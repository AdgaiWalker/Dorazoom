import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}
@MainActor private final class SettingsDocumentView: NSView { override var isFlipped: Bool { true } }
@MainActor private final class SettingsClipView: NSClipView { override var isFlipped: Bool { true } }

/// Reactive view model shared across all declarative SwiftUI Settings sections.
@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var settings: AppSettings
    @Published var recordingSlot: AppSettings.HotKeySlot?
    @Published var permissionPlan: PermissionCenterPlan?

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
    private let onSelectSection: (SettingsNavigationSectionID) -> Void
    private let onOpenFontPanel: () -> Void
    private let hotkeyCaptureSession: HotkeyCaptureSession
    private var hotKeyMonitor: Any?

    init(
        settingsStore: SettingsStore,
        fileAccess: FileAccessService,
        onHotKeyChange: @escaping () -> Void,
        onSettingsChange: @escaping () -> Void,
        onSuspendHotkeys: @escaping () -> Void,
        onResumeHotkeys: @escaping () -> Void,
        onRequestMicrophone: @escaping () -> Void,
        onRequestCamera: @escaping () -> Void,
        onOpenTrimEditor: @escaping () -> Void,
        onOpenPermissionCenter: @escaping () -> Void,
        permissionPlanProvider: (() -> PermissionCenterPlan)?,
        onPerformPermissionAction: ((PermissionCenterKind) -> Void)?,
        onSelectSection: @escaping (SettingsNavigationSectionID) -> Void,
        onOpenFontPanel: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.fileAccess = fileAccess
        self.onHotKeyChange = onHotKeyChange
        self.onSettingsChange = onSettingsChange
        self.onRequestMicrophone = onRequestMicrophone
        self.onRequestCamera = onRequestCamera
        self.onOpenTrimEditor = onOpenTrimEditor
        self.onOpenPermissionCenter = onOpenPermissionCenter
        self.permissionPlanProvider = permissionPlanProvider
        self.onPerformPermissionAction = onPerformPermissionAction
        self.onSelectSection = onSelectSection
        self.onOpenFontPanel = onOpenFontPanel
        self.hotkeyCaptureSession = HotkeyCaptureSession(suspendHotkeys: onSuspendHotkeys, resumeHotkeys: onResumeHotkeys)
        self.settings = settingsStore.load()
        self.permissionPlan = permissionPlanProvider?()
    }

    func reloadFromStore() {
        settings = settingsStore.load()
        permissionPlan = permissionPlanProvider?()
    }

    func refreshPermissions() {
        permissionPlan = permissionPlanProvider?()
    }

    func persist() {
        settingsStore.save(settings)
        onSettingsChange()
    }

    func mutate(_ update: (inout AppSettings) -> Void) {
        update(&settings)
        persist()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        settings.launchAtLogin = enabled
        persist()
        do { try LaunchAtLogin.setEnabled(enabled) } catch {
            let alert = NSAlert()
            alert.messageText = L("settings.general.login_item_error.title", "Couldn’t update the login item")
            alert.informativeText = AppLocalization.format(
                "settings.general.login_item_error.message",
                defaultValue: "DoraZoom saved your startup preference and will try again next launch. macOS reported: %@",
                error.localizedDescription
            )
            alert.addButton(withTitle: L("common.ok", "OK"))
            alert.runModal()
        }
    }

    func setRecordMicrophone(_ enabled: Bool) {
        settings.recordMicrophone = enabled
        persist()
        if enabled { onRequestMicrophone() }
    }

    func setRecordOverlayToggle(_ keyPath: WritableKeyPath<AppSettings, Bool>, _ enabled: Bool) {
        settings[keyPath: keyPath] = enabled
        persist()
        if enabled { onOpenPermissionCenter() }
    }

    func setWebcamEnabled(_ enabled: Bool) {
        settings.webcamEnabled = enabled
        persist()
        if enabled { onRequestCamera() }
    }

    func toggleRecording(slot: AppSettings.HotKeySlot) {
        if recordingSlot != nil { finishRecording(); return }
        recordingSlot = slot
        hotkeyCaptureSession.begin()
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.captureHotKey(event) ?? event
        }
    }

    func finishRecording() {
        if let hotKeyMonitor { NSEvent.removeMonitor(hotKeyMonitor) }
        hotKeyMonitor = nil
        recordingSlot = nil
        hotkeyCaptureSession.finish()
    }

    private func captureHotKey(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { finishRecording(); return nil }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !modifiers.isEmpty, let slot = recordingSlot else { NSSound.beep(); return nil }
        let code = Int(event.keyCode), mods = modifiers.rawValue
        let includeDemo = DemoTypeBuildAvailability.isIncludedInBuild
        if settings.hasHotKeyConflict(assigning: slot, code: code, modifiers: mods, includeDemoType: includeDemo) {
            NSSound.beep(); finishRecording(); return nil
        }
        settings.setHotKey(slot, code: code, modifiers: mods)
        settingsStore.save(settings)
        onHotKeyChange()
        finishRecording()
        return nil
    }

    func restoreDefaultShortcuts() {
        finishRecording()
        let defaults = AppSettings.defaults
        for slot in AppSettings.HotKeySlot.allCases {
#if DORAZOOM_APP_STORE
            if slot == .demoType { continue }
#endif
            let def = defaults.hotKey(for: slot)
            settings.setHotKey(slot, code: def.code, modifiers: def.modifiers)
        }
        settingsStore.save(settings)
        onHotKeyChange()
        onSettingsChange()
    }

    func hotKeyLabel(for slot: AppSettings.HotKeySlot) -> String {
        if recordingSlot == slot {
            return L("settings.shortcuts.recording_prompt", "Type shortcut… (Esc cancels)")
        }
        let hk = settings.hotKey(for: slot)
        guard HotkeyService.isShortcutBound(keyCode: hk.code, modifiers: hk.modifiers) else {
            return L("common.none", "None")
        }
        return SettingsWindowController.describe(keyCode: hk.code, modifiers: NSEvent.ModifierFlags(rawValue: hk.modifiers))
    }

    func chooseSnipDirectory() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = true
        panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = L("common.choose", "Choose")
        panel.title = L("settings.snip.folder_picker.title", "DoraZoom: Choose Snip Folder")
        if panel.runModal() == .OK, let url = panel.url { applyChosenSaveDirectory(url) }
    }

    func applyChosenSaveDirectory(_ url: URL) {
        settings.snipSaveDirectory = url.path
        do { _ = try fileAccess.grantAccess(to: url) } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L("settings.snip.folder_grant_failed.title", "DoraZoom could not remember this folder")
            alert.informativeText = L("settings.snip.folder_grant_failed.message", "DoraZoom could not record a lasting permission for this folder, so saving into it may stop working after DoraZoom restarts. Choose a folder inside your home folder, or let DoraZoom ask where to save each time.")
            alert.addButton(withTitle: L("common.ok", "OK"))
            alert.runModal()
        }
        persist()
    }

    func pickFile(title: String, types: [UTType], onPick: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false; panel.title = title
        if !types.isEmpty { panel.allowedContentTypes = types }
        if panel.runModal() == .OK, let url = panel.url { onPick(url) }
    }

    func applyFont(_ font: NSFont) {
        settings.typingFontName = font.fontName
        settings.typingFontSize = font.pointSize
        persist()
    }

    func selectSection(_ id: SettingsNavigationSectionID) { onSelectSection(id) }
    func openFontPanel() { onOpenFontPanel() }
    func openTrimEditor() { onOpenTrimEditor() }
    func openPermissionCenter() { onOpenPermissionCenter() }
    func performPermissionAction(_ kind: PermissionCenterKind) { onPerformPermissionAction?(kind) }
}

/// Native macOS settings window with six product-oriented navigation groups.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let navigationPlan = SettingsNavigationModel.defaultPlan
    private var viewModel: SettingsViewModel!
    private var window: NSWindow?
    private weak var navigationTableView: NSTableView?
    private weak var sectionContentContainer: NSView?
    private var sectionViews: [SettingsNavigationSectionID: NSView] = [:]

    private static let contentWidth: CGFloat = 620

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
        super.init()
        self.viewModel = SettingsViewModel(
            settingsStore: settingsStore, fileAccess: fileAccess,
            onHotKeyChange: onHotKeyChange, onSettingsChange: onSettingsChange,
            onSuspendHotkeys: onSuspendHotkeys, onResumeHotkeys: onResumeHotkeys,
            onRequestMicrophone: onRequestMicrophone, onRequestCamera: onRequestCamera,
            onOpenTrimEditor: onOpenTrimEditor, onOpenPermissionCenter: onOpenPermissionCenter,
            permissionPlanProvider: permissionPlanProvider,
            onPerformPermissionAction: onPerformPermissionAction,
            onSelectSection: { [weak self] in self?.selectSection($0) },
            onOpenFontPanel: { [weak self] in self?.presentFontPanel() }
        )
    }

    func show(section: SettingsNavigationSectionID? = nil) {
        viewModel.reloadFromStore()
        if window == nil { window = makeWindow() }
        guard let window else { return }
        Self.ensureUsableFrame(window, defaultContentSize: NSSize(width: 860, height: 640), minimumContentSize: NSSize(width: 760, height: 520))
        if let section { selectSection(section) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func selectSection(_ id: SettingsNavigationSectionID) {
        guard let index = navigationPlan.sections.firstIndex(where: { $0.id == id }) else { return }
        navigationTableView?.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        showSection(at: index)
    }

    func refreshPermissionsIfVisible() {
        guard let window, window.isVisible else { return }
        viewModel.refreshPermissions()
    }

    func syncLaunchAtLoginIfVisible() {
        guard let window, window.isVisible else { return }
        viewModel.reloadFromStore()
    }

    func restoreDefaultShortcuts() { viewModel.restoreDefaultShortcuts() }
    func applyChosenSaveDirectory(_ url: URL) { viewModel.applyChosenSaveDirectory(url) }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { viewModel.finishRecording() }

    private func presentFontPanel() {
        guard let window else { return }
        let mgr = NSFontManager.shared
        mgr.target = self
        mgr.action = #selector(changeFont(_:))
        mgr.setSelectedFont(AnnotationController.typingFont(named: viewModel.settings.typingFontName, size: viewModel.settings.typingFontSize), isMultiple: false)
        window.makeFirstResponder(window)
        mgr.orderFrontFontPanel(self)
    }

    @objc func changeFont(_ sender: Any?) {
        let mgr = sender as? NSFontManager ?? NSFontManager.shared
        let cur = AnnotationController.typingFont(named: viewModel.settings.typingFontName, size: viewModel.settings.typingFontSize)
        viewModel.applyFont(mgr.convert(cur))
    }

    // MARK: - Split Window Chrome

    private func makeWindow() -> NSWindow {
        sectionViews = Dictionary(uniqueKeysWithValues: navigationPlan.sections.map { ($0.id, makeSectionScrollView(for: $0)) })

        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settings-navigation"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.rowHeight = 36; table.style = .sourceList
        table.dataSource = self; table.delegate = self
        navigationTableView = table

        let sidebarScroll = NSScrollView()
        sidebarScroll.drawsBackground = false; sidebarScroll.hasVerticalScroller = true; sidebarScroll.documentView = table

        let sidebarVC = NSViewController(); sidebarVC.view = sidebarScroll
        let contentContainer = NSView(); sectionContentContainer = contentContainer
        let contentVC = NSViewController(); contentVC.view = contentContainer

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 170; sidebarItem.maximumThickness = 220; sidebarItem.canCollapse = false
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: contentVC))

        let defaultSize = NSSize(width: 860, height: 640), minSize = NSSize(width: 760, height: 520)
        let window = SettingsWindow(contentRect: NSRect(origin: .zero, size: defaultSize),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L("settings.window.title", "DoraZoom Settings")
        window.contentViewController = split
        window.isReleasedWhenClosed = false; window.minSize = minSize; window.delegate = self
        Self.configureAsNormalWindow(window)
        window.setFrameAutosaveName("DoraZoom.SettingsWindow")
        Self.ensureUsableFrame(window, defaultContentSize: defaultSize, minimumContentSize: minSize)

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        showSection(at: 0)
        return window
    }

    private func makeSectionScrollView(for section: SettingsNavigationSection) -> NSView {
        let title = NSTextField(labelWithString: section.title)
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let hosting = NSHostingView(rootView: SettingsSectionBodyView(section: section.id, model: viewModel))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let doc = SettingsDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(title)
        doc.addSubview(hosting)

        let scroll = NSScrollView()
        scroll.contentView = SettingsClipView()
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
            doc.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.contentWidth),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        return scroll
    }

    static func configureAsNormalWindow(_ window: NSWindow) {
        window.level = .normal
        window.hidesOnDeactivate = false
    }

    static func ensureUsableFrame(_ window: NSWindow, defaultContentSize: NSSize, minimumContentSize: NSSize) {
        let frame = window.frame
        guard frame.width + 0.5 < minimumContentSize.width || frame.height + 0.5 < minimumContentSize.height else { return }
        var restored = frame
        restored.size = defaultContentSize
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            restored.origin.x = min(max(visible.midX - restored.width / 2, visible.minX), visible.maxX - restored.width)
            restored.origin.y = min(max(visible.midY - restored.height / 2, visible.minY), visible.maxY - restored.height)
        }
        window.setFrame(restored, display: true)
        window.center()
        window.saveFrame(usingName: window.frameAutosaveName)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { navigationPlan.sections.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard navigationPlan.sections.indices.contains(row) else { return nil }
        let section = navigationPlan.sections[row]
        let id = NSUserInterfaceItemIdentifier("settings-navigation-cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = id
        if cell.textField == nil {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyDown
            icon.contentTintColor = .secondaryLabelColor
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon); cell.addSubview(label)
            cell.imageView = icon; cell.textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = section.title
        cell.imageView?.image = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: section.title)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView else { return }
        showSection(at: table.selectedRow)
    }

    private func showSection(at index: Int) {
        guard navigationPlan.sections.indices.contains(index),
              let container = sectionContentContainer,
              let view = sectionViews[navigationPlan.sections[index].id] else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    static func fontSamplePreviewFont(name: String, size: CGFloat) -> NSFont {
        AnnotationController.typingFont(named: name, size: min(max(size, 12), 36))
    }

    static func describe(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> String {
        VirtualKeyCode.formatShortcut(keyCode: keyCode, rawModifiers: modifiers.rawValue)
    }
}

// MARK: - Declarative SwiftUI Settings Sections

private func L(_ key: String, _ defaultValue: String) -> String {
    AppLocalization.string(key, defaultValue: defaultValue)
}

private struct SettingsCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content

    init(title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title, !title.isEmpty {
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

private struct SettingsSectionBodyView: View {
    let section: SettingsNavigationSectionID
    @ObservedObject var model: SettingsViewModel

    private static let breakColorOptions: [(key: String, defaultName: String, rgb: UInt32)] = [
        ("color.red", "Red", 0xFF0000), ("color.green", "Green", 0x00FF00), ("color.blue", "Blue", 0x0000FF),
        ("color.orange", "Orange", 0xFFA500), ("color.yellow", "Yellow", 0xFFFF00), ("color.pink", "Pink", 0xFF69B4),
        ("color.white", "White", 0xFFFFFF), ("color.black", "Black", 0x000000)
    ]

    private static let breakPositionKeys: [(String, String)] = [
        ("position.top_left", "Top Left"), ("position.top", "Top"), ("position.top_right", "Top Right"),
        ("position.left", "Left"), ("position.center", "Center"), ("position.right", "Right"),
        ("position.bottom_left", "Bottom Left"), ("position.bottom", "Bottom"), ("position.bottom_right", "Bottom Right")
    ]

    private static let webcamPositionItems: [(String, String, Int)] = [
        ("position.top_left", "Top Left", 0), ("position.top_right", "Top Right", 1),
        ("position.center", "Center", 4), ("position.bottom_left", "Bottom Left", 2),
        ("position.bottom_right", "Bottom Right", 3)
    ]

    private static let webcamSizeKeys: [(String, String)] = [
        ("size.small", "Small"), ("size.medium", "Medium"), ("size.large", "Large"),
        ("size.extra_large", "Extra Large"), ("size.full_screen", "Full Screen")
    ]

    private static let webcamShapeKeys: [(String, String)] = [
        ("shape.rectangle", "Rectangle"), ("shape.rounded_rectangle", "Rounded Rectangle"),
        ("shape.rounded_square", "Rounded Square"), ("shape.circle", "Circle")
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

    // MARK: - General

    @ViewBuilder private var generalSection: some View {
        SettingsCard(title: L("settings.general.group.startup", "Startup")) {
            Toggle(L("settings.general.launch_at_login", "Launch DoraZoom when I log in"), isOn: Binding(
                get: { model.settings.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.checkbox)
            .disabled(!LaunchAtLogin.isAvailable)
            .help(LaunchAtLogin.isAvailable ? "" : LaunchAtLogin.unavailableMessage)
            Text(L("settings.general.launch_at_login_subtitle", "Stays ready in the menu bar so your shortcuts work right after sign-in."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }

        SettingsCard(title: L("settings.shortcuts.group.core", "Core Shortcuts")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    shortcutPair(.zoom, minWidth: 110)
                    shortcutPair(.draw, minWidth: 110)
                }
                GridRow {
                    shortcutPair(.record, minWidth: 110)
                    shortcutPair(.snip, minWidth: 110)
                }
            }
            Button(L("settings.general.view_all_shortcuts", "View All Shortcuts…")) {
                model.selectSection(.shortcuts)
            }
            .buttonStyle(.link).font(.system(size: 12))
        }

        SettingsCard(title: L("settings.zoom.group.title", "Zoom")) {
            HStack {
                Text(L("settings.zoom.initial_magnification", "Initial magnification:"))
                Picker("", selection: binding(\.defaultZoomFactor)) {
                    ForEach(AppSettings.zoomLevels, id: \.self) { level in
                        Text(String(format: "%gx", level)).tag(level)
                    }
                }
                .labelsHidden().frame(width: 90)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("settings.zoom.animate", "Animate zooming"), isOn: binding(\.animateZoom)).toggleStyle(.checkbox)
                Toggle(L("settings.zoom.smooth_image", "Smooth the zoomed image"), isOn: binding(\.smoothImage)).toggleStyle(.checkbox)
            }
            DisclosureGroup(L("settings.zoom.controls_guide", "Zoom Controls Guide")) {
                Text(L("settings.zoom.description", "After activating DoraZoom, zoom with the mouse wheel or Control+Up and Control+Down, then pan by moving the mouse. Exit zoom mode with Escape or the right mouse button."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    // MARK: - Shortcuts

    @ViewBuilder private var shortcutsSection: some View {
        Text(L("settings.shortcuts.description", "Click a shortcut, then enter a new key combination. Global shortcuts pause only while recording; press Escape to cancel."))
            .font(.system(size: 13)).foregroundStyle(.secondary)

        SettingsCard(title: L("settings.shortcuts.group.core", "Core Shortcuts")) {
            shortcutListGrid(AppSettings.HotKeySlot.coreSettingsSlots)
        }

        SettingsCard(title: L("settings.shortcuts.group.more", "More Features")) {
            shortcutListGrid(AppSettings.HotKeySlot.moreSettingsSlots)
        }

        Button(L("settings.shortcuts.restore_defaults", "Restore Default Shortcuts")) {
            model.restoreDefaultShortcuts()
        }
    }

    // MARK: - Capture & Draw

    @ViewBuilder private var captureAndDrawSection: some View {
        SettingsCard(title: L("status_menu.screenshot", "Screenshot")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.snip.shortcut", "Snip shortcut:")).gridColumnAlignment(.trailing)
                    shortcutButton(.snip, minWidth: 130)
                    Text(L("settings.snip.ocr_shortcut", "OCR shortcut:")).gridColumnAlignment(.trailing)
                    shortcutButton(.snipOcr, minWidth: 130)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("settings.snip.copy_when_saving", "Also copy to the clipboard when saving a file"), isOn: binding(\.copySnipToClipboardOnSave)).toggleStyle(.checkbox)
                Toggle(L("settings.snip.save_to_folder", "Save to a folder instead of asking each time"), isOn: binding(\.saveSnipToDirectory)).toggleStyle(.checkbox)
            }
            HStack(spacing: 8) {
                Text(L("settings.snip.folder", "Folder:"))
                let displayDir = model.settings.snipSaveDirectory.trimmingCharacters(in: .whitespaces).isEmpty
                    ? ImageExporter.defaultSaveDirectory().path : model.settings.snipSaveDirectory
                Text(displayDir).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading)
                Button(L("common.browse", "Browse…")) { model.chooseSnipDirectory() }
            }
            .padding(.leading, 16)
            .disabled(!model.settings.saveSnipToDirectory)

            DisclosureGroup(L("settings.snip.guide_title", "Screenshot & OCR Guide")) {
                Text(L("settings.snip.description", "While zoomed, press Command+S to save the entire viewport to a file or Command+C to copy it to the clipboard.\n\nTo capture part of the screen at any time, press the snip shortcut and drag a rectangle. Releasing the drag copies the selected region to the clipboard. Hold Shift with the shortcut to save the region to a file instead. Press Escape to cancel.\n\nThe OCR shortcut works the same way, but recognizes the text in the selected region and copies that text to the clipboard.\n\nSaved images are PNG files named with the current date and time."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }

        SettingsCard(title: L("status_menu.draw", "Draw")) {
            HStack {
                Text(L("settings.draw.shortcut", "Draw without zoom:"))
                shortcutButton(.draw, minWidth: 140)
            }
            DisclosureGroup(L("settings.draw.guide_title", "Drawing Shortcuts & Controls")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("settings.draw.description", "While zoomed, press the left mouse button to start drawing and the right mouse button to stop. Undo with Command-Z or Control-Z, and press E to erase all drawing."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    guideItem("settings.draw.pen.title", "Pen Control", L("settings.draw.pen.description", "Change pen width with the mouse wheel, the [ and ] keys, or Shift with the Up and Down Arrow keys."))
                    guideItem("settings.draw.colors.title", "Colors", DrawingShortcutGuide.colors)
                    guideItem("settings.draw.highlight.title", "Highlight", L("settings.draw.highlight.description", "Hold Shift with a color key, such as Shift+R, to draw with a translucent highlighter. Press the color key again without Shift to return to a solid pen."))
                    guideItem("settings.draw.privacy_tools.title", "Privacy Tools", L("settings.draw.privacy_tools.description", "Press M for the blur pen, X for a solid redaction, or N to add an automatically numbered marker. These remain only in the current drawing session and are composited into copied or recorded pixels. Undo with Command-Z or Control-Z before sharing."))
                    guideItem("settings.draw.shapes.title", "Shapes", L("settings.draw.shapes.description", "While dragging, hold Shift for a line, Control for a rectangle, Tab for an ellipse, or Shift+Control for an arrow."))
                    guideItem("settings.draw.screen.title", "Screen", DrawingShortcutGuide.canvas)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }

        SettingsCard(title: L("settings.type.group.title", "Text Annotation")) {
            HStack {
                Text(L("settings.type.font", "Typing font:"))
                Button(L("settings.type.select_font", "Select Font…")) { model.openFontPanel() }
            }
            let previewNSFont = SettingsWindowController.fontSamplePreviewFont(name: model.settings.typingFontName, size: model.settings.typingFontSize)
            Text(AppLocalization.format("settings.type.sample", defaultValue: "Sample — %@ %d pt", previewNSFont.displayName ?? previewNSFont.fontName, Int(model.settings.typingFontSize)))
                .font(Font(previewNSFont))
            Text(DrawingShortcutGuide.text + " " + L("settings.type.color_note", "Text uses the current pen color."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    // MARK: - Recording

    @ViewBuilder private var recordingSection: some View {
        let mics = AudioDevices.availableMicrophones()
        let windSupported = model.settings.recordMicrophone && AudioDevices.supportsWindNoiseRemoval(deviceID: model.settings.microphoneDeviceID)

        SettingsCard {
            HStack {
                Text(L("settings.record.shortcut", "Record shortcut:"))
                shortcutButton(.record, minWidth: 140)
            }
            HStack {
                Text(L("settings.shortcuts.record_window", "Record Window Under Pointer:"))
                shortcutButton(.recordWindow, minWidth: 140)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("settings.record.system_audio", "Capture system audio"), isOn: binding(\.recordSystemAudio)).toggleStyle(.checkbox)
                Toggle(L("settings.record.microphone", "Capture microphone audio"), isOn: Binding(
                    get: { model.settings.recordMicrophone },
                    set: { model.setRecordMicrophone($0) }
                )).toggleStyle(.checkbox)
                Toggle(L("settings.record.mouse_clicks", "Show mouse clicks"), isOn: Binding(
                    get: { model.settings.recordMouseClicks },
                    set: { model.setRecordOverlayToggle(\.recordMouseClicks, $0) }
                )).toggleStyle(.checkbox)
                Toggle(L("settings.record.shortcut_keys", "Show shortcuts (never ordinary typing)"), isOn: Binding(
                    get: { model.settings.recordShortcutKeys },
                    set: { model.setRecordOverlayToggle(\.recordShortcutKeys, $0) }
                )).toggleStyle(.checkbox)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle(
                    windSupported
                        ? L("settings.record.noise_cancellation", "Noise cancellation")
                        : L("settings.record.noise_cancellation.unsupported", "Noise cancellation (not supported by this microphone)"),
                    isOn: Binding(
                        get: { model.settings.recordNoiseCancellation && windSupported },
                        set: { val in model.mutate { $0.recordNoiseCancellation = val } }
                    )
                )
                .toggleStyle(.checkbox)
                .disabled(!windSupported)
                .help(windSupported
                      ? L("settings.record.noise_cancellation.supported_help", "Uses AVFoundation wind noise removal for the selected microphone.")
                      : L("settings.record.noise_cancellation.unsupported_help", "Wind noise removal requires macOS 15 and a compatible microphone."))

                HStack {
                    Text(L("settings.record.microphone_device", "Microphone:"))
                    Picker("", selection: binding(\.microphoneDeviceID)) {
                        ForEach(mics, id: \.id) { mic in
                            Text(mic.name).tag(mic.id)
                        }
                    }
                    .labelsHidden().frame(width: 220)
                    .disabled(!model.settings.recordMicrophone)
                }
            }
            .padding(.leading, 16)

            DisclosureGroup(L("settings.record.guide_title", "Recording Guide")) {
                Text(L("settings.record.description", "Press the record shortcut to record the whole screen to a MOV file; hold Shift with the shortcut to drag a rectangle and record just that region. Press the shortcut again to stop, then choose where to save the recording. To record a single window, point at it and use the window recording shortcut.\n\nEnable system audio to capture what you hear, and choose a microphone to also record your voice. Microphone recording requires the bundled app and microphone permission."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    // MARK: - Permissions

    @ViewBuilder private var permissionsSection: some View {
        Text(L("settings.permissions.description", "Review Screen Recording, Accessibility, Input Monitoring, microphone, and camera permissions."))
            .font(.system(size: 13))
        if let plan = model.permissionPlan {
            Text(L("permission_center.explanation", "DoraZoom requests access only when you use the related feature. This page refreshes automatically when you return to DoraZoom."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            PermissionCenterContentView(plan: plan, embedded: true) { kind in
                model.performPermissionAction(kind)
            }
        } else {
            Button(L("settings.permissions.open_center", "Open Permission Center…")) {
                model.openPermissionCenter()
            }
        }
    }

    // MARK: - Advanced

    @ViewBuilder private var advancedSection: some View {
        SettingsCard(title: L("status_menu.live_zoom", "Live Zoom")) {
            HStack {
                Text(L("settings.live_zoom.shortcut", "Live Zoom shortcut:"))
                shortcutButton(.live, minWidth: 140)
            }
            Text(L("settings.live_zoom.description", "Live Zoom magnifies the live screen, so motion and updates remain visible. Use the same zoom and pan controls."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.advanced_capture.title", "Advanced Capture")).font(.system(size: 13, weight: .semibold))
            Text(L("settings.advanced_capture.description", "Capture Window Under Pointer copies the frontmost standard window beneath the pointer without creating a local file."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Toggle(L("settings.advanced_capture.include_shadow", "Include window shadow"), isOn: binding(\.includeWindowShadow)).toggleStyle(.checkbox)
        }

#if !DORAZOOM_APP_STORE
        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.demo_type.description", "DemoType types text from an input file when you activate its shortcut. Separate snippets with [end], or insert clipboard text after a [start] prefix."))
                .font(.system(size: 12))
            Text(L("settings.demo_type.commands_help", "- Insert pauses with the [pause:n] keyword where 'n' is seconds.\n- Send text via the clipboard with [paste] and [/paste].\n- Send keystrokes with [enter], [up], [down], [left], and [right].\n\nYou can have DoraZoom send text automatically, or select the option to drive input with typing. When driving input, your key releases advance the script. Press Escape to stop.\n\nWhen you reach the end of the file, DoraZoom reloads the file and starts at the beginning. Enter the hotkey with Shift toggled to step back to the last [end]."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Text(L("settings.demo_type.shortcut", "DemoType shortcut:"))
                shortcutButton(.demoType, minWidth: 140)
            }
            HStack {
                Text(L("settings.demo_type.input_file", "Input file:"))
                pathLabel(model.settings.demoTypeFile)
                Button(L("common.browse", "Browse…")) {
                    model.pickFile(title: L("settings.demo_type.file_picker.title", "DoraZoom: Choose DemoType File"), types: []) { url in
                        model.mutate { $0.demoTypeFile = url.path }
                    }
                }
            }
            HStack {
                Text(L("settings.demo_type.typing_speed", "Typing speed:"))
                Text(L("settings.demo_type.speed.slow", "Slow")).font(.system(size: 12)).foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { Double(min(max(model.settings.demoTypeSpeed, 10), 100)) },
                    set: { v in model.mutate { $0.demoTypeSpeed = min(max(Int(v.rounded()), 10), 100) } }
                ), in: 10...100).frame(width: 220)
                Text(L("settings.demo_type.speed.fast", "Fast")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Toggle(L("settings.demo_type.drive_with_typing", "Drive input with typing"), isOn: binding(\.demoTypeUserDriven)).toggleStyle(.checkbox)
        }
#endif

        breakTimerSubSection

        VStack(alignment: .leading, spacing: 8) {
            Text(L("settings.panorama.description", "Press the panorama shortcut and drag a rectangle over scrollable content (for example, a long web page or document). DoraZoom then captures the region repeatedly while you scroll.\n\nScroll smoothly in one direction—vertically or horizontally—and press the shortcut again to finish. The captured frames are aligned and stitched into a single tall or wide image.\n\nThe base shortcut copies the stitched panorama to the clipboard; hold Shift with the shortcut to save it as a PNG file instead."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Text(L("settings.panorama.shortcut", "Panorama shortcut:"))
                shortcutButton(.panorama, minWidth: 140)
            }
        }

        advancedRecordingSubSection
    }

    @ViewBuilder private var breakTimerSubSection: some View {
        let mins = model.settings.breakDurationMinutes
        let durationText = AppLocalization.format(mins == 1 ? "settings.break_timer.minute" : "settings.break_timer.minutes",
                                                  defaultValue: mins == 1 ? "%d minute" : "%d minutes", mins)
        let imageBackdrop = model.settings.breakBackgroundMode == 2

        VStack(alignment: .leading, spacing: 10) {
            Text(L("settings.break_timer.description", "Press the break timer shortcut to show a full-screen countdown. Use the Arrow keys or mouse wheel to adjust the time, color keys to change the timer color, and Escape or right-click to exit."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.break_timer.shortcut", "Start timer:")).gridColumnAlignment(.trailing)
                    shortcutButton(.breakTimer, minWidth: 130)
                    Text(L("settings.break_timer.duration", "Duration:")).gridColumnAlignment(.trailing)
                    HStack(spacing: 6) {
                        Stepper("", value: binding(\.breakDurationMinutes), in: 1...99).labelsHidden()
                        Text(durationText)
                    }
                }
                GridRow {
                    Text(L("settings.break_timer.timer_color", "Timer color:"))
                    colorPicker(selection: binding(\.breakTextColorRGB))
                    Text(L("settings.break_timer.background_color", "Background:"))
                    colorPicker(selection: binding(\.breakBackgroundColorRGB))
                }
                GridRow {
                    Text(L("settings.break_timer.position", "Position:"))
                    Picker("", selection: binding(\.breakTimerPosition)) {
                        ForEach(Array(Self.breakPositionKeys.enumerated()), id: \.offset) { idx, item in
                            Text(L(item.0, item.1)).tag(idx)
                        }
                    }.labelsHidden().frame(width: 150)
                    Text(L("settings.break_timer.opacity", "Opacity:"))
                    Picker("", selection: binding(\.breakOpacity)) {
                        ForEach(Array(stride(from: 10, through: 100, by: 10)), id: \.self) { v in
                            Text("\(v)%").tag(v)
                        }
                    }.labelsHidden().frame(width: 90)
                }
                GridRow {
                    Text(L("settings.break_timer.backdrop", "Backdrop:"))
                    Picker("", selection: binding(\.breakBackgroundMode)) {
                        Text(L("settings.break_timer.backdrop.none", "No Image")).tag(0)
                        Text(L("settings.break_timer.backdrop.faded_desktop", "Faded Desktop")).tag(1)
                        Text(L("settings.break_timer.backdrop.image_file", "Image File")).tag(2)
                    }.labelsHidden().frame(width: 150)
                    Toggle(L("settings.break_timer.scale_to_screen", "Scale to screen"), isOn: binding(\.breakBackgroundStretch))
                        .toggleStyle(.checkbox).disabled(!imageBackdrop).gridCellColumns(2)
                }
                GridRow {
                    Text(L("settings.break_timer.image_file", "Image file:"))
                    pathLabel(model.settings.breakBackgroundFile).disabled(!imageBackdrop).gridCellColumns(2)
                    Button(L("common.browse", "Browse…")) {
                        model.pickFile(title: L("settings.break_timer.background_picker.title", "DoraZoom: Choose Background Image"), types: [.image]) { url in
                            model.mutate { $0.breakBackgroundFile = url.path }
                        }
                    }.disabled(!imageBackdrop)
                }
                GridRow {
                    Text(L("settings.break_timer.sound", "Sound:"))
                    pathLabel(model.settings.breakSoundFile).gridCellColumns(2)
                    Button(L("common.browse", "Browse…")) {
                        model.pickFile(title: L("settings.break_timer.sound_picker.title", "DoraZoom: Choose Sound File"), types: [.audio]) { url in
                            model.mutate { $0.breakSoundFile = url.path }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("settings.break_timer.show_elapsed", "Show elapsed time after expiration"), isOn: binding(\.breakShowExpiredTime)).toggleStyle(.checkbox)
                Toggle(L("settings.break_timer.play_sound", "Play a sound on expiration"), isOn: binding(\.breakPlaySound)).toggleStyle(.checkbox)
            }
        }
    }

    @ViewBuilder private var advancedRecordingSubSection: some View {
        let cams = VideoDevices.availableCameras()
        let camEnabled = model.settings.webcamEnabled

        VStack(alignment: .leading, spacing: 10) {
            Text(L("settings.advanced_recording.title", "Advanced Recording")).font(.system(size: 13, weight: .semibold))
            Text(L("settings.advanced_recording.description", "Standard recordings use MOV / H.264 / AAC. MP4, GIF, and more complex editing are available in the advanced workflow."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Text(L("settings.webcam.title", "Camera overlay")).font(.system(size: 13, weight: .semibold))
                Toggle("", isOn: Binding(get: { camEnabled }, set: { model.setWebcamEnabled($0) })).toggleStyle(.checkbox).labelsHidden()
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(L("settings.webcam.camera", "Camera:")).gridColumnAlignment(.trailing)
                    Picker("", selection: binding(\.webcamDeviceID)) {
                        ForEach(cams, id: \.id) { cam in Text(cam.name).tag(cam.id) }
                    }.labelsHidden().frame(width: 185).disabled(!camEnabled)
                    Text(L("settings.webcam.position", "Position:")).gridColumnAlignment(.trailing)
                    Picker("", selection: binding(\.webcamPosition)) {
                        ForEach(Self.webcamPositionItems, id: \.2) { item in Text(L(item.0, item.1)).tag(item.2) }
                    }.labelsHidden().frame(width: 120).disabled(!camEnabled)
                }
                GridRow {
                    Text(L("settings.webcam.size", "Size:"))
                    Picker("", selection: binding(\.webcamSize)) {
                        ForEach(Array(Self.webcamSizeKeys.enumerated()), id: \.offset) { idx, item in Text(L(item.0, item.1)).tag(idx) }
                    }.labelsHidden().frame(width: 120).disabled(!camEnabled)
                    Text(L("settings.webcam.shape", "Shape:"))
                    Picker("", selection: binding(\.webcamShape)) {
                        ForEach(Array(Self.webcamShapeKeys.enumerated()), id: \.offset) { idx, item in Text(L(item.0, item.1)).tag(idx) }
                    }.labelsHidden().frame(width: 165).disabled(!camEnabled || model.settings.webcamSize == 4)
                }
            }
            HStack {
                Text(L("settings.advanced_recording.edit_video", "Edit an existing video:"))
                Button(L("settings.advanced_recording.open_editor", "Open Advanced Editor…")) { model.openTrimEditor() }
            }
        }
    }

    // MARK: - Footer & Helpers

    private var footerView: some View {
        VStack(spacing: 2) {
            Text("\(AppInfo.productName) \(AppInfo.version)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(AppInfo.copyright).font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                footerLink(L("settings.footer.privacy", "Privacy"), "https://dorazoom.iwalk.pro/privacy/")
                footerLink(L("settings.footer.terms", "Terms"), "https://dorazoom.iwalk.pro/terms/")
                footerLink(L("settings.footer.support", "Support"), "https://dorazoom.iwalk.pro/support/")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }

    private func footerLink(_ title: String, _ urlString: String) -> some View {
        Button(title) { if let u = URL(string: urlString) { NSWorkspace.shared.open(u) } }
            .buttonStyle(.link).font(.system(size: 11))
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in model.mutate { $0[keyPath: keyPath] = value } }
        )
    }

    private func shortcutListGrid(_ slots: [AppSettings.HotKeySlot]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            ForEach(slots, id: \.self) { slot in
                GridRow {
                    Text(L(slot.settingsTitleKey, slot.settingsDefaultTitle)).gridColumnAlignment(.trailing)
                    shortcutButton(slot, minWidth: 150)
                }
            }
        }
    }

    @ViewBuilder private func shortcutPair(_ slot: AppSettings.HotKeySlot, minWidth: CGFloat) -> some View {
        Text(L(slot.settingsTitleKey, slot.settingsDefaultTitle)).gridColumnAlignment(.trailing)
        shortcutButton(slot, minWidth: minWidth)
    }

    private func shortcutButton(_ slot: AppSettings.HotKeySlot, minWidth: CGFloat) -> some View {
        Button {
            model.toggleRecording(slot: slot)
        } label: {
            Text(model.hotKeyLabel(for: slot)).frame(minWidth: minWidth)
        }
    }

    private func colorPicker(selection: Binding<UInt32>) -> some View {
        Picker("", selection: selection) {
            ForEach(Self.breakColorOptions, id: \.rgb) { opt in
                Text(L(opt.key, opt.defaultName)).tag(opt.rgb)
            }
        }.labelsHidden().frame(width: 110)
    }

    private func pathLabel(_ path: String) -> some View {
        Text(path.isEmpty ? L("common.no_file_selected", "No file selected") : path)
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(path.isEmpty ? .secondary : .primary)
            .frame(maxWidth: 220, alignment: .leading)
    }

    private func guideItem(_ titleKey: String, _ titleDefault: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L(titleKey, titleDefault)).font(.system(size: 12, weight: .semibold))
            Text(body).font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 12)
        }
    }
}
