import AppKit

@MainActor
final class PermissionCenterWindowController: NSObject, PermissionCenterPresenting, NSWindowDelegate {
    private let onSelectRowAction: (PermissionCenterKind) -> Void
    private(set) var window: NSWindow?
    private(set) var renderedPlan: PermissionCenterPlan?

    var isVisible: Bool { window?.isVisible == true }
    var renderedRowKinds: [PermissionCenterKind] { renderedPlan?.rows.map(\.kind) ?? [] }

    init(onSelectRowAction: @escaping (PermissionCenterKind) -> Void) {
        self.onSelectRowAction = onSelectRowAction; super.init()
    }

    func present(_ plan: PermissionCenterPlan) {
        let win = window ?? makeWindow()
        render(plan, in: win)
        win.makeKeyAndOrderFront(nil)
    }

    func refresh(_ plan: PermissionCenterPlan) { if let window { render(plan, in: window) } }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { window = nil; renderedPlan = nil }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 430),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = AppLocalization.string("permission_center.window_title", defaultValue: "DoraZoom Permissions")
        w.level = .normal; w.isReleasedWhenClosed = false; w.minSize = NSSize(width: 560, height: 360)
        w.delegate = self; w.center(); window = w
        return w
    }

    private func render(_ plan: PermissionCenterPlan, in window: NSWindow) {
        renderedPlan = plan
        let title = NSTextField(labelWithString: AppLocalization.string("permission_center.title", defaultValue: "Permissions"))
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        let explanation = NSTextField(labelWithString: AppLocalization.string("permission_center.explanation", defaultValue: "DoraZoom requests access only when you use the related feature. This page refreshes automatically when you return to DoraZoom."))
        explanation.font = .systemFont(ofSize: 13); explanation.textColor = .secondaryLabelColor
        explanation.maximumNumberOfLines = 0; explanation.lineBreakMode = .byWordWrapping

        let rowStack = NSStackView(views: plan.rows.enumerated().map { makeRow($1, index: $0) })
        rowStack.orientation = .vertical; rowStack.alignment = .leading; rowStack.spacing = 10; rowStack.distribution = .fill

        let content = NSStackView(views: [title, explanation, rowStack])
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        content.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView(); container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
            rowStack.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        window.contentView = container
    }

    private func makeRow(_ row: PermissionCenterRow, index: Int) -> NSView {
        let meta = Self.meta(for: row.kind)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: meta.symbol, accessibilityDescription: meta.title)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 24), icon.heightAnchor.constraint(equalToConstant: 24)])

        let title = NSTextField(labelWithString: meta.title); title.font = .systemFont(ofSize: 13, weight: .semibold)
        let purpose = NSTextField(labelWithString: row.purpose)
        purpose.font = .systemFont(ofSize: 12); purpose.textColor = .secondaryLabelColor
        purpose.maximumNumberOfLines = 0; purpose.lineBreakMode = .byWordWrapping
        let st = Self.statusMeta(for: row.state)
        let status = NSTextField(labelWithString: st.text); status.font = .systemFont(ofSize: 12, weight: .medium); status.textColor = st.color

        let labels = NSStackView(views: [title, purpose, status])
        labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 3
        var views: [NSView] = [icon, labels]
        if row.action != .none {
            let btn = NSButton(title: Self.actionTitle(for: row.action), target: self, action: #selector(rowAction(_:)))
            btn.bezelStyle = .rounded; btn.tag = index; views.append(btn)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 11, left: 12, bottom: 11, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView(); box.wantsLayer = true; box.layer?.borderWidth = 0.5
        box.layer?.borderColor = NSColor.separatorColor.cgColor; box.layer?.cornerRadius = 9
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            box.widthAnchor.constraint(greaterThanOrEqualToConstant: 500)
        ])
        return box
    }

    @objc private func rowAction(_ sender: NSButton) {
        guard let rows = renderedPlan?.rows, rows.indices.contains(sender.tag) else { return }
        onSelectRowAction(rows[sender.tag].kind)
    }

    private static func meta(for kind: PermissionCenterKind) -> (title: String, symbol: String) {
        switch kind {
        case .screenCapture: (AppLocalization.string("permission_center.kind.screen_recording", defaultValue: "Screen Recording"), "rectangle.on.rectangle")
        case .inputPosting: (AppLocalization.string("permission_center.kind.accessibility", defaultValue: "Accessibility"), "keyboard")
        case .inputListeningFallback: (AppLocalization.string("permission_center.kind.input_monitoring_fallback", defaultValue: "Input Monitoring (Fallback)"), "keyboard.badge.ellipsis")
        case .microphone: (AppLocalization.string("permission_center.kind.microphone", defaultValue: "Microphone"), "mic")
        case .camera: (AppLocalization.string("permission_center.kind.camera", defaultValue: "Camera"), "video")
        }
    }

    private static func statusMeta(for state: PermissionCenterRowState) -> (text: String, color: NSColor) {
        switch state {
        case .ready: (AppLocalization.string("permission_center.status.ready", defaultValue: "Ready"), .systemGreen)
        case .notRequested: (AppLocalization.string("permission_center.status.not_requested", defaultValue: "Not Requested"), .secondaryLabelColor)
        case .optionalNotRequested: (AppLocalization.string("permission_center.status.optional_not_enabled", defaultValue: "Optional · Not Enabled"), .secondaryLabelColor)
        case .needsSettings: (AppLocalization.string("permission_center.status.needs_settings", defaultValue: "Open System Settings to Continue"), .systemOrange)
        case .restartRequired: (AppLocalization.string("permission_center.status.restart_required", defaultValue: "Granted · Restart Required"), .systemBlue)
        }
    }

    private static func actionTitle(for action: PermissionCenterAction) -> String {
        switch action {
        case .none: ""
        case .requestPermission: AppLocalization.string("permission_center.action.request", defaultValue: "Request Permission")
        case .openSystemSettings: AppLocalization.string("permission_center.action.open_system_settings", defaultValue: "Open System Settings")
        case .restartApp: AppLocalization.string("permission_center.action.restart_app", defaultValue: "Restart DoraZoom")
        }
    }
}
