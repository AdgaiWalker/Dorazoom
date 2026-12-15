import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}
@MainActor private final class SettingsDocumentView: NSView { override var isFlipped: Bool { true } }
@MainActor private final class SettingsClipView: NSClipView { override var isFlipped: Bool { true } }

@MainActor
private final class CallbackTrampoline: NSObject {
    let handler: (AnyObject) -> Void
    init(_ handler: @escaping (AnyObject) -> Void) { self.handler = handler }
    @objc func invoke(_ sender: AnyObject) { handler(sender) }
}

/// Native macOS settings window with six product-oriented navigation groups.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let onHotKeyChange: () -> Void
    private let onSettingsChange: () -> Void
    private let onSuspendHotkeys: () -> Void
    private let onResumeHotkeys: () -> Void
    private let onRequestMicrophone: () -> Void
    private let onRequestCamera: () -> Void
    private let onOpenTrimEditor: () -> Void
    private let onOpenPermissionCenter: () -> Void
    private let permissionPlanProvider: (() -> PermissionCenterPlan)?
    private let onPerformPermissionAction: ((PermissionCenterKind) -> Void)?
    private var settings: AppSettings
    private let navigationPlan = SettingsNavigationModel.defaultPlan
    private lazy var hotkeyCaptureSession = HotkeyCaptureSession(
        suspendHotkeys: onSuspendHotkeys, resumeHotkeys: onResumeHotkeys
    )
    private var trampolines: [CallbackTrampoline] = []
    private var inlinePermissionsHostingView: NSHostingView<PermissionCenterContentView>?

    private static let contentWidth: CGFloat = 620
    private static let wrappedLabelWidth: CGFloat = contentWidth - 56

    private var window: NSWindow?
    private weak var navigationTableView: NSTableView?
    private weak var sectionContentContainer: NSView?
    private var sectionViews: [SettingsNavigationSectionID: NSView] = [:]

    var windowLevel: NSWindow.Level? { window?.level }
    var usesSplitNavigation: Bool { window?.contentViewController is NSSplitViewController }
    var renderedSectionIDs: [SettingsNavigationSectionID] { navigationPlan.sections.map(\.id) }
    var windowFrameAutosaveName: String? { window?.frameAutosaveName }

    private weak var fontSampleLabel: NSTextField?
    private weak var launchAtLoginCheckbox: NSButton?
    private weak var microphonePopup: NSPopUpButton?
    private weak var noiseCancellationCheckbox: NSButton?
    private weak var snipSaveDirectoryField: NSTextField?
    private weak var snipSaveDirectoryBrowseButton: NSButton?
#if !DORAZOOM_APP_STORE
    private weak var demoTypeFileField: NSTextField?
#endif
    private weak var webcamDevicePopup: NSPopUpButton?
    private weak var webcamPositionPopup: NSPopUpButton?
    private weak var webcamSizePopup: NSPopUpButton?
    private weak var webcamShapePopup: NSPopUpButton?
    private weak var breakDurationLabel: NSTextField?
    private weak var breakSoundFileField: NSTextField?
    private weak var breakBackgroundFileField: NSTextField?
    private weak var breakBackgroundBrowseButton: NSButton?
    private weak var breakBackgroundStretchCheckbox: NSButton?

    private var hotKeyButtons: [AppSettings.HotKeySlot: [NSButton]] = [:]
    private weak var activeHotKeyButton: NSButton?
    private var hotKeyMonitor: Any?
    private var recordingSlot: AppSettings.HotKeySlot?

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
        self.settingsStore = settingsStore
        self.fileAccess = fileAccess
        self.onHotKeyChange = onHotKeyChange
        self.onSettingsChange = onSettingsChange
        self.onSuspendHotkeys = onSuspendHotkeys
        self.onResumeHotkeys = onResumeHotkeys
        self.onRequestMicrophone = onRequestMicrophone
        self.onRequestCamera = onRequestCamera
        self.onOpenTrimEditor = onOpenTrimEditor
        self.onOpenPermissionCenter = onOpenPermissionCenter
        self.permissionPlanProvider = permissionPlanProvider
        self.onPerformPermissionAction = onPerformPermissionAction
        self.settings = settingsStore.load()
        super.init()
    }

    func show(section: SettingsNavigationSectionID? = nil) {
        settings = settingsStore.load()
        if window == nil { window = makeWindow() }
        guard let window else { return }
        Self.ensureUsableFrame(window, defaultContentSize: NSSize(width: 860, height: 640), minimumContentSize: NSSize(width: 760, height: 520))
        if let section { selectSection(section) }
        refreshHotKeyButtons()
        rebuildInlinePermissionsRows()
        launchAtLoginCheckbox?.state = settings.launchAtLogin ? .on : .off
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
        rebuildInlinePermissionsRows()
    }

    func syncLaunchAtLoginIfVisible() {
        guard let window, window.isVisible else { return }
        settings = settingsStore.load()
        launchAtLoginCheckbox?.state = settings.launchAtLogin ? .on : .off
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { finishRecording() }

    // MARK: - Window construction

    private func makeWindow() -> NSWindow {
        hotKeyButtons = [:]
        trampolines = []
        sectionViews = Dictionary(uniqueKeysWithValues: navigationPlan.sections.map { ($0.id, makeSectionView(for: $0.id)) })

        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settings-navigation"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 36
        table.style = .sourceList
        table.dataSource = self
        table.delegate = self
        navigationTableView = table

        let sidebarScroll = NSScrollView()
        sidebarScroll.drawsBackground = false
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.documentView = table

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
        window.title = localized("settings.window.title", "DoraZoom Settings")
        window.contentViewController = split
        window.isReleasedWhenClosed = false
        window.minSize = minSize
        window.delegate = self
        Self.configureAsNormalWindow(window)
        window.setFrameAutosaveName("DoraZoom.SettingsWindow")
        Self.ensureUsableFrame(window, defaultContentSize: defaultSize, minimumContentSize: minSize)

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        showSection(at: 0)
        return window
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
            cell.addSubview(icon)
            cell.addSubview(label)
            cell.imageView = icon
            cell.textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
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

    // MARK: - Section assembly

    private func makeSectionView(for id: SettingsNavigationSectionID) -> NSView {
        let section = navigationPlan.section(for: id)!
        let title = NSTextField(labelWithString: section.title)
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        let contentViews: [NSView]
        switch id {
        case .general: contentViews = [makeGeneralTab(), makeGeneralCoreShortcutsCard(), makeZoomTab()]
        case .shortcuts: contentViews = [makeShortcutsView()]
        case .captureAndDraw: contentViews = [makeSnipTab(), makeDrawTab(), makeTypeTab()]
        case .recording: contentViews = [makeRecordTab()]
        case .permissions:
            contentViews = makePermissionsSectionViews()
        case .advanced:
#if DORAZOOM_APP_STORE
            contentViews = [makeLiveZoomTab(), makeAdvancedCaptureView(), makeBreakTab(), makePanoramaTab(), makeAdvancedRecordingView()]
#else
            contentViews = [makeLiveZoomTab(), makeAdvancedCaptureView(), makeDemoTypeTab(), makeBreakTab(), makePanoramaTab(), makeAdvancedRecordingView()]
#endif
        }

        let stack = NSStackView(views: [title] + contentViews + [makeFooter()])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 22
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let doc = SettingsDocumentView()
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.contentWidth)
        ])
        let scroll = NSScrollView()
        scroll.contentView = SettingsClipView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false; scroll.drawsBackground = false
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        return scroll
    }

    private func makePermissionsSectionViews() -> [NSView] {
        let explanation = makeLabel(localized("settings.permissions.description", "Review Screen Recording, Accessibility, Input Monitoring, microphone, and camera permissions."), wraps: true)
        guard let plan = permissionPlanProvider?() else {
            let button = makeButton(localized("settings.permissions.open_center", "Open Permission Center…")) { [weak self] _ in self?.onOpenPermissionCenter() }
            return [explanation, button]
        }
        let autoNote = makeLabel(localized("permission_center.explanation", "DoraZoom requests access only when you use the related feature. This page refreshes automatically when you return to DoraZoom."), wraps: true)
        autoNote.textColor = .secondaryLabelColor; autoNote.font = .systemFont(ofSize: 12)
        let hosting = NSHostingView(rootView: PermissionCenterContentView(plan: plan, embedded: true) { [weak self] kind in
            self?.onPerformPermissionAction?(kind)
        })
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.widthAnchor.constraint(equalToConstant: Self.wrappedLabelWidth).isActive = true
        inlinePermissionsHostingView = hosting
        return [explanation, autoNote, hosting]
    }

    private func rebuildInlinePermissionsRows() {
        guard let hosting = inlinePermissionsHostingView, let plan = permissionPlanProvider?() else { return }
        hosting.rootView = PermissionCenterContentView(plan: plan, embedded: true) { [weak self] kind in
            self?.onPerformPermissionAction?(kind)
        }
    }

    private func makeShortcutsView() -> NSView {
        let explanation = makeLabel(localized("settings.shortcuts.description", "Click a shortcut, then enter a new key combination. Global shortcuts pause only while recording; press Escape to cancel."), wraps: true)
        explanation.textColor = .secondaryLabelColor
        let coreSlots: [(String, String, AppSettings.HotKeySlot)] = [
            ("settings.shortcuts.zoom", "Static Zoom:", .zoom),
            ("settings.shortcuts.draw", "Draw:", .draw),
            ("settings.shortcuts.record", "Record:", .record),
            ("settings.shortcuts.snip", "Snip:", .snip)
        ]
        var moreSlots: [(String, String, AppSettings.HotKeySlot)] = [
            ("settings.shortcuts.live_zoom", "Live Zoom:", .live),
            ("settings.shortcuts.ocr", "OCR:", .snipOcr),
            ("settings.shortcuts.record_window", "Record Window Under Pointer:", .recordWindow),
            ("settings.shortcuts.panorama", "Panorama:", .panorama),
            ("settings.shortcuts.break_timer", "Break Timer:", .breakTimer)
        ]
#if !DORAZOOM_APP_STORE
        moreSlots.append(("settings.shortcuts.demo_type", "DemoType:", .demoType))
#endif
        let coreCard = makeCardGroup(
            title: localized("settings.shortcuts.group.core", "Core Shortcuts"),
            views: [makeFormGrid(coreSlots.map { [makeLabel(localized($0.0, $0.1)), makeHotKeyButton(for: $0.2, minWidth: 150)] })]
        )
        let moreCard = makeCardGroup(
            title: localized("settings.shortcuts.group.more", "More Features"),
            views: [makeFormGrid(moreSlots.map { [makeLabel(localized($0.0, $0.1)), makeHotKeyButton(for: $0.2, minWidth: 150)] })]
        )
        let restoreBtn = makeButton(localized("settings.shortcuts.restore_defaults", "Restore Default Shortcuts")) { [weak self] _ in
            self?.restoreDefaultShortcuts()
        }
        return makeColumn([explanation, coreCard, moreCard, restoreBtn], spacing: 14)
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
        refreshHotKeyButtons()
    }

    private func makeFooter() -> NSView {
        let title = makeLabel("\(AppInfo.productName) \(AppInfo.version)")
        title.font = .systemFont(ofSize: 11, weight: .semibold); title.textColor = .secondaryLabelColor; title.alignment = .center
        let copy = makeLabel(AppInfo.copyright)
        copy.font = .systemFont(ofSize: 11); copy.textColor = .secondaryLabelColor; copy.alignment = .center
        let links = NSStackView(views: [
            makeLinkButton(localized("settings.footer.privacy", "Privacy"), url: "https://dorazoom.iwalk.pro/privacy/"),
            makeLinkButton(localized("settings.footer.terms", "Terms"), url: "https://dorazoom.iwalk.pro/terms/"),
            makeLinkButton(localized("settings.footer.support", "Support"), url: "https://dorazoom.iwalk.pro/support/")
        ])
        links.orientation = .horizontal; links.alignment = .centerY; links.spacing = 12
        let stack = NSStackView(views: [title, copy, links])
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 2
        return stack
    }

    // MARK: - Tabs

    private func makeGeneralTab() -> NSView {
        let launchCheck = makeCheckbox(localized("settings.general.launch_at_login", "Launch DoraZoom when I log in"), state: settings.launchAtLogin) { [weak self] btn in
            guard let self else { return }
            let enable = btn.state == .on
            self.settings.launchAtLogin = enable
            self.persist()
            do { try LaunchAtLogin.setEnabled(enable) } catch {
                let alert = NSAlert()
                alert.messageText = self.localized("settings.general.login_item_error.title", "Couldn’t update the login item")
                alert.informativeText = AppLocalization.format("settings.general.login_item_error.message", defaultValue: "DoraZoom saved your startup preference and will try again next launch. macOS reported: %@", error.localizedDescription)
                alert.addButton(withTitle: self.localized("common.ok", "OK"))
                alert.runModal()
            }
        }
        launchCheck.isEnabled = LaunchAtLogin.isAvailable
        if !LaunchAtLogin.isAvailable { launchCheck.toolTip = LaunchAtLogin.unavailableMessage }
        launchAtLoginCheckbox = launchCheck
        let subtitle = makeLabel(localized("settings.general.launch_at_login_subtitle", "Stays ready in the menu bar so your shortcuts work right after sign-in."), wraps: true)
        subtitle.font = .systemFont(ofSize: 12); subtitle.textColor = .secondaryLabelColor
        return makeCardGroup(title: localized("settings.general.group.startup", "Startup"), views: [launchCheck, subtitle])
    }

    private func makeGeneralCoreShortcutsCard() -> NSView {
        let rows: [[NSView]] = [
            [makeLabel(localized("settings.shortcuts.zoom", "Static Zoom:")), makeHotKeyButton(for: .zoom, minWidth: 110),
             makeLabel(localized("settings.shortcuts.draw", "Draw:")), makeHotKeyButton(for: .draw, minWidth: 110)],
            [makeLabel(localized("settings.shortcuts.record", "Record:")), makeHotKeyButton(for: .record, minWidth: 110),
             makeLabel(localized("settings.shortcuts.snip", "Snip:")), makeHotKeyButton(for: .snip, minWidth: 110)]
        ]
        let manageAll = makeButton(localized("settings.general.view_all_shortcuts", "View All Shortcuts…")) { [weak self] _ in
            self?.selectSection(.shortcuts)
        }
        manageAll.bezelStyle = .inline; manageAll.isBordered = false
        manageAll.font = .systemFont(ofSize: 12); manageAll.contentTintColor = .controlAccentColor
        return makeCardGroup(
            title: localized("settings.shortcuts.group.core", "Core Shortcuts"),
            views: [makeFormGrid(rows), manageAll]
        )
    }

    private func makeZoomTab() -> NSView {
        let selectedIdx = AppSettings.zoomLevels.firstIndex { abs($0 - settings.defaultZoomFactor) < 0.001 } ?? AppSettings.zoomLevels.firstIndex(of: 2.0) ?? 0
        let magPopup = makePopup(titles: AppSettings.zoomLevels.map { String(format: "%gx", $0) }, selectedIndex: selectedIdx) { [weak self] p in
            guard let self, AppSettings.zoomLevels.indices.contains(p.indexOfSelectedItem) else { return }
            self.settings.defaultZoomFactor = AppSettings.zoomLevels[p.indexOfSelectedItem]; self.persist()
        }
        let magRow = makeRow([makeLabel(localized("settings.zoom.initial_magnification", "Initial magnification:")), magPopup])
        let animateCheck = makeCheckbox(localized("settings.zoom.animate", "Animate zooming"), state: settings.animateZoom) { [weak self] b in self?.settings.animateZoom = b.state == .on; self?.persist() }
        let smoothCheck = makeCheckbox(localized("settings.zoom.smooth_image", "Smooth the zoomed image"), state: settings.smoothImage) { [weak self] b in self?.settings.smoothImage = b.state == .on; self?.persist() }
        let help = makeLabel(localized("settings.zoom.description", "After activating DoraZoom, zoom with the mouse wheel or Control+Up and Control+Down, then pan by moving the mouse. Exit zoom mode with Escape or the right mouse button."), wraps: true)
        help.font = .systemFont(ofSize: 12); help.textColor = .secondaryLabelColor
        let guide = makeDisclosureSection(title: localized("settings.zoom.controls_guide", "Zoom Controls Guide"), bodyViews: [help])
        return makeCardGroup(
            title: localized("settings.zoom.group.title", "Zoom"),
            views: [magRow, makeColumn([animateCheck, smoothCheck], spacing: 6), guide]
        )
    }

    private func makeLiveZoomTab() -> NSView {
        let help = makeLabel(localized("settings.live_zoom.description", "Live Zoom magnifies the live screen, so motion and updates remain visible. Use the same zoom and pan controls."), wraps: true)
        help.font = .systemFont(ofSize: 12); help.textColor = .secondaryLabelColor
        return makeCardGroup(
            title: localized("status_menu.live_zoom", "Live Zoom"),
            views: [makeRow([makeLabel(localized("settings.live_zoom.shortcut", "Live Zoom shortcut:")), makeHotKeyButton(for: .live)]), help]
        )
    }

    private func makeDrawTab() -> NSView {
        let sections: [(String, String, String)] = [
            ("settings.draw.pen.title", "Pen Control", localized("settings.draw.pen.description", "Change pen width with the mouse wheel, the [ and ] keys, or Shift with the Up and Down Arrow keys.")),
            ("settings.draw.colors.title", "Colors", DrawingShortcutGuide.colors),
            ("settings.draw.highlight.title", "Highlight", localized("settings.draw.highlight.description", "Hold Shift with a color key, such as Shift+R, to draw with a translucent highlighter. Press the color key again without Shift to return to a solid pen.")),
            ("settings.draw.privacy_tools.title", "Privacy Tools", localized("settings.draw.privacy_tools.description", "Press M for the blur pen, X for a solid redaction, or N to add an automatically numbered marker. These remain only in the current drawing session and are composited into copied or recorded pixels. Undo with Command-Z or Control-Z before sharing.")),
            ("settings.draw.shapes.title", "Shapes", localized("settings.draw.shapes.description", "While dragging, hold Shift for a line, Control for a rectangle, Tab for an ellipse, or Shift+Control for an arrow.")),
            ("settings.draw.screen.title", "Screen", DrawingShortcutGuide.canvas)
        ]
        let intro = makeLabel(localized("settings.draw.description", "While zoomed, press the left mouse button to start drawing and the right mouse button to stop. Undo with Command-Z or Control-Z, and press E to erase all drawing."), wraps: true)
        intro.font = .systemFont(ofSize: 12); intro.textColor = .secondaryLabelColor
        var guideViews: [NSView] = [intro]
        for (k, def, body) in sections {
            let secLabel = makeSectionLabel(localized(k, def)); secLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            let bodyLabel = makeLabel(body, wraps: true); bodyLabel.font = .systemFont(ofSize: 12); bodyLabel.textColor = .secondaryLabelColor
            guideViews.append(secLabel)
            guideViews.append(makeIndentedColumn([bodyLabel]))
        }
        let guide = makeDisclosureSection(title: localized("settings.draw.guide_title", "Drawing Shortcuts & Controls"), bodyViews: guideViews)
        return makeCardGroup(
            title: localized("status_menu.draw", "Draw"),
            views: [makeRow([makeLabel(localized("settings.draw.shortcut", "Draw without zoom:")), makeHotKeyButton(for: .draw)]), guide]
        )
    }

    private func makeTypeTab() -> NSView {
        let help = makeLabel(DrawingShortcutGuide.text + " " + localized("settings.type.color_note", "Text uses the current pen color."), wraps: true)
        help.font = .systemFont(ofSize: 12); help.textColor = .secondaryLabelColor
        let sample = makeLabel(""); fontSampleLabel = sample; updateFontSample()
        let fontButton = makeButton(localized("settings.type.select_font", "Select Font…")) { [weak self] btn in
            guard let self, let window = self.window else { return }
            let mgr = NSFontManager.shared; mgr.target = self; mgr.action = #selector(self.changeFont(_:))
            mgr.setSelectedFont(AnnotationController.typingFont(named: self.settings.typingFontName, size: self.settings.typingFontSize), isMultiple: false)
            window.makeFirstResponder(window); mgr.orderFrontFontPanel(btn)
        }
        return makeCardGroup(
            title: localized("settings.type.group.title", "Text Annotation"),
            views: [makeRow([makeLabel(localized("settings.type.font", "Typing font:")), fontButton]), sample, help]
        )
    }

    private func makeSnipTab() -> NSView {
        let help = makeLabel(localized("settings.snip.description", "While zoomed, press Command+S to save the entire viewport to a file or Command+C to copy it to the clipboard.\n\nTo capture part of the screen at any time, press the snip shortcut and drag a rectangle. Releasing the drag copies the selected region to the clipboard. Hold Shift with the shortcut to save the region to a file instead. Press Escape to cancel.\n\nThe OCR shortcut works the same way, but recognizes the text in the selected region and copies that text to the clipboard.\n\nSaved images are PNG files named with the current date and time."), wraps: true)
        help.font = .systemFont(ofSize: 12); help.textColor = .secondaryLabelColor
        let shortcutGrid = makeFormGrid([
            [makeLabel(localized("settings.snip.shortcut", "Snip shortcut:")), makeHotKeyButton(for: .snip),
             makeLabel(localized("settings.snip.ocr_shortcut", "OCR shortcut:")), makeHotKeyButton(for: .snipOcr)]
        ])
        let copyCheck = makeCheckbox(localized("settings.snip.copy_when_saving", "Also copy to the clipboard when saving a file"), state: settings.copySnipToClipboardOnSave) { [weak self] b in self?.settings.copySnipToClipboardOnSave = b.state == .on; self?.persist() }
        let saveCheck = makeCheckbox(localized("settings.snip.save_to_folder", "Save to a folder instead of asking each time"), state: settings.saveSnipToDirectory) { [weak self] b in
            guard let self else { return }
            self.settings.saveSnipToDirectory = b.state == .on; self.updateSnipDirectoryEnabled(); self.persist()
        }
        let pathText = settings.snipSaveDirectory.trimmingCharacters(in: .whitespaces).isEmpty ? ImageExporter.defaultSaveDirectory().path : settings.snipSaveDirectory
        let dirField = makePathField(pathText, width: 340); snipSaveDirectoryField = dirField
        let dirBrowse = makeButton(localized("common.browse", "Browse…")) { [weak self] _ in
            guard let self else { return }
            let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = true
            panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = self.localized("common.choose", "Choose")
            panel.title = self.localized("settings.snip.folder_picker.title", "DoraZoom: Choose Snip Folder")
            if panel.runModal() == .OK, let url = panel.url { self.applyChosenSaveDirectory(url) }
        }
        snipSaveDirectoryBrowseButton = dirBrowse
        updateSnipDirectoryEnabled()
        let guide = makeDisclosureSection(title: localized("settings.snip.guide_title", "Screenshot & OCR Guide"), bodyViews: [help])
        return makeCardGroup(
            title: localized("status_menu.screenshot", "Screenshot"),
            views: [shortcutGrid, makeColumn([copyCheck, saveCheck], spacing: 6),
                    makeIndentedColumn([makeRow([makeLabel(localized("settings.snip.folder", "Folder:")), dirField, dirBrowse])]), guide]
        )
    }

    func applyChosenSaveDirectory(_ url: URL) {
        settings.snipSaveDirectory = url.path
        snipSaveDirectoryField?.stringValue = url.path
        do { _ = try fileAccess.grantAccess(to: url) } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = localized("settings.snip.folder_grant_failed.title", "DoraZoom could not remember this folder")
            alert.informativeText = localized("settings.snip.folder_grant_failed.message", "DoraZoom could not record a lasting permission for this folder, so saving into it may stop working after DoraZoom restarts. Choose a folder inside your home folder, or let DoraZoom ask where to save each time.")
            alert.addButton(withTitle: localized("common.ok", "OK"))
            alert.runModal()
        }
        persist()
    }

    private func makeRecordTab() -> NSView {
        let help = makeLabel(localized("settings.record.description", "Press the record shortcut to record the whole screen to a MOV file; hold Shift with the shortcut to drag a rectangle and record just that region. Press the shortcut again to stop, then choose where to save the recording. To record a single window, point at it and use the window recording shortcut.\n\nEnable system audio to capture what you hear, and choose a microphone to also record your voice. Microphone recording requires the bundled app and microphone permission."), wraps: true)
        help.font = .systemFont(ofSize: 12); help.textColor = .secondaryLabelColor
        let sysAudio = makeCheckbox(localized("settings.record.system_audio", "Capture system audio"), state: settings.recordSystemAudio) { [weak self] b in self?.settings.recordSystemAudio = b.state == .on; self?.persist() }
        let micCheck = makeCheckbox(localized("settings.record.microphone", "Capture microphone audio"), state: settings.recordMicrophone) { [weak self] b in
            guard let self else { return }
            self.settings.recordMicrophone = b.state == .on; self.updateMicControls(); self.persist()
            if self.settings.recordMicrophone { self.onRequestMicrophone() }
        }
        let clicks = makeCheckbox(localized("settings.record.mouse_clicks", "Show mouse clicks"), state: settings.recordMouseClicks) { [weak self] b in
            self?.settings.recordMouseClicks = b.state == .on; self?.persist(); if b.state == .on { self?.onOpenPermissionCenter() }
        }
        let shortcuts = makeCheckbox(localized("settings.record.shortcut_keys", "Show shortcuts (never ordinary typing)"), state: settings.recordShortcutKeys) { [weak self] b in
            self?.settings.recordShortcutKeys = b.state == .on; self?.persist(); if b.state == .on { self?.onOpenPermissionCenter() }
        }
        let wind = makeCheckbox(localized("settings.record.noise_cancellation", "Noise cancellation"), state: settings.recordNoiseCancellation) { [weak self] b in self?.settings.recordNoiseCancellation = b.state == .on; self?.persist() }
        noiseCancellationCheckbox = wind

        let mics = AudioDevices.availableMicrophones()
        let micIdx = mics.firstIndex { $0.id == settings.microphoneDeviceID } ?? 0
        let micPopup = makePopup(titles: mics.map(\.name), objects: mics.map(\.id), selectedIndex: micIdx, width: 220) { [weak self] p in
            self?.settings.microphoneDeviceID = (p.selectedItem?.representedObject as? String) ?? ""
            self?.updateMicControls(); self?.persist()
        }
        microphonePopup = micPopup
        updateMicControls()
        let guide = makeDisclosureSection(title: localized("settings.record.guide_title", "Recording Guide"), bodyViews: [help])
        return makeCardGroup(
            title: nil,
            views: [
                makeRow([makeLabel(localized("settings.record.shortcut", "Record shortcut:")), makeHotKeyButton(for: .record)]),
                makeRow([makeLabel(localized("settings.shortcuts.record_window", "Record Window Under Pointer:")), makeHotKeyButton(for: .recordWindow)]),
                makeColumn([sysAudio, micCheck, clicks, shortcuts], spacing: 6),
                makeIndentedColumn([wind, makeRow([makeLabel(localized("settings.record.microphone_device", "Microphone:")), micPopup])]),
                guide
            ]
        )
    }

    private func makeBreakTab() -> NSView {
        let help = makeLabel(localized("settings.break_timer.description", "Press the break timer shortcut to show a full-screen countdown. Use the Arrow keys or mouse wheel to adjust the time, color keys to change the timer color, and Escape or right-click to exit."), wraps: true)
        let stepper = NSStepper(); stepper.minValue = 1; stepper.maxValue = 99; stepper.integerValue = settings.breakDurationMinutes; stepper.increment = 1
        bind(stepper) { [weak self] s in
            guard let self, let st = s as? NSStepper else { return }
            self.settings.breakDurationMinutes = min(max(st.integerValue, 1), 99); self.updateBreakDurationLabel(); self.persist()
        }
        let durLabel = makeLabel(""); breakDurationLabel = durLabel; updateBreakDurationLabel()

        let textColor = makeColorPopup(selected: settings.breakTextColorRGB) { [weak self] rgb in self?.settings.breakTextColorRGB = rgb; self?.persist() }
        let bgColor = makeColorPopup(selected: settings.breakBackgroundColorRGB) { [weak self] rgb in self?.settings.breakBackgroundColorRGB = rgb; self?.persist() }
        let posTitles = [("position.top_left", "Top Left"), ("position.top", "Top"), ("position.top_right", "Top Right"),
                         ("position.left", "Left"), ("position.center", "Center"), ("position.right", "Right"),
                         ("position.bottom_left", "Bottom Left"), ("position.bottom", "Bottom"), ("position.bottom_right", "Bottom Right")].map { localized($0.0, $0.1) }
        let posPopup = makePopup(titles: posTitles, selectedIndex: settings.breakTimerPosition, width: 150) { [weak self] p in self?.settings.breakTimerPosition = p.indexOfSelectedItem; self?.persist() }
        let opacities = Array(stride(from: 10, through: 100, by: 10))
        let opIdx = opacities.firstIndex(of: min(max(settings.breakOpacity, 10), 100)) ?? opacities.count - 1
        let opPopup = makePopup(titles: opacities.map { "\($0)%" }, objects: opacities, selectedIndex: opIdx) { [weak self] p in
            if let v = p.selectedItem?.representedObject as? Int { self?.settings.breakOpacity = v; self?.persist() }
        }
        let bgModePopup = makePopup(titles: [
            localized("settings.break_timer.backdrop.none", "No Image"),
            localized("settings.break_timer.backdrop.faded_desktop", "Faded Desktop"),
            localized("settings.break_timer.backdrop.image_file", "Image File")
        ], selectedIndex: settings.breakBackgroundMode, width: 150) { [weak self] p in
            self?.settings.breakBackgroundMode = p.indexOfSelectedItem; self?.updateBreakBgControls(); self?.persist()
        }
        let soundField = makePathField(settings.breakSoundFile); breakSoundFileField = soundField
        let soundBrowse = makeButton(localized("common.browse", "Browse…")) { [weak self] _ in
            self?.pickFile(title: self?.localized("settings.break_timer.sound_picker.title", "DoraZoom: Choose Sound File") ?? "", types: [.audio]) { url in
                self?.settings.breakSoundFile = url.path; self?.breakSoundFileField?.stringValue = url.path; self?.persist()
            }
        }
        let bgField = makePathField(settings.breakBackgroundFile); breakBackgroundFileField = bgField
        let bgBrowse = makeButton(localized("common.browse", "Browse…")) { [weak self] _ in
            self?.pickFile(title: self?.localized("settings.break_timer.background_picker.title", "DoraZoom: Choose Background Image") ?? "", types: [.image]) { url in
                self?.settings.breakBackgroundFile = url.path; self?.breakBackgroundFileField?.stringValue = url.path; self?.persist()
            }
        }
        breakBackgroundBrowseButton = bgBrowse
        let stretch = makeCheckbox(localized("settings.break_timer.scale_to_screen", "Scale to screen"), state: settings.breakBackgroundStretch) { [weak self] b in self?.settings.breakBackgroundStretch = b.state == .on; self?.persist() }
        breakBackgroundStretchCheckbox = stretch
        let expired = makeCheckbox(localized("settings.break_timer.show_elapsed", "Show elapsed time after expiration"), state: settings.breakShowExpiredTime) { [weak self] b in self?.settings.breakShowExpiredTime = b.state == .on; self?.persist() }
        let playSound = makeCheckbox(localized("settings.break_timer.play_sound", "Play a sound on expiration"), state: settings.breakPlaySound) { [weak self] b in self?.settings.breakPlaySound = b.state == .on; self?.persist() }

        let grid = makeFormGrid([
            [makeLabel(localized("settings.break_timer.shortcut", "Start timer:")), makeHotKeyButton(for: .breakTimer), makeLabel(localized("settings.break_timer.duration", "Duration:")), makeRow([stepper, durLabel])],
            [makeLabel(localized("settings.break_timer.timer_color", "Timer color:")), textColor, makeLabel(localized("settings.break_timer.background_color", "Background:")), bgColor],
            [makeLabel(localized("settings.break_timer.position", "Position:")), posPopup, makeLabel(localized("settings.break_timer.opacity", "Opacity:")), opPopup],
            [makeLabel(localized("settings.break_timer.backdrop", "Backdrop:")), bgModePopup, stretch],
            [makeLabel(localized("settings.break_timer.image_file", "Image file:")), bgField, bgBrowse],
            [makeLabel(localized("settings.break_timer.sound", "Sound:")), soundField, soundBrowse]
        ])
        updateBreakBgControls()
        return makeColumn([help, grid, makeColumn([expired, playSound], spacing: 6)], spacing: 12)
    }

    private func makePanoramaTab() -> NSView {
        let help = makeLabel(localized("settings.panorama.description", "Press the panorama shortcut and drag a rectangle over scrollable content (for example, a long web page or document). DoraZoom then captures the region repeatedly while you scroll.\n\nScroll smoothly in one direction—vertically or horizontally—and press the shortcut again to finish. The captured frames are aligned and stitched into a single tall or wide image.\n\nThe base shortcut copies the stitched panorama to the clipboard; hold Shift with the shortcut to save it as a PNG file instead."), wraps: true)
        return makeColumn([help, makeRow([makeLabel(localized("settings.panorama.shortcut", "Panorama shortcut:")), makeHotKeyButton(for: .panorama)])])
    }

    private func makeAdvancedCaptureView() -> NSView {
        let heading = makeSectionLabel(localized("settings.advanced_capture.title", "Advanced Capture"))
        let exp = makeLabel(localized("settings.advanced_capture.description", "Capture Window Under Pointer copies the frontmost standard window beneath the pointer without creating a local file."), wraps: true)
        let shadow = makeCheckbox(localized("settings.advanced_capture.include_shadow", "Include window shadow"), state: settings.includeWindowShadow) { [weak self] b in self?.settings.includeWindowShadow = b.state == .on; self?.persist() }
        return makeColumn([heading, exp, shadow], spacing: 10)
    }

    private func makeAdvancedRecordingView() -> NSView {
        let heading = makeSectionLabel(localized("settings.advanced_recording.title", "Advanced Recording"))
        let format = makeLabel(localized("settings.advanced_recording.description", "Standard recordings use MOV / H.264 / AAC. MP4, GIF, and more complex editing are available in the advanced workflow."), wraps: true)
        let trimBtn = makeButton(localized("settings.advanced_recording.open_editor", "Open Advanced Editor…")) { [weak self] _ in self?.onOpenTrimEditor() }
        return makeColumn([heading, format] + makeWebcamRows() + [makeRow([makeLabel(localized("settings.advanced_recording.edit_video", "Edit an existing video:")), trimBtn])], spacing: 10)
    }

    private func makeWebcamRows() -> [NSView] {
        let heading = makeSectionLabel(localized("settings.webcam.title", "Camera overlay"))
        let enableCheck = makeCheckbox("", state: settings.webcamEnabled) { [weak self] b in
            guard let self else { return }
            self.settings.webcamEnabled = b.state == .on; self.updateWebcamControls(); self.persist()
            if self.settings.webcamEnabled { self.onRequestCamera() }
        }
        let cams = VideoDevices.availableCameras()
        let camIdx = cams.firstIndex { $0.id == settings.webcamDeviceID } ?? 0
        let devPopup = makePopup(titles: cams.map(\.name), objects: cams.map(\.id), selectedIndex: camIdx, width: 185) { [weak self] p in
            self?.settings.webcamDeviceID = (p.selectedItem?.representedObject as? String) ?? ""; self?.persist()
        }
        webcamDevicePopup = devPopup
        let posItems: [(String, Int)] = [
            (localized("position.top_left", "Top Left"), 0), (localized("position.top_right", "Top Right"), 1),
            (localized("position.center", "Center"), 4), (localized("position.bottom_left", "Bottom Left"), 2),
            (localized("position.bottom_right", "Bottom Right"), 3)
        ]
        let posIdx = posItems.firstIndex { $0.1 == settings.webcamPosition } ?? 4
        let posPopup = makePopup(titles: posItems.map(\.0), objects: posItems.map(\.1), selectedIndex: posIdx, width: 120) { [weak self] p in
            self?.settings.webcamPosition = (p.selectedItem?.representedObject as? Int) ?? 3; self?.persist()
        }
        webcamPositionPopup = posPopup
        let sizePopup = makePopup(titles: [("size.small", "Small"), ("size.medium", "Medium"), ("size.large", "Large"), ("size.extra_large", "Extra Large"), ("size.full_screen", "Full Screen")].map { localized($0.0, $0.1) }, selectedIndex: settings.webcamSize, width: 115) { [weak self] p in
            self?.settings.webcamSize = p.indexOfSelectedItem; self?.updateWebcamControls(); self?.persist()
        }
        webcamSizePopup = sizePopup
        let shapePopup = makePopup(titles: [("shape.rectangle", "Rectangle"), ("shape.rounded_rectangle", "Rounded Rectangle"), ("shape.rounded_square", "Rounded Square"), ("shape.circle", "Circle")].map { localized($0.0, $0.1) }, selectedIndex: settings.webcamShape, width: 165) { [weak self] p in
            self?.settings.webcamShape = p.indexOfSelectedItem; self?.persist()
        }
        webcamShapePopup = shapePopup
        updateWebcamControls()
        return [
            makeRow([heading, enableCheck]),
            makeFormGrid([
                [makeLabel(localized("settings.webcam.camera", "Camera:")), devPopup, makeLabel(localized("settings.webcam.position", "Position:")), posPopup],
                [makeLabel(localized("settings.webcam.size", "Size:")), sizePopup, makeLabel(localized("settings.webcam.shape", "Shape:")), shapePopup]
            ])
        ]
    }

#if !DORAZOOM_APP_STORE
    private func makeDemoTypeTab() -> NSView {
        let help = makeLabel(localized("settings.demo_type.description", "DemoType types text from an input file when you activate its shortcut. Separate snippets with [end], or insert clipboard text after a [start] prefix."), wraps: true)
        let controlsHelp = makeLabel(localized("settings.demo_type.commands_help", "- Insert pauses with the [pause:n] keyword where 'n' is seconds.\n- Send text via the clipboard with [paste] and [/paste].\n- Send keystrokes with [enter], [up], [down], [left], and [right].\n\nYou can have DoraZoom send text automatically, or select the option to drive input with typing. When driving input, your key releases advance the script. Press Escape to stop.\n\nWhen you reach the end of the file, DoraZoom reloads the file and starts at the beginning. Enter the hotkey with Shift toggled to step back to the last [end]."), wraps: true)
        let fileField = makePathField(settings.demoTypeFile); demoTypeFileField = fileField
        let browse = makeButton(localized("common.browse", "Browse…")) { [weak self] _ in
            self?.pickFile(title: self?.localized("settings.demo_type.file_picker.title", "DoraZoom: Choose DemoType File") ?? "", types: []) { url in
                self?.settings.demoTypeFile = url.path; self?.demoTypeFileField?.stringValue = url.path; self?.persist()
            }
        }
        let slider = NSSlider(value: Double(min(max(settings.demoTypeSpeed, 10), 100)), minValue: 10, maxValue: 100, target: nil, action: nil)
        slider.translatesAutoresizingMaskIntoConstraints = false; slider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        bind(slider) { [weak self] s in
            guard let sl = s as? NSSlider else { return }
            self?.settings.demoTypeSpeed = min(max(sl.integerValue, 10), 100); self?.persist()
        }
        let userDriven = makeCheckbox(localized("settings.demo_type.drive_with_typing", "Drive input with typing"), state: settings.demoTypeUserDriven) { [weak self] b in self?.settings.demoTypeUserDriven = b.state == .on; self?.persist() }
        return makeColumn([
            help, controlsHelp,
            makeRow([makeLabel(localized("settings.demo_type.shortcut", "DemoType shortcut:")), makeHotKeyButton(for: .demoType)]),
            makeRow([makeLabel(localized("settings.demo_type.input_file", "Input file:")), fileField, browse]),
            makeRow([makeLabel(localized("settings.demo_type.typing_speed", "Typing speed:")), makeLabel(localized("settings.demo_type.speed.slow", "Slow")), slider, makeLabel(localized("settings.demo_type.speed.fast", "Fast"))]),
            userDriven
        ], spacing: 8)
    }
#endif

    // MARK: - Unified Hotkey Recorder (Symmetric Conflict Matrix)

    private func makeHotKeyButton(for slot: AppSettings.HotKeySlot, minWidth: CGFloat = 140) -> NSButton {
        let button = makeButton(hotKeyDisplayString(for: slot)) { [weak self] btn in
            self?.beginRecording(slot: slot, sender: btn)
        }
        button.setButtonType(.momentaryPushIn)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true
        hotKeyButtons[slot, default: []].append(button)
        return button
    }

    private func beginRecording(slot: AppSettings.HotKeySlot, sender: NSButton) {
        if recordingSlot != nil { finishRecording(); return }
        recordingSlot = slot
        activeHotKeyButton = sender
        hotkeyCaptureSession.begin()
        sender.title = localized("settings.shortcuts.recording_prompt", "Type shortcut… (Esc cancels)")
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.captureHotKey(event) ?? event
        }
    }

    private func captureHotKey(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 { finishRecording(); return nil }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !modifiers.isEmpty, let slot = recordingSlot else { NSSound.beep(); return nil }
        let code = Int(event.keyCode), mods = modifiers.rawValue
#if DORAZOOM_APP_STORE
        let includeDemo = false
#else
        let includeDemo = true
#endif
        if settings.hasHotKeyConflict(assigning: slot, code: code, modifiers: mods, includeDemoType: includeDemo) {
            NSSound.beep(); finishRecording(); return nil
        }
        settings.setHotKey(slot, code: code, modifiers: mods)
        settingsStore.save(settings)
        onHotKeyChange()
        finishRecording()
        return nil
    }

    private func finishRecording() {
        if let hotKeyMonitor { NSEvent.removeMonitor(hotKeyMonitor) }
        hotKeyMonitor = nil; recordingSlot = nil; activeHotKeyButton = nil
        hotkeyCaptureSession.finish()
        refreshHotKeyButtons()
    }

    private func refreshHotKeyButtons() {
        for (slot, buttons) in hotKeyButtons {
            let title = hotKeyDisplayString(for: slot)
            buttons.forEach { $0.title = title }
        }
    }

    private func hotKeyDisplayString(for slot: AppSettings.HotKeySlot) -> String {
        let hk = settings.hotKey(for: slot)
        if !HotkeyService.isShortcutBound(keyCode: hk.code, modifiers: hk.modifiers) {
            return localized("common.none", "None")
        }
        return Self.describe(keyCode: hk.code, modifiers: NSEvent.ModifierFlags(rawValue: hk.modifiers))
    }

    // MARK: - State sync & font panel

    private func updateSnipDirectoryEnabled() {
        snipSaveDirectoryField?.isEnabled = settings.saveSnipToDirectory
        snipSaveDirectoryBrowseButton?.isEnabled = settings.saveSnipToDirectory
    }

    private func updateBreakDurationLabel() {
        let one = settings.breakDurationMinutes == 1
        breakDurationLabel?.stringValue = AppLocalization.format(
            one ? "settings.break_timer.minute" : "settings.break_timer.minutes",
            defaultValue: one ? "%d minute" : "%d minutes",
            settings.breakDurationMinutes
        )
    }

    private func updateBreakBgControls() {
        let img = settings.breakBackgroundMode == 2
        breakBackgroundFileField?.isEnabled = img; breakBackgroundBrowseButton?.isEnabled = img; breakBackgroundStretchCheckbox?.isEnabled = img
    }

    private func updateMicControls() {
        microphonePopup?.isEnabled = settings.recordMicrophone
        let supported = settings.recordMicrophone && AudioDevices.supportsWindNoiseRemoval(deviceID: settings.microphoneDeviceID)
        noiseCancellationCheckbox?.title = supported
            ? localized("settings.record.noise_cancellation", "Noise cancellation")
            : localized("settings.record.noise_cancellation.unsupported", "Noise cancellation (not supported by this microphone)")
        noiseCancellationCheckbox?.isEnabled = supported
        noiseCancellationCheckbox?.state = (settings.recordNoiseCancellation && supported) ? .on : .off
        noiseCancellationCheckbox?.toolTip = supported
            ? localized("settings.record.noise_cancellation.supported_help", "Uses AVFoundation wind noise removal for the selected microphone.")
            : localized("settings.record.noise_cancellation.unsupported_help", "Wind noise removal requires macOS 15 and a compatible microphone.")
    }

    private func updateWebcamControls() {
        let en = settings.webcamEnabled
        webcamDevicePopup?.isEnabled = en; webcamPositionPopup?.isEnabled = en; webcamSizePopup?.isEnabled = en
        webcamShapePopup?.isEnabled = en && settings.webcamSize != 4
    }

    private func updateFontSample() {
        let font = Self.fontSamplePreviewFont(name: settings.typingFontName, size: settings.typingFontSize)
        fontSampleLabel?.font = font
        fontSampleLabel?.stringValue = AppLocalization.format("settings.type.sample", defaultValue: "Sample — %@ %d pt", font.displayName ?? font.fontName, Int(settings.typingFontSize))
    }

    static func fontSamplePreviewFont(name: String, size: CGFloat) -> NSFont {
        AnnotationController.typingFont(named: name, size: min(max(size, 12), 36))
    }

    @objc func changeFont(_ sender: Any?) {
        let mgr = sender as? NSFontManager ?? NSFontManager.shared
        let cur = AnnotationController.typingFont(named: settings.typingFontName, size: settings.typingFontSize)
        let newFont = mgr.convert(cur)
        settings.typingFontName = newFont.fontName
        settings.typingFontSize = newFont.pointSize
        updateFontSample()
        persist()
    }

    private func persist() { settingsStore.save(settings); onSettingsChange() }

    // MARK: - UI helpers

    private func bind(_ control: NSControl, handler: @escaping (AnyObject) -> Void) {
        let t = CallbackTrampoline(handler)
        trampolines.append(t)
        control.target = t
        control.action = #selector(CallbackTrampoline.invoke(_:))
    }

    private func makeButton(_ title: String, handler: @escaping (NSButton) -> Void) -> NSButton {
        let btn = NSButton(title: title, target: nil, action: nil)
        btn.bezelStyle = .rounded
        bind(btn) { if let b = $0 as? NSButton { handler(b) } }
        return btn
    }

    private func makeLinkButton(_ title: String, url: String) -> NSButton {
        let btn = makeButton(title) { _ in if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
        btn.bezelStyle = .inline; btn.isBordered = false; btn.font = .systemFont(ofSize: 11); btn.contentTintColor = .controlAccentColor
        return btn
    }

    private func makeCheckbox(_ title: String, state: Bool, handler: @escaping (NSButton) -> Void) -> NSButton {
        let btn = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        btn.state = state ? .on : .off
        bind(btn) { if let b = $0 as? NSButton { handler(b) } }
        return btn
    }

    private func makePopup(titles: [String], objects: [Any]? = nil, selectedIndex: Int, width: CGFloat? = nil, handler: @escaping (NSPopUpButton) -> Void) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.translatesAutoresizingMaskIntoConstraints = false
        for (i, t) in titles.enumerated() {
            popup.addItem(withTitle: t)
            if let objects, objects.indices.contains(i) { popup.lastItem?.representedObject = objects[i] }
        }
        if !titles.isEmpty { popup.selectItem(at: min(max(selectedIndex, 0), titles.count - 1)) }
        if let width { popup.widthAnchor.constraint(equalToConstant: width).isActive = true }
        bind(popup) { if let p = $0 as? NSPopUpButton { handler(p) } }
        return popup
    }

    private func makeColorPopup(selected: UInt32, onChange: @escaping (UInt32) -> Void) -> NSPopUpButton {
        let idx = Self.breakColorOptions.firstIndex { $0.rgb == selected } ?? 0
        return makePopup(titles: Self.breakColorOptions.map { localized($0.key, $0.defaultName) },
                         objects: Self.breakColorOptions.map { Int($0.rgb) }, selectedIndex: idx) { p in
            if let v = p.selectedItem?.representedObject as? Int { onChange(UInt32(truncatingIfNeeded: v)) }
        }
    }

    private func makePathField(_ path: String, width: CGFloat = 220) -> NSTextField {
        let f = NSTextField(labelWithString: path.isEmpty ? localized("common.no_file_selected", "No file selected") : path)
        f.translatesAutoresizingMaskIntoConstraints = false; f.lineBreakMode = .byTruncatingMiddle
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return f
    }

    private func makeLabel(_ text: String, wraps: Bool = false) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.translatesAutoresizingMaskIntoConstraints = false
        if wraps {
            f.lineBreakMode = .byWordWrapping; f.maximumNumberOfLines = 0
            f.preferredMaxLayoutWidth = Self.wrappedLabelWidth
        }
        return f
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let f = makeLabel(text); f.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold); return f
    }

    private func makeRow(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .horizontal; s.alignment = .centerY; s.spacing = 8; return s
    }

    private func makeColumn(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let s = NSStackView(views: views); s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing; return s
    }

    private func makeIndentedColumn(_ views: [NSView]) -> NSStackView {
        let s = makeColumn(views, spacing: 6); s.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 0); return s
    }

    private func makeCardGroup(title: String?, views: [NSView]) -> NSView {
        var inner: [NSView] = []
        if let title, !title.isEmpty {
            let header = makeSectionLabel(title)
            inner.append(header)
        }
        inner.append(contentsOf: views)
        let stack = makeColumn(inner, spacing: 10)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 0.5
        box.borderColor = .separatorColor
        box.fillColor = NSColor.controlBackgroundColor.withAlphaComponent(0.5)
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false
        box.contentView?.addSubview(stack)
        if let content = box.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor)
            ])
        }
        box.widthAnchor.constraint(equalToConstant: Self.wrappedLabelWidth).isActive = true
        return box
    }

    private func makeDisclosureSection(title: String, bodyViews: [NSView]) -> NSView {
        let arrow = NSButton(title: "", target: nil, action: nil)
        arrow.bezelStyle = .disclosure
        arrow.setButtonType(.pushOnPushOff)
        arrow.state = .off
        let titleBtn = NSButton(title: title, target: nil, action: nil)
        titleBtn.isBordered = false
        titleBtn.font = .systemFont(ofSize: 12, weight: .medium)
        titleBtn.contentTintColor = .secondaryLabelColor
        let body = makeIndentedColumn(bodyViews)
        body.isHidden = true
        let toggle: () -> Void = {
            let expanded = body.isHidden
            body.isHidden = !expanded
            arrow.state = expanded ? .on : .off
        }
        bind(arrow) { _ in toggle() }
        bind(titleBtn) { _ in toggle() }
        return makeColumn([makeRow([arrow, titleBtn]), body], spacing: 6)
    }

    private func makeFormGrid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10; grid.columnSpacing = 10; grid.yPlacement = .center
        if grid.numberOfColumns > 0 { grid.column(at: 0).xPlacement = .trailing }
        if grid.numberOfColumns > 2 { grid.column(at: 2).xPlacement = .trailing; grid.column(at: 2).leadingPadding = 12 }
        return grid
    }

    private func pickFile(title: String, types: [UTType], onPick: (URL) -> Void) {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false; p.canChooseDirectories = false; p.title = title
        if !types.isEmpty { p.allowedContentTypes = types }
        if p.runModal() == .OK, let url = p.url { onPick(url) }
    }

    private func localized(_ key: String, _ defaultValue: String) -> String {
        AppLocalization.string(key, defaultValue: defaultValue)
    }

    private static let breakColorOptions: [(key: String, defaultName: String, rgb: UInt32)] = [
        ("color.red", "Red", 0xFF0000), ("color.green", "Green", 0x00FF00), ("color.blue", "Blue", 0x0000FF),
        ("color.orange", "Orange", 0xFFA500), ("color.yellow", "Yellow", 0xFFFF00), ("color.pink", "Pink", 0xFF69B4),
        ("color.white", "White", 0xFFFFFF), ("color.black", "Black", 0x000000)
    ]

    // MARK: - Key formatting

    static func describe(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> String {
        VirtualKeyCode.formatShortcut(keyCode: keyCode, rawModifiers: modifiers.rawValue)
    }
}
