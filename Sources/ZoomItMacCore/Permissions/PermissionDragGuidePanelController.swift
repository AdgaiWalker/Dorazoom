import AppKit
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

/// Compact, borderless floating card anchored over macOS System Settings'
/// permission list for list-based privacy permissions (Screen Recording,
/// Accessibility, Input Monitoring).
@MainActor
final class PermissionDragGuidePanelController: NSObject, NSWindowDelegate {
    private static let systemSettingsBundleID = "com.apple.systempreferences"

    private let planProvider: () -> PermissionCenterPlan
    private let onReopenSystemSettings: (PermissionCenterKind) -> Void
    private let onRestartApp: () -> Void
    private let onPermissionResolved: () -> Void
    private let appBundleURLProvider: () -> URL
    private let duplicateBundlesProvider: () -> [URL]
    private let onRevealDuplicates: ([URL]) -> Void

    private(set) var panel: NSPanel?
    private(set) var activeKind: PermissionCenterKind?
    private(set) var displayedState: PermissionCenterRowState?
    private(set) var pendingRequestKind: PermissionCenterKind?

    private var pollTimer: Timer?
    private var pendingRequestTimeoutWorkItem: DispatchWorkItem?
    private var workspaceObserver: NSObjectProtocol?
    private var lastAnchoredSettingsFrame: NSRect?
    private var userManuallyMovedPanel = false
    private var isProgrammaticallyPositioning = false
    private var isHiddenForUnrelatedApp = false

    var isVisible: Bool { panel?.isVisible == true }

    static func supportsDragGuide(for kind: PermissionCenterKind) -> Bool {
        switch kind {
        case .screenCapture, .inputPosting, .inputListeningFallback: true
        case .microphone, .camera: false
        }
    }

    init(
        planProvider: @escaping () -> PermissionCenterPlan,
        onReopenSystemSettings: @escaping (PermissionCenterKind) -> Void,
        onRestartApp: @escaping () -> Void,
        onPermissionResolved: @escaping () -> Void = {},
        appBundleURLProvider: @escaping () -> URL = { Bundle.main.bundleURL },
        duplicateBundlesProvider: @escaping () -> [URL] = { InstallLocationGuard.currentAssessment().duplicateBundleURLs },
        onRevealDuplicates: @escaping ([URL]) -> Void = { InstallLocationGuard.revealDuplicateBundles($0) }
    ) {
        self.planProvider = planProvider
        self.onReopenSystemSettings = onReopenSystemSettings
        self.onRestartApp = onRestartApp
        self.onPermissionResolved = onPermissionResolved
        self.appBundleURLProvider = appBundleURLProvider
        self.duplicateBundlesProvider = duplicateBundlesProvider
        self.onRevealDuplicates = onRevealDuplicates
        super.init()
    }

    func armForPendingRequest(kind: PermissionCenterKind) {
        guard Self.supportsDragGuide(for: kind) else { return }
        pendingRequestKind = kind
        ensureWorkspaceObserver()
        pendingRequestTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingRequestKind = nil
                if self.panel == nil { self.removeWorkspaceObserver() }
            }
        }
        pendingRequestTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)
    }

    func show(for kind: PermissionCenterKind) {
        guard Self.supportsDragGuide(for: kind) else { return }
        pendingRequestKind = nil
        pendingRequestTimeoutWorkItem?.cancel()
        pendingRequestTimeoutWorkItem = nil
        activeKind = kind
        lastAnchoredSettingsFrame = nil
        userManuallyMovedPanel = false
        isHiddenForUnrelatedApp = false

        let state = planProvider().row(for: kind)?.state ?? .needsSettings
        let panel = self.panel ?? makePanel()
        render(kind: kind, state: state, in: panel)
        anchorPanelToSystemSettings(panel, force: true)
        panel.orderFrontRegardless()
        ensureWorkspaceObserver()
        startPolling()

        for delay in [0.35, 0.85] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let panel = self.panel, !self.isHiddenForUnrelatedApp else { return }
                self.anchorPanelToSystemSettings(panel, force: false)
            }
        }
    }

    func refreshIfVisible() {
        guard let kind = activeKind, let panel else { return }
        if lastAnchoredSettingsFrame != nil, Self.systemSettingsWindowFrame() == nil, isHiddenForUnrelatedApp {
            close()
            return
        }
        if !isHiddenForUnrelatedApp, !userManuallyMovedPanel {
            anchorPanelToSystemSettings(panel, force: false)
        }
        let state = planProvider().row(for: kind)?.state ?? .needsSettings
        guard state != displayedState else { return }
        render(kind: kind, state: state, in: panel)
        if state == .ready {
            stopPolling()
            onPermissionResolved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                guard let self, self.displayedState == .ready else { return }
                self.close()
            }
        } else if state == .restartRequired {
            onPermissionResolved()
        }
    }

    func handleActivatedApplication(bundleIdentifier: String?) {
        if let pending = pendingRequestKind, bundleIdentifier == Self.systemSettingsBundleID {
            show(for: pending)
            return
        }
        guard let panel, activeKind != nil else { return }
        let ownBundleID = Bundle.main.bundleIdentifier
        if bundleIdentifier == Self.systemSettingsBundleID {
            isHiddenForUnrelatedApp = false
            anchorPanelToSystemSettings(panel, force: false)
            panel.orderFrontRegardless()
            if displayedState != .ready { startPolling() }
        } else if ownBundleID != nil, bundleIdentifier == ownBundleID {
            isHiddenForUnrelatedApp = false
            panel.orderFrontRegardless()
            if displayedState != .ready { startPolling() }
        } else {
            isHiddenForUnrelatedApp = true
            stopPolling()
            panel.orderOut(nil)
        }
    }

    func close() {
        stopPolling()
        pendingRequestKind = nil
        pendingRequestTimeoutWorkItem?.cancel()
        pendingRequestTimeoutWorkItem = nil
        removeWorkspaceObserver()
        panel?.close()
    }

    func windowDidMove(_ notification: Notification) {
        if !isProgrammaticallyPositioning { userManuallyMovedPanel = true }
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        removeWorkspaceObserver()
        panel = nil; activeKind = nil; displayedState = nil
        lastAnchoredSettingsFrame = nil; userManuallyMovedPanel = false; isHiddenForUnrelatedApp = false
    }

    private func ensureWorkspaceObserver() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in self?.handleActivatedApplication(bundleIdentifier: bundleID) }
        }
    }

    private func removeWorkspaceObserver() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    private func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshIfVisible() }
        }
    }

    private func stopPolling() { pollTimer?.invalidate(); pollTimer = nil }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 344, height: 130),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating; p.isFloatingPanel = true; p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false; p.isOpaque = false; p.backgroundColor = .clear
        p.hasShadow = true; p.isMovableByWindowBackground = true; p.sharingType = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.delegate = self; panel = p
        return p
    }

    private func anchorPanelToSystemSettings(_ panel: NSPanel, force: Bool) {
        let panelSize = panel.frame.size
        if let settingsFrame = Self.systemSettingsWindowFrame() {
            if !force, let prev = lastAnchoredSettingsFrame,
               abs(prev.origin.x - settingsFrame.origin.x) < 1, abs(prev.origin.y - settingsFrame.origin.y) < 1,
               abs(prev.width - settingsFrame.width) < 1, abs(prev.height - settingsFrame.height) < 1 { return }
            lastAnchoredSettingsFrame = settingsFrame
            let target = NSPoint(x: settingsFrame.maxX - panelSize.width - 28, y: settingsFrame.minY + 52)
            setPanelOriginProgrammatically(panel, origin: Self.clampOrigin(target, size: panelSize, near: settingsFrame))
            return
        }
        guard force, let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        setPanelOriginProgrammatically(panel, origin: NSPoint(x: visible.midX - panelSize.width / 2 + 80, y: visible.minY + max(96, visible.height * 0.22)))
    }

    private func setPanelOriginProgrammatically(_ panel: NSPanel, origin: NSPoint) {
        isProgrammaticallyPositioning = true; panel.setFrameOrigin(origin); isProgrammaticallyPositioning = false
    }

    nonisolated static func selectPrimarySettingsWindow(from candidates: [CGRect], primaryDisplayHeight: CGFloat) -> NSRect? {
        guard primaryDisplayHeight.isFinite, primaryDisplayHeight > 0 else { return nil }
        let best = candidates.filter {
            $0.width.isFinite && $0.height.isFinite && $0.origin.x.isFinite && $0.origin.y.isFinite && $0.width >= 400 && $0.height >= 300
        }.max { ($0.width * $0.height) < ($1.width * $1.height) }
        guard let cgRect = best else { return nil }
        return NSRect(x: cgRect.origin.x, y: primaryDisplayHeight - (cgRect.origin.y + cgRect.height), width: cgRect.width, height: cgRect.height)
    }

    private static func systemSettingsWindowFrame() -> NSRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: systemSettingsBundleID).map(\.processIdentifier))
        let primaryScreen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primaryHeight = primaryScreen?.frame.height else { return nil }
        let candidates: [CGRect] = list.compactMap { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: dict)
        }
        return selectPrimarySettingsWindow(from: candidates, primaryDisplayHeight: primaryHeight)
    }

    nonisolated static func clampOrigin(_ origin: NSPoint, size: NSSize, within visible: NSRect) -> NSPoint {
        let minX = visible.minX + 12, maxX = max(minX, visible.maxX - size.width - 12)
        let minY = visible.minY + 12, maxY = max(minY, visible.maxY - size.height - 12)
        return NSPoint(x: min(max(origin.x, minX), maxX), y: min(max(origin.y, minY), maxY))
    }

    private static func clampOrigin(_ origin: NSPoint, size: NSSize, near referenceRect: NSRect) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.intersects(referenceRect) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return origin }
        return clampOrigin(origin, size: size, within: visible)
    }

    private func render(kind: PermissionCenterKind, state: PermissionCenterRowState, in panel: NSPanel) {
        displayedState = state
        let bundleURL = appBundleURLProvider()
        let appName = bundleURL.pathExtension == "app" ? bundleURL.deletingPathExtension().lastPathComponent : AppInfo.productName
        let duplicates = duplicateBundlesProvider()
        let duplicateWarning: String? = duplicates.isEmpty
            ? nil
            : AppLocalization.format(
                "install_guard.duplicate_warning",
                defaultValue: "Found %d other DoraZoom copies on this Mac, which can break permissions after relaunch.",
                duplicates.count
            )
        let iconImage = DoraZoomAppIcon.loadColorIcon() ?? NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 24, height: 24))
        let view = PermissionDragGuideCardView(
            prompt: Self.promptText(for: kind, state: state, appName: appName),
            staleToggleHint: Self.staleToggleHintText(for: state, appName: appName),
            duplicateWarning: duplicateWarning,
            state: state, appURL: bundleURL, appName: appName, appIcon: iconImage,
            onRestart: { [weak self] in self?.onRestartApp() },
            onRevealDuplicates: { [weak self] in self?.onRevealDuplicates(duplicates) },
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 344, height: 180)
        panel.contentView = host
        let fitting = host.fittingSize
        var frame = panel.frame
        frame.size = NSSize(width: 344, height: max(116, fitting.height))
        isProgrammaticallyPositioning = true; panel.setFrame(frame, display: true); isProgrammaticallyPositioning = false
    }

    private static func staleToggleHintText(for state: PermissionCenterRowState, appName: String) -> String? {
        switch state {
        case .ready, .restartRequired:
            return nil
        case .notRequested, .optionalNotRequested, .needsSettings:
            return AppLocalization.format(
                "permission_drag_guide.stale_toggle_hint",
                defaultValue: "Already turned on? Select “%@”, click “−” at the bottom-left to remove the old entry, then drag the app above back in and restart.",
                appName
            )
        }
    }

    private static func promptText(for kind: PermissionCenterKind, state: PermissionCenterRowState, appName: String) -> String {
        switch state {
        case .ready:
            return AppLocalization.format("permission_drag_guide.prompt.granted", defaultValue: "%@ is now allowed", appName)
        case .restartRequired:
            return AppLocalization.string("permission_center.guidance.restart_required", defaultValue: "Permission was granted. Click Restart DoraZoom to apply the change.")
        case .notRequested, .optionalNotRequested, .needsSettings:
            let sectionName: String = switch kind {
            case .screenCapture: AppLocalization.string("permission_drag_guide.setting_name.screen_recording", defaultValue: "Screen & System Audio Recording")
            case .inputPosting: AppLocalization.string("permission_drag_guide.setting_name.accessibility", defaultValue: "Accessibility / Device Control & Data Access")
            case .inputListeningFallback: AppLocalization.string("permission_drag_guide.setting_name.input_monitoring", defaultValue: "Input Monitoring")
            case .microphone: AppLocalization.string("permission_center.kind.microphone", defaultValue: "Microphone")
            case .camera: AppLocalization.string("permission_center.kind.camera", defaultValue: "Camera")
            }
            return AppLocalization.format("permission_drag_guide.prompt.drag", defaultValue: "Turn on “%1$@” in “%2$@”, or drag the app below into the list", appName, sectionName)
        }
    }
    nonisolated static func makeFileURLDragProvider(for appURL: URL) -> NSItemProvider {
        let provider = NSItemProvider()
        let fileURLData = appURL.dataRepresentation
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(fileURLData, nil)
            return nil
        }
        return provider
    }
}

private struct PermissionDragGuideCardView: View {
    let prompt: String
    let staleToggleHint: String?
    let duplicateWarning: String?
    let state: PermissionCenterRowState
    let appURL: URL
    let appName: String
    let appIcon: NSImage
    let onRestart: () -> Void
    let onRevealDuplicates: () -> Void
    let onClose: () -> Void

    private var iconSpec: (name: String, color: Color) {
        switch state {
        case .ready: ("checkmark.circle.fill", .green)
        case .restartRequired: ("arrow.clockwise.circle.fill", .blue)
        case .notRequested, .optionalNotRequested, .needsSettings: ("arrow.up", .blue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconSpec.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iconSpec.color)
                    .frame(width: 20, height: 20)
                Text(prompt)
                    .font(.system(size: 13.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string("permission_drag_guide.close", defaultValue: "Done"))
            }

            if state == .restartRequired {
                Button(AppLocalization.string("permission_center.action.restart_app", defaultValue: "Restart DoraZoom"), action: onRestart)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            } else {
                HStack(spacing: 10) {
                    Image(nsImage: appIcon).resizable().frame(width: 24, height: 24)
                    Text(appName).font(.system(size: 14.5)).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(height: 44)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5))
                .onDrag { PermissionDragGuidePanelController.makeFileURLDragProvider(for: appURL) }

                if let staleToggleHint {
                    Text(staleToggleHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let duplicateWarning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(duplicateWarning)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(
                            AppLocalization.string("install_guard.reveal_duplicates", defaultValue: "Show Older Copies in Finder"),
                            action: onRevealDuplicates
                        )
                        .controlSize(.small)
                    }
                }

                if state == .needsSettings {
                    Button(AppLocalization.string("permission_center.action.restart_app", defaultValue: "Restart DoraZoom"), action: onRestart)
                        .controlSize(.small)
                }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 14))
        .frame(width: 344)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5))
    }
}
