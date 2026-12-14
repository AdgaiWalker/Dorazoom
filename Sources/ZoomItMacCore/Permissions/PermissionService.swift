import AppKit
import AVFoundation

struct PermissionStatus: Equatable { var isGranted: Bool }
enum MicrophonePermission: Equatable { case granted, denied, notDetermined }
struct PermissionState: Equatable { var screenCapture: PermissionStatus }

protocol PermissionService {
    func currentState() -> PermissionState
    func requestScreenCaptureAccess() -> Bool
    func openSystemSettings()
    func microphoneStatus() -> MicrophonePermission
    func requestMicrophoneAccess(completion: (@MainActor @Sendable () -> Void)?)
    func openMicrophoneSettings()
    func cameraStatus() -> MicrophonePermission
    func requestCameraAccess(completion: (@MainActor @Sendable () -> Void)?)
    func openCameraSettings()
}

final class SystemPermissionService: PermissionService {
    func currentState() -> PermissionState {
        PermissionState(screenCapture: PermissionStatus(isGranted: CGPreflightScreenCaptureAccess()))
    }
    func requestScreenCaptureAccess() -> Bool { CGRequestScreenCaptureAccess() }
    func openSystemSettings() { openPrivacy("Privacy_ScreenCapture") }
    func microphoneStatus() -> MicrophonePermission { mediaStatus(for: .audio) }
    func cameraStatus() -> MicrophonePermission { mediaStatus(for: .video) }
    func openMicrophoneSettings() { openPrivacy("Privacy_Microphone") }
    func openCameraSettings() { openPrivacy("Privacy_Camera") }

    func requestMicrophoneAccess(completion: (@MainActor @Sendable () -> Void)? = nil) {
        requestMedia(.audio, completion: completion)
    }
    func requestCameraAccess(completion: (@MainActor @Sendable () -> Void)? = nil) {
        requestMedia(.video, completion: completion)
    }

    private func mediaStatus(for type: AVMediaType) -> MicrophonePermission {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    private func requestMedia(_ type: AVMediaType, completion: (@MainActor @Sendable () -> Void)?) {
        AVCaptureDevice.requestAccess(for: type) { _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    static func openPrivacyAnchor(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    private func openPrivacy(_ anchor: String) {
        Self.openPrivacyAnchor(anchor)
    }
}

enum ScreenRecordingPermissionPromptChoice: Equatable, Sendable { case continueToSystemPrompt, cancel }
@MainActor protocol ScreenRecordingPermissionPrompting: AnyObject { func promptForScreenRecordingAccess() -> ScreenRecordingPermissionPromptChoice }

@MainActor
final class SystemScreenRecordingPermissionPrompter: ScreenRecordingPermissionPrompting {
    func promptForScreenRecordingAccess() -> ScreenRecordingPermissionPromptChoice {
        let alert = NSAlert()
        alert.messageText = AppLocalization.string("screen_recording_permission.title", defaultValue: "DoraZoom Needs Screen Recording Access")
        alert.informativeText = AppLocalization.string("screen_recording_permission.message", defaultValue: "Zoom, drawing, screenshots, screen recording, and panorama capture require macOS to let DoraZoom read screen content.\n\nIf DoraZoom is already turned on in System Settings after an update, select it, click “−” at the bottom-left to remove the old entry, then add or drag DoraZoom back in.\n\nAfter you grant access, macOS may ask DoraZoom to quit. DoraZoom will reopen automatically. Then try Control+1, Control+2, or Control+6 again.")
        alert.addButton(withTitle: AppLocalization.string("permission_prompt.continue", defaultValue: "Continue"))
        alert.addButton(withTitle: AppLocalization.string("permission_prompt.not_now", defaultValue: "Not Now"))
        return alert.runModal() == .alertFirstButtonReturn ? .continueToSystemPrompt : .cancel
    }
}

@MainActor
enum ScreenRecordingPrompt {
    @discardableResult
    static func ensureGranted(
        _ service: PermissionService,
        permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
        permissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter(),
        prompter: ScreenRecordingPermissionPrompting = SystemScreenRecordingPermissionPrompter(),
        now: Date = Date()
    ) -> Bool {
        let prompted = permissionArbiter.hasPrompted(.screenCapture)
        let state = PermissionGate.state(for: PermissionGateSnapshot(
            kind: .screenCapture,
            systemReport: .screenCapture(isGranted: service.currentState().screenCapture.isGranted),
            isRequestInFlight: permissionArbiter.inFlight == .screenCapture,
            isWaitingForSettings: prompted,
            restartRequired: permissionArbiter.isRestartPending(.screenCapture),
            hasUserBeenPrompted: prompted
        ))
        if state.canProceed {
            permissionArbiter.clearRestartPending(.screenCapture)
            return true
        }
        guard state.canRequestAuthorization else {
            if state == .waitingForSettings || state == .requiresRestart {
                permissionArbiter.onWaitingForScreenRecordingSettings?()
            }
            return false
        }
        guard permissionArbiter.beginFlow(.screenCapture) else { return false }
        guard prompter.promptForScreenRecordingAccess() == .continueToSystemPrompt else {
            permissionArbiter.endFlow(); return false
        }
        permissionRelaunchCoordinator?.notePermissionFlowMayRequireRelaunch(now: now)
        permissionArbiter.markRestartPending(.screenCapture)
        permissionArbiter.waitForSettings(.screenCapture)
        permissionArbiter.onArmScreenRecordingGuide?()
        _ = service.requestScreenCaptureAccess()
        return false
    }
}
