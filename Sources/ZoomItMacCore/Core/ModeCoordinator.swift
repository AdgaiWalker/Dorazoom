import AppKit

@MainActor
final class ModeCoordinator {
    private let captureService: ScreenCaptureService
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let viewportController: ZoomViewportController
    private let annotationController: AnnotationController
    private let overlayController: OverlayWindowController
    private let windowCaptureService: WindowCaptureService
    private let recordingRecoveryStore: RecordingRecoveryStoring
    private let pasteCompatibilityCoordinator: PasteCompatibilityCoordinator
    private let feedbackAdapter: FeedbackPresentationAdapter
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?
    private let screenRecordingPermissionArbiter: PermissionFlowArbiter

    private lazy var snipController = SnipController(
        captureService: captureService, displayManager: displayManager, permissionService: permissionService,
        settingsStore: settingsStore, fileAccess: fileAccess, permissionRelaunchCoordinator: permissionRelaunchCoordinator,
        screenRecordingPermissionArbiter: screenRecordingPermissionArbiter, windowCaptureService: windowCaptureService,
        onPasteboardOutput: { [weak self] in self?.handleSnipPasteboardOutput($0) },
        onSnipCaptured: { [weak self] image, action, targetPID in
            self?.recordSnipPersonalContext(image: image, action: action, targetProcessID: targetPID)
        }
    )
    private lazy var recordingController = RecordingController(
        captureService: captureService, windowCaptureService: windowCaptureService, displayManager: displayManager, permissionService: permissionService,
        settingsStore: settingsStore, permissionRelaunchCoordinator: permissionRelaunchCoordinator,
        screenRecordingPermissionArbiter: screenRecordingPermissionArbiter,
        preflightProvider: SystemRecordingPreflightProvider(permissionService: permissionService),
        preflightWindowController: RecordingPreflightWindowController(),
        recoveryStore: recordingRecoveryStore
    )
    private lazy var panoramaController = PanoramaController(
        displayManager: displayManager, permissionService: permissionService, settingsStore: settingsStore,
        fileAccess: fileAccess, permissionRelaunchCoordinator: permissionRelaunchCoordinator,
        screenRecordingPermissionArbiter: screenRecordingPermissionArbiter
    )
    private lazy var breakTimerController = BreakTimerController(
        displayManager: displayManager, captureService: captureService, settingsStore: settingsStore
    )
#if !DORAZOOM_APP_STORE
    private lazy var demoTypeController = DemoTypeController(settingsStore: settingsStore)
#endif

    private(set) var mode: AppMode = .idle {
        didSet {
            if (oldValue == .typing) != (mode == .typing) { onTextEditingStateChanged?(mode == .typing) }
            onModeChanged?(mode)
        }
    }
    private var modeBeforeTyping: AppMode = .staticZoom
    private var isActivatingOverlay = false
    private var isActivatingBreakTimer = false
    private var overlaySessionID: UInt64 = 0
    private var isExiting = false
    private var isAutoRedacting = false
    private var isSharingLink = false
    private var isSnipping = false
    private let shareLinkUploader: ShareLinkUploader
    private let copyStringToPasteboard: @MainActor (String) -> Int
    private var isRecordingActive = false
    private var isRecordingPaused = false
    private var liveCaptureSession: LiveCaptureSession?
    private var activeContextScene: PersonalContextScene?
    private var lastExternalScene: PersonalContextScene?
    private var lastExternalPID: pid_t?
    private var didRecordContextInCurrentOverlaySession = false
    nonisolated(unsafe) private var workspaceActivationObserver: NSObjectProtocol?
    private var sessionStartDate: Date?
    private var sessionInitialPreset: HabitProjection.Preset?
    private var userOverrodePreset = false

    var currentLauncherRecordingStatus: LauncherRecordingStatus {
        guard isRecordingActive else { return .idle }
        return isRecordingPaused ? .paused : .recording
    }

    var onModeChanged: ((AppMode) -> Void)?
    var onBeginLiveZoomNavigation: (() -> Void)?
    var onEndLiveZoomNavigation: (() -> Void)?
    var onRecordingStateChanged: ((Bool) -> Void)?
    var onTextEditingStateChanged: ((Bool) -> Void)?

    init(
        settingsStore: SettingsStore, fileAccess: FileAccessService = FileAccessService(),
        permissionService: PermissionService, displayManager: DisplayManager,
        captureService: ScreenCaptureService, windowCaptureService: WindowCaptureService,
        overlayController: OverlayWindowController, annotationController: AnnotationController,
        viewportController: ZoomViewportController, feedbackAdapter: FeedbackPresentationAdapter,
        recordingRecoveryStore: RecordingRecoveryStoring,
        permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
        screenRecordingPermissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter(),
        pasteCompatibilityCoordinator: PasteCompatibilityCoordinator = PasteCompatibilityCoordinator(
            permissionRequester: SystemInputCompatibilityPermissionRequester()
        ),
        shareLinkUploader: ShareLinkUploader = ShareLinkUploader(),
        copyStringToPasteboard: @escaping @MainActor (String) -> Int = { ImageExporter.copyStringToPasteboard($0) }
    ) {
        self.settingsStore = settingsStore; self.fileAccess = fileAccess; self.permissionService = permissionService
        self.displayManager = displayManager; self.captureService = captureService
        self.windowCaptureService = windowCaptureService; self.overlayController = overlayController
        self.annotationController = annotationController; self.viewportController = viewportController
        self.feedbackAdapter = feedbackAdapter; self.recordingRecoveryStore = recordingRecoveryStore
        self.permissionRelaunchCoordinator = permissionRelaunchCoordinator
        self.screenRecordingPermissionArbiter = screenRecordingPermissionArbiter
        self.pasteCompatibilityCoordinator = pasteCompatibilityCoordinator
        self.shareLinkUploader = shareLinkUploader
        self.copyStringToPasteboard = copyStringToPasteboard
        seedAndObserveExternalApplications()
    }

    deinit {
        if let obs = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    func handle(_ command: AppCommand) {
        if isSnipping {
            switch command {
            case .activateStaticZoom, .activateLiveZoom, .activateDrawWithoutZoom, .snipRegion, .snipPreviousRegion, .snipWindowAtPointer, .snipOcr, .zoomIn, .zoomOut, .adjustZoomFromScroll:
                return
            default: break
            }
        }
        if LiveZoomCommandPolicy.effect(mode: mode, command: command) == .toggleDrawingWithinLiveZoom {
            if mode == .liveZoom { overlayController.toggleDrawingMode() }
            return
        }
        switch command {
        case .activateStaticZoom: activateOverlay(target: .staticZoom)
        case .activateLiveZoom: activateOverlay(target: .liveZoom)
        case .activateDrawWithoutZoom: activateOverlay(target: .drawOnly)
        case .snipRegion(let save): startSnip(action: save ? .saveImage : .copyImage)
        case .snipPreviousRegion: startPreviousRegionSnip()
        case .snipWindowAtPointer: startWindowSnip()
        case .snipOcr: startSnip(action: .recognizeText)
        case .toggleRecording(let scope): toggleRecording(scope)
        case .toggleRecordingPause:
            switch recordingController.togglePause() {
            case .pause:
                isRecordingPaused = true
                feedbackAdapter.present(.warning(AppLocalization.string("recording_feedback.paused", defaultValue: "Recording paused")))
                onRecordingStateChanged?(isRecordingActive)
            case .resume:
                isRecordingPaused = false
                feedbackAdapter.present(.warning(AppLocalization.string("recording_feedback.resumed", defaultValue: "Recording resumed")))
                onRecordingStateChanged?(isRecordingActive)
            case .reject: break
            }
        case .startPanorama(let save): togglePanorama(save: save)
        case .toggleBreakTimer: toggleBreakTimer()
        case .startDemoType, .resetDemoType:
#if !DORAZOOM_APP_STORE
            if command == .startDemoType { demoTypeController.startOrStop() } else { demoTypeController.reset() }
#endif
        case .exit: animateExit()
        case .zoomIn: zoomStep(inward: true)
        case .zoomOut: zoomStep(inward: false)
        case .adjustZoomFromScroll(let dy, let precise): adjustZoomFromScroll(scrollingDeltaY: dy, isPrecise: precise)
        case .undo: annotationController.undo(); overlayController.requestRedraw()
        case .clear: annotationController.clear(); overlayController.requestRedraw()
        case .autoRedactSecrets: performAutoRedactSecrets()
        case .shareLink: performShareLink()
        case .setTool(let tool):
            annotationController.currentTool = tool
            if let initial = sessionInitialPreset, initial.tool != tool { userOverrodePreset = true }
            if tool == .redact { annotationController.currentStyle.color = .black; annotationController.currentStyle.alpha = 1 }
            else if tool == .blur { annotationController.currentStyle.alpha = 1 }
            presentToolFeedback(tool: tool)
        case .setColor(let color):
            annotationController.currentStyle.color = color; annotationController.currentStyle.alpha = 1
            if let initial = sessionInitialPreset, initial.color != color { userOverrodePreset = true }
            presentToolFeedback(tool: annotationController.currentTool)
        case .setHighlightColor(let color):
            annotationController.currentStyle.color = color; annotationController.currentStyle.alpha = AnnotationStyle.highlightAlpha
            presentToolFeedback(tool: .highlighter)
        case .setCanvas(let bg):
            annotationController.setCanvasBackground(bg); overlayController.requestRedraw()
            presentToolFeedback(tool: annotationController.currentTool)
        case .increasePenWidth:
            annotationController.currentStyle.rootWidth += 1; presentToolFeedback(tool: annotationController.currentTool)
        case .decreasePenWidth:
            annotationController.currentStyle.rootWidth = max(1, annotationController.currentStyle.rootWidth - 1)
            presentToolFeedback(tool: annotationController.currentTool)
        case .toggleTyping(let rightAligned):
            if mode == .typing { mode = modeBeforeTyping }
            else { modeBeforeTyping = mode; mode = .typing; annotationController.beginTypingSession(rightAligned: rightAligned) }
            overlayController.updateInteractionMode(mode); overlayController.requestRedraw()
            feedbackAdapter.present(.modeEntered(.typing(rightAligned: rightAligned)))
        case .increaseFontSize: annotationController.increaseFontSize(); saveFontSize(); overlayController.requestRedraw()
        case .decreaseFontSize: annotationController.decreaseFontSize(); saveFontSize(); overlayController.requestRedraw()
        }
    }

    private func saveFontSize() {
        var s = settingsStore.load(); s.typingFontSize = annotationController.typingFontSize; settingsStore.save(s)
    }

    private func presentToolFeedback(tool: AnnotationTool) {
        feedbackAdapter.present(.toolChanged(tool: tool, color: annotationController.currentStyle.color,
                                             width: annotationController.currentStyle.rootWidth, canvas: annotationController.canvasBackground))
    }

    private func performAutoRedactSecrets() {
        guard mode == .staticZoom || mode == .drawOnly || mode == .liveZoom, !isExiting, !isAutoRedacting else { return }
        guard let scanTarget = overlayController.captureImageForSecretScan() else { return }
        isAutoRedacting = true
        let expectedSession = overlaySessionID
        Task { @MainActor [weak self] in
            defer { self?.isAutoRedacting = false }
            let viewRects = await SecretRedactionScanner.scanImage(scanTarget.image, contentSize: scanTarget.viewportSize)
            guard let self, self.overlaySessionID == expectedSession, self.mode != .idle, !self.isExiting else { return }
            let contentRects = viewRects.map(scanTarget.mapViewRectToContent)
            let applied = self.annotationController.applyBatchRedactions(contentRects, tool: .redact)
            if applied > 0 {
                self.overlayController.requestRedraw()
                self.feedbackAdapter.present(.completed(.secretsRedacted(count: applied)))
            } else {
                self.feedbackAdapter.present(.warning(AppLocalization.string(
                    "feedback.warning.no_secrets_found",
                    defaultValue: "No sensitive text detected"
                )))
            }
        }
    }

    private func performShareLink() {
        guard mode == .staticZoom || mode == .drawOnly || mode == .liveZoom, !isExiting, !isSharingLink else { return }
        guard let image = overlayController.captureImageForShare(),
              let pngData = MCPHandoffSpool.encodePNG(image)
        else {
            feedbackAdapter.present(.error(AppLocalization.string(
                "feedback.share.failed",
                defaultValue: "Could not create share link"
            )))
            return
        }

        let cleanContext = overlayController.captureCleanImageForContext()
        let shareTool = annotationController.currentTool
        let shareColor = annotationController.currentStyle.color
        isSharingLink = true
        feedbackAdapter.present(.warning(AppLocalization.string(
            "feedback.share.uploading",
            defaultValue: "Creating share link…"
        )))

        let uploader = shareLinkUploader
        let lang = Locale.preferredLanguages.first
        let expectedSession = overlaySessionID
        Task { @MainActor [weak self] in
            defer { self?.isSharingLink = false }
            do {
                let result = try await uploader.upload(pngData: pngData, source: "macos", lang: lang)
                guard let self else { return }
                _ = self.copyStringToPasteboard(result.url.absoluteString)
                if let cleanContext {
                    self.didRecordContextInCurrentOverlaySession = true
                    self.recordPersonalContext(
                        cleanImage: cleanContext.image,
                        annotations: cleanContext.annotations,
                        viewportSize: cleanContext.viewportSize,
                        tool: shareTool,
                        color: shareColor,
                        intent: "annotate.share_link",
                        artifactRef: result.url.absoluteString
                    )
                }
                if self.overlaySessionID == expectedSession,
                   self.mode == .staticZoom || self.mode == .drawOnly || self.mode == .liveZoom, !self.isExiting {
                    self.animateExit()
                }
                self.feedbackAdapter.present(.completed(.shareLinkCopied))
            } catch {
                self?.feedbackAdapter.present(.error(AppLocalization.string(
                    "feedback.share.failed",
                    defaultValue: "Could not create share link"
                )))
            }
        }
    }

    private func activateOverlay(target: AppMode) {
        guard !isActivatingOverlay, !isActivatingBreakTimer else { return }
        guard mode == .idle else { animateExit(); return }
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator,
                                                  permissionArbiter: screenRecordingPermissionArbiter) else { return }
        guard let display = displayManager.activeDisplay() else { AppPresentation.beep(); return }

        captureActiveForegroundScene()
        isActivatingOverlay = true
        switch target {
        case .staticZoom: feedbackAdapter.present(.modeEntered(.staticZoom))
        case .liveZoom: feedbackAdapter.present(.modeEntered(.liveZoom))
        case .drawOnly: feedbackAdapter.present(.modeEntered(.drawing(live: false)))
        default: break
        }

        Task { @MainActor in
            defer { isActivatingOverlay = false }
            do {
                let frame = try await captureDisplayForOverlay(display)
                guard mode == .idle, !isExiting, !isSnipping else { return }
                overlaySessionID &+= 1
                let s = settingsStore.load()
                let isDrawOnly = target == .drawOnly
                viewportController.configure(for: frame, initialZoom: isDrawOnly ? 1 : s.defaultZoomFactor)
                annotationController.reset()
                annotationController.currentStyle.rootWidth = s.rootPenWidth
                annotationController.typingFontName = s.typingFontName
                annotationController.typingFontSize = s.typingFontSize
                applyHabitPresetIfEnabled(settings: s)
                if !isDrawOnly && s.animateZoom {
                    viewportController.beginZoomInAnimation(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                }
                overlayController.show(
                    frame: frame, viewportController: viewportController, annotationController: annotationController,
                    smoothImage: s.smoothImage, settingsStore: settingsStore, fileAccess: fileAccess,
                    excludeFromScreenCapture: target == .liveZoom,
                    commandSink: { [weak self] in self?.handle($0) },
                    onPasteboardOutput: { [weak self] in self?.handleSnipPasteboardOutput($0) },
                    onContextArtifactCaptured: { [weak self] cleanImage, annotations, viewportSize, tool, color, intent, artifactRef in
                        self?.didRecordContextInCurrentOverlaySession = true
                        self?.recordPersonalContext(
                            cleanImage: cleanImage,
                            annotations: annotations,
                            viewportSize: viewportSize,
                            tool: tool,
                            color: color,
                            intent: intent,
                            artifactRef: artifactRef
                        )
                    },
                    onRegionSnipCaptured: { [weak self] image, action, targetPID in
                        self?.recordSnipPersonalContext(image: image, action: action, targetProcessID: targetPID)
                    }
                )
                mode = target
                if target == .liveZoom || target == .drawOnly { overlayController.updateInteractionMode(target) }
                if target == .liveZoom {
                    let session = LiveCaptureSession(
                        frameHandler: { [weak self] liveFrame in
                            guard let self, self.mode == .liveZoom || self.isExiting else { return }
                            self.overlayController.updateLiveFrame(liveFrame)
                        },
                        onStreamStopped: { [weak self] error in
                            guard let self,
                                  self.mode == .liveZoom || (self.mode == .typing && self.modeBeforeTyping == .liveZoom) else { return }
                            self.exitActiveMode()
                            if let error {
                                self.feedbackAdapter.present(.error(error.localizedDescription))
                            }
                        }
                    )
                    liveCaptureSession = session
                    let excluded = [overlayController.overlayWindowNumber, recordingController.webcamWindowNumberForScreenCaptureExclusion].compactMap { $0 }
                    try await session.start(display: display, excludingWindowNumbers: excluded)
                    guard mode == .liveZoom || (mode == .typing && modeBeforeTyping == .liveZoom), !isExiting else {
                        await session.stop()
                        stopLiveCapture()
                        return
                    }
                    onBeginLiveZoomNavigation?()
                }
                if !isDrawOnly && s.animateZoom { overlayController.runZoomAnimation() }
            } catch {
                if mode != .idle {
                    exitActiveMode()
                } else if target == .liveZoom {
                    stopLiveCapture()
                }
                feedbackAdapter.present(.error(error.localizedDescription))
            }
        }
    }

    static func exitsOnZoomOutFloor(mode _: AppMode) -> Bool { false }

    private func zoomStep(inward: Bool) {
        guard mode == .staticZoom || mode == .liveZoom || mode == .typing, !isExiting else { return }
        let s = settingsStore.load(), cur = viewportController.targetZoomFactor
        let target: CGFloat
        if inward {
            guard cur < s.maximumZoomFactor else { return }
            target = cur < 2 ? 2 : min(s.maximumZoomFactor, cur * 2)
        } else {
            guard cur > s.minimumZoomFactor else {
                if Self.exitsOnZoomOutFloor(mode: mode) { animateExit() }; return
            }
            target = cur <= 2 ? max(s.minimumZoomFactor, cur * 0.75) : cur / 2
        }
        applyZoom(to: target, animate: s.animateZoom)
    }

    private func adjustZoomFromScroll(scrollingDeltaY: CGFloat, isPrecise: Bool) {
        guard mode == .staticZoom || mode == .liveZoom || mode == .typing, !isExiting else { return }
        let s = settingsStore.load(), cur = viewportController.targetZoomFactor
        let target = ZoomScrollInputPolicy.targetZoomFactor(current: cur, scrollingDeltaY: scrollingDeltaY, isPrecise: isPrecise,
                                                            minimum: s.minimumZoomFactor, maximum: s.maximumZoomFactor)
        guard abs(target - cur) > 0.0001 else { return }
        applyZoom(to: target, animate: s.animateZoom)
    }

    private func applyZoom(to target: CGFloat, animate: Bool) {
        feedbackAdapter.present(.zoomChanged(factor: target))
        if animate {
            viewportController.animateZoom(to: target, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            overlayController.runZoomAnimation()
        } else {
            viewportController.setZoomFactor(target); overlayController.requestRedraw()
        }
    }

    private func captureDisplayForOverlay(_ display: DisplayDescriptor) async throws -> CapturedFrame {
        let excluded = recordingController.webcamWindowNumberForScreenCaptureExclusion.map { [$0] } ?? []
        return try await captureService.captureDisplay(display, excludingWindowNumbers: excluded)
    }

    private func animateExit() {
        guard mode != .idle, !isExiting else { return }
        overlayController.commitActiveTextEditingIfNeeded()
        if !didRecordContextInCurrentOverlaySession,
           !overlayController.hasEmittedContextInSession,
           !annotationController.annotationSnapshot.isEmpty,
           let cleanContext = overlayController.captureCleanImageForContext() {
            didRecordContextInCurrentOverlaySession = true
            let exitTool = annotationController.currentTool
            let exitColor = annotationController.currentStyle.color
            recordPersonalContext(
                cleanImage: cleanContext.image,
                annotations: cleanContext.annotations,
                viewportSize: cleanContext.viewportSize,
                tool: exitTool,
                color: exitColor,
                intent: "annotate.exit_with_drawings",
                artifactRef: nil
            )
        }
        isExiting = true
        viewportController.animateZoom(to: 1, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        overlayController.runZoomAnimation { [weak self] in self?.exitActiveMode() }
    }

    private func exitActiveMode() {
        overlaySessionID &+= 1
        if mode == .breakTimer { breakTimerController.close(); mode = .idle; isExiting = false; return }
        stopLiveCapture(); overlayController.close(); annotationController.reset(); mode = .idle; isExiting = false
    }

    private func startSnip(action: SnipAction) {
        guard !isSnipping, !isActivatingOverlay, !isActivatingBreakTimer else { AppPresentation.beep(); return }
        if mode == .idle {
            captureActiveForegroundScene()
        }
        switch action {
        case .copyImage: feedbackAdapter.present(.modeEntered(.regionSelection(.screenshotToClipboard)))
        case .saveImage: feedbackAdapter.present(.modeEntered(.regionSelection(.screenshotToFile)))
        case .recognizeText: feedbackAdapter.present(.modeEntered(.regionSelection(.ocrToClipboard)))
        }
        switch mode {
        case .idle:
            isSnipping = true; snipController.begin(action: action) { [weak self] in self?.isSnipping = false }
        case .staticZoom, .liveZoom, .drawOnly, .typing:
            isSnipping = true
            overlayController.beginRegionSnip(action: action, onPasteboardOutput: { [weak self] in self?.handleSnipPasteboardOutput($0) }) { [weak self] in
                self?.isSnipping = false
            }
        default: AppPresentation.beep()
        }
    }

    private func startPreviousRegionSnip() {
        guard mode == .idle else { startSnip(action: .copyImage); return }
        guard !isSnipping else { AppPresentation.beep(); return }
        captureActiveForegroundScene()
        feedbackAdapter.present(.modeEntered(.regionSelection(.screenshotToClipboard)))
        isSnipping = true; snipController.beginPreviousRegion { [weak self] in self?.isSnipping = false }
    }

    private func startWindowSnip() {
        guard !isSnipping else { AppPresentation.beep(); return }
        captureActiveForegroundScene()
        feedbackAdapter.present(.modeEntered(.regionSelection(.screenshotToClipboard)))
        isSnipping = true; snipController.beginWindowAtPointer { [weak self] in self?.isSnipping = false }
    }

    private func handleSnipPasteboardOutput(_ output: SnipPasteboardOutput) {
        pasteCompatibilityCoordinator.screenshotCopied(changeCount: output.changeCount)
        feedbackAdapter.present(.completed(output.feedbackCompletion))
    }

    func openTrimEditor() { recordingController.openForTrim() }

    private func toggleRecording(_ scope: RecordingScope) {
        recordingController.overlayFrameProvider = { [weak self] r in self?.overlayController.captureFrameForRecording(sourceRect: r) }
        recordingController.onWillShowSaveDialog = { [weak self] in self?.overlayController.prepareForPresentedWindow(); self?.exitActiveMode() }
        recordingController.toggle(scope: scope) { [weak self] active in
            self?.isRecordingActive = active
            if !active { self?.isRecordingPaused = false }
            self?.onRecordingStateChanged?(active)
        }
    }

    private func togglePanorama(save: Bool) {
        feedbackAdapter.present(.modeEntered(.panorama(save: save)))
        panoramaController.onWillShowSaveDialog = { [weak self] in
            if let self, self.mode != .idle {
                self.overlayController.prepareForPresentedWindow()
                self.exitActiveMode()
            }
        }
        panoramaController.toggle(save: save) { _ in }
    }

    private func toggleBreakTimer() {
        if mode == .breakTimer { breakTimerController.close(); mode = .idle; isExiting = false; return }
        guard !isActivatingBreakTimer, !isActivatingOverlay, !isSnipping else { return }
        guard mode == .idle else { animateExit(); return }
        isActivatingBreakTimer = true
        feedbackAdapter.present(.modeEntered(.timer))
        Task { @MainActor in
            defer { isActivatingBreakTimer = false }
            do { try await breakTimerController.begin(settings: settingsStore.load()) { [weak self] in self?.mode = .idle }; mode = .breakTimer }
            catch { feedbackAdapter.present(.error(error.localizedDescription)) }
        }
    }

    private func stopLiveCapture() {
        onEndLiveZoomNavigation?()
        guard let session = liveCaptureSession else { return }
        liveCaptureSession = nil; Task { await session.stop() }
    }

    // MARK: - Personal Context Kernel v1

    private func seedAndObserveExternalApplications() {
        if let front = NSWorkspace.shared.frontmostApplication {
            updateLastExternalScene(from: front)
        }
        if lastExternalScene == nil, let fallback = PersonalContextStore.frontmostExternalScene() {
            lastExternalPID = fallback.pid
            lastExternalScene = fallback.scene
        }
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.updateLastExternalScene(from: app)
            }
        }
    }

    private func updateLastExternalScene(from app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier,
              !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              bundleID != "com.duola.dorazoom" else {
            return
        }
        lastExternalPID = app.processIdentifier
        lastExternalScene = PersonalContextScene(
            appID: bundleID,
            appName: app.localizedName ?? bundleID,
            windowTitle: PersonalContextStore.frontmostWindowTitle(forProcessID: app.processIdentifier)
        )
    }

    private func captureActiveForegroundScene() {
        sessionStartDate = Date()
        userOverrodePreset = false
        sessionInitialPreset = nil
        didRecordContextInCurrentOverlaySession = false
        if let front = NSWorkspace.shared.frontmostApplication {
            updateLastExternalScene(from: front)
        }
        if lastExternalScene == nil, let fallback = PersonalContextStore.frontmostExternalScene() {
            lastExternalPID = fallback.pid
            lastExternalScene = fallback.scene
        } else if let pid = lastExternalPID,
                  let freshTitle = PersonalContextStore.frontmostWindowTitle(forProcessID: pid) {
            lastExternalScene?.windowTitle = freshTitle
        }
        activeContextScene = lastExternalScene
    }

    private func recordSnipPersonalContext(
        image: CGImage,
        action: SnipAction,
        targetProcessID: pid_t? = nil
    ) {
        guard settingsStore.load().rememberAppHabits else { return }
        let resolvedScene: PersonalContextScene
        if let pid = targetProcessID,
           let app = NSRunningApplication(processIdentifier: pid),
           let bundleID = app.bundleIdentifier,
           !bundleID.isEmpty {
            resolvedScene = PersonalContextScene(
                appID: bundleID,
                appName: app.localizedName ?? bundleID,
                windowTitle: PersonalContextStore.frontmostWindowTitle(forProcessID: pid)
            )
        } else {
            resolvedScene = activeContextScene ?? lastExternalScene ?? PersonalContextScene(appID: "unknown", appName: "Unknown")
        }
        let scene = resolvedScene
        guard !PersonalContextStore.isBlacklisted(bundleID: scene.appID) else { return }
        let tStart = sessionStartDate ?? Date()
        let tEnd = Date()
        let intent: String = switch action {
        case .recognizeText: "snip.ocr"
        case .saveImage: "snip.save"
        case .copyImage: "snip.copy"
        }
        let shouldSpoolImage = (action == .copyImage || action == .saveImage)
        let size = CGSize(width: image.width, height: image.height)
        Task.detached(priority: .userInitiated) {
            let scan = await SecretRedactionScanner.recognizeWordBoxesAndSecrets(
                in: image,
                contentSize: size,
                includeSecretScan: shouldSpoolImage
            )
            let byLine = Dictionary(grouping: scan.tokens, by: \.lineIndex)
            let orderedLines = byLine.keys.sorted().map { idx in
                (byLine[idx] ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }.map(\.text).joined(separator: " ")
            }.filter { !$0.isEmpty }
            let focus = PersonalContextStore.snipFocus(fromOrderedLines: orderedLines, isOCR: action == .recognizeText)

            var artifactRef: String?
            var visualPrivacyCount = 0
            if shouldSpoolImage,
               scan.scanSucceeded,
               let safeImage = SecretRedactionScanner.redactImageForHandoff(
                   image,
                   secretRects: scan.secretRects,
                   contentSize: size
               ) {
                visualPrivacyCount = scan.secretRects.count
                artifactRef = MCPHandoffSpool.write(
                    image: safeImage,
                    calloutCount: 0,
                    privacyCount: visualPrivacyCount,
                    source: "macos"
                )?.metadata.imageFile
            }

            PersonalContextStore.append(
                tStart: tStart,
                tEnd: tEnd,
                scene: scene,
                intent: intent,
                focus: focus,
                habit: nil,
                visualPrivacyCount: visualPrivacyCount,
                artifactRef: artifactRef
            )
        }
    }

    private func applyHabitPresetIfEnabled(settings: AppSettings) {
        guard settings.rememberAppHabits, let scene = activeContextScene else { return }
        let recent = PersonalContextStore.loadRecentHabitEvents(forAppID: scene.appID, limit: 20)
        if let preset = HabitProjection.recommendedPreset(forAppID: scene.appID, events: recent) {
            annotationController.currentTool = preset.tool
            annotationController.currentStyle.color = preset.color
            annotationController.currentStyle.alpha = (preset.tool == .highlighter) ? AnnotationStyle.highlightAlpha : 1
            sessionInitialPreset = preset
        } else {
            sessionInitialPreset = HabitProjection.Preset(
                tool: annotationController.currentTool,
                color: annotationController.currentStyle.color
            )
        }
    }

    private func recordPersonalContext(
        cleanImage: CGImage,
        annotations: [Annotation],
        viewportSize: CGSize,
        tool currentTool: AnnotationTool,
        color currentColor: AnnotationColor,
        intent: String,
        artifactRef: String?
    ) {
        guard settingsStore.load().rememberAppHabits else { return }
        let scene = activeContextScene ?? lastExternalScene ?? PersonalContextScene(appID: "unknown", appName: "Unknown")
        guard !PersonalContextStore.isBlacklisted(bundleID: scene.appID) else { return }

        let tStart = sessionStartDate ?? Date()
        let tEnd = Date()
        let overrode = userOverrodePreset || (sessionInitialPreset.map { $0.tool != currentTool || $0.color != currentColor } ?? false)
        let habit: PersonalContextHabit? = annotations.isEmpty
            ? nil
            : PersonalContextHabit(
                tool: HabitProjection.toolName(currentTool),
                color: currentColor.rawValue,
                overrodePreset: overrode
            )
        let privacyCount = annotations.filter { $0.tool == .blur || $0.tool == .redact }.count

        Task.detached(priority: .userInitiated) {
            let focus = await DeicticFocusExtractor.extract(
                cleanImage: cleanImage,
                annotations: annotations,
                contentSize: viewportSize
            )
            PersonalContextStore.append(
                tStart: tStart,
                tEnd: tEnd,
                scene: scene,
                intent: intent,
                focus: focus,
                habit: habit,
                visualPrivacyCount: privacyCount,
                artifactRef: artifactRef
            )
        }
    }
}
