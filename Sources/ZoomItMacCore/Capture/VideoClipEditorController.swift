import AppKit
import AVFoundation
import AVKit
import UniformTypeIdentifiers

private final class ClipEditorWindow: NSWindow {
    var onTogglePlay: (() -> Void)?
    var onDeleteSelection: (() -> Bool)?
    var onUndo: (() -> Bool)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { onTogglePlay?(); return }
        if (event.keyCode == 51 || event.keyCode == 117), onDeleteSelection?() == true { return }
        if event.keyCode == 6, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, onUndo?() == true { return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { close() }
}

private struct ClipSegment: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let timeRange: CMTimeRange
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let videoTrack: AVAssetTrack?
    let audioTracks: [AVAssetTrack]
    var hasAudio: Bool { !audioTracks.isEmpty }
    var durationSeconds: Double { timeRange.duration.seconds }

    static func load(asset: AVURLAsset) async -> ClipSegment {
        let dur = (try? await asset.load(.duration)) ?? .zero
        let video = try? await asset.loadTracks(withMediaType: .video).first
        let size = (try? await video?.load(.naturalSize)) ?? CGSize(width: 1920, height: 1080)
        let xform = (try? await video?.load(.preferredTransform)) ?? .identity
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        return ClipSegment(url: asset.url, asset: asset, timeRange: CMTimeRange(start: .zero, duration: dur),
                           naturalSize: size, preferredTransform: xform, videoTrack: video, audioTracks: audio)
    }

    func sliced(startOffset: Double, endOffset: Double) -> ClipSegment? {
        let len = endOffset - startOffset
        guard len > 0.01 else { return nil }
        let ts = timeRange.start.timescale > 0 ? timeRange.start.timescale : 600
        let newStart = CMTimeAdd(timeRange.start, CMTime(seconds: startOffset, preferredTimescale: ts))
        return ClipSegment(url: url, asset: asset, timeRange: CMTimeRange(start: newStart, duration: CMTime(seconds: len, preferredTimescale: ts)),
                           naturalSize: naturalSize, preferredTransform: preferredTransform, videoTrack: videoTrack, audioTracks: audioTracks)
    }
}

/// Recording review & clip editor (lightweight trim/mute + advanced append/delete/transitions).
@MainActor
final class VideoClipEditorController: NSObject, NSWindowDelegate, VideoTimelineViewDelegate {
    enum JoinKind: Equatable { case append, delete }
    enum Transition: CaseIterable {
        case none, fadeThroughBlack
        var title: String {
            switch self {
            case .none: AppLocalization.string("recording.editor.transition.none", defaultValue: "No Transition")
            case .fadeThroughBlack: AppLocalization.string("recording.editor.transition.fade_to_black", defaultValue: "Fade to Black")
            }
        }
    }

    private struct EditSnapshot {
        var segments: [ClipSegment]; var joinKinds: [JoinKind]; var joinTransitions: [Transition]
        var trimStart: Double; var trimEnd: Double
    }
    private struct BuiltComposition {
        let composition: AVMutableComposition
        let videoComposition: AVMutableVideoComposition?
        let audioMix: AVMutableAudioMix?
    }
    private struct ActiveAudioSegment { let start: CMTime; let end: CMTime }

    private var window: NSWindow?
    private var activeExportSession: AVAssetExportSession?
    private var activeExportURL: URL?
    private var playerView: AVPlayerView!
    private var player: AVPlayer?
    private var timeline: VideoTimelineView!
    private var playButton: NSButton!
    private var positionLabel: NSTextField!
    private var deleteButton: NSButton?
    private var transitionPopup: NSPopUpButton?
    private var volumeButton: NSButton!
    private var volumeSlider: NSSlider!

    private var segments: [ClipSegment] = []
    private var joinKinds: [JoinKind] = []
    private var joinTransitions: [Transition] = []
    private var selectedTransition: Transition = .none
    private var undoStack: [EditSnapshot] = []
    private var pendingDeleteStart: Double?
    private var pendingDeleteEnd: Double?
    private var duration: Double = 0
    private var trimStart: Double = 0
    private var trimEnd: Double = 0
    private var isPlaying = false
    private var playbackVolume: Float = 1
    private var lastAudibleVolume: Float = 1
    private var isMuted = false
    private var timeObserver: Any?
    private var exporting = false
    private var didFinish = false
    private var originalURL: URL!
    private var suggestedName = ""
    private var outputProfile = RecordingOutputStrategy.defaultMovieProfile
    private var presentationMode: RecordingEditorPresentationMode = .lightweight
    private var onSave: ((URL) -> Void)?
    private var onCancel: (() -> Void)?

    var preferredWindowLevel: NSWindow.Level { .normal }

    func present(tempURL: URL, suggestedName: String,
                 outputProfile: MovieRecordingProfile = RecordingOutputStrategy.defaultMovieProfile,
                 mode: RecordingEditorPresentationMode = .lightweight,
                 onSave: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.originalURL = tempURL; self.suggestedName = suggestedName; self.presentationMode = mode
        self.outputProfile = outputProfile; self.onSave = onSave; self.onCancel = onCancel
        Task { @MainActor in
            let seg = await ClipSegment.load(asset: AVURLAsset(url: tempURL))
            self.segments = [seg]; self.joinKinds = []; self.joinTransitions = []; self.undoStack = []
            self.selectedTransition = .none; self.pendingDeleteStart = nil; self.pendingDeleteEnd = nil
            self.duration = max(seg.durationSeconds, 0.1); self.trimStart = 0; self.trimEnd = self.duration
            self.playbackVolume = 1; self.lastAudibleVolume = 1; self.isMuted = false
            self.buildWindow(); self.rebuildPlayer(); self.syncTimeline()
        }
    }

    // MARK: - Window

    private func buildWindow() {
        let win = ClipEditorWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        win.title = AppLocalization.string(presentationMode == .lightweight ? "recording.editor.window.result_title" : "recording.editor.window.advanced_title",
                                           defaultValue: presentationMode == .lightweight ? "DoraZoom: Recording Result" : "DoraZoom: Advanced Editor")
        win.minSize = NSSize(width: 560, height: 400); win.center(); win.delegate = self; win.isReleasedWhenClosed = false
        win.level = preferredWindowLevel; win.hidesOnDeactivate = false
        win.onTogglePlay = { [weak self] in self?.togglePlay() }
        win.onDeleteSelection = { [weak self] in self?.commitPendingDeleteFromShortcut() ?? false }
        win.onUndo = { [weak self] in self?.undoLastEdit() ?? false }

        let content = NSView(); win.contentView = content
        playerView = AVPlayerView(); playerView.controlsStyle = .none; playerView.videoGravity = .resizeAspect
        playerView.wantsLayer = true; playerView.layer?.backgroundColor = NSColor.black.cgColor
        playerView.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(playerView)

        timeline = VideoTimelineView(); timeline.delegate = self; timeline.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(timeline)

        positionLabel = NSTextField(labelWithString: "0:00.00")
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); positionLabel.textColor = .secondaryLabelColor
        playButton = transportButton("play.fill", #selector(togglePlay))
        let controls = NSStackView(views: [transportButton("backward.end.fill", #selector(skipStart)),
                                           transportButton("backward.fill", #selector(stepBack)), playButton,
                                           transportButton("forward.fill", #selector(stepForward)),
                                           transportButton("forward.end.fill", #selector(skipEnd))])
        controls.spacing = 14; controls.alignment = .centerY

        volumeButton = transportButton("speaker.wave.2.fill", #selector(toggleMute))
        volumeButton.contentTintColor = .secondaryLabelColor
        volumeButton.toolTip = AppLocalization.string("recording.editor.audio.mute", defaultValue: "Mute")
        volumeSlider = NSSlider(value: Double(playbackVolume), minValue: 0, maxValue: 1, target: self, action: #selector(volumeChanged))
        volumeSlider.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let volume = NSStackView(views: [volumeButton, volumeSlider]); volume.spacing = 6; volume.alignment = .centerY

        let transport = NSView(); transport.translatesAutoresizingMaskIntoConstraints = false
        [positionLabel!, controls, volume].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; transport.addSubview($0) }
        content.addSubview(transport)

        func actionBtn(_ key: String, _ def: String, _ sel: Selector) -> NSButton {
            let b = NSButton(title: AppLocalization.string(key, defaultValue: def), target: self, action: sel); b.bezelStyle = .rounded; return b
        }
        let cancel = actionBtn("common.cancel", "Cancel", #selector(cancel))
        let save = actionBtn("recording.editor.action.export", "Export…", #selector(save)); save.keyEquivalent = "\r"
        let reveal = actionBtn("recording.editor.action.reveal_in_finder", "Show in Finder", #selector(revealOriginalInFinder))

        let bottomViews: [NSView]
        if presentationMode == .lightweight {
            deleteButton = nil; transitionPopup = nil
            bottomViews = [reveal, actionBtn("recording.editor.action.advanced_editing", "Advanced Editing…", #selector(showAdvancedEditor)), NSView(), cancel, save]
        } else {
            let append = actionBtn("recording.editor.action.append", "Append…", #selector(appendClip))
            let del = actionBtn("recording.editor.action.delete_range", "Delete Range", #selector(commitPendingDelete))
            del.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil); del.imagePosition = .imageLeading
            del.contentTintColor = .systemRed; del.isEnabled = false
            del.toolTip = AppLocalization.string("recording.editor.action.delete_range_help", defaultValue: "Delete the selected timeline range (Delete). Use Command-Z to undo.")
            deleteButton = del
            let tLabel = NSTextField(labelWithString: AppLocalization.string("recording.editor.transition.label", defaultValue: "Transition:")); tLabel.textColor = .secondaryLabelColor
            let popup = NSPopUpButton(); popup.addItems(withTitles: Transition.allCases.map(\.title))
            popup.selectItem(at: Transition.allCases.firstIndex(of: selectedTransition) ?? 0)
            popup.target = self; popup.action = #selector(transitionChanged); transitionPopup = popup
            let tControls = NSStackView(views: [tLabel, popup]); tControls.spacing = 6; tControls.alignment = .centerY
            bottomViews = [reveal, append, del, tControls, NSView(), cancel, save]
        }
        let bottom = NSStackView(views: bottomViews); bottom.spacing = 12; bottom.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(bottom)

        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            playerView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            playerView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            timeline.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: 12),
            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            timeline.heightAnchor.constraint(equalToConstant: 70),
            transport.topAnchor.constraint(equalTo: timeline.bottomAnchor, constant: 8),
            transport.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            transport.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            transport.heightAnchor.constraint(equalToConstant: 32),
            positionLabel.leadingAnchor.constraint(equalTo: transport.leadingAnchor), positionLabel.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            controls.centerXAnchor.constraint(equalTo: transport.centerXAnchor), controls.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            volume.trailingAnchor.constraint(equalTo: transport.trailingAnchor), volume.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            bottom.topAnchor.constraint(equalTo: transport.bottomAnchor, constant: 16),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])

        self.window = win; AppPresentation.presentWindow(win, activate: false)
        DispatchQueue.main.async { [weak self, weak win] in
            guard let self, !self.didFinish, let win, self.window === win else { return }
            if !AppPresentation.isSilentTestMode {
                DoraZoomAppIcon.apply(); NSApp.setActivationPolicy(.regular); DoraZoomAppIcon.apply()
            }
            AppPresentation.presentWindow(win, activate: true)
        }
        syncTimeline()
    }

    private func transportButton(_ symbol: String, _ action: Selector) -> NSButton {
        let b = HoverButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: action)
        b.bezelStyle = .regularSquare; b.isBordered = false; b.contentTintColor = .labelColor
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    // MARK: - Player & Timeline

    private func rebuildPlayer() {
        if let obs = timeObserver { player?.removeTimeObserver(obs); timeObserver = nil }
        let comp = buildComposition()
        duration = max(comp.composition.duration.seconds, 0.1)
        if trimEnd <= 0 || trimEnd > duration { trimEnd = duration }
        let item = AVPlayerItem(asset: comp.composition)
        item.videoComposition = comp.videoComposition; item.audioMix = comp.audioMix
        let p = AVPlayer(playerItem: item); p.volume = playbackVolume; p.isMuted = isMuted
        player = p; playerView.player = p
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        seek(trimStart); syncVolumeButton(); syncTimeline()
    }

    private func tick(_ pos: Double) {
        timeline.position = pos; positionLabel.stringValue = VideoTimelineView.format(pos - trimStart)
        if isPlaying && pos >= trimEnd - 0.02 { seek(trimStart); pause() }
    }

    private func seek(_ t: Double) {
        let clamped = max(0, min(t, duration))
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        timeline.position = clamped; positionLabel.stringValue = VideoTimelineView.format(clamped - trimStart)
    }

    private func syncTimeline() {
        timeline.duration = duration; timeline.trimStart = trimStart; timeline.trimEnd = trimEnd
        var bound = 0.0, appMarks: [Double] = [], delMarks: [Double] = []
        for i in 0..<max(0, segments.count - 1) {
            bound += segments[i].durationSeconds
            if joinKinds[i] == .append { appMarks.append(bound) } else { delMarks.append(bound) }
        }
        timeline.clipBoundaries = appMarks; timeline.deleteJoinMarkers = delMarks
    }

    @objc private func togglePlay() { isPlaying ? pause() : play() }
    private func play() {
        if (player?.currentTime().seconds ?? 0) >= trimEnd - 0.02 { seek(trimStart) }
        player?.play(); isPlaying = true; playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
    }
    private func pause() {
        player?.pause(); isPlaying = false; playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
    }
    @objc private func skipStart() { pause(); seek(trimStart) }
    @objc private func skipEnd() { pause(); seek(trimEnd) }
    @objc private func stepBack() { pause(); seek(max(trimStart, (player?.currentTime().seconds ?? 0) - 2)) }
    @objc private func stepForward() { pause(); seek(min(trimEnd, (player?.currentTime().seconds ?? 0) + 2)) }
    @objc private func volumeChanged() {
        let v = volumeSlider.floatValue; playbackVolume = v; player?.volume = v
        if v > 0 { lastAudibleVolume = v; isMuted = false } else { isMuted = true }
        player?.isMuted = isMuted; syncVolumeButton()
    }
    @objc private func toggleMute() {
        if isMuted || volumeSlider.floatValue <= 0 {
            isMuted = false
            if volumeSlider.floatValue <= 0 { volumeSlider.floatValue = max(lastAudibleVolume, 0.5); playbackVolume = volumeSlider.floatValue }
        } else { lastAudibleVolume = volumeSlider.floatValue; isMuted = true }
        player?.volume = volumeSlider.floatValue; player?.isMuted = isMuted; syncVolumeButton()
    }

    private func syncVolumeButton() {
        guard let volumeButton else { return }
        let v = volumeSlider?.floatValue ?? 0, muted = isMuted || v <= 0
        let sym = muted ? "speaker.slash.fill" : (v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
        let title = AppLocalization.string(muted ? "recording.editor.audio.unmute" : "recording.editor.audio.mute", defaultValue: muted ? "Unmute" : "Mute")
        volumeButton.image = NSImage(systemSymbolName: sym, accessibilityDescription: title)
        volumeButton.toolTip = title; volumeButton.contentTintColor = muted ? .secondaryLabelColor : .labelColor
        volumeSlider?.isEnabled = !muted
    }

    private var exportVolume: Float { RecordingResultAudioPolicy.exportVolume(sliderVolume: playbackVolume, isMuted: isMuted) }

    func timelineDidScrub(to position: Double, scrubbing: Bool) { pause(); seek(position) }
    func timelineDidChangeSelection(start: Double, end: Double) {
        pause(); trimStart = start; trimEnd = end
        if let p = player?.currentTime().seconds, p < start || p > end { seek(start) }
        positionLabel.stringValue = VideoTimelineView.format((player?.currentTime().seconds ?? start) - trimStart)
    }
    func timelineDidChangePendingDelete(start: Double, end: Double) {
        pendingDeleteStart = start; pendingDeleteEnd = end; syncDeleteButton()
    }
    func timelineDidCommitDeleteSelection() { _ = commitPendingDeleteFromShortcut() }
    func timelineDidRequestUndo() { _ = undoLastEdit() }

    private func syncDeleteButton() {
        if let s = pendingDeleteStart, let e = pendingDeleteEnd { deleteButton?.isEnabled = (e - s) >= 0.05 }
        else { deleteButton?.isEnabled = false }
    }

    // MARK: - Edits (Append, Delete, Transitions, Undo)

    @objc private func revealOriginalInFinder() { NSWorkspace.shared.activateFileViewerSelecting([originalURL]) }
    @objc private func showAdvancedEditor() {
        guard presentationMode == .lightweight else { return }
        let frame = window?.frame
        presentationMode = .advanced; window?.delegate = nil; window?.orderOut(nil); window = nil
        buildWindow(); if let frame { window?.setFrame(frame, display: true) }
        rebuildPlayer(); syncTimeline()
    }
    @objc private func transitionChanged() {
        guard let idx = transitionPopup?.indexOfSelectedItem, Transition.allCases.indices.contains(idx) else { return }
        selectedTransition = Transition.allCases[idx]
        guard !joinTransitions.isEmpty else { return }
        pushUndoSnapshot(); pause()
        joinTransitions = Array(repeating: selectedTransition, count: joinTransitions.count)
        rebuildPlayer()
    }

    @objc private func appendClip() {
        pause()
        let open = NSOpenPanel()
        open.title = AppLocalization.string("recording.editor.append.open_panel.title", defaultValue: "Select a Video to Append")
        open.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]; open.canChooseDirectories = false; open.allowsMultipleSelection = false
        guard open.runModal() == .OK, let url = open.url else { return }
        Task { @MainActor [weak self] in
            let seg = await ClipSegment.load(asset: AVURLAsset(url: url))
            guard let self, !self.didFinish, seg.durationSeconds > 0.01, seg.videoTrack != nil else { return }
            self.pushUndoSnapshot()
            let wasAtEnd = abs(self.trimEnd - self.duration) < 0.05
            self.segments.append(seg); self.joinKinds.append(.append); self.joinTransitions.append(self.selectedTransition)
            self.rebuildPlayer()
            if wasAtEnd { self.trimEnd = self.duration; self.syncTimeline() }
        }
    }

    @objc private func commitPendingDelete() { _ = commitPendingDeleteFromShortcut() }
    private func commitPendingDeleteFromShortcut() -> Bool {
        guard presentationMode == .advanced, let s = pendingDeleteStart, let e = pendingDeleteEnd, (e - s) >= 0.05 else { return false }
        deleteRange(start: s, end: e); return true
    }

    private func pushUndoSnapshot() {
        undoStack.append(EditSnapshot(segments: segments, joinKinds: joinKinds, joinTransitions: joinTransitions, trimStart: trimStart, trimEnd: trimEnd))
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    private func undoLastEdit() -> Bool {
        guard let snap = undoStack.popLast() else { return false }
        pause()
        segments = snap.segments; joinKinds = snap.joinKinds; joinTransitions = snap.joinTransitions
        trimStart = snap.trimStart; trimEnd = snap.trimEnd
        pendingDeleteStart = nil; pendingDeleteEnd = nil
        timeline.clearPendingDeleteSelection(); syncDeleteButton(); rebuildPlayer(); return true
    }

    private func deleteRange(start: Double, end: Double) {
        let dStart = max(0, min(start, duration)), dEnd = max(0, min(end, duration)), dDur = dEnd - dStart
        guard dDur >= 0.05 else { return }
        guard duration - dDur >= 0.05 else { AppPresentation.beep(); return }

        var newSegs: [ClipSegment] = [], newKinds: [JoinKind] = [], newTrans: [Transition] = []
        var cursor = 0.0, deletedSinceLastKept = false, pendingKind: JoinKind = .append, pendingTr: Transition = selectedTransition
        func appendKept(_ seg: ClipSegment, viaDelete: Bool) {
            if !newSegs.isEmpty {
                newKinds.append(viaDelete ? .delete : pendingKind)
                newTrans.append(viaDelete ? selectedTransition : pendingTr)
            }
            newSegs.append(seg); deletedSinceLastKept = false
        }
        for (i, seg) in segments.enumerated() {
            let s0 = cursor, s1 = cursor + seg.durationSeconds
            if i > 0 { pendingKind = joinKinds[i - 1]; pendingTr = joinTransitions[i - 1] }
            if s1 <= dStart || s0 >= dEnd {
                appendKept(seg, viaDelete: deletedSinceLastKept)
            } else {
                if dStart > s0, let left = seg.sliced(startOffset: 0, endOffset: dStart - s0) { appendKept(left, viaDelete: deletedSinceLastKept) }
                deletedSinceLastKept = true
                if dEnd < s1, let right = seg.sliced(startOffset: dEnd - s0, endOffset: seg.durationSeconds) { appendKept(right, viaDelete: true) }
            }
            cursor = s1
        }
        guard !newSegs.isEmpty else { AppPresentation.beep(); return }

        pushUndoSnapshot(); pause()
        let oldStart = trimStart, oldEnd = trimEnd
        segments = newSegs; joinKinds = newKinds; joinTransitions = newTrans
        let mapped = Self.mappedTrimAfterDelete(oldTrimStart: oldStart, oldTrimEnd: oldEnd, deleteStart: dStart, deleteEnd: dEnd, newDuration: max(0.05, duration - dDur))
        trimStart = mapped.start; trimEnd = mapped.end
        rebuildPlayer()
        let clamped = Self.mappedTrimAfterDelete(oldTrimStart: trimStart, oldTrimEnd: trimEnd, deleteStart: 0, deleteEnd: 0, newDuration: duration)
        trimStart = clamped.start; trimEnd = clamped.end
        seek(min(dStart, duration))
        pendingDeleteStart = nil; pendingDeleteEnd = nil
        timeline.clearPendingDeleteSelection(); syncDeleteButton(); syncTimeline()
    }

    static func mappedTrimAfterDelete(oldTrimStart: Double, oldTrimEnd: Double, deleteStart: Double, deleteEnd: Double,
                                      newDuration: Double, minSpan: Double = 0.05) -> (start: Double, end: Double) {
        let dDur = max(0, deleteEnd - deleteStart)
        func map(_ t: Double) -> Double { t <= deleteStart ? t : (t >= deleteEnd ? t - dDur : deleteStart) }
        let safeDur = max(0, newDuration), span = min(minSpan, safeDur)
        var s = min(max(0, map(oldTrimStart)), safeDur), e = min(max(0, map(oldTrimEnd)), safeDur)
        if e - s < span {
            if s + span <= safeDur { e = s + span } else { e = safeDur; s = max(0, safeDur - span) }
        }
        return (s, e)
    }

    static func nonOverlappingAudioFadeDurations(segmentDuration: Double, hasFadeIn: Bool, hasFadeOut: Bool, requestedFade: Double) -> (fadeIn: Double, fadeOut: Double) {
        let safe = max(0, segmentDuration), req = max(0, requestedFade)
        if hasFadeIn && hasFadeOut { let h = min(req, safe / 2); return (h, h) }
        return (hasFadeIn ? min(req, safe) : 0, hasFadeOut ? min(req, safe) : 0)
    }

    // MARK: - Save & Composition

    @objc private func cancel() { finish(result: nil) }
    @objc private func save() {
        guard !exporting else { return }
        pause()
        let untouched = segments.count == 1 && segments[0].url == originalURL &&
            CMTimeCompare(segments[0].timeRange.start, .zero) == 0 && trimStart < 0.05 && (duration - trimEnd) < 0.05 &&
            !RecordingResultAudioPolicy.requiresExport(sliderVolume: playbackVolume, isMuted: isMuted)
        if untouched { finish(result: originalURL); return }

        exporting = true
        let comp = buildComposition()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(RecordingFileNaming.temporaryMovieFilename(profile: outputProfile))
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: comp.composition, presetName: AVAssetExportPresetHighestQuality) else {
            exporting = false
            NSAlert(error: ScreenCaptureError.recordingFailed).runModal()
            return
        }
        session.outputURL = out; session.outputFileType = outputProfile.avFileType
        session.videoComposition = comp.videoComposition; session.audioMix = comp.audioMix
        session.timeRange = CMTimeRange(start: CMTime(seconds: trimStart, preferredTimescale: 600),
                                        end: CMTime(seconds: trimEnd, preferredTimescale: 600))
        activeExportSession = session
        activeExportURL = out
        nonisolated(unsafe) let exp = session
        exp.exportAsynchronously {
            Task { @MainActor [weak self] in
                guard let self else {
                    try? FileManager.default.removeItem(at: out)
                    return
                }
                self.exporting = false
                self.activeExportSession = nil
                self.activeExportURL = nil
                if self.didFinish {
                    try? FileManager.default.removeItem(at: out)
                    return
                }
                if exp.status == .completed {
                    self.finish(result: out)
                } else {
                    try? FileManager.default.removeItem(at: out)
                    // Never silently fall back to unedited/unmuted originalURL on export failure.
                    NSAlert(error: exp.error ?? ScreenCaptureError.recordingFailed).runModal()
                }
            }
        }
    }

    func windowWillClose(_ notification: Notification) { if !didFinish { finish(result: nil) } }

    private func finish(result: URL?) {
        guard !didFinish else { return }
        didFinish = true; pause()
        if result == nil {
            activeExportSession?.cancelExport()
            if let out = activeExportURL { try? FileManager.default.removeItem(at: out) }
        }
        activeExportSession = nil
        activeExportURL = nil
        if let obs = timeObserver { player?.removeTimeObserver(obs); timeObserver = nil }
        player = nil; window?.delegate = nil; window?.orderOut(nil); window = nil
        NSApp.setActivationPolicy(.accessory)
        if let result { onSave?(result) } else { onCancel?() }
        onSave = nil; onCancel = nil
    }

    private func buildComposition() -> BuiltComposition {
        let comp = AVMutableComposition()
        let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let aTracks = (0..<maxAudioTracks()).map { _ in comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }.compactMap { $0 }
        var aActive: [[ActiveAudioSegment]] = Array(repeating: [], count: aTracks.count)
        var cursor = CMTime.zero, joinTimes: [CMTime] = [], instructions: [AVMutableVideoCompositionInstruction] = []
        let targetSize = segments.first.map { displaySize(of: $0) } ?? CGSize(width: 1920, height: 1080)

        for (i, seg) in segments.enumerated() {
            if i > 0 { joinTimes.append(cursor) }
            if let sv = seg.videoTrack, let vt = vTrack {
                try? vt.insertTimeRange(seg.timeRange, of: sv, at: cursor)
                let instr = AVMutableVideoCompositionInstruction(); instr.timeRange = CMTimeRange(start: cursor, duration: seg.timeRange.duration)
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: vt)
                layer.setTransform(aspectFitTransform(for: seg, into: targetSize), at: cursor)
                instr.layerInstructions = [layer]; instructions.append(instr)
            }
            for (ti, sa) in seg.audioTracks.enumerated() where ti < aTracks.count {
                try? aTracks[ti].insertTimeRange(seg.timeRange, of: sa, at: cursor)
                aActive[ti].append(ActiveAudioSegment(start: cursor, end: CMTimeAdd(cursor, seg.timeRange.duration)))
            }
            cursor = CMTimeAdd(cursor, seg.timeRange.duration)
        }

        let fadeDur = CMTime(seconds: 1.0, preferredTimescale: 600)
        var vComp: AVMutableVideoComposition?
        if segments.count > 1 || joinTransitions.contains(.fadeThroughBlack) {
            let vc = AVMutableVideoComposition(); vc.renderSize = targetSize; vc.frameDuration = CMTime(value: 1, timescale: 30)
            vc.instructions = applyTransitions(to: instructions, joinTimes: joinTimes, fadeDuration: fadeDur)
            vComp = vc
        }
        return BuiltComposition(composition: comp, videoComposition: vComp,
                                audioMix: buildAudioMix(audioTracks: aTracks, activeSegments: aActive, joinTimes: joinTimes, fadeDuration: fadeDur))
    }

    private func maxAudioTracks() -> Int {
        segments.map(\.audioTracks.count).max() ?? 0
    }

    private func displaySize(of seg: ClipSegment) -> CGSize {
        let r = CGRect(origin: .zero, size: seg.naturalSize).applying(seg.preferredTransform)
        return CGSize(width: max(2, round(abs(r.width))), height: max(2, round(abs(r.height))))
    }

    private func aspectFitTransform(for seg: ClipSegment, into target: CGSize) -> CGAffineTransform {
        let r = CGRect(origin: .zero, size: seg.naturalSize).applying(seg.preferredTransform)
        let norm = seg.preferredTransform.concatenating(CGAffineTransform(translationX: -r.minX, y: -r.minY))
        let scale = min(target.width / max(1, r.width), target.height / max(1, r.height))
        let dx = (target.width - r.width * scale) / 2, dy = (target.height - r.height * scale) / 2
        return norm.concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: dx, y: dy))
    }

    private func applyTransitions(to instructions: [AVMutableVideoCompositionInstruction], joinTimes: [CMTime], fadeDuration: CMTime) -> [AVMutableVideoCompositionInstruction] {
        guard instructions.count > 1 else { return instructions }
        for (i, jt) in joinTimes.enumerated() where i < joinTransitions.count && joinTransitions[i] == .fadeThroughBlack && (i + 1) < instructions.count {
            if let prev = instructions[i].layerInstructions.first as? AVMutableVideoCompositionLayerInstruction {
                let d = min(fadeDuration.seconds, instructions[i].timeRange.duration.seconds / 2)
                if d > 0 {
                    let f = CMTime(seconds: d, preferredTimescale: fadeDuration.timescale)
                    prev.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0, timeRange: CMTimeRange(start: CMTimeSubtract(jt, f), duration: f))
                }
            }
            if let next = instructions[i + 1].layerInstructions.first as? AVMutableVideoCompositionLayerInstruction {
                let d = min(fadeDuration.seconds, instructions[i + 1].timeRange.duration.seconds / 2)
                if d > 0 {
                    next.setOpacityRamp(fromStartOpacity: 0, toEndOpacity: 1, timeRange: CMTimeRange(start: jt, duration: CMTime(seconds: d, preferredTimescale: fadeDuration.timescale)))
                }
            }
        }
        return instructions
    }

    private func buildAudioMix(audioTracks: [AVMutableCompositionTrack], activeSegments: [[ActiveAudioSegment]], joinTimes: [CMTime], fadeDuration: CMTime) -> AVMutableAudioMix? {
        guard !audioTracks.isEmpty else { return nil }
        let fades = zip(joinTimes, joinTransitions).filter { $0.1 == .fadeThroughBlack }
        let needsVol = RecordingResultAudioPolicy.requiresExport(sliderVolume: playbackVolume, isMuted: isMuted)
        guard !fades.isEmpty || needsVol else { return nil }
        let mix = AVMutableAudioMix()
        let sameTime: (CMTime, CMTime) -> Bool = { abs(CMTimeSubtract($0, $1).seconds) < 0.01 }
        mix.inputParameters = audioTracks.enumerated().map { idx, track in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(exportVolume, at: .zero)
            for seg in activeSegments[idx] {
                let d = Self.nonOverlappingAudioFadeDurations(
                    segmentDuration: max(0, CMTimeSubtract(seg.end, seg.start).seconds),
                    hasFadeIn: fades.contains { sameTime(seg.start, $0.0) },
                    hasFadeOut: fades.contains { sameTime(seg.end, $0.0) },
                    requestedFade: fadeDuration.seconds
                )
                if d.fadeIn > 0 {
                    let f = CMTime(seconds: d.fadeIn, preferredTimescale: fadeDuration.timescale)
                    p.setVolume(0, at: seg.start); p.setVolumeRamp(fromStartVolume: 0, toEndVolume: exportVolume, timeRange: CMTimeRange(start: seg.start, duration: f))
                    p.setVolume(exportVolume, at: CMTimeAdd(seg.start, f))
                }
                if d.fadeOut > 0 {
                    let f = CMTime(seconds: d.fadeOut, preferredTimescale: fadeDuration.timescale)
                    let fs = CMTimeSubtract(seg.end, f)
                    p.setVolume(exportVolume, at: fs); p.setVolumeRamp(fromStartVolume: exportVolume, toEndVolume: 0, timeRange: CMTimeRange(start: fs, duration: f))
                    p.setVolume(0, at: seg.end)
                }
            }
            return p
        }
        return mix
    }
}
