import AppKit

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class OverlayWindowController {
    private var window: NSWindow?
    private weak var canvasView: ZoomCanvasView?
    private var viewportController: ZoomViewportController?
    private var annotationController: AnnotationController?
    private var zoomDriver: DisplaySynchronizedZoomDriver?
    private let actionBarController = OverlayActionBarController()
    private var previousFrontmostApp: NSRunningApplication?
    private var stashedBackgroundWindows: [NSWindow] = []
    private var suppressPreviousAppRestore = false

    func show(
        frame capturedFrame: CapturedFrame,
        viewportController: ZoomViewportController,
        annotationController: AnnotationController,
        smoothImage: Bool,
        settingsStore: SettingsStore = UserDefaultsSettingsStore(),
        fileAccess: FileAccessService = FileAccessService(),
        excludeFromScreenCapture: Bool = false,
        commandSink: @escaping (AppCommand) -> Void,
        onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil
    ) {
        close()

        let window = OverlayWindow(
            contentRect: capturedFrame.display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = .black
        window.isOpaque = true
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        if excludeFromScreenCapture {
            // Live zoom captures the screen live and displays it in this overlay.
            // Marking the window as non-shareable keeps ScreenCaptureKit from
            // capturing the overlay back into itself, which would otherwise feed
            // the magnified output into the next frame and zoom in infinitely.
            window.sharingType = .none
        } else {
            // Static zoom and draw-only overlays must be visible to the recorder
            // so annotations made during screen recording are captured.
            window.sharingType = .readOnly
        }

        let canvasView = ZoomCanvasView(
            frame: CGRect(origin: .zero, size: capturedFrame.display.frame.size),
            capturedFrame: capturedFrame,
            viewportController: viewportController,
            annotationController: annotationController,
            smoothImage: smoothImage,
            settingsStore: settingsStore,
            fileAccess: fileAccess,
            commandSink: commandSink,
            onPasteboardOutput: onPasteboardOutput
        )
        window.contentView = canvasView
        stashBackgroundWindowsIfInactive(excluding: window)
        window.makeKeyAndOrderFront(nil)
        // Activate the app so NSCursor.hide() takes effect immediately; as a
        // menu-bar accessory the app is otherwise inactive and the hidden cursor
        // would stay visible until the first click or mouse move.
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(canvasView)
        self.canvasView = canvasView
        self.window = window
        self.viewportController = viewportController
        self.annotationController = annotationController
        canvasView.onStrokeActivityChanged = { [weak self] active in
            self?.actionBarController.setTemporarilyHidden(active)
        }
        actionBarController.show(
            on: capturedFrame.display.frame,
            initialTool: annotationController.currentTool,
            initialColor: annotationController.currentStyle.color,
            onAction: { [weak self] action in
                guard let self else { return }
                switch action {
                case .selectTool(let tool):
                    commandSink(.setTool(tool))
                    self.syncActionBarState()
                case .toggleText:
                    commandSink(.toggleTyping(rightAligned: false))
                    self.syncActionBarState()
                case .selectColor(let color):
                    commandSink(.setColor(color))
                    self.syncActionBarState()
                case .copyToAI:
                    self.canvasView?.triggerCopyToAIAndExit()
                case .shareLink:
                    commandSink(.shareLink)
                case .autoRedactSecrets:
                    commandSink(.autoRedactSecrets)
                case .undo:
                    commandSink(.undo)
                case .exit:
                    commandSink(.exit)
                }
            },
            onHoverChanged: { [weak self] hovering in
                self?.canvasView?.setExternalHUDHovered(hovering)
            }
        )
    }

    /// Drives the viewport's telescope zoom animation, redrawing each step, and
    /// invokes `completion` once the target zoom is reached.
    func runZoomAnimation(completion: (() -> Void)? = nil) {
        zoomDriver?.stop()
        zoomDriver = nil

        guard let viewportController, viewportController.isAnimatingZoom, let canvasView else {
            completion?()
            return
        }

        let clock = ViewDisplaySynchronizedMotionClock(view: canvasView)
        let driver = DisplaySynchronizedZoomDriver(
            viewportController: viewportController,
            clock: clock,
            redraw: { [weak canvasView] in canvasView?.needsDisplay = true }
        )
        zoomDriver = driver
        driver.start(completion: completion)
    }

    func updateInteractionMode(_ mode: AppMode) {
        canvasView?.interactionMode = mode
        actionBarController.setTemporarilyHidden(mode == .typing)
        syncActionBarState(isTyping: mode == .typing)
        requestRedraw()
    }

    /// Pushes a freshly captured zero-copy live surface to the canvas during live zoom.
    func updateLiveFrame(_ frame: LiveVideoFrame) {
        canvasView?.updateLiveFrame(frame)
    }

    /// Pushes a freshly captured live CGImage (used by tests or fallback paths).
    func updateLiveImage(_ image: CGImage) {
        canvasView?.updateLiveImage(image)
    }

    /// Toggles drawing mode on the overlay (used by the draw hotkey while live
    /// zoomed): arms drawing if idle, or leaves it if already drawing.
    func toggleDrawingMode() {
        canvasView?.toggleDrawingMode()
    }
    /// Begins a region snip on the current viewport (used when the snip hotkey is
    /// pressed while already zoomed). `onFinished` is called when it ends.
    func beginRegionSnip(
        action: SnipAction,
        onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil,
        onFinished: @escaping () -> Void
    ) {
        guard let canvasView else {
            onFinished()
            return
        }
        actionBarController.setTemporarilyHidden(true)
        canvasView.beginRegionSnip(
            action: action,
            onPasteboardOutput: onPasteboardOutput,
            onFinished: { [weak self] in
                self?.actionBarController.setTemporarilyHidden(false)
                onFinished()
            }
        )
    }
    /// The overlay's window number, used to exclude it from live screen capture
    /// so the magnified overlay is never captured back into itself.
    var overlayWindowNumber: Int? { window?.windowNumber }

    /// Renders the overlay exactly as ZoomIt shows it so the recorder can encode
    /// zoom/drawing even when ScreenCaptureKit omits our own windows.
    func captureFrameForRecording(sourceRect: CGRect?) -> CGImage? {
        canvasView?.captureRecordingImage(sourceRect: sourceRect)
    }

    func captureImageForSecretScan() -> (image: CGImage, viewportSize: CGSize, mapViewRectToContent: (CGRect) -> CGRect)? {
        canvasView?.captureImageForSecretScan()
    }

    func captureImageForShare() -> CGImage? {
        canvasView?.captureShareImage()
    }

    func requestRedraw() {
        syncActionBarState()
        canvasView?.needsDisplay = true
    }

    private func syncActionBarState(isTyping: Bool? = nil) {
        guard let annotationController else { return }
        actionBarController.syncState(
            tool: annotationController.currentTool,
            color: annotationController.currentStyle.color,
            isTyping: isTyping ?? (canvasView?.interactionMode == .typing)
        )
    }

    func prepareForPresentedWindow() {
        suppressPreviousAppRestore = true
        actionBarController.close()
        guard let window else { return }
        canvasView?.prepareForClose()
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
    }

    func close() {
        zoomDriver?.stop()
        zoomDriver = nil
        actionBarController.close()

        guard let window else {
            restorePreviousAppAndBackgroundWindows()
            return
        }

        canvasView?.prepareForClose()
        window.orderOut(nil)
        canvasView = nil
        viewportController = nil
        annotationController = nil
        self.window = nil

        restorePreviousAppAndBackgroundWindows()

        // Defer the final close so the window and its content view are not
        // deallocated while still unwinding the key event that triggered exit.
        DispatchQueue.main.async {
            window.close()
        }
    }

    private func stashBackgroundWindowsIfInactive(excluding overlay: NSWindow) {
        suppressPreviousAppRestore = false
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            previousFrontmostApp = nil
            stashedBackgroundWindows = []
            return
        }
        previousFrontmostApp = front
        let background = NSApp.windows.filter { $0 !== overlay && $0.isVisible && $0.level == .normal }
        stashedBackgroundWindows = background
        for win in background { win.orderOut(nil) }
    }

    private func restorePreviousAppAndBackgroundWindows() {
        let windows = stashedBackgroundWindows
        stashedBackgroundWindows = []
        let prevApp = previousFrontmostApp
        previousFrontmostApp = nil
        let suppress = suppressPreviousAppRestore
        suppressPreviousAppRestore = false
        for win in windows { win.orderBack(nil) }
        if !suppress {
            prevApp?.activate()
        }
    }
}
