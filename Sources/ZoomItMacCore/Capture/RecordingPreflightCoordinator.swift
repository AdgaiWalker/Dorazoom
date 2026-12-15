import AppKit
import SwiftUI

@MainActor
final class SystemRecordingPreflightProvider {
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

private struct RecordingPreflightView: View {
    let plan: RecordingPreflightPlan
    @State var audioSelection: RecordingPreflightAudioSelection
    let onProceed: (RecordingPreflightAudioSelection) -> Void
    let onCancel: () -> Void

    private var titleText: String {
        switch plan.decision {
        case .ready: AppLocalization.string("recording.preflight.decision.ready", defaultValue: "Ready to Record")
        case .requiresConfirmation: AppLocalization.string("recording.preflight.decision.confirm_warnings", defaultValue: "Review the Warnings")
        case .blocked: AppLocalization.string("recording.preflight.decision.blocked", defaultValue: "Recording Cannot Start")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(titleText).font(.system(size: 18, weight: .semibold))
            ForEach(Array(plan.rows.enumerated()), id: \.offset) { _, row in
                rowView(row)
            }
            HStack(spacing: 10) {
                if plan.decision != .blocked {
                    Button(plan.decision == .ready
                           ? AppLocalization.string("recording.preflight.action.start", defaultValue: "Start Recording")
                           : AppLocalization.string("recording.preflight.action.start_anyway", defaultValue: "Start Anyway")) {
                        onProceed(audioSelection)
                    }
                    .keyboardShortcut(.defaultAction)
                }
                Button(AppLocalization.string("common.cancel", defaultValue: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(minWidth: 440, alignment: .leading)
    }

    @ViewBuilder
    private func rowView(_ row: RecordingPreflightRow) -> some View {
        let symbol = switch row.status { case .ready: "✓"; case .disabled: "—"; case .warning: "!"; case .blocked: "×" }
        if row.kind == .systemAudio || row.kind == .microphone {
            let isSys = row.kind == .systemAudio
            HStack(spacing: 8) {
                Toggle(
                    isSys
                        ? AppLocalization.string("recording.preflight.checkbox.system_audio", defaultValue: "Record system audio")
                        : AppLocalization.string("recording.preflight.checkbox.microphone", defaultValue: "Record microphone"),
                    isOn: Binding(
                        get: { isSys ? audioSelection.systemAudio : audioSelection.microphone },
                        set: { if isSys { audioSelection.systemAudio = $0 } else { audioSelection.microphone = $0 } }
                    )
                )
                .toggleStyle(.checkbox)
                Text(AppLocalization.format("recording.preflight.row.audio_detail", defaultValue: "%@ %@", symbol, row.detail))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        } else {
            let name = switch row.kind {
            case .target: AppLocalization.string("recording.preflight.row.target", defaultValue: "Target")
            case .disk: AppLocalization.string("recording.preflight.row.disk", defaultValue: "Disk")
            case .systemAudio: AppLocalization.string("recording.preflight.row.system_audio", defaultValue: "System Audio")
            case .microphone: AppLocalization.string("recording.preflight.row.microphone", defaultValue: "Microphone")
            case .camera: AppLocalization.string("recording.preflight.row.camera", defaultValue: "Camera")
            }
            Text(AppLocalization.format("recording.preflight.row.summary", defaultValue: "%@  %@: %@", symbol, name, row.detail))
                .font(.system(size: 13))
        }
    }
}

@MainActor
final class RecordingPreflightWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private(set) var renderedPlan: RecordingPreflightPlan?
    private var onProceed: ((RecordingPreflightAudioSelection) -> Void)?
    private var onCancel: (() -> Void)?

    func present(_ plan: RecordingPreflightPlan, audioSelection: RecordingPreflightAudioSelection,
                 onProceed: @escaping (RecordingPreflightAudioSelection) -> Void, onCancel: @escaping () -> Void) {
        close(invokeCancel: false)
        renderedPlan = plan; self.onProceed = onProceed; self.onCancel = onCancel
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = AppLocalization.string("recording.preflight.window.title", defaultValue: "Recording Check")
        w.level = .normal; w.isReleasedWhenClosed = false; w.delegate = self
        let hosting = NSHostingController(rootView: RecordingPreflightView(
            plan: plan,
            audioSelection: audioSelection,
            onProceed: { [weak self] sel in let cb = self?.onProceed; self?.close(invokeCancel: false); cb?(sel) },
            onCancel: { [weak self] in self?.close(invokeCancel: true) }
        ))
        hosting.sizingOptions = .preferredContentSize
        w.contentViewController = hosting
        w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); self.window = w
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window { close(invokeCancel: true) }
    }

    private func close(invokeCancel: Bool) {
        let cb = invokeCancel ? onCancel : nil
        onProceed = nil; onCancel = nil; renderedPlan = nil
        let w = window; window = nil; w?.delegate = nil; w?.orderOut(nil); cb?()
    }
}
