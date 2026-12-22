import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor private final class SettingsWindow: NSWindow { override func cancelOperation(_ sender: Any?) { close() } }
@MainActor private final class SettingsDocumentView: NSView { override var isFlipped: Bool { true } }
@MainActor private final class SettingsClipView: NSClipView { override var isFlipped: Bool { true } }

/// Lightweight observable state bag with a `weak` back-reference to the window
/// controller so `NSHostingView` never creates a retain cycle with `NSWindow`.
@MainActor
private final class SettingsUIState: ObservableObject {
    @Published var settings: AppSettings
    @Published var recordingSlot: AppSettings.HotKeySlot?
    @Published var permissionPlan: PermissionCenterPlan?
    @Published var contextStats: PersonalContextStats
#if !DORAZOOM_APP_STORE
    @Published var skillSyncReport: SkillSyncReport?
#endif
    weak var controller: SettingsWindowController?

    init(settings: AppSettings, permissionPlan: PermissionCenterPlan?, contextStats: PersonalContextStats = PersonalContextStore.stats()) {
        self.settings = settings; self.permissionPlan = permissionPlan; self.contextStats = contextStats
    }
}

/// Native macOS settings window with six product-oriented navigation groups.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    fileprivate let uiState: SettingsUIState
    private var settings: AppSettings {
        get { uiState.settings }
        set { uiState.settings = newValue }
    }
    private var recordingSlot: AppSettings.HotKeySlot? {
        get { uiState.recordingSlot }
        set { uiState.recordingSlot = newValue }
    }
    private var permissionPlan: PermissionCenterPlan? {
        get { uiState.permissionPlan }
        set { uiState.permissionPlan = newValue }
    }

    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let onHotKeyChange: () -> Void
    private let onSettingsChange: () -> Void
    private let onRequestMicrophone: () -> Void
    private let onRequestCamera: () -> Void
    private let onOpenTrimEditor: () -> Void
    private let onOpenPermissionCenter: () -> Void
    private let permissionPlanProvider: (() -> PermissionCenterPlan)?
    private let onPerformPermissionAction: ((PermissionCenterKind) -> Void)?
    private let hotkeyCaptureSession: HotkeyCaptureSession
    private let navigationPlan = SettingsNavigationModel.defaultPlan

    private var hotKeyMonitor: Any?
    private var window: NSWindow?
    private weak var navigationTableView: NSTableView?
    private weak var sectionContentContainer: NSView?
    private var sectionViews: [SettingsNavigationSectionID: NSView] = [:]
    private var contextStatsGeneration: UInt64 = 0
#if !DORAZOOM_APP_STORE
    private var skillSyncGeneration: UInt64 = 0
#endif

    var windowLevel: NSWindow.Level? { window?.level }
    var usesSplitNavigation: Bool { window?.contentViewController is NSSplitViewController }
    var renderedSectionIDs: [SettingsNavigationSectionID] { navigationPlan.sections.map(\.id) }
    var windowFrameAutosaveName: String? { window?.frameAutosaveName }

    init(
        settingsStore: SettingsStore,
        fileAccess: FileAccessService = FileAccessService(),
        onHotKeyChange: @escaping () -> Void,
        onSettingsChange: @escaping () -> Void,
        onSuspendHotkeys: @escaping () -> Void,
        onResumeHotkeys: @escaping () -> Void,
        onRequestMicrophone: @escaping () -> Void,
        onRequestCamera: @escaping () -> Void,
        onOpenTrimEditor: @escaping () -> Void,
        onOpenPermissionCenter: @escaping () -> Void,
        permissionPlanProvider: (() -> PermissionCenterPlan)? = nil,
        onPerformPermissionAction: ((PermissionCenterKind) -> Void)? = nil
    ) {
        self.settingsStore = settingsStore; self.fileAccess = fileAccess
        self.onHotKeyChange = onHotKeyChange; self.onSettingsChange = onSettingsChange
        self.onRequestMicrophone = onRequestMicrophone; self.onRequestCamera = onRequestCamera
        self.onOpenTrimEditor = onOpenTrimEditor; self.onOpenPermissionCenter = onOpenPermissionCenter
        self.permissionPlanProvider = permissionPlanProvider; self.onPerformPermissionAction = onPerformPermissionAction
        self.hotkeyCaptureSession = HotkeyCaptureSession(suspendHotkeys: onSuspendHotkeys, resumeHotkeys: onResumeHotkeys)
        self.uiState = SettingsUIState(settings: settingsStore.load(), permissionPlan: permissionPlanProvider?())
        super.init()
        self.uiState.controller = self
    }

    func show(section: SettingsNavigationSectionID? = nil) {
        settings = settingsStore.load(); permissionPlan = permissionPlanProvider?()
        refreshContextStatsAsync()
#if !DORAZOOM_APP_STORE
        refreshSkillStatusAsync()
#endif
        if window == nil { window = makeWindow() }
        guard let window else { return }
        Self.ensureUsableFrame(window, defaultContentSize: NSSize(width: 860, height: 640), minimumContentSize: NSSize(width: 760, height: 520))
        if let section { selectSection(section) }
        AppPresentation.presentWindow(window, activate: true)
    }

    func selectSection(_ id: SettingsNavigationSectionID) {
        guard let index = navigationPlan.sections.firstIndex(where: { $0.id == id }) else { return }
        navigationTableView?.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        showSection(at: index)
    }

    func refreshPermissionsIfVisible() {
        if window?.isVisible == true {
            permissionPlan = permissionPlanProvider?()
            refreshContextStatsAsync()
        }
    }
    func syncLaunchAtLoginIfVisible() { if window?.isVisible == true { settings = settingsStore.load() } }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { finishRecording() }
    func openTrimEditor() { onOpenTrimEditor() }
    func openPermissionCenter() { onOpenPermissionCenter() }
    func performPermissionAction(_ kind: PermissionCenterKind) { onPerformPermissionAction?(kind) }
    func clearPersonalContext() {
        contextStatsGeneration &+= 1
        PersonalContextStore.clear()
        uiState.contextStats = .empty
    }

#if !DORAZOOM_APP_STORE
    func setAutoRegisterAISkills(_ enabled: Bool) {
        mutate { $0.autoRegisterAISkills = enabled }
        skillSyncGeneration &+= 1
        let expectedGeneration = skillSyncGeneration
        let bundleURL = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier
        let version = AppInfo.version
        let isSilent = AppPresentation.isSilentTestMode
        SkillSelfRegistrar.syncQueue.async { [weak self] in
            let report: SkillSyncReport
            if enabled {
                report = SkillSelfRegistrar.syncIfEligible(
                    autoRegisterEnabled: true,
                    isSilentTestMode: isSilent,
                    bundleURL: bundleURL,
                    bundleIdentifier: bundleID,
                    version: version
                )
            } else {
                report = isSilent
                    ? .skipped(reason: "silent_test_mode", version: version, cliPath: SkillSelfRegistrar.helperURL(forBundleURL: bundleURL).path, symlinkPath: SkillSelfRegistrar.defaultSymlinkURL().path)
                    : SkillSelfRegistrar.uninstall()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.skillSyncGeneration == expectedGeneration else { return }
                self.uiState.skillSyncReport = report
            }
        }
    }

    func syncAISkillsNow() {
        skillSyncGeneration &+= 1
        let expectedGeneration = skillSyncGeneration
        let bundleURL = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier
        let version = AppInfo.version
        let enabled = settings.autoRegisterAISkills
        let isSilent = AppPresentation.isSilentTestMode
        SkillSelfRegistrar.syncQueue.async { [weak self] in
            let report = SkillSelfRegistrar.syncIfEligible(
                autoRegisterEnabled: enabled,
                isSilentTestMode: isSilent,
                bundleURL: bundleURL,
                bundleIdentifier: bundleID,
                version: version
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.skillSyncGeneration == expectedGeneration else { return }
                self.uiState.skillSyncReport = report
            }
        }
    }

    private func refreshSkillStatusAsync() {
        skillSyncGeneration &+= 1
        let expectedGeneration = skillSyncGeneration
        let cliPath = SkillSelfRegistrar.helperURL(forBundleURL: Bundle.main.bundleURL).path
        let version = AppInfo.version
        SkillSelfRegistrar.syncQueue.async { [weak self] in
            let report = SkillSelfRegistrar.status(expectedCLIPath: cliPath, version: version)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.skillSyncGeneration == expectedGeneration else { return }
                self.uiState.skillSyncReport = report
            }
        }
    }
#endif

    private func refreshContextStatsAsync() {
        contextStatsGeneration &+= 1
        let expectedGeneration = contextStatsGeneration
        Task.detached(priority: .utility) { [weak self] in
            let stats = PersonalContextStore.stats()
            await MainActor.run { [weak self] in
                guard let self, self.contextStatsGeneration == expectedGeneration else { return }
                self.uiState.contextStats = stats
            }
        }
    }

    func mutate(_ update: (inout AppSettings) -> Void) { update(&settings); settingsStore.save(settings); onSettingsChange() }

    func setLaunchAtLogin(_ enabled: Bool) {
        mutate { $0.launchAtLogin = enabled }
        do { try LaunchAtLogin.setEnabled(enabled) } catch {
            presentAlert(title: L("settings.general.login_item_error.title", "Couldn’t update the login item"),
                         message: AppLocalization.format("settings.general.login_item_error.message", defaultValue: "DoraZoom saved your startup preference and will try again next launch. macOS reported: %@", error.localizedDescription))
        }
    }

    func setRecordMicrophone(_ enabled: Bool) { mutate { $0.recordMicrophone = enabled }; if enabled { onRequestMicrophone() } }
    func setRecordOverlayToggle(_ kp: WritableKeyPath<AppSettings, Bool>, _ enabled: Bool) { mutate { $0[keyPath: kp] = enabled }; if enabled { onOpenPermissionCenter() } }
    func setWebcamEnabled(_ enabled: Bool) { mutate { $0.webcamEnabled = enabled }; if enabled { onRequestCamera() } }

    func toggleRecording(slot: AppSettings.HotKeySlot) {
        if recordingSlot != nil { finishRecording(); return }
        recordingSlot = slot; hotkeyCaptureSession.begin()
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] in self?.captureHotKey($0) ?? $0 }
    }

    private func captureHotKey(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { finishRecording(); return nil }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !modifiers.isEmpty, let slot = recordingSlot else { AppPresentation.beep(); return nil }
        let code = Int(event.keyCode), mods = modifiers.rawValue
        if settings.hasHotKeyConflict(assigning: slot, code: code, modifiers: mods, includeDemoType: DemoTypeBuildAvailability.isIncludedInBuild) {
            AppPresentation.beep(); finishRecording(); return nil
        }
        settings.setHotKey(slot, code: code, modifiers: mods); settingsStore.save(settings); onHotKeyChange(); finishRecording()
        return nil
    }

    private func finishRecording() {
        if let hotKeyMonitor { NSEvent.removeMonitor(hotKeyMonitor) }
        hotKeyMonitor = nil; recordingSlot = nil; hotkeyCaptureSession.finish()
    }

    func restoreDefaultShortcuts() {
        finishRecording()
        for slot in AppSettings.HotKeySlot.allCases {
#if DORAZOOM_APP_STORE
            if slot == .demoType { continue }
#endif
            let def = AppSettings.defaults.hotKey(for: slot)
            settings.setHotKey(slot, code: def.code, modifiers: def.modifiers)
        }
        settingsStore.save(settings); onHotKeyChange(); onSettingsChange()
    }

    func hotKeyLabel(for slot: AppSettings.HotKeySlot) -> String {
        if recordingSlot == slot { return L("settings.shortcuts.recording_prompt", "Type shortcut… (Esc cancels)") }
        let hk = settings.hotKey(for: slot)
        return HotkeyService.isShortcutBound(keyCode: hk.code, modifiers: hk.modifiers)
            ? Self.describe(keyCode: hk.code, modifiers: NSEvent.ModifierFlags(rawValue: hk.modifiers))
            : L("common.none", "None")
    }

    func chooseSnipDirectory() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false; p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("common.choose", "Choose"); p.title = L("settings.snip.folder_picker.title", "DoraZoom: Choose Snip Folder")
        if p.runModal() == .OK, let url = p.url { applyChosenSaveDirectory(url) }
    }

    func applyChosenSaveDirectory(_ url: URL) {
        settings.snipSaveDirectory = url.path
        do { _ = try fileAccess.grantAccess(to: url) } catch {
            AppPresentation.activateAppIfInteractive()
            presentAlert(title: L("settings.snip.folder_grant_failed.title", "DoraZoom could not remember this folder"),
                         message: L("settings.snip.folder_grant_failed.message", "DoraZoom could not record a lasting permission for this folder, so saving into it may stop working after DoraZoom restarts. Choose a folder inside your home folder, or let DoraZoom ask where to save each time."))
        }
        settingsStore.save(settings); onSettingsChange()
    }

    func pickFile(title: String, types: [UTType], onPick: (URL) -> Void) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false; p.canChooseDirectories = false; p.title = title
        if !types.isEmpty { p.allowedContentTypes = types }
        if p.runModal() == .OK, let url = p.url { onPick(url) }
    }

    func presentFontPanel() {
        guard let window else { return }
        let mgr = NSFontManager.shared; mgr.target = self; mgr.action = #selector(changeFont(_:))
        mgr.setSelectedFont(AnnotationController.typingFont(named: settings.typingFontName, size: settings.typingFontSize), isMultiple: false)
        AppPresentation.orderFrontFontPanel(from: self, in: window)
    }

    @objc func changeFont(_ sender: Any?) {
        let mgr = sender as? NSFontManager ?? NSFontManager.shared
        let next = mgr.convert(AnnotationController.typingFont(named: settings.typingFontName, size: settings.typingFontSize))
        mutate { $0.typingFontName = next.fontName; $0.typingFontSize = next.pointSize }
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = message
        alert.addButton(withTitle: L("common.ok", "OK")); alert.runModal()
    }

    // MARK: - Split Window Chrome

    private func makeWindow() -> NSWindow {
        sectionViews = Dictionary(uniqueKeysWithValues: navigationPlan.sections.map { ($0.id, makeSectionScrollView(for: $0)) })
        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settings-navigation"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column); table.headerView = nil; table.rowHeight = 36; table.style = .sourceList
        table.dataSource = self; table.delegate = self; navigationTableView = table

        let sidebarScroll = NSScrollView(); sidebarScroll.drawsBackground = false; sidebarScroll.hasVerticalScroller = true; sidebarScroll.documentView = table
        let sidebarVC = NSViewController(); sidebarVC.view = sidebarScroll
        let contentContainer = NSView(); sectionContentContainer = contentContainer
        let contentVC = NSViewController(); contentVC.view = contentContainer

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 170; sidebarItem.maximumThickness = 220; sidebarItem.canCollapse = false
        split.addSplitViewItem(sidebarItem); split.addSplitViewItem(NSSplitViewItem(viewController: contentVC))

        let defaultSize = NSSize(width: 860, height: 640), minSize = NSSize(width: 760, height: 520)
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: defaultSize), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L("settings.window.title", "DoraZoom Settings"); window.contentViewController = split
        window.isReleasedWhenClosed = false; window.minSize = minSize; window.delegate = self
        Self.configureAsNormalWindow(window); window.setFrameAutosaveName("DoraZoom.SettingsWindow")
        Self.ensureUsableFrame(window, defaultContentSize: defaultSize, minimumContentSize: minSize)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false); showSection(at: 0)
        return window
    }

    private func makeSectionScrollView(for section: SettingsNavigationSection) -> NSView {
        let title = NSTextField(labelWithString: section.title)
        title.font = .systemFont(ofSize: 22, weight: .semibold); title.translatesAutoresizingMaskIntoConstraints = false
        let hosting = NSHostingView(rootView: SettingsSectionBodyView(section: section.id, state: uiState))
        hosting.sizingOptions = [.intrinsicContentSize]; hosting.translatesAutoresizingMaskIntoConstraints = false
        let doc = SettingsDocumentView(); doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(title); doc.addSubview(hosting)
        let scroll = NSScrollView(); scroll.contentView = SettingsClipView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false; scroll.drawsBackground = false
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: doc.topAnchor, constant: 24),
            title.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 28),
            title.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -28),
            hosting.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 20),
            hosting.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 28),
            hosting.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -28),
            hosting.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -24),
            doc.widthAnchor.constraint(greaterThanOrEqualToConstant: 620),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        return scroll
    }

    static func configureAsNormalWindow(_ window: NSWindow) { window.level = .normal; window.hidesOnDeactivate = false }

    static func ensureUsableFrame(_ window: NSWindow, defaultContentSize: NSSize, minimumContentSize: NSSize) {
        let frame = window.frame
        guard frame.width + 0.5 < minimumContentSize.width || frame.height + 0.5 < minimumContentSize.height else { return }
        var restored = frame; restored.size = defaultContentSize
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            restored.origin.x = min(max(visible.midX - restored.width / 2, visible.minX), visible.maxX - restored.width)
            restored.origin.y = min(max(visible.midY - restored.height / 2, visible.minY), visible.maxY - restored.height)
        }
        window.setFrame(restored, display: true); window.center(); window.saveFrame(usingName: window.frameAutosaveName)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { navigationPlan.sections.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard navigationPlan.sections.indices.contains(row) else { return nil }
        let section = navigationPlan.sections[row]
        let id = NSUserInterfaceItemIdentifier("settings-navigation-cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = id
        if cell.textField == nil {
            let icon = NSImageView(); icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyDown; icon.contentTintColor = .secondaryLabelColor
            let label = NSTextField(labelWithString: ""); label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon); cell.addSubview(label); cell.imageView = icon; cell.textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = section.title
        cell.textField?.setAccessibilityIdentifier("settings.nav.\(section.id)")
        cell.imageView?.image = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: section.title)
        cell.setAccessibilityIdentifier("settings.nav.\(section.id)")
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let table = notification.object as? NSTableView { showSection(at: table.selectedRow) }
    }

    private func showSection(at index: Int) {
        guard navigationPlan.sections.indices.contains(index), let container = sectionContentContainer,
              let view = sectionViews[navigationPlan.sections[index].id] else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor), view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor), view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    static func fontSamplePreviewFont(name: String, size: CGFloat) -> NSFont { AnnotationController.typingFont(named: name, size: min(max(size, 12), 36)) }
    static func describe(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> String { VirtualKeyCode.formatShortcut(keyCode: keyCode, rawModifiers: modifiers.rawValue) }
}

// MARK: - Declarative SwiftUI Settings Sections

private func L(_ key: String, _ defaultValue: String) -> String { AppLocalization.string(key, defaultValue: defaultValue) }

private struct SettingsCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    init(title: String? = nil, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title, !title.isEmpty { Text(title).font(.system(size: 13, weight: .semibold)) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

private struct SettingsSectionBodyView: View {
    let section: SettingsNavigationSectionID
    @ObservedObject var state: SettingsUIState
    private var controller: SettingsWindowController { state.controller! }

    private static let breakColors: [(String, String, UInt32)] = [
        ("color.red", "Red", 0xFF0000), ("color.green", "Green", 0x00FF00), ("color.blue", "Blue", 0x0000FF),
        ("color.orange", "Orange", 0xFFA500), ("color.yellow", "Yellow", 0xFFFF00), ("color.pink", "Pink", 0xFF69B4),
        ("color.white", "White", 0xFFFFFF), ("color.black", "Black", 0x000000)
    ]
    private static let breakPositions: [(String, String)] = [
        ("position.top_left", "Top Left"), ("position.top", "Top"), ("position.top_right", "Top Right"),
        ("position.left", "Left"), ("position.center", "Center"), ("position.right", "Right"),
        ("position.bottom_left", "Bottom Left"), ("position.bottom", "Bottom"), ("position.bottom_right", "Bottom Right")
    ]
    private static let webcamPositions: [(String, String, Int)] = [
        ("position.top_left", "Top Left", 0), ("position.top_right", "Top Right", 1), ("position.center", "Center", 4),
        ("position.bottom_left", "Bottom Left", 2), ("position.bottom_right", "Bottom Right", 3)
    ]
    private static let webcamSizes: [(String, String)] = [
        ("size.small", "Small"), ("size.medium", "Medium"), ("size.large", "Large"), ("size.extra_large", "Extra Large"), ("size.full_screen", "Full Screen")
    ]
    private static let webcamShapes: [(String, String)] = [
        ("shape.rectangle", "Rectangle"), ("shape.rounded_rectangle", "Rounded Rectangle"), ("shape.rounded_square", "Rounded Square"), ("shape.circle", "Circle")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch section {
            case .general: generalSection
            case .shortcuts: shortcutsSection
            case .captureAndDraw: captureAndDrawSection
            case .recording: recordingSection
            case .permissions: permissionsSection
            case .advanced: advancedSection
            }
            footerView
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var generalSection: some View {
        SettingsCard(title: L("settings.general.group.startup", "Startup")) {
            Toggle(L("settings.general.launch_at_login", "Launch DoraZoom when I log in"), isOn: Binding(get: { state.settings.launchAtLogin }, set: { controller.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox).disabled(!LaunchAtLogin.isAvailable).help(LaunchAtLogin.isAvailable ? "" : LaunchAtLogin.unavailableMessage)
                .accessibilityIdentifier("settings.general.launchAtLogin")
            secondaryText(L("settings.general.launch_at_login_subtitle", "Stays ready in the menu bar so your shortcuts work right after sign-in."))
        }
        SettingsCard(title: L("settings.shortcuts.group.core", "Core Shortcuts")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow { shortcutPair(.zoom, 110); shortcutPair(.draw, 110) }
                GridRow { shortcutPair(.record, 110); shortcutPair(.snip, 110) }
            }
            Button(L("settings.general.view_all_shortcuts", "View All Shortcuts…")) { controller.selectSection(.shortcuts) }.buttonStyle(.link).font(.system(size: 12))
                .accessibilityIdentifier("settings.general.viewAllShortcuts")
        }
        SettingsCard(title: L("settings.zoom.group.title", "Zoom")) {
            HStack {
                Text(L("settings.zoom.initial_magnification", "Initial magnification:"))
                tagPicker(binding(\.defaultZoomFactor), options: AppSettings.zoomLevels.map { (String(format: "%gx", $0), $0) }, width: 90)
                    .accessibilityIdentifier("settings.zoom.defaultFactor")
            }
            VStack(alignment: .leading, spacing: 6) {
                checkbox("settings.zoom.animate", "Animate zooming", \.animateZoom)
                    .accessibilityIdentifier("settings.zoom.animate")
                checkbox("settings.zoom.smooth_image", "Smooth the zoomed image", \.smoothImage)
                    .accessibilityIdentifier("settings.zoom.smoothImage")
            }
            guideDisclosure("settings.zoom.controls_guide", "Zoom Controls Guide") {
                secondaryText(L("settings.zoom.description", "After activating DoraZoom, zoom with the mouse wheel or Control+Up and Control+Down, then pan by moving the mouse. Exit zoom mode with Escape or the right mouse button."))
            }
        }
    }

    @ViewBuilder private var shortcutsSection: some View {
        Text(L("settings.shortcuts.description", "Click a shortcut, then enter a new key combination. Global shortcuts pause only while recording; press Escape to cancel."))
            .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        SettingsCard(title: L("settings.shortcuts.group.core", "Core Shortcuts")) { shortcutListGrid(AppSettings.HotKeySlot.coreSettingsSlots) }
        SettingsCard(title: L("settings.shortcuts.group.more", "More Features")) { shortcutListGrid(AppSettings.HotKeySlot.moreSettingsSlots) }
        Button(L("settings.shortcuts.restore_defaults", "Restore Default Shortcuts")) { controller.restoreDefaultShortcuts() }
            .accessibilityIdentifier("settings.shortcuts.restoreDefaults")
    }

    @ViewBuilder private var captureAndDrawSection: some View {
        let displayDir = state.settings.snipSaveDirectory.trimmingCharacters(in: .whitespaces).isEmpty
            ? ImageExporter.defaultSaveDirectory().path : state.settings.snipSaveDirectory
        SettingsCard(title: L("status_menu.screenshot", "Screenshot")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.snip.shortcut", "Snip shortcut:")).gridColumnAlignment(.trailing); shortcutButton(.snip, 130)
                    Text(L("settings.snip.ocr_shortcut", "OCR shortcut:")).gridColumnAlignment(.trailing); shortcutButton(.snipOcr, 130)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                checkbox("settings.snip.copy_when_saving", "Also copy to the clipboard when saving a file", \.copySnipToClipboardOnSave)
                    .accessibilityIdentifier("settings.snip.copyOnSave")
                checkbox("settings.snip.save_to_folder", "Save to a folder instead of asking each time", \.saveSnipToDirectory)
                    .accessibilityIdentifier("settings.snip.saveToFolder")
            }
            HStack(spacing: 8) {
                Text(L("settings.snip.folder", "Folder:"))
                Text(displayDir).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading)
                Button(L("common.browse", "Browse…")) { controller.chooseSnipDirectory() }
                    .accessibilityIdentifier("settings.snip.browseFolder")
            }.padding(.leading, 16).disabled(!state.settings.saveSnipToDirectory)
            guideDisclosure("settings.snip.guide_title", "Screenshot & OCR Guide") {
                secondaryText(L("settings.snip.description", "While zoomed, press Command+S to save the entire viewport to a file or Command+C to copy it to the clipboard.\n\nTo capture part of the screen at any time, press the snip shortcut and drag a rectangle. Releasing the drag copies the selected region to the clipboard. Hold Shift with the shortcut to save the region to a file instead. Press Escape to cancel.\n\nThe OCR shortcut works the same way, but recognizes the text in the selected region and copies that text to the clipboard.\n\nSaved images are PNG files named with the current date and time."))
            }
        }
        SettingsCard(title: L("status_menu.draw", "Draw")) {
            HStack { Text(L("settings.draw.shortcut", "Draw without zoom:")); shortcutButton(.draw, 140) }
            guideDisclosure("settings.draw.guide_title", "Drawing Shortcuts & Controls") {
                VStack(alignment: .leading, spacing: 8) {
                    secondaryText(L("settings.draw.description", "While zoomed, press the left mouse button to start drawing and the right mouse button to stop. Undo with Command-Z or Control-Z, and press E to erase all drawing."))
                    guideItem("settings.draw.pen.title", "Pen Control", L("settings.draw.pen.description", "Change pen width with the mouse wheel, the [ and ] keys, or Shift with the Up and Down Arrow keys."))
                    guideItem("settings.draw.colors.title", "Colors", DrawingShortcutGuide.colors)
                    guideItem("settings.draw.highlight.title", "Highlight", L("settings.draw.highlight.description", "Hold Shift with a color key, such as Shift+R, to draw with a translucent highlighter. Press the color key again without Shift to return to a solid pen."))
                    guideItem("settings.draw.privacy_tools.title", "Privacy Tools", L("settings.draw.privacy_tools.description", "Press M for the blur pen, X for a solid redaction, or N to add an automatically numbered marker. These remain only in the current drawing session and are composited into copied or recorded pixels. Undo with Command-Z or Control-Z before sharing."))
                    guideItem("settings.draw.shapes.title", "Shapes", L("settings.draw.shapes.description", "While dragging, hold Shift for a line, Control for a rectangle, Tab for an ellipse, or Shift+Control for an arrow."))
                    guideItem("settings.draw.screen.title", "Screen", DrawingShortcutGuide.canvas)
                }
            }
        }
        SettingsCard(title: L("settings.type.group.title", "Text Annotation")) {
            HStack {
                Text(L("settings.type.font", "Typing font:"))
                Button(L("settings.type.select_font", "Select Font…")) { controller.presentFontPanel() }
                    .accessibilityIdentifier("settings.type.selectFont")
            }
            let preview = SettingsWindowController.fontSamplePreviewFont(name: state.settings.typingFontName, size: state.settings.typingFontSize)
            Text(AppLocalization.format("settings.type.sample", defaultValue: "Sample — %@ %d pt", preview.displayName ?? preview.fontName, Int(state.settings.typingFontSize))).font(Font(preview))
            secondaryText(DrawingShortcutGuide.text + " " + L("settings.type.color_note", "Text uses the current pen color."))
        }
    }

    @ViewBuilder private var recordingSection: some View {
        let mics = AudioDevices.availableMicrophones()
        let windOK = state.settings.recordMicrophone && AudioDevices.supportsWindNoiseRemoval(deviceID: state.settings.microphoneDeviceID)
        SettingsCard {
            HStack { Text(L("settings.record.shortcut", "Record shortcut:")); shortcutButton(.record, 140) }
            HStack { Text(L("settings.shortcuts.record_window", "Record Window Under Pointer:")); shortcutButton(.recordWindow, 140) }
            VStack(alignment: .leading, spacing: 6) {
                checkbox("settings.record.system_audio", "Capture system audio", \.recordSystemAudio)
                    .accessibilityIdentifier("settings.record.systemAudio")
                Toggle(L("settings.record.microphone", "Capture microphone audio"), isOn: Binding(get: { state.settings.recordMicrophone }, set: { controller.setRecordMicrophone($0) })).toggleStyle(.checkbox)
                    .accessibilityIdentifier("settings.record.microphone")
                Toggle(L("settings.record.mouse_clicks", "Show mouse clicks"), isOn: Binding(get: { state.settings.recordMouseClicks }, set: { controller.setRecordOverlayToggle(\.recordMouseClicks, $0) })).toggleStyle(.checkbox)
                    .accessibilityIdentifier("settings.record.mouseClicks")
                Toggle(L("settings.record.shortcut_keys", "Show shortcuts (never ordinary typing)"), isOn: Binding(get: { state.settings.recordShortcutKeys }, set: { controller.setRecordOverlayToggle(\.recordShortcutKeys, $0) })).toggleStyle(.checkbox)
                    .accessibilityIdentifier("settings.record.shortcutKeys")
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle(windOK ? L("settings.record.noise_cancellation", "Noise cancellation") : L("settings.record.noise_cancellation.unsupported", "Noise cancellation (not supported by this microphone)"),
                       isOn: Binding(get: { state.settings.recordNoiseCancellation && windOK }, set: { v in controller.mutate { $0.recordNoiseCancellation = v } }))
                    .toggleStyle(.checkbox).disabled(!windOK)
                    .help(windOK ? L("settings.record.noise_cancellation.supported_help", "Uses AVFoundation wind noise removal for the selected microphone.") : L("settings.record.noise_cancellation.unsupported_help", "Wind noise removal requires macOS 15 and a compatible microphone."))
                HStack {
                    Text(L("settings.record.microphone_device", "Microphone:"))
                    tagPicker(binding(\.microphoneDeviceID), options: mics.map { ($0.name, $0.id) }, width: 220).disabled(!state.settings.recordMicrophone)
                }
            }.padding(.leading, 16)
            guideDisclosure("settings.record.guide_title", "Recording Guide") {
                secondaryText(L("settings.record.description", "Press the record shortcut to record the whole screen to a MOV file; hold Shift with the shortcut to drag a rectangle and record just that region. Press the shortcut again to stop, then choose where to save the recording. To record a single window, point at it and use the window recording shortcut.\n\nEnable system audio to capture what you hear, and choose a microphone to also record your voice. Microphone recording requires the bundled app and microphone permission."))
            }
        }
    }

    @ViewBuilder private var permissionsSection: some View {
        Text(L("settings.permissions.description", "Review Screen Recording, Accessibility, Input Monitoring, microphone, and camera permissions."))
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        if let plan = state.permissionPlan {
            secondaryText(L("permission_center.explanation", "DoraZoom requests access only when you use the related feature. This page refreshes automatically when you return to DoraZoom."))
            PermissionCenterContentView(plan: plan, embedded: true) { controller.performPermissionAction($0) }
        } else {
            Button(L("settings.permissions.open_center", "Open Permission Center…")) { controller.openPermissionCenter() }
                .accessibilityIdentifier("settings.permissions.openCenter")
        }
    }

#if !DORAZOOM_APP_STORE
    private var aiSkillSummary: String {
        guard state.settings.autoRegisterAISkills else {
            return L("settings.ai_skill.summary_disabled", "Auto-registration is off")
        }
        guard let report = state.skillSyncReport else {
            return L("settings.ai_skill.summary_none", "No AI tools synced yet")
        }
        if !report.eligible, let reason = report.skipReason {
            return AppLocalization.format("settings.ai_skill.summary_skipped", defaultValue: "Skipped (%@)", reason)
        }
        let names = report.syncedDisplayNames
        if names.isEmpty {
            return L("settings.ai_skill.summary_none", "No AI tools synced yet")
        }
        return AppLocalization.format(
            "settings.ai_skill.summary_synced",
            defaultValue: "Synced %d AI tool(s): %@",
            names.count,
            names.joined(separator: ", ")
        )
    }
#endif

    @ViewBuilder private var advancedSection: some View {
        SettingsCard(title: L("status_menu.live_zoom", "Live Zoom")) {
            HStack { Text(L("settings.live_zoom.shortcut", "Live Zoom shortcut:")); shortcutButton(.live, 140) }
            secondaryText(L("settings.live_zoom.description", "Live Zoom magnifies the live screen, so motion and updates remain visible. Use the same zoom and pan controls."))
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.advanced_capture.title", "Advanced Capture")).font(.system(size: 13, weight: .semibold))
            secondaryText(L("settings.advanced_capture.description", "Capture Window Under Pointer copies the frontmost standard window beneath the pointer without creating a local file."))
            checkbox("settings.advanced_capture.include_shadow", "Include window shadow", \.includeWindowShadow)
                .accessibilityIdentifier("settings.advanced.includeShadow")
        }
#if !DORAZOOM_APP_STORE
        SettingsCard(title: L("settings.context.title", "Personal Context & Habits")) {
            checkbox("settings.context.remember_habits", "Remember per-app drawing habits & local timeline", \.rememberAppHabits)
                .accessibilityIdentifier("settings.context.rememberHabits")
            HStack(spacing: 12) {
                secondaryText(AppLocalization.format(
                    "settings.context.summary",
                    defaultValue: "Recorded %d events · Redacted %d items · Agent reads %d",
                    state.contextStats.eventCount,
                    state.contextStats.redactedCount,
                    state.contextStats.agentReadCount
                ))
                .accessibilityIdentifier("settings.context.summary")
                Spacer()
                Button(L("settings.context.clear", "Clear Local History")) { controller.clearPersonalContext() }
                    .controlSize(.small)
                    .accessibilityIdentifier("settings.context.clear")
            }
        }
        SettingsCard(title: L("settings.ai_skill.title", "AI Skill Auto-Registration")) {
            Toggle(
                L("settings.ai_skill.toggle", "Auto-register DoraZoom Skill for local AI tools on launch"),
                isOn: Binding(
                    get: { state.settings.autoRegisterAISkills },
                    set: { controller.setAutoRegisterAISkills($0) }
                )
            )
            .accessibilityIdentifier("settings.aiSkill.autoRegister")
            HStack(spacing: 12) {
                secondaryText(aiSkillSummary)
                    .accessibilityIdentifier("settings.aiSkill.summary")
                Spacer()
                Button(L("settings.ai_skill.sync_now", "Sync Now")) { controller.syncAISkillsNow() }
                    .controlSize(.small)
                    .accessibilityIdentifier("settings.aiSkill.syncNow")
            }
        }
#endif
#if !DORAZOOM_APP_STORE
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.demo_type.description", "DemoType types text from an input file when you activate its shortcut. Separate snippets with [end], or insert clipboard text after a [start] prefix."))
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            secondaryText(L("settings.demo_type.commands_help", "- Insert pauses with the [pause:n] keyword where 'n' is seconds.\n- Send text via the clipboard with [paste] and [/paste].\n- Send keystrokes with [enter], [up], [down], [left], and [right].\n\nYou can have DoraZoom send text automatically, or select the option to drive input with typing. When driving input, your key releases advance the script. Press Escape to stop.\n\nWhen you reach the end of the file, DoraZoom reloads the file and starts at the beginning. Enter the hotkey with Shift toggled to step back to the last [end]."))
            HStack { Text(L("settings.demo_type.shortcut", "DemoType shortcut:")); shortcutButton(.demoType, 140) }
            fileBrowseRow("settings.demo_type.input_file", "Input file:", path: state.settings.demoTypeFile, pickerTitleKey: "settings.demo_type.file_picker.title", pickerTitleDef: "DoraZoom: Choose DemoType File", types: []) { u in controller.mutate { $0.demoTypeFile = u.path } }
            HStack {
                Text(L("settings.demo_type.typing_speed", "Typing speed:"))
                secondaryText(L("settings.demo_type.speed.slow", "Slow"))
                Slider(value: Binding(get: { Double(min(max(state.settings.demoTypeSpeed, 10), 100)) }, set: { v in controller.mutate { $0.demoTypeSpeed = min(max(Int(v.rounded()), 10), 100) } }), in: 10...100).frame(width: 220)
                secondaryText(L("settings.demo_type.speed.fast", "Fast"))
            }
            checkbox("settings.demo_type.drive_with_typing", "Drive input with typing", \.demoTypeUserDriven)
        }
#endif
        breakTimerSubSection
        VStack(alignment: .leading, spacing: 8) {
            secondaryText(L("settings.panorama.description", "Press the panorama shortcut and drag a rectangle over scrollable content (for example, a long web page or document). DoraZoom then captures the region repeatedly while you scroll.\n\nScroll smoothly in one direction—vertically or horizontally—and press the shortcut again to finish. The captured frames are aligned and stitched into a single tall or wide image.\n\nThe base shortcut copies the stitched panorama to the clipboard; hold Shift with the shortcut to save it as a PNG file instead."))
            HStack { Text(L("settings.panorama.shortcut", "Panorama shortcut:")); shortcutButton(.panorama, 140) }
        }
        advancedRecordingSubSection
    }

    @ViewBuilder private var breakTimerSubSection: some View {
        let mins = state.settings.breakDurationMinutes
        let durationText = AppLocalization.format(mins == 1 ? "settings.break_timer.minute" : "settings.break_timer.minutes", defaultValue: mins == 1 ? "%d minute" : "%d minutes", mins)
        let imageBackdrop = state.settings.breakBackgroundMode == 2
        let colorOptions = Self.breakColors.map { (L($0.0, $0.1), $0.2) }
        VStack(alignment: .leading, spacing: 10) {
            secondaryText(L("settings.break_timer.description", "Press the break timer shortcut to show a full-screen countdown. Use the Arrow keys or mouse wheel to adjust the time, color keys to change the timer color, and Escape or right-click to exit."))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.break_timer.shortcut", "Start timer:")).gridColumnAlignment(.trailing); shortcutButton(.breakTimer, 130)
                    Text(L("settings.break_timer.duration", "Duration:")).gridColumnAlignment(.trailing)
                    HStack(spacing: 6) { Stepper("", value: binding(\.breakDurationMinutes), in: 1...99).labelsHidden(); Text(durationText) }
                }
                GridRow {
                    Text(L("settings.break_timer.timer_color", "Timer color:")); tagPicker(binding(\.breakTextColorRGB), options: colorOptions, width: 110)
                    Text(L("settings.break_timer.background_color", "Background:")); tagPicker(binding(\.breakBackgroundColorRGB), options: colorOptions, width: 110)
                }
                GridRow {
                    Text(L("settings.break_timer.position", "Position:")); indexedPicker(\.breakTimerPosition, keys: Self.breakPositions, width: 150)
                    Text(L("settings.break_timer.opacity", "Opacity:")); tagPicker(binding(\.breakOpacity), options: stride(from: 10, through: 100, by: 10).map { ("\($0)%", $0) }, width: 90)
                }
                GridRow {
                    Text(L("settings.break_timer.backdrop", "Backdrop:"))
                    indexedPicker(\.breakBackgroundMode, keys: [("settings.break_timer.backdrop.none", "No Image"), ("settings.break_timer.backdrop.faded_desktop", "Faded Desktop"), ("settings.break_timer.backdrop.image_file", "Image File")], width: 150)
                    checkbox("settings.break_timer.scale_to_screen", "Scale to screen", \.breakBackgroundStretch).disabled(!imageBackdrop).gridCellColumns(2)
                }
                GridRow {
                    Text(L("settings.break_timer.image_file", "Image file:")); pathLabel(state.settings.breakBackgroundFile).disabled(!imageBackdrop).gridCellColumns(2)
                    Button(L("common.browse", "Browse…")) { controller.pickFile(title: L("settings.break_timer.background_picker.title", "DoraZoom: Choose Background Image"), types: [.image]) { u in controller.mutate { $0.breakBackgroundFile = u.path } } }.disabled(!imageBackdrop)
                }
                GridRow {
                    Text(L("settings.break_timer.sound", "Sound:")); pathLabel(state.settings.breakSoundFile).gridCellColumns(2)
                    Button(L("common.browse", "Browse…")) { controller.pickFile(title: L("settings.break_timer.sound_picker.title", "DoraZoom: Choose Sound File"), types: [.audio]) { u in controller.mutate { $0.breakSoundFile = u.path } } }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                checkbox("settings.break_timer.show_elapsed", "Show elapsed time after expiration", \.breakShowExpiredTime)
                    .accessibilityIdentifier("settings.break.showElapsed")
                checkbox("settings.break_timer.play_sound", "Play a sound on expiration", \.breakPlaySound)
                    .accessibilityIdentifier("settings.break.playSound")
            }
        }
    }

    @ViewBuilder private var advancedRecordingSubSection: some View {
        let cams = VideoDevices.availableCameras(), camOn = state.settings.webcamEnabled
        VStack(alignment: .leading, spacing: 10) {
            Text(L("settings.advanced_recording.title", "Advanced Recording")).font(.system(size: 13, weight: .semibold))
            secondaryText(L("settings.advanced_recording.description", "Standard recordings use MOV / H.264 / AAC. MP4, GIF, and more complex editing are available in the advanced workflow."))
            HStack {
                Text(L("settings.webcam.title", "Camera overlay")).font(.system(size: 13, weight: .semibold))
                Toggle("", isOn: Binding(get: { camOn }, set: { controller.setWebcamEnabled($0) })).toggleStyle(.checkbox).labelsHidden()
                    .accessibilityIdentifier("settings.webcam.enabled")
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.webcam.camera", "Camera:")).gridColumnAlignment(.trailing)
                    tagPicker(binding(\.webcamDeviceID), options: cams.map { ($0.name, $0.id) }, width: 185).disabled(!camOn)
                    Text(L("settings.webcam.position", "Position:")).gridColumnAlignment(.trailing)
                    tagPicker(binding(\.webcamPosition), options: Self.webcamPositions.map { (L($0.0, $0.1), $0.2) }, width: 120).disabled(!camOn)
                }
                GridRow {
                    Text(L("settings.webcam.size", "Size:")); indexedPicker(\.webcamSize, keys: Self.webcamSizes, width: 120).disabled(!camOn)
                    Text(L("settings.webcam.shape", "Shape:")); indexedPicker(\.webcamShape, keys: Self.webcamShapes, width: 165).disabled(!camOn || state.settings.webcamSize == 4)
                }
            }
            HStack {
                Text(L("settings.advanced_recording.edit_video", "Edit an existing video:"))
                Button(L("settings.advanced_recording.open_editor", "Open Advanced Editor…")) { controller.openTrimEditor() }
                    .accessibilityIdentifier("settings.advanced.openEditor")
            }
        }
    }

    private var footerView: some View {
        VStack(spacing: 2) {
            Text("\(AppInfo.productName) \(AppInfo.version)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(AppInfo.copyright).font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                footerLink(L("settings.footer.privacy", "Privacy"), "https://dorazoom.iwalk.pro/privacy/")
                footerLink(L("settings.footer.terms", "Terms"), "https://dorazoom.iwalk.pro/terms/")
                footerLink(L("settings.footer.support", "Support"), "https://dorazoom.iwalk.pro/support/")
            }
        }.frame(maxWidth: .infinity).padding(.top, 6)
    }

    // MARK: - Reusable SwiftUI Form Helpers

    private func binding<T>(_ kp: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { state.settings[keyPath: kp] }, set: { v in controller.mutate { $0[keyPath: kp] = v } })
    }
    private func checkbox(_ key: String, _ def: String, _ kp: WritableKeyPath<AppSettings, Bool>) -> some View {
        Toggle(L(key, def), isOn: binding(kp)).toggleStyle(.checkbox)
    }
    private func tagPicker<T: Hashable>(_ selection: Binding<T>, options: [(String, T)], width: CGFloat) -> some View {
        Picker("", selection: selection) { ForEach(options, id: \.1) { Text($0.0).tag($0.1) } }.labelsHidden().frame(width: width)
    }
    private func indexedPicker(_ kp: WritableKeyPath<AppSettings, Int>, keys: [(String, String)], width: CGFloat) -> some View {
        tagPicker(binding(kp), options: keys.enumerated().map { (L($0.element.0, $0.element.1), $0.offset) }, width: width)
    }
    private func fileBrowseRow(_ labelKey: String, _ labelDef: String, path: String, pickerTitleKey: String, pickerTitleDef: String, types: [UTType], onPick: @escaping (URL) -> Void) -> some View {
        HStack { Text(L(labelKey, labelDef)); pathLabel(path); Button(L("common.browse", "Browse…")) { controller.pickFile(title: L(pickerTitleKey, pickerTitleDef), types: types, onPick: onPick) } }
    }
    private func guideDisclosure<Content: View>(_ key: String, _ def: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(L(key, def)) { content().frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4) }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }
    private func shortcutListGrid(_ slots: [AppSettings.HotKeySlot]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) { ForEach(slots, id: \.self) { slot in GridRow { shortcutPair(slot, 150) } } }
    }
    @ViewBuilder private func shortcutPair(_ slot: AppSettings.HotKeySlot, _ minWidth: CGFloat) -> some View {
        Text(L(slot.settingsTitleKey, slot.settingsDefaultTitle)).gridColumnAlignment(.trailing); shortcutButton(slot, minWidth)
    }
    private func shortcutButton(_ slot: AppSettings.HotKeySlot, _ minWidth: CGFloat) -> some View {
        Button { controller.toggleRecording(slot: slot) } label: { Text(controller.hotKeyLabel(for: slot)).frame(minWidth: minWidth) }
            .accessibilityIdentifier("settings.shortcut.\(slot)")
    }
    private func secondaryText(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private func footerLink(_ title: String, _ urlString: String) -> some View {
        Button(title) { if let u = URL(string: urlString) { NSWorkspace.shared.open(u) } }.buttonStyle(.link).font(.system(size: 11))
    }
    private func pathLabel(_ path: String) -> some View {
        Text(path.isEmpty ? L("common.no_file_selected", "No file selected") : path)
            .lineLimit(1).truncationMode(.middle).foregroundStyle(path.isEmpty ? .secondary : .primary).frame(maxWidth: 220, alignment: .leading)
    }
    private func guideItem(_ titleKey: String, _ titleDefault: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(L(titleKey, titleDefault)).font(.system(size: 12, weight: .semibold)); secondaryText(body).padding(.leading, 12) }
    }
}
