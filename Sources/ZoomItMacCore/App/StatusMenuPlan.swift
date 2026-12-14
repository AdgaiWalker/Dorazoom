import Foundation

enum StatusMenuItemID: Equatable, Hashable, Sendable {
    case status, openLauncher, draw, staticZoom, liveZoom, screenshot, snipRegion, snipOCR, snipPreviousRegion, snipWindow
    case recordScreen, toggleRecordingPause, coreSeparator, moreFeatures, panorama, demoType, breakTimer
    case advancedEditor, managementSeparator, permissions, settings, checkForUpdates, quitSeparator, quit
    var isSeparator: Bool { self == .coreSeparator || self == .managementSeparator || self == .quitSeparator }
}

enum StatusMenuShortcutModifier: Equatable, Hashable, Sendable { case control, option, shift, command }
struct StatusMenuShortcut: Equatable, Sendable { var key: String; var modifiers: Set<StatusMenuShortcutModifier> }
enum StatusMenuRuntimeStatus: Equatable, Sendable { case idle, active, recording }

struct StatusMenuItemPlan: Equatable, Sendable {
    var id: StatusMenuItemID; var title: String
    var isEnabled: Bool = true; var needsAttention: Bool = false
    var shortcut: StatusMenuShortcut?; var children: [StatusMenuItemPlan] = []
    var isSeparator: Bool { id.isSeparator }
}

struct StatusMenuPlan: Equatable, Sendable {
    var topLevelItems: [StatusMenuItemPlan]

    func item(_ id: StatusMenuItemID) -> StatusMenuItemPlan? {
        func find(in items: [StatusMenuItemPlan]) -> StatusMenuItemPlan? {
            for item in items { if item.id == id { return item }; if let c = find(in: item.children) { return c } }
            return nil
        }
        return find(in: topLevelItems)
    }

    static func make(status: StatusMenuRuntimeStatus, permissions: PermissionCenterPlan, settings: AppSettings,
                     demoTypeAvailable: Bool = DemoTypeBuildAvailability.isIncludedInBuild,
                     updatesAvailable: Bool = !InstallLocationPolicy.currentIsAppStoreBuild,
                     availableUpdateVersion: String? = nil) -> StatusMenuPlan {
        let attention = permissions.requiresImmediateAttention
        var more: [StatusMenuItemPlan] = [
            cmd(.liveZoom, text("status_menu.live_zoom", "Live Zoom"), shortcut(settings.liveHotKeyCode, settings.liveHotKeyModifiers)),
            cmd(.snipOCR, text("status_menu.extract_text_ocr", "Extract Text (OCR)"), shortcut(settings.snipOcrHotKeyCode, settings.snipOcrHotKeyModifiers)),
            cmd(.snipPreviousRegion, text("status_menu.capture_previous_region", "Capture Previous Region")),
            cmd(.snipWindow, text("status_menu.capture_window_under_pointer", "Capture Window Under Pointer")),
            cmd(.panorama, text("status_menu.panorama_capture", "Panorama Capture"), shortcut(settings.panoramaHotKeyCode, settings.panoramaHotKeyModifiers))
        ]
        if demoTypeAvailable {
            more.append(cmd(.demoType, text("status_menu.demo_type", "DemoType"), shortcut(settings.demoTypeHotKeyCode, settings.demoTypeHotKeyModifiers)))
        }
        more += [
            cmd(.breakTimer, text("status_menu.break_timer", "Break Timer"), shortcut(settings.breakHotKeyCode, settings.breakHotKeyModifiers)),
            cmd(.advancedEditor, text("status_menu.advanced_video_editor", "Advanced Video Editor…"))
        ]
        let statusTitle = status == .idle ? text("status_menu.status.ready", "Ready")
            : (status == .active ? text("status_menu.status.drawing", "Drawing") : text("status_menu.status.recording", "Recording"))

        var items: [StatusMenuItemPlan] = [
            .init(id: .status, title: statusTitle, isEnabled: false),
            cmd(.openLauncher, text("status_menu.open_launcher", "Quick Panel…")),
            cmd(.staticZoom, text("status_menu.static_zoom", "Static Zoom"), shortcut(settings.hotKeyCode, settings.hotKeyModifiers)),
            cmd(.draw, text("status_menu.draw", "Draw"), shortcut(settings.drawHotKeyCode, settings.drawHotKeyModifiers)),
            cmd(.recordScreen, text("status_menu.record_screen", "Record Screen"), shortcut(settings.recordHotKeyCode, settings.recordHotKeyModifiers))
        ]
        if status == .recording {
            items.append(cmd(.toggleRecordingPause, text("status_menu.pause_resume_recording", "Pause/Resume Recording")))
        }
        items += [
            cmd(.snipRegion, text("status_menu.capture_region", "Capture Region"), shortcut(settings.snipHotKeyCode, settings.snipHotKeyModifiers)),
            .init(id: .coreSeparator, title: ""),
            .init(id: .moreFeatures, title: text("status_menu.more_features", "More Features"), children: more),
            .init(id: .managementSeparator, title: ""),
            .init(id: .permissions, title: attention ? text("status_menu.permissions.action_required", "Permissions · Action Required") : text("status_menu.permissions", "Permissions"), needsAttention: attention),
            cmd(.settings, text("status_menu.settings", "Settings…"), .init(key: ",", modifiers: [.command]))
        ]
        if updatesAvailable {
            let updateTitle: String = if let ver = availableUpdateVersion, !ver.isEmpty {
                AppLocalization.format("status_menu.update_available", defaultValue: "Update to %@…", ver)
            } else {
                text("status_menu.check_for_updates", "Check for Updates…")
            }
            items.append(.init(id: .checkForUpdates, title: updateTitle, needsAttention: availableUpdateVersion != nil))
        }
        items += [
            .init(id: .quitSeparator, title: ""),
            cmd(.quit, text("status_menu.quit", "Quit DoraZoom"), .init(key: "q", modifiers: [.command]))
        ]
        return StatusMenuPlan(topLevelItems: items)
    }

    private static func text(_ key: String, _ defaultValue: String) -> String { AppLocalization.string(key, defaultValue: defaultValue) }
    private static func cmd(_ id: StatusMenuItemID, _ title: String, _ sc: StatusMenuShortcut? = nil) -> StatusMenuItemPlan { .init(id: id, title: title, shortcut: sc) }

    private static func shortcut(_ keyCode: Int, _ raw: UInt) -> StatusMenuShortcut? {
        guard !(keyCode == 0 && raw == 0), let key = VirtualKeyCode.menuKeyEquivalents[keyCode] else { return nil }
        var mods: Set<StatusMenuShortcutModifier> = []
        if raw & (1 << 18) != 0 { mods.insert(.control) }
        if raw & (1 << 19) != 0 { mods.insert(.option) }
        if raw & (1 << 17) != 0 { mods.insert(.shift) }
        if raw & (1 << 20) != 0 { mods.insert(.command) }
        return StatusMenuShortcut(key: key, modifiers: mods)
    }
}
