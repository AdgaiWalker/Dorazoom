import Foundation
import ServiceManagement

enum LaunchAtLoginRegistrationStatus: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

enum LaunchAtLoginReconciliationAction: Equatable, Sendable {
    case noChange
    case register
    case unregister
}

/// Thin wrapper over `SMAppService.mainApp` for the "launch at login" option.
/// Requires the app to be a bundled `.app` registered with launchd; when run as
/// a bare executable the register/unregister calls throw, which the settings UI
/// surfaces to the user.
enum LaunchAtLogin {
    static let unavailableMessage = AppLocalization.string(
        "launch_at_login.unavailable",
        defaultValue: "Launch at login requires running DoraZoom from DoraZoom.app."
    )

    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    /// Pure decision rule for launch-time reconciliation.
    ///
    /// Never silently unregisters `.requiresApproval` when `savedPreference` is
    /// `false`: if a user added DoraZoom in macOS System Settings -> Login Items
    /// while it awaits approval, startup reconciliation must not destroy their
    /// System Settings choice.
    static func startupReconciliationAction(
        savedPreference: Bool,
        status: LaunchAtLoginRegistrationStatus
    ) -> LaunchAtLoginReconciliationAction {
        if savedPreference {
            return (status == .enabled || status == .requiresApproval) ? .noChange : .register
        }
        return status == .enabled ? .unregister : .noChange
    }

    /// Pure decision rule when the user explicitly toggles the checkbox in Settings.
    static func explicitToggleAction(
        enabled: Bool,
        status: LaunchAtLoginRegistrationStatus
    ) -> LaunchAtLoginReconciliationAction {
        if enabled {
            return status == .enabled ? .noChange : .register
        }
        return (status == .notRegistered || status == .notFound) ? .noChange : .unregister
    }

    /// True when the app is currently registered to launch at login.
    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// True when macOS already has a registered or pending login item for the
    /// app, used to migrate the older status-only setting into UserDefaults.
    static var isEnabledOrPending: Bool {
        guard isAvailable else { return false }
        let status = currentRegistrationStatus()
        return status == .enabled || status == .requiresApproval
    }

    /// Best-effort reconciliation of the persisted preference at app launch.
    static func applySavedPreference(_ enabled: Bool) {
        guard isAvailable else { return }
        let action = startupReconciliationAction(
            savedPreference: enabled,
            status: currentRegistrationStatus()
        )
        try? perform(action)
    }

    /// Registers or unregisters the app as a login item from an explicit user action.
    static func setEnabled(_ enabled: Bool) throws {
        guard isAvailable else {
            throw LaunchAtLoginError.requiresAppBundle
        }
        let action = explicitToggleAction(
            enabled: enabled,
            status: currentRegistrationStatus()
        )
        try perform(action)
    }

    private static func currentRegistrationStatus() -> LaunchAtLoginRegistrationStatus {
        switch SMAppService.mainApp.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    private static func perform(_ action: LaunchAtLoginReconciliationAction) throws {
        let service = SMAppService.mainApp
        switch action {
        case .noChange:
            break
        case .register:
            try service.register()
        case .unregister:
            try service.unregister()
        }
    }
}

private enum LaunchAtLoginError: LocalizedError {
    case requiresAppBundle

    var errorDescription: String? {
        LaunchAtLogin.unavailableMessage
    }
}
