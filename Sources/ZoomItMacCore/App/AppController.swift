import AppKit

@MainActor
final class AppController: NSObject {
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let permissionService: PermissionService
    private let hotkeyService: HotkeyService
    private let modeCoordinator: ModeCoordinator
    private let permissionCenterCoordinator: PermissionCenterCoordinator
    private let permissionArbiter: PermissionFlowArbiter
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?
    private let permissionPlanProvider: () -> PermissionCenterPlan
    private let onCheckForUpdates: (() -> Void)?
    private let onMenuNeedsUpdate: () -> Void

    private lazy var launcherWindowController = LauncherWindowController { [weak self] action in
        self?.handleLauncherAction(action)
    }

    private lazy var settingsWindowController = SettingsWindowController(
        settingsStore: settingsStore,
        fileAccess: fileAccess,
        onHotKeyChange: { [weak self] in
            self?.hotkeyService.reloadHotkey()
            self?.refreshAuxiliaryWindows()
        },
        onSettingsChange: { [weak self] in
            self?.onMenuNeedsUpdate()
            self?.refreshAuxiliaryWindows()
        },
        onSuspendHotkeys: { [weak self] in self?.hotkeyService.stop() },
        onResumeHotkeys: { [weak self] in self?.hotkeyService.start() },
        onRequestMicrophone: { [weak self] in
            guard let self, self.permissionArbiter.beginFlow(.microphone) else { return }
            self.permissionService.requestMicrophoneAccess { [weak self] in
                self?.permissionArbiter.endFlow()
                self?.onMenuNeedsUpdate()
                self?.refreshAuxiliaryWindows()
            }
        },
        onRequestCamera: { [weak self] in
            guard let self, self.permissionArbiter.beginFlow(.camera) else { return }
            self.permissionService.requestCameraAccess { [weak self] in
                self?.permissionArbiter.endFlow()
                self?.onMenuNeedsUpdate()
                self?.refreshAuxiliaryWindows()
            }
        },
        onOpenTrimEditor: { [weak self] in self?.modeCoordinator.openTrimEditor() },
        onOpenPermissionCenter: { [weak self] in self?.checkPermissions() },
        permissionPlanProvider: permissionPlanProvider,
        onPerformPermissionAction: { [weak self] kind in
            self?.permissionCenterCoordinator.performAction(for: kind)
            self?.refreshAuxiliaryWindows()
        }
    )

    init(
        settingsStore: SettingsStore,
        fileAccess: FileAccessService,
        permissionService: PermissionService,
        hotkeyService: HotkeyService,
        modeCoordinator: ModeCoordinator,
        permissionCenterCoordinator: PermissionCenterCoordinator,
        permissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter(),
        permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
        permissionPlanProvider: @escaping () -> PermissionCenterPlan = { .init(rows: [], platformBoundary: .simulatedOnly) },
        onCheckForUpdates: (() -> Void)? = nil,
        onMenuNeedsUpdate: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.fileAccess = fileAccess
        self.permissionService = permissionService
        self.hotkeyService = hotkeyService
        self.modeCoordinator = modeCoordinator
        self.permissionCenterCoordinator = permissionCenterCoordinator
        self.permissionArbiter = permissionArbiter
        self.permissionRelaunchCoordinator = permissionRelaunchCoordinator
        self.permissionPlanProvider = permissionPlanProvider
        self.onCheckForUpdates = onCheckForUpdates
        self.onMenuNeedsUpdate = onMenuNeedsUpdate
        super.init()
    }

    @objc func showLauncher() {
        launcherWindowController.present(currentLauncherPlan())
    }

    func presentInitialLauncherIfNeeded(defaults: UserDefaults = .standard, isLoginItemLaunch: Bool = false) {
        let alreadyShown = defaults.bool(forKey: LauncherStartupPolicy.initialPresentationDefaultsKey)
        guard LauncherStartupPolicy.shouldPresentOnLaunch(
            hasPresentedInitialLauncher: alreadyShown,
            isLoginItemLaunch: isLoginItemLaunch
        ) else { return }
        defaults.set(true, forKey: LauncherStartupPolicy.initialPresentationDefaultsKey)
        showLauncher()
    }

    func presentReopen(isUserInitiated: Bool) {
        switch AppReopenPolicy.intent(
            isUserInitiated: isUserInitiated,
            isRecording: modeCoordinator.currentLauncherRecordingStatus.isActive
        ) {
        case .stayInMenuBar:
            break
        case .showPrimaryEntry, .showRecordingStatus:
            showLauncher()
        }
    }

    func refreshAuxiliaryWindows() {
        launcherWindowController.refresh(currentLauncherPlan())
        settingsWindowController.refreshPermissionsIfVisible()
        settingsWindowController.syncLaunchAtLoginIfVisible()
    }

    private func currentLauncherPlan() -> LauncherPlan {
        LauncherPlan.make(
            recordingStatus: modeCoordinator.currentLauncherRecordingStatus,
            permissions: permissionPlanProvider(),
            settings: settingsStore.load()
        )
    }

    private func handleLauncherAction(_ action: LauncherActionID) {
        switch action {
        case .staticZoom: activateStaticZoom()
        case .liveZoom: activateLiveZoom()
        case .draw: activateDrawWithoutZoom()
        case .snipRegion: snipRegion()
        case .snipOCR: snipOCR()
        case .recordFullScreen: toggleRecording()
        case .recordRegion: toggleRegionRecording()
        case .toggleRecordingPause: toggleRecordingPause()
        case .stopRecording:
            if modeCoordinator.currentLauncherRecordingStatus.isActive {
                toggleRecording()
            }
        case .enableScreenRecording:
            permissionCenterCoordinator.performAction(for: .screenCapture)
            refreshAuxiliaryWindows()
        case .toggleLaunchAtLogin:
            var next = settingsStore.load()
            next.launchAtLogin.toggle()
            settingsStore.save(next)
            try? LaunchAtLogin.setEnabled(next.launchAtLogin)
            refreshAuxiliaryWindows()
        case .openPermissions: checkPermissions()
        case .openSettings: showSettings()
        }
    }

    @objc func activateStaticZoom() {
        modeCoordinator.handle(.activateStaticZoom)
    }

    @objc func activateDrawWithoutZoom() {
        modeCoordinator.handle(.activateDrawWithoutZoom)
    }

    @objc func activateLiveZoom() {
        modeCoordinator.handle(.activateLiveZoom)
    }

    @objc func toggleRecording() {
        modeCoordinator.handle(.toggleRecording(.fullScreen))
    }

    @objc func toggleRegionRecording() {
        modeCoordinator.handle(.toggleRecording(.region))
    }

    @objc func toggleRecordingPause() {
        modeCoordinator.handle(.toggleRecordingPause)
    }

    @objc func snipRegion() {
        modeCoordinator.handle(.snipRegion(save: false))
    }

    @objc func snipPreviousRegion() {
        modeCoordinator.handle(.snipPreviousRegion)
    }

    @objc func snipWindowAtPointer() {
        modeCoordinator.handle(.snipWindowAtPointer)
    }

    @objc func snipOCR() {
        modeCoordinator.handle(.snipOcr)
    }

    @objc func startPanorama() {
        modeCoordinator.handle(.startPanorama(save: false))
    }

#if !DORAZOOM_APP_STORE
    @objc func startDemoType() {
        modeCoordinator.handle(.startDemoType)
    }
#endif

    @objc func toggleBreakTimer() {
        modeCoordinator.handle(.toggleBreakTimer)
    }

    @objc func openAdvancedEditor() {
        modeCoordinator.openTrimEditor()
    }

    @objc func showSettings() {
        settingsWindowController.show(section: .general)
    }

    @objc func checkPermissions() {
        settingsWindowController.show(section: .permissions)
    }

#if !DORAZOOM_APP_STORE
    @objc func checkForUpdates() {
        onCheckForUpdates?()
    }
#endif

    func applicationBecameActive() {
        permissionCenterCoordinator.applicationBecameActive()
        refreshAuxiliaryWindows()
    }

    @objc func quit() {
        permissionRelaunchCoordinator?.noteExplicitQuit()
        hotkeyService.stop()
        NSApplication.shared.terminate(nil)
    }
}
