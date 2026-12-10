import AppKit

@MainActor
protocol RecordingPreflightProviding {
    func input(targetName: String, targetAvailable: Bool, settings: AppSettings) -> RecordingPreflightInput
}

@MainActor
final class SystemRecordingPreflightProvider: RecordingPreflightProviding {
    private let permissionService: PermissionService
    private let minimumAvailableBytes: Int64

    init(permissionService: PermissionService, minimumAvailableBytes: Int64 = 512 * 1_024 * 1_024) {
        self.permissionService = permissionService; self.minimumAvailableBytes = minimumAvailableBytes
    }

    func input(targetName: String, targetAvailable: Bool, settings: AppSettings) -> RecordingPreflightInput {
        RecordingPreflightInput(
            targetName: targetName, targetAvailable: targetAvailable,
            availableDiskBytes: availableDiskBytes(), requiredDiskBytes: minimumAvailableBytes,
            systemAudio: settings.recordSystemAudio ? .enabled(permission: .allowed, availability: .available, level: .unknown) : .disabled,
            microphone: source(enabled: settings.recordMicrophone, permission: permissionService.microphoneStatus(),
                               available: AudioDevices.microphone(forID: settings.microphoneDeviceID) != nil, measuresLevel: true),
            camera: source(enabled: settings.webcamEnabled, permission: permissionService.cameraStatus(),
                           available: VideoDevices.camera(forID: settings.webcamDeviceID) != nil, measuresLevel: false)
        )
    }

    private func source(enabled: Bool, permission: MicrophonePermission, available: Bool, measuresLevel: Bool) -> RecordingPreflightSource {
        guard enabled else { return .disabled }
        let perm: RecordingPreflightPermission = permission == .granted ? .allowed : (permission == .denied ? .denied : .notRequested)
        return .enabled(permission: perm, availability: available ? .available : .unavailable, level: measuresLevel ? .unknown : .notApplicable)
    }

    private func availableDiskBytes() -> Int64 {
        let vals = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return vals?.volumeAvailableCapacityForImportantUsage ?? vals?.volumeAvailableCapacity.map(Int64.init) ?? 0
    }
}

@MainActor
final class RecordingPreflightWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var renderedPlan: RecordingPreflightPlan?
    private var audioSelection = RecordingPreflightAudioSelection(settings: .defaults)
    private var onProceed: ((RecordingPreflightAudioSelection) -> Void)?
    private var onCancel: (() -> Void)?

    func present(_ plan: RecordingPreflightPlan, audioSelection: RecordingPreflightAudioSelection,
                 onProceed: @escaping (RecordingPreflightAudioSelection) -> Void, onCancel: @escaping () -> Void) {
        close(invokeCancel: false)
        renderedPlan = plan; self.audioSelection = audioSelection; self.onProceed = onProceed; self.onCancel = onCancel
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = AppLocalization.string("recording.preflight.window.title", defaultValue: "Recording Check")
        w.level = .normal; w.isReleasedWhenClosed = false; w.delegate = self; w.contentView = makeContent(plan)
        w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); self.window = w
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window { close(invokeCancel: true) }
    }

    private func makeContent(_ plan: RecordingPreflightPlan) -> NSView {
        let titleText = switch plan.decision {
        case .ready: AppLocalization.string("recording.preflight.decision.ready", defaultValue: "Ready to Record")
        case .requiresConfirmation: AppLocalization.string("recording.preflight.decision.confirm_warnings", defaultValue: "Review the Warnings")
        case .blocked: AppLocalization.string("recording.preflight.decision.blocked", defaultValue: "Recording Cannot Start")
        }
        let title = NSTextField(labelWithString: titleText); title.font = .systemFont(ofSize: 18, weight: .semibold)

        let rows = plan.rows.map { row -> NSView in
            let symbol = switch row.status { case .ready: "✓"; case .disabled: "—"; case .warning: "!"; case .blocked: "×" }
            let name = switch row.kind {
            case .target: AppLocalization.string("recording.preflight.row.target", defaultValue: "Target")
            case .disk: AppLocalization.string("recording.preflight.row.disk", defaultValue: "Disk")
            case .systemAudio: AppLocalization.string("recording.preflight.row.system_audio", defaultValue: "System Audio")
            case .microphone: AppLocalization.string("recording.preflight.row.microphone", defaultValue: "Microphone")
            case .camera: AppLocalization.string("recording.preflight.row.camera", defaultValue: "Camera")
            }
            if row.kind == .systemAudio || row.kind == .microphone {
                let isSys = row.kind == .systemAudio
                let cb = NSButton(
                    checkboxWithTitle: isSys
                        ? AppLocalization.string("recording.preflight.checkbox.system_audio", defaultValue: "Record system audio")
                        : AppLocalization.string("recording.preflight.checkbox.microphone", defaultValue: "Record microphone"),
                    target: self, action: isSys ? #selector(systemAudioChanged(_:)) : #selector(microphoneChanged(_:))
                )
                cb.state = (isSys ? audioSelection.systemAudio : audioSelection.microphone) ? .on : .off; cb.font = .systemFont(ofSize: 13)
                let detail = NSTextField(labelWithString: AppLocalization.format("recording.preflight.row.audio_detail", defaultValue: "%@ %@", symbol, row.detail))
                detail.font = .systemFont(ofSize: 12); detail.textColor = .secondaryLabelColor
                let s = NSStackView(views: [cb, detail]); s.orientation = .horizontal; s.spacing = 8; return s
            }
            let lbl = NSTextField(labelWithString: AppLocalization.format("recording.preflight.row.summary", defaultValue: "%@  %@: %@", symbol, name, row.detail))
            lbl.font = .systemFont(ofSize: 13); return lbl
        }

        let cancel = NSButton(title: AppLocalization.string("common.cancel", defaultValue: "Cancel"), target: self, action: #selector(cancelPressed))
        cancel.bezelStyle = .rounded
        var buttons = [cancel]
        if plan.decision != .blocked {
            let proceed = NSButton(
                title: plan.decision == .ready
                    ? AppLocalization.string("recording.preflight.action.start", defaultValue: "Start Recording")
                    : AppLocalization.string("recording.preflight.action.start_anyway", defaultValue: "Start Anyway"),
                target: self, action: #selector(proceedPressed)
            )
            proceed.bezelStyle = .rounded; proceed.keyEquivalent = "\r"; buttons.insert(proceed, at: 0)
        }
        let buttonRow = NSStackView(views: buttons); buttonRow.orientation = .horizontal; buttonRow.spacing = 10
        let stack = NSStackView(views: [title] + rows + [buttonRow])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        return stack
    }

    @objc private func proceedPressed() { let cb = onProceed, sel = audioSelection; close(invokeCancel: false); cb?(sel) }
    @objc private func systemAudioChanged(_ sender: NSButton) { audioSelection.systemAudio = sender.state == .on }
    @objc private func microphoneChanged(_ sender: NSButton) { audioSelection.microphone = sender.state == .on }
    @objc private func cancelPressed() { close(invokeCancel: true) }

    private func close(invokeCancel: Bool) {
        let cb = invokeCancel ? onCancel : nil
        onProceed = nil; onCancel = nil; renderedPlan = nil
        let w = window; window = nil; w?.delegate = nil; w?.orderOut(nil); cb?()
    }
}
