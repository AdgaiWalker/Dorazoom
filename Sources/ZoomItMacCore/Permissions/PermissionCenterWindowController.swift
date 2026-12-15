import AppKit
import SwiftUI

/// SwiftUI view for the Permission Center, reusable inside both the standalone
/// Permission Center window and Settings.
struct PermissionCenterContentView: View {
    let plan: PermissionCenterPlan
    var embedded: Bool = false
    let onSelectRowAction: (PermissionCenterKind) -> Void

    private var requiredRows: [PermissionCenterRow] {
        plan.rows.filter { $0.kind == .screenCapture }
    }

    private var optionalRows: [PermissionCenterRow] {
        plan.rows.filter { $0.kind != .screenCapture }
    }

    var body: some View {
        if embedded {
            rowsContent
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(AppLocalization.string("permission_center.title", defaultValue: "Permissions"))
                        .font(.system(size: 22, weight: .semibold))
                    Text(AppLocalization.string(
                        "permission_center.explanation",
                        defaultValue: "DoraZoom requests access only when you use the related feature. This page refreshes automatically when you return to DoraZoom."
                    ))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    rowsContent
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var rowsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !requiredRows.isEmpty {
                sectionHeader(AppLocalization.string("permission_center.section.required", defaultValue: "Required for Core Features"))
                ForEach(requiredRows, id: \.kind) { row in
                    rowCard(row)
                }
            }

            if !optionalRows.isEmpty {
                sectionHeader(AppLocalization.string("permission_center.section.optional", defaultValue: "Optional Enhancements"))
                    .padding(.top, requiredRows.isEmpty ? 0 : 6)
                ForEach(optionalRows, id: \.kind) { row in
                    rowCard(row)
                }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func rowCard(_ row: PermissionCenterRow) -> some View {
        let meta = Self.meta(for: row.kind)
        let st = Self.statusMeta(for: row.state)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: meta.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(meta.title).font(.system(size: 13, weight: .semibold))
                    Text(row.purpose).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(st.text).font(.system(size: 12, weight: .medium)).foregroundStyle(st.color)
                }
                Spacer(minLength: 8)
                if row.action != .none {
                    Button(Self.actionTitle(for: row.action)) {
                        onSelectRowAction(row.kind)
                    }
                    .controlSize(.regular)
                    .accessibilityIdentifier("permissions.action.\(row.kind)")
                }
            }
            if let guidance = row.guidance, !guidance.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text(guidance)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permissions.row.\(row.kind)")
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

    private static func statusMeta(for state: PermissionCenterRowState) -> (text: String, color: Color) {
        switch state {
        case .ready: (AppLocalization.string("permission_center.status.ready", defaultValue: "Ready"), .green)
        case .notRequested: (AppLocalization.string("permission_center.status.not_requested", defaultValue: "Not Requested"), .secondary)
        case .optionalNotRequested: (AppLocalization.string("permission_center.status.optional_not_enabled", defaultValue: "Optional · Not Enabled"), .secondary)
        case .needsSettings: (AppLocalization.string("permission_center.status.needs_settings", defaultValue: "Open System Settings to Continue"), .orange)
        case .restartRequired: (AppLocalization.string("permission_center.status.restart_required", defaultValue: "Granted · Restart Required"), .blue)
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
        AppPresentation.presentWindow(win, activate: false)
    }

    func refresh(_ plan: PermissionCenterPlan) { if let window { render(plan, in: window) } }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { window = nil; renderedPlan = nil }

    private func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 540),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = AppLocalization.string("permission_center.window_title", defaultValue: "DoraZoom Permissions")
        w.level = .normal; w.isReleasedWhenClosed = false; w.minSize = NSSize(width: 560, height: 400)
        w.delegate = self; w.center(); window = w
        return w
    }

    private func render(_ plan: PermissionCenterPlan, in window: NSWindow) {
        renderedPlan = plan
        let rootView = PermissionCenterContentView(plan: plan, onSelectRowAction: onSelectRowAction)
        if let hosting = window.contentViewController as? NSHostingController<PermissionCenterContentView> {
            hosting.rootView = rootView
        } else {
            window.contentViewController = NSHostingController(rootView: rootView)
        }
    }
}
