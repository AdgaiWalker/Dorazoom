import Foundation

enum PermissionCenterGrantState: Equatable, Sendable { case granted, notDetermined, denied, requiresRelaunch }

struct PermissionCenterInput: Equatable, Sendable {
    var screenCapture: PermissionCenterGrantState
    var inputPosting: PermissionCenterGrantState
    var inputListeningFallback: PermissionCenterGrantState
    var microphone: PermissionCenterGrantState
    var camera: PermissionCenterGrantState
    var controlVPasteEnabled: Bool
    var inputListeningFallbackNeeded: Bool
    var microphoneEnabled: Bool
    var cameraEnabled: Bool
}

enum PermissionCenterKind: Equatable, Hashable, Sendable { case screenCapture, inputPosting, inputListeningFallback, microphone, camera }
enum PermissionCenterRowState: Equatable, Sendable { case ready, notRequested, optionalNotRequested, needsSettings, restartRequired }
enum PermissionCenterAction: Equatable, Sendable { case none, requestPermission, openSystemSettings, restartApp }

struct PermissionCenterRow: Equatable, Sendable {
    var kind: PermissionCenterKind
    var purpose: String
    var state: PermissionCenterRowState
    var action: PermissionCenterAction
    var isOptional: Bool
}

struct PermissionCenterPlan: Equatable, Sendable {
    var rows: [PermissionCenterRow]
    var platformBoundary: AutomationPlatformBoundary
    func row(for kind: PermissionCenterKind) -> PermissionCenterRow? { rows.first { $0.kind == kind } }
}

enum PermissionCenterLifecycleEvent: Equatable, Sendable { case userOpenedPermissionCenter, applicationBecameActive }

struct PermissionCenterLifecyclePlan: Equatable, Sendable {
    var presentsWindow: Bool
    var refreshesRows: Bool
    var requestsSystemPermission: Bool
}

struct PermissionCapabilityDemands: Equatable, Sendable { var needsInputListening: Bool }

enum PermissionCapabilityDemandModel {
    static func demands(settings: AppSettings, hotkeyFallbackNeeded: Bool) -> PermissionCapabilityDemands {
        PermissionCapabilityDemands(needsInputListening: hotkeyFallbackNeeded || settings.recordMouseClicks || settings.recordShortcutKeys)
    }
}

enum PermissionCenterModel {
    static func plan(for input: PermissionCenterInput) -> PermissionCenterPlan {
        PermissionCenterPlan(rows: [
            row(.screenCapture, AppLocalization.string("permission_center.purpose.screen_capture", defaultValue: "Used for zoom, drawing, screenshots, and screen recording"), input.screenCapture, optional: false, enabled: true),
            row(.inputPosting, AppLocalization.string("permission_center.purpose.input_posting", defaultValue: "Used to convert ⌃V after a screenshot to native ⌘V"), input.inputPosting, optional: !input.controlVPasteEnabled, enabled: input.controlVPasteEnabled),
            row(.inputListeningFallback, AppLocalization.string("permission_center.purpose.input_listening", defaultValue: "Used to show clicks and shortcuts in recordings, or listen for fallback hotkeys"), input.inputListeningFallback, optional: true, enabled: input.inputListeningFallbackNeeded),
            row(.microphone, AppLocalization.string("permission_center.purpose.microphone", defaultValue: "Used to record your voice"), input.microphone, optional: true, enabled: input.microphoneEnabled),
            row(.camera, AppLocalization.string("permission_center.purpose.camera", defaultValue: "Used to record camera picture-in-picture"), input.camera, optional: true, enabled: input.cameraEnabled)
        ], platformBoundary: .simulatedOnly)
    }

    static func lifecyclePlan(for event: PermissionCenterLifecycleEvent) -> PermissionCenterLifecyclePlan {
        PermissionCenterLifecyclePlan(presentsWindow: event == .userOpenedPermissionCenter, refreshesRows: true, requestsSystemPermission: false)
    }

    private static func row(_ kind: PermissionCenterKind, _ purpose: String, _ grant: PermissionCenterGrantState, optional: Bool, enabled: Bool) -> PermissionCenterRow {
        let (state, action): (PermissionCenterRowState, PermissionCenterAction) = switch grant {
        case .granted: (.ready, .none)
        case .requiresRelaunch: (.restartRequired, .restartApp)
        case .notDetermined: (optional && !enabled) ? (.optionalNotRequested, .none) : (.notRequested, .requestPermission)
        case .denied: (optional && !enabled) ? (.optionalNotRequested, .none) : (.needsSettings, .openSystemSettings)
        }
        return PermissionCenterRow(kind: kind, purpose: purpose, state: state, action: action, isOptional: optional)
    }
}
