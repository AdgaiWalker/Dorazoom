import AppKit
import SwiftUI

enum OverlayActionBarAction: Equatable, Sendable {
    case copyToAI
    case shareLink
    case autoRedactSecrets
    case undo
    case exit
}

/// Compact, behavior-triggered floating pill anchored at the bottom-center of
/// the active overlay display. It automatically fades out while the user is
/// actively stroking or typing so it never blocks drawing, and is marked
/// `sharingType = .none` so it never appears in screenshots, share links, or
/// screen recordings.
@MainActor
final class OverlayActionBarController {
    private(set) var panel: NSPanel?
    private var isTemporarilyHidden = false
    private var onAction: ((OverlayActionBarAction) -> Void)?
    private var onHoverChanged: ((Bool) -> Void)?

    var isVisible: Bool { panel?.isVisible == true && !isTemporarilyHidden }

    func show(
        on displayFrame: NSRect,
        onAction: @escaping (OverlayActionBarAction) -> Void,
        onHoverChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.onAction = onAction
        self.onHoverChanged = onHoverChanged
        self.isTemporarilyHidden = false

        let panel = self.panel ?? makePanel()
        let content = OverlayActionBarHostView(
            rootView: OverlayActionBarView(onAction: { [weak self] action in
                self?.onAction?(action)
            }),
            onHoverChanged: { [weak self] hovering in
                self?.onHoverChanged?(hovering)
            }
        )
        panel.contentView = content
        let fitting = content.fittingSize
        let size = NSSize(width: max(360, fitting.width), height: max(40, fitting.height))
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
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 44),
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
    let onAction: (OverlayActionBarAction) -> Void

    var body: some View {
        HStack(spacing: 4) {
            actionButton(
                title: AppLocalization.string("overlay_bar.copy_ai", defaultValue: "Copy to AI"),
                shortcut: "⏎",
                isPrimary: true
            ) { onAction(.copyToAI) }

            divider

            actionButton(
                title: AppLocalization.string("overlay_bar.share_link", defaultValue: "Share Link"),
                shortcut: "⌘⇧L"
            ) { onAction(.shareLink) }

            actionButton(
                title: AppLocalization.string("overlay_bar.auto_redact", defaultValue: "Redact"),
                shortcut: "D"
            ) { onAction(.autoRedactSecrets) }

            actionButton(
                title: AppLocalization.string("overlay_bar.undo", defaultValue: "Undo"),
                shortcut: "⌘Z"
            ) { onAction(.undo) }

            divider

            actionButton(
                title: AppLocalization.string("overlay_bar.exit", defaultValue: "Done"),
                shortcut: "Esc"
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

    private func actionButton(
        title: String,
        shortcut: String,
        isPrimary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
                    .foregroundStyle(isPrimary ? Color.white : Color.white.opacity(0.92))
                Text(shortcut)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(isPrimary ? Color.white.opacity(0.85) : Color.white.opacity(0.5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isPrimary ? Color.accentColor : Color.white.opacity(0.001),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
