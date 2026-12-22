import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var appController: AppController?
    private var pasteCompatibilityEventTap: SystemPasteCompatibilityEventTap?
    private var controlVPasteHotkeyService: ControlVPasteHotkeyService?
    private var recordingRecoveryCoordinator: RecordingRecoveryCoordinator?
    private let permissionCenterRestartIntent = PermissionCenterRestartIntent()
    private let permissionRelaunchCoordinator = PermissionRelaunchCoordinator()
    private var permissionDragGuideController: PermissionDragGuidePanelController?
#if !DORAZOOM_APP_STORE
    private var updateController: AppUpdateController?
    private var lastSkillSyncReport: SkillSyncReport?
#endif
    private var permissionPlanProvider: (() -> PermissionCenterPlan)?
    private var settingsProvider: (() -> AppSettings)?
    private var statusMenuRuntimeStatus: StatusMenuRuntimeStatus = .idle

    public override init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard SingleInstance.claimOrActivateExisting() else { NSApplication.shared.terminate(nil); return }
#if !DORAZOOM_APP_STORE
        if InstallLocationGuard.promptToMoveToApplicationsIfNeeded() { return }
#endif
        DoraZoomAppIcon.apply()

        let settingsStore = UserDefaultsSettingsStore()
        let fileAccessService = FileAccessService()
        let saved = settingsStore.load()
        let wasRegisteredLoginItem = LaunchAtLogin.isEnabled
        if settingsStore.hasLaunchAtLoginPreference {
            LaunchAtLogin.applySavedPreference(saved.launchAtLogin)
        } else if LaunchAtLogin.isEnabledOrPending {
            var migrated = saved; migrated.launchAtLogin = true; settingsStore.save(migrated)
        }

        let permissionService = SystemPermissionService()
        let sharedPermissionArbiter = PermissionFlowArbiter()
        let displayManager = SystemDisplayManager()
        let captureService = ScreenCaptureKitCaptureService(displayManager: displayManager)
        let feedbackAdapter = FeedbackPresentationAdapter(
            feedback: InteractionFeedback(),
            scheduler: RunLoopFeedbackDismissalScheduler(),
            presenter: TransientFeedbackWindowController(),
            environmentProvider: {
                FeedbackPresentationEnvironment(
                    reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                    increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                )
            }
        )
        let inputRequester = SystemInputCompatibilityPermissionRequester()
        let pasteCoordinator = PasteCompatibilityCoordinator(permissionRequester: inputRequester)
        let recoveryStore = FileRecordingRecoveryStore()
        let modeCoordinator = ModeCoordinator(
            settingsStore: settingsStore, fileAccess: fileAccessService,
            permissionService: permissionService, displayManager: displayManager,
            captureService: captureService, windowCaptureService: ScreenCaptureKitWindowCaptureService(),
            overlayController: OverlayWindowController(), annotationController: AnnotationController(),
            viewportController: ZoomViewportController(), feedbackAdapter: feedbackAdapter,
            recordingRecoveryStore: recoveryStore,
            permissionRelaunchCoordinator: permissionRelaunchCoordinator,
            screenRecordingPermissionArbiter: sharedPermissionArbiter,
            pasteCompatibilityCoordinator: pasteCoordinator
        )

        let poster = SystemKeyboardEventPoster()
        let pasteTap = SystemPasteCompatibilityEventTap(coordinator: pasteCoordinator, poster: poster, permissionRequester: inputRequester)
        pasteCoordinator.onAccessBecameComplete = { [weak pasteTap] in _ = pasteTap?.start() }
        _ = pasteTap.start()
        self.pasteCompatibilityEventTap = pasteTap

        let ctrlV = ControlVPasteHotkeyService(permissionRequester: inputRequester, poster: poster)
        pasteCoordinator.onScreenshotCopied = { [weak ctrlV] in ctrlV?.screenshotCopied(changeCount: $0) }
        modeCoordinator.onTextEditingStateChanged = { [weak ctrlV] in ctrlV?.setTextEditingActive($0) }
        self.controlVPasteHotkeyService = ctrlV

        let hotkeyService = HotkeyService(
            settingsStore: settingsStore,
            permissionRelaunchCoordinator: permissionRelaunchCoordinator
        ) { cmd in Task { @MainActor in modeCoordinator.handle(cmd) } }
        modeCoordinator.onBeginLiveZoomNavigation = { [weak hotkeyService] in hotkeyService?.beginLiveZoomNavigation() }
        modeCoordinator.onEndLiveZoomNavigation = { [weak hotkeyService] in hotkeyService?.endLiveZoomNavigation() }

        var permissionCenterCoordinator: PermissionCenterCoordinator!
        let permissionAdapter = PermissionCenterSystemAdapter(
            platformAccess: SystemPermissionCenterPlatformAccess(permissionService: permissionService, inputPermissionRequester: inputRequester),
            restarter: permissionCenterRestartIntent,
            settingsProvider: { settingsStore.load() },
            inputListeningFallbackNeeded: {
                PermissionCapabilityDemandModel.demands(settings: settingsStore.load(), hotkeyFallbackNeeded: hotkeyService.requiresInputListeningFallback).needsInputListening
            },
            onStateChanged: { [weak self] in
                permissionCenterCoordinator?.applicationBecameActive()
                self?.appController?.refreshAuxiliaryWindows()
                self?.rebuildStatusMenu()
            }
        )
        let dragGuide = PermissionDragGuidePanelController(
            planProvider: { permissionAdapter.plan() },
            onRestartApp: { permissionAdapter.perform(.screenCapture, action: .restartApp) },
            onPermissionResolved: { [weak self] in
                permissionCenterCoordinator?.applicationBecameActive()
                self?.appController?.refreshAuxiliaryWindows()
                self?.rebuildStatusMenu()
            }
        )
        self.permissionDragGuideController = dragGuide
        sharedPermissionArbiter.onArmScreenRecordingGuide = { [weak dragGuide] in
            dragGuide?.armForPendingRequest(kind: .screenCapture)
        }
        sharedPermissionArbiter.onWaitingForScreenRecordingSettings = { [weak dragGuide, weak permissionService] in
            permissionService?.openSystemSettings()
            dragGuide?.show(for: .screenCapture)
        }
        let permWindow = PermissionCenterWindowController { permissionCenterCoordinator?.performAction(for: $0) }
        permissionCenterCoordinator = PermissionCenterCoordinator(
            planProvider: { permissionAdapter.plan() }, presenter: permWindow,
            actionHandler: { kind, action in
                if action == .requestPermission, PermissionDragGuidePanelController.supportsDragGuide(for: kind) {
                    dragGuide.armForPendingRequest(kind: kind)
                }
                permissionAdapter.perform(kind, action: action)
                if action == .openSystemSettings, PermissionDragGuidePanelController.supportsDragGuide(for: kind) {
                    dragGuide.show(for: kind)
                }
            }
        )
        permissionPlanProvider = { permissionAdapter.plan() }
        settingsProvider = { settingsStore.load() }

#if !DORAZOOM_APP_STORE
        let updater = AppUpdateController(onAvailableUpdateChanged: { [weak self] _ in
            self?.rebuildStatusMenu()
        })
        self.updateController = updater
#endif

        let controller = AppController(
            settingsStore: settingsStore, fileAccess: fileAccessService, permissionService: permissionService,
            hotkeyService: hotkeyService, modeCoordinator: modeCoordinator,
            permissionCenterCoordinator: permissionCenterCoordinator,
            permissionArbiter: sharedPermissionArbiter,
            permissionRelaunchCoordinator: permissionRelaunchCoordinator,
            permissionPlanProvider: { permissionAdapter.plan() },
            onCheckForUpdates: {
#if !DORAZOOM_APP_STORE
                updater.checkForUpdatesInteractively()
#endif
            },
            onMenuNeedsUpdate: { [weak self] in self?.rebuildStatusMenu() }
        )
        // Do not interrupt screenshots with the Permissions window for the optional ⌃V -> ⌘V helper;
        // native ⌘V already works and users can opt in from Settings -> Permissions anytime.
        appController = controller

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(showPrimaryEntryFromOtherInstance(_:)),
            name: SingleInstance.showPrimaryEntryNotification, object: nil
        )
        statusItem = makeStatusItem(controller: controller, plan: StatusMenuPlan.make(status: statusMenuRuntimeStatus, permissions: permissionAdapter.plan(), settings: settingsStore.load()))
        modeCoordinator.onRecordingStateChanged = { [weak self] recording in
            self?.updateRecordingIndicator(recording)
            self?.statusMenuRuntimeStatus = recording ? .recording : .idle
            self?.rebuildStatusMenu()
            self?.appController?.refreshAuxiliaryWindows()
        }
        hotkeyService.start()

        let isLoginLaunch = settingsStore.load().launchAtLogin && wasRegisteredLoginItem
        let recovery = RecordingRecoveryCoordinator(store: recoveryStore)
        self.recordingRecoveryCoordinator = recovery
        DispatchQueue.main.async {
            recovery.presentPendingIfNeeded()
            controller.presentInitialLauncherIfNeeded(isLoginItemLaunch: isLoginLaunch)
#if !DORAZOOM_APP_STORE
            updater.checkInBackgroundIfDue()
            if saved.autoRegisterAISkills && !AppPresentation.isSilentTestMode {
                let bundleURL = Bundle.main.bundleURL
                let bundleID = Bundle.main.bundleIdentifier
                let version = AppInfo.version
                Task.detached(priority: .utility) { [weak self] in
                    let report = SkillSelfRegistrar.syncIfEligible(
                        autoRegisterEnabled: true,
                        isSilentTestMode: false,
                        bundleURL: bundleURL,
                        bundleIdentifier: bundleID,
                        version: version
                    )
                    await MainActor.run { [weak self] in
                        self?.lastSkillSyncReport = report
                    }
                }
            }
#endif
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        let shouldRelaunch = permissionCenterRestartIntent.consume() || permissionRelaunchCoordinator.consumeRelaunchRequest()
        controlVPasteHotkeyService?.stop(); pasteCompatibilityEventTap?.stop()
        DistributedNotificationCenter.default().removeObserver(self)
        SingleInstance.release()
        if shouldRelaunch {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false; cfg.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg)
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        permissionDragGuideController?.refreshIfVisible()
        appController?.applicationBecameActive(); rebuildStatusMenu()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentReopenIntent(isUserInitiated: true); return false
    }

    @objc private func showPrimaryEntryFromOtherInstance(_ notification: Notification) { presentReopenIntent(isUserInitiated: true) }

    private func presentReopenIntent(isUserInitiated: Bool) {
        if let appController {
            appController.presentReopen(isUserInitiated: isUserInitiated)
            return
        }
        switch AppReopenPolicy.intent(isUserInitiated: isUserInitiated, isRecording: statusMenuRuntimeStatus == .recording) {
        case .stayInMenuBar: break
        case .showPrimaryEntry, .showRecordingStatus:
            AppPresentation.activateAppIfInteractive(); statusItem?.button?.performClick(nil)
        }
    }

    private func updateRecordingIndicator(_ recording: Bool) {
        guard let button = statusItem?.button else { return }
        if recording {
            let img = NSImage(systemSymbolName: "record.circle.fill",
                              accessibilityDescription: AppLocalization.string("accessibility.recording_indicator", defaultValue: "Recording"))?
                .withSymbolConfiguration(.init(paletteColors: [.systemRed]))
            img?.size = NSSize(width: Self.menuBarIconGlyph, height: Self.menuBarIconGlyph)
            button.image = img
        } else {
            button.image = Self.menuBarIcon()
        }
    }

    private func makeStatusItem(controller: AppController, plan: StatusMenuPlan) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = NSStatusItem.AutosaveName("com.duola.DoraZoom.statusItem")
        statusMenu = makeMenu(plan.topLevelItems, controller: controller)
        if let button = item.button {
            if let img = Self.menuBarIcon() { button.image = img } else { button.title = AppInfo.productName }
            button.toolTip = AppLocalization.string("status_menu.tooltip", defaultValue: "Left-click to draw · Right-click for menu")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        return item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsMenu = statusMenuRuntimeStatus == .recording
            || event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
            || event?.modifierFlags.contains(.option) == true
        if wantsMenu {
            showStatusMenu()
        } else {
            appController?.activateDrawWithoutZoom()
        }
    }

    private func showStatusMenu() {
        guard let statusItem, let statusMenu else { return }
        statusItem.menu = statusMenu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func rebuildStatusMenu() {
        guard statusItem != nil, let appController, let permissionPlanProvider, let settingsProvider else { return }
#if !DORAZOOM_APP_STORE
        let updateVer = updateController?.availableVersion
#else
        let updateVer: String? = nil
#endif
        statusMenu = makeMenu(
            StatusMenuPlan.make(
                status: statusMenuRuntimeStatus,
                permissions: permissionPlanProvider(),
                settings: settingsProvider(),
                availableUpdateVersion: updateVer
            ).topLevelItems,
            controller: appController
        )
    }

    private func makeMenu(_ plans: [StatusMenuItemPlan], controller: AppController) -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        for plan in plans {
            if plan.isSeparator { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: plan.title, action: Self.actionSelector(for: plan.id), keyEquivalent: plan.shortcut?.key ?? "")
            item.target = controller; item.isEnabled = plan.isEnabled
            if let shortcut = plan.shortcut { item.keyEquivalentModifierMask = modifierFlags(shortcut.modifiers) }
            if !plan.children.isEmpty { item.submenu = makeMenu(plan.children, controller: controller) }
            menu.addItem(item)
        }
        return menu
    }

    static func actionSelector(for id: StatusMenuItemID) -> Selector? {
        switch id {
        case .openLauncher: #selector(AppController.showLauncher)
        case .draw: #selector(AppController.activateDrawWithoutZoom)
        case .staticZoom: #selector(AppController.activateStaticZoom)
        case .liveZoom: #selector(AppController.activateLiveZoom)
        case .snipRegion: #selector(AppController.snipRegion)
        case .snipOCR: #selector(AppController.snipOCR)
        case .snipPreviousRegion: #selector(AppController.snipPreviousRegion)
        case .snipWindow: #selector(AppController.snipWindowAtPointer)
        case .recordScreen: #selector(AppController.toggleRecording)
        case .toggleRecordingPause: #selector(AppController.toggleRecordingPause)
        case .panorama: #selector(AppController.startPanorama)
        case .demoType:
#if DORAZOOM_APP_STORE
            nil
#else
            #selector(AppController.startDemoType)
#endif
        case .breakTimer: #selector(AppController.toggleBreakTimer)
        case .advancedEditor: #selector(AppController.openAdvancedEditor)
        case .permissions: #selector(AppController.checkPermissions)
        case .settings: #selector(AppController.showSettings)
        case .checkForUpdates:
#if DORAZOOM_APP_STORE
            nil
#else
            #selector(AppController.checkForUpdates)
#endif
        case .quit: #selector(AppController.quit)
        case .status, .screenshot, .coreSeparator, .moreFeatures, .managementSeparator, .quitSeparator: nil
        }
    }

    private func modifierFlags(_ modifiers: Set<StatusMenuShortcutModifier>) -> NSEvent.ModifierFlags {
        modifiers.reduce(into: NSEvent.ModifierFlags()) { flags, m in
            switch m {
            case .control: flags.insert(.control)
            case .option: flags.insert(.option)
            case .shift: flags.insert(.shift)
            case .command: flags.insert(.command)
            }
        }
    }

    private static func menuBarIcon() -> NSImage? { DoraZoomAppIcon.loadTemplateIcon().map(menuBarImage(from:)) }

    static let menuBarIconCanvas: CGFloat = 18
    static let menuBarIconGlyph: CGFloat = 15

    static func menuBarImage(from source: NSImage) -> NSImage {
        let canvas = NSSize(width: menuBarIconCanvas, height: menuBarIconCanvas)
        let img = NSImage(size: canvas)
        img.lockFocus()
        source.draw(in: NSRect(x: (canvas.width - menuBarIconGlyph) / 2, y: (canvas.height - menuBarIconGlyph) / 2, width: menuBarIconGlyph, height: menuBarIconGlyph),
                    from: .zero, operation: .sourceOver, fraction: 1)
        img.unlockFocus(); img.isTemplate = true
        return img
    }
}
