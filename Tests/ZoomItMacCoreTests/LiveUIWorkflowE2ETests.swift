import AppKit
import SwiftUI
import XCTest
@testable import ZoomItMacCore

/// Layer-1 in-process real-window E2E tests (strictly inside the CI simulation
/// boundary: no system pasteboard, no CGEvent taps, no ScreenCaptureKit).
final class LiveUIWorkflowE2ETests: XCTestCase {
    @MainActor
    func testE2E_SettingsAllSixSectionsRenderMutatePersistAndDeallocateCleanly() {
        let suiteName = "com.duola.dorazoom.e2e.layer1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var hotKeyChanges = 0
        var settingsChanges = 0
        var permissionActions: [PermissionCenterKind] = []

        let permissionPlan = PermissionCenterModel.plan(
            for: PermissionCenterInput(
                screenCapture: .granted,
                inputPosting: .denied,
                inputListeningFallback: .granted,
                microphone: .granted,
                camera: .notDetermined,
                controlVPasteEnabled: true,
                inputListeningFallbackNeeded: false,
                microphoneEnabled: false,
                cameraEnabled: false
            )
        )

        weak var weakController: SettingsWindowController?

        autoreleasepool {
            let controller = SettingsWindowController(
                settingsStore: store,
                onHotKeyChange: { hotKeyChanges += 1 },
                onSettingsChange: { settingsChanges += 1 },
                onSuspendHotkeys: {},
                onResumeHotkeys: {},
                onRequestMicrophone: {},
                onRequestCamera: {},
                onOpenTrimEditor: {},
                onOpenPermissionCenter: {},
                permissionPlanProvider: { permissionPlan },
                onPerformPermissionAction: { permissionActions.append($0) }
            )
            weakController = controller

            controller.show()
            let window = NSApp.windows.first { $0.title == "DoraZoom Settings" }
            XCTAssertNotNil(window)
            XCTAssertEqual(controller.windowLevel, .normal)
            XCTAssertTrue(controller.usesSplitNavigation)
            XCTAssertEqual(controller.windowFrameAutosaveName, "DoraZoom.SettingsWindow")

            @MainActor func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(descendants)
            }

            for section in SettingsNavigationSectionID.allCases {
                controller.selectSection(section)
                window?.contentView?.layoutSubtreeIfNeeded()
                let root = try? XCTUnwrap(window?.contentView)
                XCTAssertNotNil(root)
                if let root {
                    let scroll = descendants(root).compactMap { $0 as? NSScrollView }
                        .first { !($0.documentView is NSTableView) }
                    XCTAssertNotNil(scroll, "Section \(section) must mount a detail scroll view")
                    if let scroll {
                        XCTAssertTrue(scroll.documentView?.isFlipped == true)
                        let title = descendants(scroll).compactMap { $0 as? NSTextField }.first
                        XCTAssertNotNil(title)
                        if let title {
                            let y = title.convert(title.bounds, to: scroll.contentView).minY
                            XCTAssertEqual(y, 24, accuracy: 2.0, "Section \(section) title must stay anchored at top")
                        }
                        let hasSwiftUIHost = descendants(scroll).contains {
                            String(describing: type(of: $0)).contains("NSHostingView")
                        }
                        XCTAssertTrue(hasSwiftUIHost, "Section \(section) must host SwiftUI content")
                    }
                }
            }

            // Mutate settings and verify store persistence + callback
            let beforeAnimate = store.load().animateZoom
            controller.mutate { $0.animateZoom = !beforeAnimate }
            XCTAssertEqual(store.load().animateZoom, !beforeAnimate)
            XCTAssertGreaterThanOrEqual(settingsChanges, 1)

            // Restore defaults and verify hotkey + settings callbacks
            controller.mutate { $0.setHotKey(.zoom, code: 18, modifiers: NSEvent.ModifierFlags.option.rawValue) }
            controller.restoreDefaultShortcuts()
            let restoredZoom = store.load().hotKey(for: .zoom)
            let defaultZoom = AppSettings.defaults.hotKey(for: .zoom)
            XCTAssertEqual(restoredZoom.code, defaultZoom.code)
            XCTAssertEqual(restoredZoom.modifiers, defaultZoom.modifiers)
            XCTAssertGreaterThanOrEqual(hotKeyChanges, 1)

            // Refresh helpers and permission action dispatch while visible
            controller.syncLaunchAtLoginIfVisible()
            controller.refreshPermissionsIfVisible()
            controller.performPermissionAction(.inputPosting)
            XCTAssertEqual(permissionActions, [.inputPosting])

            // Font panel callback path
            controller.changeFont(NSFontManager.shared)

            controller.close()
        }

        // Verify zero retain cycle between SettingsWindowController and NSHostingView/NSWindow
        XCTAssertNil(weakController, "SettingsWindowController must deallocate cleanly after close()")
    }

    @MainActor
    func testE2E_LauncherTransitionsIdleRecordingPausedAndDismissesOnCapture() {
        var fired: [LauncherActionID] = []
        let controller = LauncherWindowController(reduceMotionProvider: { true }) { action in
            fired.append(action)
        }
        defer { controller.close() }

        let grantedPermissions = PermissionCenterModel.plan(
            for: PermissionCenterInput(
                screenCapture: .granted,
                inputPosting: .granted,
                inputListeningFallback: .granted,
                microphone: .granted,
                camera: .notDetermined,
                controlVPasteEnabled: true,
                inputListeningFallbackNeeded: false,
                microphoneEnabled: false,
                cameraEnabled: false
            )
        )
        let missingScreenPermissions = PermissionCenterModel.plan(
            for: PermissionCenterInput(
                screenCapture: .denied,
                inputPosting: .notDetermined,
                inputListeningFallback: .notDetermined,
                microphone: .notDetermined,
                camera: .notDetermined,
                controlVPasteEnabled: false,
                inputListeningFallbackNeeded: false,
                microphoneEnabled: false,
                cameraEnabled: false
            )
        )

        let idlePlan = LauncherPlan.make(
            recordingStatus: .idle,
            permissions: grantedPermissions,
            settings: .defaults,
            launchAtLoginAvailable: true
        )
        controller.present(idlePlan)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.window?.level, .normal)
        XCTAssertEqual(controller.window?.sharingType, NSWindow.SharingType.none)
        XCTAssertNil(controller.renderedPlan?.recordingBanner)

        // Transition to recording and paused states while open
        let recordingPlan = LauncherPlan.make(
            recordingStatus: .recording,
            permissions: grantedPermissions,
            settings: .defaults,
            launchAtLoginAvailable: true
        )
        controller.refresh(recordingPlan)
        XCTAssertEqual(controller.renderedPlan?.recordingBanner?.isPaused, false)

        let pausedPlan = LauncherPlan.make(
            recordingStatus: .paused,
            permissions: grantedPermissions,
            settings: .defaults,
            launchAtLoginAvailable: true
        )
        controller.refresh(pausedPlan)
        XCTAssertEqual(controller.renderedPlan?.recordingBanner?.isPaused, true)

        // Missing screen permission prompts user cleanly
        let missingPlan = LauncherPlan.make(
            recordingStatus: .idle,
            permissions: missingScreenPermissions,
            settings: .defaults,
            launchAtLoginAvailable: true
        )
        controller.refresh(missingPlan)
        XCTAssertNotNil(controller.renderedPlan?.screenRecordingPrompt)

        // Non-capture action keeps launcher open
        controller.performAction(.openSettings)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(fired, [.openSettings])

        // Capture action dismisses launcher before executing
        controller.performAction(.draw)
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(fired, [.openSettings, .draw])
    }

    @MainActor
    func testE2E_RecordingPreflightAllDecisionsAndCloseCleanup() {
        let controller = RecordingPreflightWindowController()
        let baseSelection = RecordingPreflightAudioSelection(settings: .defaults)

        let readyPlan = RecordingPreflightPlanner.plan(RecordingPreflightInput(
            targetName: "Main Display",
            targetAvailable: true,
            availableDiskBytes: 20_000_000_000,
            requiredDiskBytes: 512_000_000,
            systemAudio: .disabled,
            microphone: .disabled,
            camera: .disabled
        ))
        let warningPlan = RecordingPreflightPlanner.plan(RecordingPreflightInput(
            targetName: "Main Display",
            targetAvailable: true,
            availableDiskBytes: 20_000_000_000,
            requiredDiskBytes: 512_000_000,
            systemAudio: .disabled,
            microphone: .enabled(permission: .allowed, availability: .available, level: .silent),
            camera: .disabled
        ))
        let blockedPlan = RecordingPreflightPlanner.plan(RecordingPreflightInput(
            targetName: "Main Display",
            targetAvailable: true,
            availableDiskBytes: 20_000_000_000,
            requiredDiskBytes: 512_000_000,
            systemAudio: .disabled,
            microphone: .enabled(permission: .denied, availability: .available, level: .unknown),
            camera: .disabled
        ))

        for (plan, expectedDecision) in [
            (readyPlan, RecordingPreflightDecision.ready),
            (warningPlan, RecordingPreflightDecision.requiresConfirmation),
            (blockedPlan, RecordingPreflightDecision.blocked)
        ] {
            var cancelCount = 0
            controller.present(
                plan,
                audioSelection: baseSelection,
                onProceed: { _ in },
                onCancel: { cancelCount += 1 }
            )
            XCTAssertEqual(controller.renderedPlan?.decision, expectedDecision)
            XCTAssertNotNil(controller.window)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.close()
            XCTAssertEqual(cancelCount, 1)
            XCTAssertNil(controller.window)
            XCTAssertNil(controller.renderedPlan)
        }
    }

    @MainActor
    func testSilentPresentationSuppressesOpaqueWindowsAndBeepsInTests() {
        XCTAssertTrue(AppPresentation.isSilentTestMode)

        let permissions = PermissionCenterModel.plan(
            for: PermissionCenterInput(
                screenCapture: .granted,
                inputPosting: .granted,
                inputListeningFallback: .granted,
                microphone: .granted,
                camera: .notDetermined,
                controlVPasteEnabled: true,
                inputListeningFallbackNeeded: false,
                microphoneEnabled: false,
                cameraEnabled: false
            )
        )
        let launcher = LauncherWindowController(reduceMotionProvider: { false }) { _ in }
        launcher.present(LauncherPlan.make(
            recordingStatus: .idle,
            permissions: permissions,
            settings: .defaults,
            launchAtLoginAvailable: true
        ))
        XCTAssertTrue(launcher.isVisible)
        XCTAssertEqual(launcher.window?.level, .normal)
        XCTAssertEqual(launcher.window?.alphaValue, 0)
        launcher.close()

        let feedback = TransientFeedbackWindowController()
        feedback.present(FeedbackPresentationAdapter.plan(
            for: .completed(.screenshotCopied),
            environment: .default
        ))
        XCTAssertTrue(feedback.isVisible)
        XCTAssertEqual(feedback.window?.alphaValue, 0)
        feedback.dismiss()

        let bar = OverlayActionBarController()
        bar.show(on: NSRect(x: 0, y: 0, width: 1280, height: 800), onAction: { _ in })
        XCTAssertTrue(bar.isVisible)
        XCTAssertEqual(bar.panel?.ignoresMouseEvents, false)
        XCTAssertEqual(bar.panel?.alphaValue, 0)
        bar.setTemporarilyHidden(true)
        XCTAssertEqual(bar.panel?.ignoresMouseEvents, true)
        XCTAssertEqual(bar.panel?.alphaValue, 0)
        bar.setTemporarilyHidden(false)
        XCTAssertEqual(bar.panel?.ignoresMouseEvents, false)
        XCTAssertEqual(bar.panel?.alphaValue, 0)
        bar.close()

        AppPresentation.activateAppIfInteractive()
        AppPresentation.beep()
    }
}
