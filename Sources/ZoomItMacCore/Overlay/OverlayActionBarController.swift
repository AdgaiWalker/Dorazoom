import AppKit
import Combine
import SwiftUI

enum OverlayActionBarAction: Equatable, Sendable {
    case selectTool(AnnotationTool)
    case toggleText
    case selectColor(AnnotationColor)
    case copyToAI
    case shareLink
    case autoRedactSecrets
    case undo
    case exit
}

@MainActor
final class OverlayActionBarModel: ObservableObject {
    @Published var activeTool: AnnotationTool = .pen
    @Published var activeColor: AnnotationColor = .red
    @Published var isTyping: Bool = false
}

/// Compact, behavior-triggered floating pill anchored at the bottom-center of
/// the active overlay display. It automatically fades out while the user is
/// actively stroking or typing so it never blocks drawing, and is marked
/// `sharingType = .none` so it never appears in screenshots, share links, or
/// screen recordings.
@MainActor
final class OverlayActionBarController {
    private(set) var panel: NSPanel?
    private let model = OverlayActionBarModel()
    private var isTemporarilyHidden = false
    private var onAction: ((OverlayActionBarAction) -> Void)?
    private var onHoverChanged: ((Bool) -> Void)?

    var isVisible: Bool { panel?.isVisible == true && !isTemporarilyHidden }
    var activeTool: AnnotationTool { model.activeTool }
    var activeColor: AnnotationColor { model.activeColor }

    func show(
        on displayFrame: NSRect,
        initialTool: AnnotationTool = .pen,
        initialColor: AnnotationColor = .red,
        onAction: @escaping (OverlayActionBarAction) -> Void,
        onHoverChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.onAction = onAction
        self.onHoverChanged = onHoverChanged
        self.isTemporarilyHidden = false
        model.activeTool = initialTool
        model.activeColor = initialColor
        model.isTyping = false

        let panel = self.panel ?? makePanel()
        let content = OverlayActionBarHostView(
            rootView: OverlayActionBarView(
                model: model,
                onAction: { [weak self] action in
                    self?.onAction?(action)
                }
            ),
            onHoverChanged: { [weak self] hovering in
                self?.onHoverChanged?(hovering)
            }
        )
        panel.contentView = content
        let fitting = content.fittingSize
        let size = NSSize(width: max(540, fitting.width), height: max(42, fitting.height))
        let visibleFrame = NSScreen.screens.first { $0.frame.intersects(displayFrame) }?.visibleFrame ?? displayFrame
        let origin = Self.anchoredOrigin(barSize: size, within: visibleFrame, bottomMargin: 24)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.ignoresMouseEvents = false

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    func syncState(tool: AnnotationTool, color: AnnotationColor, isTyping: Bool = false) {
        if model.activeTool != tool { model.activeTool = tool }
        if model.activeColor != color { model.activeColor = color }
        if model.isTyping != isTyping { model.isTyping = isTyping }
    }

    func setTemporarilyHidden(_ hidden: Bool) {
        guard let panel, hidden != isTemporarilyHidden else { return }
        isTemporarilyHidden = hidden
        panel.ignoresMouseEvents = hidden
        let targetAlpha: CGFloat = hidden ? 0 : 1
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = targetAlpha
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = hidden ? 0.10 : 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = targetAlpha
            }
        }
    }

    func close() {
        isTemporarilyHidden = false
        onAction = nil
        onHoverChanged = nil
        panel?.orderOut(nil)
        panel?.alphaValue = 1
    }

    nonisolated static func anchoredOrigin(barSize: NSSize, within visibleFrame: NSRect, bottomMargin: CGFloat) -> NSPoint {
        let rawX = visibleFrame.midX - barSize.width / 2
        let minX = visibleFrame.minX + 12
        let maxX = max(minX, visibleFrame.maxX - barSize.width - 12)
        let x = min(max(rawX, minX), maxX)
        let y = visibleFrame.minY + bottomMargin
        return NSPoint(x: x, y: y)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.sharingType = .none
        panel = p
        return p
    }
}

private final class OverlayActionBarHostView: NSHostingView<OverlayActionBarView> {
    private let onHoverChanged: (Bool) -> Void
    private var hoverTrackingArea: NSTrackingArea?

    init(rootView: OverlayActionBarView, onHoverChanged: @escaping (Bool) -> Void) {
        self.onHoverChanged = onHoverChanged
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @available(*, unavailable)
    required init(rootView: OverlayActionBarView) { fatalError("init(rootView:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        NSCursor.arrow.set()
        onHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged(false)
    }
}

private struct OverlayActionBarView: View {
    @ObservedObject var model: OverlayActionBarModel
    let onAction: (OverlayActionBarAction) -> Void

    private static let paletteColors: [AnnotationColor] = [.red, .yellow, .blue, .green]

    var body: some View {
        HStack(spacing: 4) {
            // Compact mouse-friendly tools
            toolButton(
                symbol: "pencil.tip",
                label: AppLocalization.string("overlay_bar.tool_pen", defaultValue: "Pen"),
                isSelected: !model.isTyping && model.activeTool == .pen,
                id: "overlay.tool.pen"
            ) { onAction(.selectTool(.pen)) }

            toolButton(
                symbol: "arrow.up.right",
                label: AppLocalization.string("overlay_bar.tool_arrow", defaultValue: "Arrow"),
                isSelected: !model.isTyping && model.activeTool == .arrow,
                id: "overlay.tool.arrow"
            ) { onAction(.selectTool(.arrow)) }

            toolButton(
                symbol: "rectangle",
                label: AppLocalization.string("overlay_bar.tool_rectangle", defaultValue: "Rectangle"),
                isSelected: !model.isTyping && model.activeTool == .rectangle,
                id: "overlay.tool.rectangle"
            ) { onAction(.selectTool(.rectangle)) }

            toolButton(
                symbol: "1.circle",
                label: AppLocalization.string("overlay_bar.tool_callout", defaultValue: "Step Number"),
                isSelected: !model.isTyping && model.activeTool == .numberedCallout,
                id: "overlay.tool.callout"
            ) { onAction(.selectTool(.numberedCallout)) }

            toolButton(
                symbol: "textformat",
                label: AppLocalization.string("overlay_bar.tool_text", defaultValue: "Text"),
                isSelected: model.isTyping,
                id: "overlay.tool.text"
            ) { onAction(.toggleText) }

            divider

            // Compact 4-color quick dots
            HStack(spacing: 6) {
                ForEach(Self.paletteColors, id: \.self) { color in
                    colorDot(color, isSelected: model.activeColor == color)
                }
            }
            .padding(.horizontal, 4)

            divider

            // Instant finish actions
            actionButton(
                title: AppLocalization.string("overlay_bar.copy_ai", defaultValue: "Copy to AI"),
                shortcut: "⏎",
                isPrimary: true,
                id: "overlay.action.copyToAI"
            ) { onAction(.copyToAI) }

            actionButton(
                title: AppLocalization.string("overlay_bar.share_link", defaultValue: "Share Link"),
                shortcut: "⌘⇧L",
                id: "overlay.action.shareLink"
            ) { onAction(.shareLink) }

            actionButton(
                title: AppLocalization.string("overlay_bar.auto_redact", defaultValue: "Redact"),
                shortcut: "D",
                id: "overlay.action.autoRedact"
            ) { onAction(.autoRedactSecrets) }

            actionButton(
                title: AppLocalization.string("overlay_bar.undo", defaultValue: "Undo"),
                shortcut: "⌘Z",
                id: "overlay.action.undo"
            ) { onAction(.undo) }

            divider

            actionButton(
                title: AppLocalization.string("overlay_bar.exit", defaultValue: "Done"),
                shortcut: "Esc",
                id: "overlay.action.exit"
            ) { onAction(.exit) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
    }

    private func toolButton(
        symbol: String,
        label: String,
        isSelected: Bool,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.76))
                .frame(width: 28, height: 26)
                .background(
                    isSelected ? Color.white.opacity(0.22) : Color.white.opacity(0.001),
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func colorDot(_ color: AnnotationColor, isSelected: Bool) -> some View {
        Button(action: { onAction(.selectColor(color)) }) {
            Circle()
                .fill(Color(nsColor: color.nsColor))
                .frame(width: 12, height: 12)
                .overlay(
                    Circle()
                        .stroke(Color.white, lineWidth: isSelected ? 1.8 : 0)
                        .padding(-2)
                )
                .frame(width: 18, height: 18)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.displayName)
        .accessibilityLabel(color.displayName)
        .accessibilityIdentifier("overlay.color.\(color)")
    }

    private func actionButton(
        title: String,
        shortcut: String,
        isPrimary: Bool = false,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: isPrimary ? .semibold : .medium))
                    .foregroundStyle(isPrimary ? Color.white : Color.white.opacity(0.92))
                Text(shortcut)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(isPrimary ? Color.white.opacity(0.85) : Color.white.opacity(0.5))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isPrimary ? Color.accentColor : Color.white.opacity(0.001),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
