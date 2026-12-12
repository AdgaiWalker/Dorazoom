import Foundation

enum LauncherActionID: Equatable, Hashable, Sendable {
    case staticZoom
    case liveZoom
    case draw
    case snipRegion
    case snipOCR
    case recordFullScreen
    case recordRegion
    case toggleRecordingPause
    case stopRecording
    case enableScreenRecording
    case toggleLaunchAtLogin
    case openPermissions
    case openSettings

    /// Screen-interacting actions hide the launcher immediately before firing
    /// so the panel never steals pointer focus or appears over the target app.
    var dismissesLauncherBeforeExecution: Bool {
        switch self {
        case .staticZoom, .liveZoom, .draw, .snipRegion, .snipOCR, .recordFullScreen, .recordRegion, .stopRecording:
            true
        case .toggleRecordingPause, .enableScreenRecording, .toggleLaunchAtLogin, .openPermissions, .openSettings:
            false
        }
    }
}

enum LauncherRecordingStatus: Equatable, Sendable {
    case idle
    case recording
    case paused

    var isActive: Bool { self != .idle }
}

struct LauncherSecondaryActionPlan: Equatable, Sendable {
    var id: LauncherActionID
    var title: String
    var shortcutBadge: String?
    var isEnabled: Bool
}

struct LauncherCardPlan: Equatable, Sendable {
    var id: LauncherActionID
    var symbolName: String
    var title: String
    var shortcutBadge: String?
    var isEnabled: Bool
    var secondaryAction: LauncherSecondaryActionPlan?
}

struct LauncherRecordingBannerPlan: Equatable, Sendable {
    var statusTitle: String
    var pauseResumeTitle: String
    var stopTitle: String
    var isPaused: Bool
}

enum LauncherStartupPolicy {
    static let initialPresentationDefaultsKey = "hasPresentedInitialLauncher"

    /// Presents the quick panel once on a user's first interactive launch so an
    /// `.accessory` menu-bar app never feels unresponsive, while staying
    /// completely silent on login-item launches and subsequent startups.
    static func shouldPresentOnLaunch(
        hasPresentedInitialLauncher: Bool,
        isLoginItemLaunch: Bool
    ) -> Bool {
        !isLoginItemLaunch && !hasPresentedInitialLauncher
    }
}

enum ShortcutBadgeFormatter {
    static func format(keyCode: Int, rawModifiers: UInt) -> String? {
        guard !(keyCode == 0 && rawModifiers == 0) else { return nil }
        var prefix = ""
        if rawModifiers & (1 << 18) != 0 { prefix += "⌃" }
        if rawModifiers & (1 << 19) != 0 { prefix += "⌥" }
        if rawModifiers & (1 << 17) != 0 { prefix += "⇧" }
        if rawModifiers & (1 << 20) != 0 { prefix += "⌘" }
        let key = keyNames[keyCode] ?? AppLocalization.format(
            "settings.shortcuts.unknown_key",
            defaultValue: "Key %d",
            keyCode
        )
        return prefix + key
    }

    static var keyNames: [Int: String] { VirtualKeyCode.displayNames }
}

struct LauncherPlan: Equatable, Sendable {
    var productTitle: String
    var statusBadge: String
    var recordingBanner: LauncherRecordingBannerPlan?
    var cards: [LauncherCardPlan]
    var needsPermissionAttention: Bool
    var permissionButtonTitle: String?
    var screenRecordingPrompt: String?
    var screenRecordingActionTitle: String?
    var launchAtLoginEnabled: Bool
    var launchAtLoginAvailable: Bool
    var launchAtLoginTitle: String
    var footerHint: String
    var settingsButtonTitle: String
    var platformBoundary: AutomationPlatformBoundary

    func card(_ id: LauncherActionID) -> LauncherCardPlan? {
        cards.first { $0.id == id }
    }

    static func make(
        recordingStatus: LauncherRecordingStatus,
        permissions: PermissionCenterPlan,
        settings: AppSettings,
        launchAtLoginAvailable: Bool = LaunchAtLogin.isAvailable
    ) -> LauncherPlan {
        let attention = permissions.requiresImmediateAttention
        let screenRow = permissions.row(for: .screenCapture)
        let screenActionTitle: String? = if attention {
            switch screenRow?.action {
            case .restartApp:
                text("permission_center.action.restart_app", "Restart DoraZoom")
            default:
                text("launcher.permissions.enable_action", "Enable")
            }
        } else {
            nil
        }
        let screenPrompt: String? = if attention {
            switch screenRow?.state {
            case .restartRequired:
                text("launcher.permissions.restart_prompt", "Screen Recording granted — restart to apply")
            default:
                text("launcher.permissions.screen_recording_prompt", "Enable Screen Recording to get started")
            }
        } else {
            nil
        }

        let statusBadge: String = switch recordingStatus {
        case .idle: text("launcher.status.ready", "Ready")
        case .recording: text("launcher.status.recording", "Recording")
        case .paused: text("launcher.status.paused", "Paused")
        }

        let banner: LauncherRecordingBannerPlan? = switch recordingStatus {
        case .idle:
            nil
        case .recording:
            LauncherRecordingBannerPlan(
                statusTitle: text("launcher.recording.active_title", "Screen recording in progress"),
                pauseResumeTitle: text("launcher.recording.action.pause", "Pause"),
                stopTitle: text("launcher.recording.action.stop", "Stop Recording"),
                isPaused: false
            )
        case .paused:
            LauncherRecordingBannerPlan(
                statusTitle: text("launcher.recording.paused_title", "Screen recording paused"),
                pauseResumeTitle: text("launcher.recording.action.resume", "Resume"),
                stopTitle: text("launcher.recording.action.stop", "Stop Recording"),
                isPaused: true
            )
        }

        let canStartNewRecording = !recordingStatus.isActive

        let cards: [LauncherCardPlan] = [
            LauncherCardPlan(
                id: .staticZoom,
                symbolName: "plus.magnifyingglass",
                title: text("launcher.card.zoom", "Zoom"),
                shortcutBadge: ShortcutBadgeFormatter.format(
                    keyCode: settings.hotKeyCode,
                    rawModifiers: settings.hotKeyModifiers
                ),
                isEnabled: true,
                secondaryAction: nil
            ),
            LauncherCardPlan(
                id: .draw,
                symbolName: "pencil.tip.crop.circle",
                title: text("launcher.card.draw", "Draw"),
                shortcutBadge: ShortcutBadgeFormatter.format(
                    keyCode: settings.drawHotKeyCode,
                    rawModifiers: settings.drawHotKeyModifiers
                ),
                isEnabled: true,
                secondaryAction: nil
            ),
            LauncherCardPlan(
                id: .recordFullScreen,
                symbolName: "record.circle",
                title: text("launcher.card.record", "Record"),
                shortcutBadge: ShortcutBadgeFormatter.format(
                    keyCode: settings.recordHotKeyCode,
                    rawModifiers: settings.recordHotKeyModifiers
                ),
                isEnabled: canStartNewRecording,
                secondaryAction: nil
            ),
            LauncherCardPlan(
                id: .snipRegion,
                symbolName: "viewfinder",
                title: text("launcher.card.snip", "Screenshot"),
                shortcutBadge: ShortcutBadgeFormatter.format(
                    keyCode: settings.snipHotKeyCode,
                    rawModifiers: settings.snipHotKeyModifiers
                ),
                isEnabled: true,
                secondaryAction: nil
            )
        ]

        return LauncherPlan(
            productTitle: AppInfo.productName,
            statusBadge: statusBadge,
            recordingBanner: banner,
            cards: cards,
            needsPermissionAttention: attention,
            permissionButtonTitle: screenActionTitle,
            screenRecordingPrompt: screenPrompt,
            screenRecordingActionTitle: screenActionTitle,
            launchAtLoginEnabled: settings.launchAtLogin,
            launchAtLoginAvailable: launchAtLoginAvailable,
            launchAtLoginTitle: text("launcher.footer.launch_at_login", "Launch at login"),
            footerHint: text("launcher.footer.hint", "Esc to close · Always ready in the menu bar"),
            settingsButtonTitle: text("status_menu.settings", "Settings…"),
            platformBoundary: .simulatedOnly
        )
    }

    private static func text(_ key: String, _ defaultValue: String) -> String {
        AppLocalization.string(key, defaultValue: defaultValue)
    }
}
