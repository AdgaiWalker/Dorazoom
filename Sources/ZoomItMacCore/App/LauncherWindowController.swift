import AppKit
import QuartzCore
import SwiftUI

@MainActor
private final class LauncherWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

private struct LauncherPanelView: View {
    let plan: LauncherPlan
    let onPerformAction: (LauncherActionID) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let icon = DoraZoomAppIcon.standardIcon(size: 32) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 30, height: 30)
                } else {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                Text(plan.productTitle)
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(plan.statusBadge)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(plan.recordingBanner == nil ? Color.secondary : Color.red)
                    .accessibilityIdentifier("launcher.statusBadge")
            }

            if let prompt = plan.screenRecordingPrompt, let actionTitle = plan.screenRecordingActionTitle {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.orange)
                    Text(prompt)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(actionTitle) { onPerformAction(.enableScreenRecording) }
                        .controlSize(.small)
                        .tint(.orange)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 0.75)
                )
            }

            if let banner = plan.recordingBanner {
                HStack(spacing: 8) {
                    Image(systemName: banner.isPaused ? "pause.circle.fill" : "record.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(banner.isPaused ? Color.orange : Color.red)
                    Text(banner.statusTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button(banner.pauseResumeTitle) { onPerformAction(.toggleRecordingPause) }
                    Button(banner.stopTitle) { onPerformAction(.stopRecording) }
                        .tint(.red)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background((banner.isPaused ? Color.orange : Color.red).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke((banner.isPaused ? Color.orange : Color.red).opacity(0.35), lineWidth: 1)
                )
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(plan.cards, id: \.id) { card in
                    Button {
                        onPerformAction(card.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: card.symbolName)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(card.isEnabled ? Color.accentColor : Color.secondary.opacity(0.5))
                                Spacer()
                                if let badge = card.shortcutBadge {
                                    Text(badge)
                                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                                }
                            }
                            Text(card.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(card.isEnabled ? Color.primary : Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!card.isEnabled)
                    .accessibilityIdentifier("launcher.card.\(card.id)")
                }
            }

            HStack(spacing: 8) {
                if plan.launchAtLoginAvailable {
                    Toggle(
                        plan.launchAtLoginTitle,
                        isOn: Binding(
                            get: { plan.launchAtLoginEnabled },
                            set: { _ in onPerformAction(.toggleLaunchAtLogin) }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 11.5))
                    .accessibilityIdentifier("launcher.launchAtLogin")
                } else {
                    Text(plan.footerHint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button(plan.settingsButtonTitle) { onPerformAction(.openSettings) }
                    .controlSize(.small)
                    .accessibilityIdentifier("launcher.openSettings")
            }
        }
        .padding(.top, 34)
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(width: 440)
        .background(.ultraThinMaterial)
    }
}

/// Low-friction quick action panel for first launch and explicit app reopen.
@MainActor
final class LauncherWindowController: NSObject, NSWindowDelegate {
    private let onPerformAction: (LauncherActionID) -> Void
    private let reduceMotionProvider: () -> Bool
    private(set) var window: NSWindow?
    private(set) var renderedPlan: LauncherPlan?

    var isVisible: Bool { window?.isVisible == true }

    init(
        reduceMotionProvider: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        onPerformAction: @escaping (LauncherActionID) -> Void
    ) {
        self.reduceMotionProvider = reduceMotionProvider
        self.onPerformAction = onPerformAction
        super.init()
    }

    func present(_ plan: LauncherPlan) {
        let wasVisible = isVisible
        let win = window ?? makeWindow()
        render(plan, in: win)
        win.layoutIfNeeded()
        if !wasVisible {
            centerWindowOnActiveScreen(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        if !wasVisible && !reduceMotionProvider() {
            win.alphaValue = 0
            win.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                win.animator().alphaValue = 1
            }
        } else {
            win.alphaValue = 1
            win.makeKeyAndOrderFront(nil)
        }
    }

    func refresh(_ plan: LauncherPlan) {
        guard let window, window.isVisible else { return }
        render(plan, in: window)
    }

    func close() { window?.orderOut(nil) }

    func performAction(_ action: LauncherActionID) {
        if action.dismissesLauncherBeforeExecution {
            window?.orderOut(nil)
        }
        onPerformAction(action)
    }

    func windowWillClose(_ notification: Notification) { renderedPlan = nil }

    private func makeWindow() -> NSWindow {
        let w = LauncherWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 296),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = AppLocalization.string("launcher.window.title", defaultValue: "DoraZoom")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.level = .normal
        w.sharingType = .none
        w.delegate = self
        window = w
        return w
    }

    private func centerWindowOnActiveScreen(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { window.center(); return }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(
            x: round(visible.midX - size.width / 2),
            y: round(visible.midY - size.height / 2 + visible.height * 0.06)
        ))
    }

    private func render(_ plan: LauncherPlan, in window: NSWindow) {
        renderedPlan = plan
        let rootView = LauncherPanelView(plan: plan) { [weak self] action in
            self?.performAction(action)
        }
        if let hosting = window.contentViewController as? NSHostingController<LauncherPanelView> {
            hosting.rootView = rootView
        } else {
            let hosting = NSHostingController(rootView: rootView)
            hosting.sizingOptions = .preferredContentSize
            window.contentViewController = hosting
        }
    }
}
