import AppKit
import Foundation
import XCTest
@testable import ZoomItMacCore

final class AppleProductizationTests: XCTestCase {

    // MARK: - Launcher Startup Policy & Pure Plan

    func testFirstInteractiveLaunchPresentsLauncherOnceWhileLoginLaunchStaysSilent() {
        XCTAssertTrue(
            LauncherStartupPolicy.shouldPresentOnLaunch(
                hasPresentedInitialLauncher: false,
                isLoginItemLaunch: false
            )
        )
        XCTAssertFalse(
            LauncherStartupPolicy.shouldPresentOnLaunch(
                hasPresentedInitialLauncher: true,
                isLoginItemLaunch: false
            )
        )
        XCTAssertFalse(
            LauncherStartupPolicy.shouldPresentOnLaunch(
                hasPresentedInitialLauncher: false,
                isLoginItemLaunch: true
            ),
            "Login-item launch must never raise a window or steal focus"
        )
    }

    func testIdleLauncherPlanReflectsCustomShortcutsAndHidesPermissionsWhenAllReady() {
        var settings = AppSettings.defaults
        // Customize Static Zoom to Command+Shift+1 (keyCode 18)
        settings.setHotKey(.zoom, code: 18, modifiers: (1 << 20) | (1 << 17))
        let readyPermissions = PermissionCenterModel.plan(for: .init(
            screenCapture: .granted,
            inputPosting: .granted,
            inputListeningFallback: .notDetermined,
            microphone: .notDetermined,
            camera: .notDetermined,
            controlVPasteEnabled: true,
            inputListeningFallbackNeeded: false,
            microphoneEnabled: false,
            cameraEnabled: false
        ))

        let plan = LauncherPlan.make(
            recordingStatus: .idle,
            permissions: readyPermissions,
            settings: settings
        )

        XCTAssertNil(plan.recordingBanner)
        XCTAssertFalse(plan.needsPermissionAttention)
        XCTAssertNil(plan.permissionButtonTitle, "Quiet footer when permissions need no action")
        XCTAssertNil(plan.screenRecordingPrompt)
        XCTAssertEqual(plan.cards.map(\.id), [.staticZoom, .draw, .recordFullScreen, .snipRegion])
        XCTAssertEqual(plan.card(.staticZoom)?.shortcutBadge, "⇧⌘1")
        XCTAssertNil(plan.card(.staticZoom)?.secondaryAction)
        XCTAssertNil(plan.card(.snipRegion)?.secondaryAction)
        XCTAssertEqual(plan.card(.recordFullScreen)?.isEnabled, true)
        XCTAssertEqual(plan.launchAtLoginEnabled, false)
        XCTAssertEqual(plan.platformBoundary, .simulatedOnly)
    }

    func testOptionalInputPostingDoesNotTriggerLauncherOrStatusMenuAttentionWhenScreenRecordingIsReady() {
        let permissions = PermissionCenterModel.plan(for: .init(
            screenCapture: .granted,
            inputPosting: .notDetermined,
            inputListeningFallback: .notDetermined,
            microphone: .notDetermined,
            camera: .notDetermined,
            controlVPasteEnabled: true,
            inputListeningFallbackNeeded: false,
            microphoneEnabled: false,
            cameraEnabled: false
        ))

        let launcherPlan = LauncherPlan.make(
            recordingStatus: .idle,
            permissions: permissions,
            settings: .defaults
        )
        XCTAssertFalse(launcherPlan.needsPermissionAttention)
        XCTAssertNil(launcherPlan.permissionButtonTitle)

        let menuPlan = StatusMenuPlan.make(
            status: .idle,
            permissions: permissions,
            settings: .defaults
        )
        XCTAssertEqual(menuPlan.item(.permissions)?.needsAttention, false)
        XCTAssertNotNil(permissions.row(for: .inputPosting)?.guidance)
        XCTAssertNil(permissions.row(for: .screenCapture)?.guidance)
    }

    func testActiveAndPausedRecordingTransformLauncherIntoControlBarAndDisableSecondCapture() {
        let missingScreenPermission = PermissionCenterModel.plan(for: .init(
            screenCapture: .denied,
            inputPosting: .granted,
            inputListeningFallback: .notDetermined,
            microphone: .notDetermined,
            camera: .notDetermined,
            controlVPasteEnabled: true,
            inputListeningFallbackNeeded: false,
            microphoneEnabled: false,
            cameraEnabled: false
        ))

        let recordingPlan = LauncherPlan.make(
            recordingStatus: .recording,
            permissions: missingScreenPermission,
            settings: .defaults
        )
        XCTAssertEqual(recordingPlan.recordingBanner?.isPaused, false)
        XCTAssertEqual(recordingPlan.recordingBanner?.pauseResumeTitle, "Pause")
        XCTAssertEqual(recordingPlan.card(.recordFullScreen)?.isEnabled, false)
        XCTAssertTrue(recordingPlan.needsPermissionAttention)
        XCTAssertNotNil(recordingPlan.permissionButtonTitle)
        XCTAssertNotNil(recordingPlan.screenRecordingPrompt)

        let pausedPlan = LauncherPlan.make(
            recordingStatus: .paused,
            permissions: missingScreenPermission,
            settings: .defaults
        )
        XCTAssertEqual(pausedPlan.recordingBanner?.isPaused, true)
        XCTAssertEqual(pausedPlan.recordingBanner?.pauseResumeTitle, "Resume")
        XCTAssertEqual(pausedPlan.statusBadge, "Paused")
    }

    @MainActor
    func testLauncherWindowExcludesItselfFromScreenCaptureAndDismissesBeforeCaptureActions() {
        var executed: [LauncherActionID] = []
        let controller = LauncherWindowController(reduceMotionProvider: { true }) { action in
            executed.append(action)
        }
        let plan = LauncherPlan.make(
            recordingStatus: .recording,
            permissions: .init(rows: [], platformBoundary: .simulatedOnly),
            settings: .defaults
        )

        controller.present(plan)
        defer { controller.close() }

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.window?.sharingType, NSWindow.SharingType.none)
        XCTAssertEqual(controller.window?.level, .normal)

        // Pause/Resume keeps the control bar visible so the user sees the updated state.
        controller.performAction(.toggleRecordingPause)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(executed, [.toggleRecordingPause])

        // Screen-capturing action immediately hides the panel before firing.
        controller.performAction(.snipRegion)
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(executed, [.toggleRecordingPause, .snipRegion])
    }

    @MainActor
    func testStatusMenuExposesCoreFourAtTopLevelAndHidesPauseWhenIdle() {
        let idlePlan = StatusMenuPlan.make(
            status: .idle,
            permissions: .init(rows: [], platformBoundary: .simulatedOnly),
            settings: .defaults
        )
        XCTAssertNotNil(idlePlan.item(.openLauncher))
        XCTAssertEqual(AppDelegate.actionSelector(for: .openLauncher), #selector(AppController.showLauncher))
        XCTAssertEqual(
            idlePlan.topLevelItems.filter { [.staticZoom, .draw, .recordScreen, .snipRegion].contains($0.id) }.map(\.id),
            [.staticZoom, .draw, .recordScreen, .snipRegion]
        )
        XCTAssertNil(idlePlan.item(.toggleRecordingPause), "Pause/Resume should only appear while recording")

        let recordingPlan = StatusMenuPlan.make(
            status: .recording,
            permissions: .init(rows: [], platformBoundary: .simulatedOnly),
            settings: .defaults
        )
        XCTAssertNotNil(recordingPlan.item(.toggleRecordingPause))
    }

    // MARK: - SafeFileExport Zero-Data-Loss Invariants

    func testSafeFileExportAtomicallyOverwritesExistingFileAndRemovesTemporarySource() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DoraZoomSafeExport.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("temp-recording.mov")
        let dest = dir.appendingPathComponent("final.mov")
        try Data("new-footage".utf8).write(to: source)
        try Data("old-footage".utf8).write(to: dest)

        try SafeFileExport.placeFile(from: source, to: dest, preserveSource: false)

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: dest), Data("new-footage".utf8))
    }

    func testSafeFileExportPreservesBothSourceAndExistingDestinationWhenWriteFails() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DoraZoomSafeExportFail.\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("src", isDirectory: true)
        let lockedDir = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
            try? FileManager.default.removeItem(at: root)
        }

        let source = sourceDir.appendingPathComponent("precious-recording.mov")
        let existingDest = lockedDir.appendingPathComponent("existing.mov")
        try Data("precious-new-recording".utf8).write(to: source)
        try Data("important-existing-video".utf8).write(to: existingDest)

        // Lock destination directory read-only to simulate permission / read-only volume failure.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)

        XCTAssertThrowsError(try SafeFileExport.placeFile(from: source, to: existingDest, preserveSource: false))
        XCTAssertEqual(
            try Data(contentsOf: source),
            Data("precious-new-recording".utf8),
            "Failed export must never destroy the temporary recording"
        )
        XCTAssertEqual(
            try Data(contentsOf: existingDest),
            Data("important-existing-video".utf8),
            "Failed overwrite must never destroy the user's pre-existing destination file"
        )
    }

    // MARK: - LaunchAtLogin System Settings Respect

    func testStartupReconciliationNeverUnregistersPendingSystemSettingsApproval() {
        XCTAssertEqual(
            LaunchAtLogin.startupReconciliationAction(savedPreference: false, status: .requiresApproval),
            .noChange,
            "Startup reconciliation must not wipe out a user's pending approval in macOS System Settings"
        )
        XCTAssertEqual(
            LaunchAtLogin.startupReconciliationAction(savedPreference: false, status: .enabled),
            .unregister
        )
        XCTAssertEqual(
            LaunchAtLogin.startupReconciliationAction(savedPreference: true, status: .requiresApproval),
            .noChange
        )
        XCTAssertEqual(
            LaunchAtLogin.startupReconciliationAction(savedPreference: true, status: .notRegistered),
            .register
        )

        // Explicit user toggle in DoraZoom Settings still unregisters requiresApproval when turned off.
        XCTAssertEqual(
            LaunchAtLogin.explicitToggleAction(enabled: false, status: .requiresApproval),
            .unregister
        )
    }

    // MARK: - Settings Inline Permissions & Restore Default Shortcuts

    @MainActor
    func testSettingsRendersInlinePermissionRowsAndRestoresDefaultShortcuts() {
        let store = InMemorySettingsStore()
        var custom = AppSettings.defaults
        custom.setHotKey(.zoom, code: 12, modifiers: 1 << 20)
        custom.setHotKey(.snip, code: 13, modifiers: 1 << 20)
        store.save(custom)

        var hotKeyReloads = 0
        var settingsUpdates = 0
        var triggeredPermissions: [PermissionCenterKind] = []
        var screenState: PermissionCenterGrantState = .notDetermined

        let controller = SettingsWindowController(
            settingsStore: store,
            onHotKeyChange: { hotKeyReloads += 1 },
            onSettingsChange: { settingsUpdates += 1 },
            onSuspendHotkeys: {},
            onResumeHotkeys: {},
            onRequestMicrophone: {},
            onRequestCamera: {},
            onOpenTrimEditor: {},
            onOpenPermissionCenter: {},
            permissionPlanProvider: {
                PermissionCenterModel.plan(for: .init(
                    screenCapture: screenState,
                    inputPosting: .granted,
                    inputListeningFallback: .notDetermined,
                    microphone: .notDetermined,
                    camera: .notDetermined,
                    controlVPasteEnabled: true,
                    inputListeningFallbackNeeded: false,
                    microphoneEnabled: false,
                    cameraEnabled: false
                ))
            },
            onPerformPermissionAction: { triggeredPermissions.append($0) }
        )

        controller.show()
        defer { controller.close() }

        controller.restoreDefaultShortcuts()
        XCTAssertEqual(store.load().hotKey(for: .zoom).code, AppSettings.defaults.hotKeyCode)
        XCTAssertEqual(store.load().hotKey(for: .snip).code, AppSettings.defaults.snipHotKeyCode)
        XCTAssertEqual(hotKeyReloads, 1)
        XCTAssertEqual(settingsUpdates, 1)

        screenState = .requiresRelaunch
        controller.refreshPermissionsIfVisible()
        XCTAssertEqual(triggeredPermissions, [])
    }

    @MainActor
    func testPermissionCenterCoordinatorPerformsActionWithoutPriorShow() {
        let presenter = NoOpPermissionCenterPresenter()
        var actions: [(PermissionCenterKind, PermissionCenterAction)] = []
        let coordinator = PermissionCenterCoordinator(
            planProvider: {
                PermissionCenterModel.plan(for: .init(
                    screenCapture: .denied,
                    inputPosting: .granted,
                    inputListeningFallback: .notDetermined,
                    microphone: .notDetermined,
                    camera: .notDetermined,
                    controlVPasteEnabled: true,
                    inputListeningFallbackNeeded: false,
                    microphoneEnabled: false,
                    cameraEnabled: false
                ))
            },
            presenter: presenter,
            actionHandler: { actions.append(($0, $1)) }
        )

        // Inline Settings permission buttons call performAction(for:) before the
        // standalone Permission Center window has ever called show().
        coordinator.performAction(for: .screenCapture)
        XCTAssertEqual(actions.map(\.0), [.screenCapture])
        XCTAssertEqual(actions.map(\.1), [.openSystemSettings])
    }

    func testShortcutFormattersPreserveKeyCodeZeroWithModifiersForKeyA() {
        XCTAssertEqual(ShortcutBadgeFormatter.format(keyCode: 0, rawModifiers: 1 << 18), "⌃A")
        XCTAssertNil(ShortcutBadgeFormatter.format(keyCode: 0, rawModifiers: 0))

        var settings = AppSettings.defaults
        settings.setHotKey(.zoom, code: 0, modifiers: 1 << 18)
        let menu = StatusMenuPlan.make(
            status: .idle,
            permissions: .init(rows: [], platformBoundary: .simulatedOnly),
            settings: settings
        )
        XCTAssertEqual(menu.item(.staticZoom)?.shortcut, .init(key: "a", modifiers: [.control]))
    }
}

@MainActor
private final class NoOpPermissionCenterPresenter: PermissionCenterPresenting {
    var isVisible = false
    func present(_ plan: PermissionCenterPlan) { isVisible = true }
    func refresh(_ plan: PermissionCenterPlan) {}
    func close() { isVisible = false }
}

private final class InMemorySettingsStore: SettingsStore {
    private var settings = AppSettings.defaults
    func load() -> AppSettings { settings }
    func save(_ settings: AppSettings) { self.settings = settings }
}
