import Foundation

enum PermissionKind: CaseIterable, Equatable, Hashable, Sendable { case screenCapture, inputListening, inputPosting, microphone, camera }
enum PermissionSystemReport: Equatable, Sendable {
    case granted, notDetermined, denied, inconclusive
    static func screenCapture(isGranted: Bool) -> Self { isGranted ? .granted : .inconclusive }
    static func eventAccess(isGranted: Bool) -> Self { isGranted ? .granted : .inconclusive }
    static func media(_ status: MicrophonePermission) -> Self {
        switch status {
        case .granted: .granted
        case .notDetermined: .notDetermined
        case .denied: .denied
        }
    }
}

enum PermissionGateState: Equatable, Sendable {
    case available, needsUserAction, requesting, waitingForSettings, requiresRestart, denied, unavailable
    var canProceed: Bool { self == .available }
    var canRequestAuthorization: Bool { self == .needsUserAction }
}

struct PermissionGateSnapshot: Equatable, Sendable {
    var kind: PermissionKind
    var systemReport: PermissionSystemReport
    var isAvailableInBuild: Bool = true
    var isRequestInFlight: Bool = false
    var isWaitingForSettings: Bool = false
    var restartRequired: Bool = false
    var hasUserBeenPrompted: Bool = false
}

enum PermissionGate {
    static func state(for snapshot: PermissionGateSnapshot) -> PermissionGateState {
        guard snapshot.isAvailableInBuild else { return .unavailable }
        switch snapshot.systemReport {
        case .granted: return .available
        case .denied: return .denied
        case .notDetermined: return snapshot.isRequestInFlight ? .requesting : .needsUserAction
        case .inconclusive:
            if snapshot.isRequestInFlight { return .requesting }
            if snapshot.isWaitingForSettings || snapshot.hasUserBeenPrompted {
                return snapshot.restartRequired ? .requiresRestart : .waitingForSettings
            }
            return .needsUserAction
        }
    }
}

@MainActor
final class PermissionFlowArbiter {
    private(set) var inFlight: PermissionKind?
    private var prompted: Set<PermissionKind> = []
    private var restartPending: Set<PermissionKind> = []
    var onArmScreenRecordingGuide: (@MainActor () -> Void)?
    var onWaitingForScreenRecordingSettings: (@MainActor () -> Void)?

    @discardableResult
    func beginFlow(_ kind: PermissionKind) -> Bool {
        guard inFlight == nil else { return false }
        inFlight = kind; prompted.insert(kind); return true
    }

    func waitForSettings(_ kind: PermissionKind) { if inFlight == kind { inFlight = nil } }
    func endFlow() { inFlight = nil }
    func hasPrompted(_ kind: PermissionKind) -> Bool { prompted.contains(kind) }
    func markRestartPending(_ kind: PermissionKind) { restartPending.insert(kind) }
    func clearRestartPending(_ kind: PermissionKind) { restartPending.remove(kind) }
    func isRestartPending(_ kind: PermissionKind) -> Bool { restartPending.contains(kind) }
    func prepareForRelaunch() { inFlight = nil }
    func reset() { inFlight = nil; prompted.removeAll(); restartPending.removeAll() }
}
