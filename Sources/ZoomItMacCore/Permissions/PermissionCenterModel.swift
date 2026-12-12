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
    var guidance: String? = nil
}

struct PermissionCenterPlan: Equatable, Sendable {
    var rows: [PermissionCenterRow]
    var platformBoundary: AutomationPlatformBoundary
    func row(for kind: PermissionCenterKind) -> PermissionCenterRow? { rows.first { $0.kind == kind } }

    /// Flags top-level launcher and menu-bar attention only when a required
    /// permission is missing, an enabled optional feature is blocked in System
    /// Settings, or a granted permission still needs a restart. Optional
    /// convenience helpers like ⌃V paste compatibility never trigger warnings.
    var requiresImmediateAttention: Bool {
        rows.contains { row in
            switch row.state {
            case .ready, .optionalNotRequested:
                false
            case .restartRequired:
                true
            case .notRequested:
                row.kind == .screenCapture
            case .needsSettings:
                row.kind != .inputPosting
            }
        }
    }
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
    static func plan(
        for input: PermissionCenterInput,
        includeInputCompatibilityRows: Bool = DemoTypeBuildAvailability.isIncludedInBuild
    ) -> PermissionCenterPlan {
        var rows: [PermissionCenterRow] = [
            row(.screenCapture, AppLocalization.string("permission_center.purpose.screen_capture", defaultValue: "Used for zoom, drawing, screenshots, and screen recording"), input.screenCapture, optional: false, enabled: true)
        ]
        if includeInputCompatibilityRows {
            rows.append(row(.inputPosting, AppLocalization.string("permission_center.purpose.input_posting", defaultValue: "Used to convert ⌃V after a screenshot to native ⌘V"), input.inputPosting, optional: !input.controlVPasteEnabled, enabled: input.controlVPasteEnabled))
            rows.append(row(.inputListeningFallback, AppLocalization.string("permission_center.purpose.input_listening", defaultValue: "Used to show clicks and shortcuts in recordings, or listen for fallback hotkeys"), input.inputListeningFallback, optional: true, enabled: input.inputListeningFallbackNeeded))
        }
        rows.append(row(.microphone, AppLocalization.string("permission_center.purpose.microphone", defaultValue: "Used to record your voice"), input.microphone, optional: true, enabled: input.microphoneEnabled))
        rows.append(row(.camera, AppLocalization.string("permission_center.purpose.camera", defaultValue: "Used to record camera picture-in-picture"), input.camera, optional: true, enabled: input.cameraEnabled))
        return PermissionCenterPlan(rows: rows, platformBoundary: .simulatedOnly)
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
        return PermissionCenterRow(
            kind: kind,
            purpose: purpose,
            state: state,
            action: action,
            isOptional: optional,
            guidance: guidance(for: kind, state: state)
        )
    }

    private static func guidance(for kind: PermissionCenterKind, state: PermissionCenterRowState) -> String? {
        switch state {
        case .ready, .optionalNotRequested:
            return nil
        case .restartRequired:
            return AppLocalization.string(
                "permission_center.guidance.restart_required",
                defaultValue: "Permission was granted. Click Restart DoraZoom to apply the change."
            )
        case .notRequested:
            switch kind {
            case .screenCapture:
                return AppLocalization.string(
                    "permission_center.guidance.screen_capture.not_requested",
                    defaultValue: "Click Request Permission, then turn on the switch next to DoraZoom in System Settings → Privacy & Security → Screen & System Audio Recording."
                )
            case .inputPosting:
                return AppLocalization.string(
                    "permission_center.guidance.input_posting.not_requested",
                    defaultValue: "Optional: macOS may ask to “Control this Mac” under Accessibility or Device Control & Data Access. DoraZoom uses this only to map ⌃V to ⌘V; standard ⌘V already works."
                )
            case .inputListeningFallback:
                return AppLocalization.string(
                    "permission_center.guidance.input_listening.settings",
                    defaultValue: "In System Settings → Input Monitoring, turn on the switch next to DoraZoom. If it isn’t listed, click “+” at the bottom left and select DoraZoom from Applications."
                )
            case .microphone, .camera:
                return nil
            }
        case .needsSettings:
            switch kind {
            case .screenCapture:
                return AppLocalization.string(
                    "permission_center.guidance.screen_capture.settings",
                    defaultValue: "In System Settings, turn on the switch next to DoraZoom. If DoraZoom isn’t listed, click “+” at the bottom left and select it from Applications. If it’s already on after an update, remove it with “−” and add it again."
                )
            case .inputPosting:
                return AppLocalization.string(
                    "permission_center.guidance.input_posting.settings",
                    defaultValue: "In System Settings (Accessibility / Device Control & Data Access), turn on the switch next to DoraZoom. If it isn’t listed, click the add button at the bottom left and select DoraZoom from Applications."
                )
            case .inputListeningFallback:
                return AppLocalization.string(
                    "permission_center.guidance.input_listening.settings",
                    defaultValue: "In System Settings → Input Monitoring, turn on the switch next to DoraZoom. If it isn’t listed, click “+” at the bottom left and select DoraZoom from Applications."
                )
            case .microphone, .camera:
                return AppLocalization.string(
                    "permission_center.guidance.media.settings",
                    defaultValue: "In System Settings, turn on the switch next to DoraZoom, then return to DoraZoom."
                )
            }
        }
    }
}
