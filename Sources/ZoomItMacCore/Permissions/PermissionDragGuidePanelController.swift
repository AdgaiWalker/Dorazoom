import AppKit
import CoreGraphics
import SwiftUI

/// Compact, borderless floating card docked beside macOS System Settings'
/// permission list for list-based privacy permissions (Screen Recording,
/// Accessibility, Input Monitoring).
///
/// Uses a native AppKit `NSDraggingSource` backed directly by `NSURL` instead of
/// SwiftUI's `.onDrag { NSItemProvider }`, which avoids SwiftUI staging 15 MB
/// duplicate `.app` bundles into `~/Library/Caches/com.apple.SwiftUI.Drag-*`
/// (which both polluted LaunchServices and broke System Settings drop acceptance).
@MainActor
final class PermissionDragGuidePanelController: NSObject, NSWindowDelegate {
    private nonisolated static let systemSettingsBundleID = "com.apple.systempreferences"
    private nonisolated static let systemAuthBundleIDs: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.SecurityAgentHelper",
        "com.apple.LocalAuthenticationUIAgent",
        "com.apple.CoreServicesUIAgent",
        "com.apple.AuthKitUI",
        "com.apple.UserNotificationCenter"
    ]

    private let planProvider: () -> PermissionCenterPlan
    private let onRestartApp: () -> Void
    private let onPermissionResolved: () -> Void
    private let appBundleURLProvider: () -> URL
    private let duplicateBundlesProvider: () -> [URL]
    private let onRevealDuplicates: ([URL]) -> Void
    private let onRevealAppInFinder: (URL) -> Void

    private(set) var panel: NSPanel?
    private(set) var activeKind: PermissionCenterKind?
    private(set) var displayedState: PermissionCenterRowState?
    private(set) var pendingRequestKind: PermissionCenterKind?
    private(set) var didDropAppIntoSettings = false

    private nonisolated(unsafe) var pollTimer: Timer?
    private nonisolated(unsafe) var pendingRequestTimeoutWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var autoCloseWorkItem: DispatchWorkItem?
    private nonisolated(unsafe) var reanchorWorkItems: [DispatchWorkItem] = []
    private nonisolated(unsafe) var workspaceObserver: NSObjectProtocol?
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

    nonisolated static func shouldRemainVisible(forActivatedBundleID bundleID: String?, ownBundleID: String?) -> Bool {
        guard let bundleID else { return false }
        if bundleID == systemSettingsBundleID { return true }
        if let ownBundleID, bundleID == ownBundleID { return true }
        return systemAuthBundleIDs.contains(bundleID)
    }

    nonisolated static func makeNativeFileURLDraggingItem(
        for appURL: URL,
        frame: NSRect,
        previewImage: NSImage? = nil
    ) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(frame, contents: previewImage)
        return item
    }

    init(
        planProvider: @escaping () -> PermissionCenterPlan,
        onRestartApp: @escaping () -> Void,
        onPermissionResolved: @escaping () -> Void = {},
        appBundleURLProvider: @escaping () -> URL = { Bundle.main.bundleURL },
        duplicateBundlesProvider: @escaping () -> [URL] = { InstallLocationGuard.currentAssessment().duplicateBundleURLs },
        onRevealDuplicates: @escaping ([URL]) -> Void = { InstallLocationGuard.revealDuplicateBundles($0) },
        onRevealAppInFinder: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) {
        self.planProvider = planProvider
        self.onRestartApp = onRestartApp
        self.onPermissionResolved = onPermissionResolved
        self.appBundleURLProvider = appBundleURLProvider
        self.duplicateBundlesProvider = duplicateBundlesProvider
        self.onRevealDuplicates = onRevealDuplicates
        self.onRevealAppInFinder = onRevealAppInFinder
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
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        reanchorWorkItems.forEach { $0.cancel() }
        reanchorWorkItems.removeAll()
        activeKind = kind
        lastAnchoredSettingsFrame = nil
        userManuallyMovedPanel = false
        isHiddenForUnrelatedApp = false
        didDropAppIntoSettings = false

        let state = planProvider().row(for: kind)?.state ?? .needsSettings
        let panel = self.panel ?? makePanel()
        render(kind: kind, state: state, in: panel)
        anchorPanelToSystemSettings(panel, force: true)
        panel.orderFrontRegardless()
        ensureWorkspaceObserver()
        startPolling()

        for delay in [0.35, 0.85] {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let panel = self.panel, !self.isHiddenForUnrelatedApp, !self.userManuallyMovedPanel else { return }
                    self.anchorPanelToSystemSettings(panel, force: false)
                }
            }
            reanchorWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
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
        if state == .ready { didDropAppIntoSettings = false }
        render(kind: kind, state: state, in: panel)
        if state == .ready {
            stopPolling()
            onPermissionResolved()
            autoCloseWorkItem?.cancel()
            let closeWork = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.displayedState == .ready else { return }
                    self.close()
                }
            }
            autoCloseWorkItem = closeWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: closeWork)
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
        if Self.shouldRemainVisible(forActivatedBundleID: bundleIdentifier, ownBundleID: ownBundleID) {
            isHiddenForUnrelatedApp = false
            if bundleIdentifier == Self.systemSettingsBundleID {
                anchorPanelToSystemSettings(panel, force: false)
            }
            panel.orderFrontRegardless()
            if displayedState != .ready { startPolling() }
            refreshIfVisible()
        } else {
            isHiddenForUnrelatedApp = true
            stopPolling()
            panel.orderOut(nil)
        }
    }

    func noteAppDroppedIntoSettings() {
        guard let kind = activeKind, let panel else { return }
        let state = planProvider().row(for: kind)?.state ?? .needsSettings
        if state == .ready {
            refreshIfVisible()
            return
        }
        guard !didDropAppIntoSettings else { return }
        didDropAppIntoSettings = true
        render(kind: kind, state: state, in: panel)
    }

    func close() {
        stopPolling()
        pendingRequestKind = nil
        pendingRequestTimeoutWorkItem?.cancel()
        pendingRequestTimeoutWorkItem = nil
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        reanchorWorkItems.forEach { $0.cancel() }
        reanchorWorkItems.removeAll()
        didDropAppIntoSettings = false
        removeWorkspaceObserver()
        panel?.close()
    }

    deinit {
        pollTimer?.invalidate()
        pendingRequestTimeoutWorkItem?.cancel()
        autoCloseWorkItem?.cancel()
        reanchorWorkItems.forEach { $0.cancel() }
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    func windowDidMove(_ notification: Notification) {
        if !isProgrammaticallyPositioning { userManuallyMovedPanel = true }
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        removeWorkspaceObserver()
        panel = nil; activeKind = nil; displayedState = nil
        lastAnchoredSettingsFrame = nil; userManuallyMovedPanel = false; isHiddenForUnrelatedApp = false; didDropAppIntoSettings = false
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
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshIfVisible() }
        }
    }

    private func stopPolling() { pollTimer?.invalidate(); pollTimer = nil }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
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
            let screen = NSScreen.screens.first { $0.frame.intersects(settingsFrame) } ?? NSScreen.main ?? NSScreen.screens.first
            let target: NSPoint
            if let visible = screen?.visibleFrame {
                target = Self.preferredDockedOrigin(for: settingsFrame, panelSize: panelSize, within: visible)
            } else {
                target = NSPoint(x: settingsFrame.maxX + 12, y: settingsFrame.maxY - panelSize.height - 96)
            }
            setPanelOriginProgrammatically(panel, origin: target)
            return
        }
        guard force, let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        setPanelOriginProgrammatically(panel, origin: NSPoint(x: visible.midX - panelSize.width / 2 + 80, y: visible.minY + max(96, visible.height * 0.22)))
    }

    private func setPanelOriginProgrammatically(_ panel: NSPanel, origin: NSPoint) {
        isProgrammaticallyPositioning = true; panel.setFrameOrigin(origin); isProgrammaticallyPositioning = false
    }

    nonisolated static func preferredDockedOrigin(for settingsFrame: NSRect, panelSize: NSSize, within visible: NSRect) -> NSPoint {
        let gap: CGFloat = 12
        let margin: CGFloat = 12
        let preferredY = settingsFrame.maxY - panelSize.height - 96
        let rightX = settingsFrame.maxX + gap
        if rightX + panelSize.width <= visible.maxX - margin {
            return clampOrigin(NSPoint(x: rightX, y: preferredY), size: panelSize, within: visible)
        }
        let leftX = settingsFrame.minX - panelSize.width - gap
        if leftX >= visible.minX + margin {
            return clampOrigin(NSPoint(x: leftX, y: preferredY), size: panelSize, within: visible)
        }
        let fallback = NSPoint(x: settingsFrame.maxX - panelSize.width - 20, y: settingsFrame.minY + 48)
        return clampOrigin(fallback, size: panelSize, within: visible)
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
        let postDropHint: String? = (didDropAppIntoSettings && state != .ready && state != .restartRequired)
            ? AppLocalization.format(
                "permission_drag_guide.post_drop_hint",
                defaultValue: "Added! Scroll down to “%@” in the list and turn its switch ON.",
                appName
            )
            : nil
        let view = PermissionDragGuideCardView(
            prompt: Self.promptText(for: kind, state: state, appName: appName),
            postDropHint: postDropHint,
            staleToggleHint: Self.staleToggleHintText(for: state, appName: appName),
            duplicateWarning: duplicateWarning,
            state: state,
            appURL: bundleURL,
            appName: appName,
            appIcon: iconImage,
            onDragEnded: { [weak self] acceptedDrop in
                Task { @MainActor [weak self] in
                    if acceptedDrop {
                        self?.noteAppDroppedIntoSettings()
                    }
                    self?.refreshIfVisible()
                    for delay in [0.4, 1.0, 2.0] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            self?.refreshIfVisible()
                        }
                    }
                }
            },
            onRevealInFinder: { [weak self] in self?.onRevealAppInFinder(bundleURL) },
            onRestart: { [weak self] in self?.onRestartApp() },
            onRevealDuplicates: { [weak self] in self?.onRevealDuplicates(duplicates) },
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        panel.contentView = host
        let fitting = host.fittingSize
        var frame = panel.frame
        frame.size = NSSize(width: 320, height: max(116, fitting.height))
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
}

/// Native AppKit drag chip that writes `NSURL` directly to `NSPasteboard`
/// (identical to dragging `/Applications/DoraZoom.app` from Finder) with zero
/// bundle copying and zero conflict with the floating panel's window dragging.
private struct NativeAppDragChipView: NSViewRepresentable {
    let appURL: URL
    let appName: String
    let appIcon: NSImage
    let onDragEnded: (Bool) -> Void

    func makeNSView(context: Context) -> NativeAppDragSourceView {
        let view = NativeAppDragSourceView(appURL: appURL, appName: appName, appIcon: appIcon, onDragEnded: onDragEnded)
        return view
    }

    func updateNSView(_ nsView: NativeAppDragSourceView, context: Context) {
        nsView.configure(appURL: appURL, appName: appName, appIcon: appIcon, onDragEnded: onDragEnded)
    }
}

private final class NativeAppDragSourceView: NSView, NSDraggingSource {
    private var appURL: URL
    private var appName: String
    private var appIcon: NSImage
    private var onDragEnded: (Bool) -> Void
    private var mouseDownLocation: NSPoint?
    private var didStartDrag = false
    private var didPushClosedHand = false
    private var isHovered = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    init(appURL: URL, appName: String, appIcon: NSImage, onDragEnded: @escaping (Bool) -> Void) {
        self.appURL = appURL
        self.appName = appName
        self.appIcon = appIcon
        self.onDragEnded = onDragEnded
        super.init(frame: NSRect(x: 0, y: 0, width: 288, height: 46))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(appURL: URL, appName: String, appIcon: NSImage, onDragEnded: @escaping (Bool) -> Void) {
        self.appURL = appURL
        self.appName = appName
        self.appIcon = appIcon
        self.onDragEnded = onDragEnded
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, didPushClosedHand {
            NSCursor.pop()
            didPushClosedHand = false
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        if !didPushClosedHand {
            NSCursor.closedHand.push()
            didPushClosedHand = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
        didStartDrag = false
        if didPushClosedHand {
            NSCursor.pop()
            didPushClosedHand = false
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }
        didStartDrag = true

        let preview = renderSnapshotImage()
        let draggingItem = PermissionDragGuidePanelController.makeNativeFileURLDraggingItem(
            for: appURL,
            frame: bounds,
            previewImage: preview
        )
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownLocation = nil
        didStartDrag = false
        if didPushClosedHand {
            NSCursor.pop()
            didPushClosedHand = false
        }
        onDragEnded(!operation.isEmpty)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        let fillAlpha: CGFloat = isHovered ? 0.10 : 0.06
        NSColor.labelColor.withAlphaComponent(fillAlpha).setFill()
        path.fill()

        let strokeColor = isHovered ? NSColor.controlAccentColor.withAlphaComponent(0.65) : NSColor.separatorColor.withAlphaComponent(0.55)
        strokeColor.setStroke()
        path.lineWidth = isHovered ? 1.25 : 0.75
        path.stroke()

        let iconRect = NSRect(x: 12, y: (bounds.height - 26) / 2, width: 26, height: 26)
        appIcon.draw(in: iconRect)

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let title = NSString(string: appName)
        let titleSize = title.size(withAttributes: titleAttrs)
        title.draw(
            in: NSRect(x: 46, y: (bounds.height - titleSize.height) / 2, width: bounds.width - 84, height: titleSize.height),
            withAttributes: titleAttrs
        )

        if let grip = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [.tertiaryLabelColor]))) {
            let gripSize = grip.size
            let gripRect = NSRect(x: bounds.width - gripSize.width - 14, y: (bounds.height - gripSize.height) / 2, width: gripSize.width, height: gripSize.height)
            grip.draw(in: gripRect)
        }
    }

    private func renderSnapshotImage() -> NSImage {
        let size = bounds.size
        return NSImage(size: size, flipped: true) { [weak self] rect in
            self?.draw(rect)
            return true
        }
    }
}

private struct PermissionDragGuideCardView: View {
    let prompt: String
    let postDropHint: String?
    let staleToggleHint: String?
    let duplicateWarning: String?
    let state: PermissionCenterRowState
    let appURL: URL
    let appName: String
    let appIcon: NSImage
    let onDragEnded: (Bool) -> Void
    let onRevealInFinder: () -> Void
    let onRestart: () -> Void
    let onRevealDuplicates: () -> Void
    let onClose: () -> Void

    private var iconSpec: (name: String, color: Color) {
        switch state {
        case .ready: ("checkmark.circle.fill", .green)
        case .restartRequired: ("arrow.clockwise.circle.fill", .blue)
        case .notRequested, .optionalNotRequested, .needsSettings: ("hand.draw.fill", .blue)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: iconSpec.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(iconSpec.color)
                    .frame(width: 20, height: 20)
                Text(prompt)
                    .font(.system(size: 13, weight: .medium))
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
            } else if state != .ready {
                if let postDropHint {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.blue)
                        Text(postDropHint)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor.opacity(0.35), lineWidth: 0.75))
                }

                NativeAppDragChipView(
                    appURL: appURL,
                    appName: appName,
                    appIcon: appIcon,
                    onDragEnded: onDragEnded
                )
                .frame(height: 46)

                HStack(spacing: 8) {
                    Button(
                        AppLocalization.string("recording.editor.action.reveal_in_finder", defaultValue: "Show in Finder"),
                        action: onRevealInFinder
                    )
                    .controlSize(.small)

                    if state == .needsSettings {
                        Button(
                            AppLocalization.string("permission_center.action.restart_app", defaultValue: "Restart DoraZoom"),
                            action: onRestart
                        )
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }

                if let staleToggleHint {
                    Text(staleToggleHint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let duplicateWarning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(duplicateWarning)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(
                            AppLocalization.string("install_guard.reveal_duplicates", defaultValue: "Show Older Copies in Finder"),
                            action: onRevealDuplicates
                        )
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 12))
        .frame(width: 320)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5))
    }
}
