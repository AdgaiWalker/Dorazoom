import AppKit

final class SnipWindow: NSWindow {
    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        // Type-level invariant: selection overlays must never appear in captures.
        self.sharingType = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class CrosshairCursorLease {
    private weak var window: NSWindow?
    private var active = false
    private var pushCount = 0
    let pointerResource: PointerResource

    init(window: NSWindow, purpose: PointerPurpose) {
        self.window = window; self.pointerResource = PointerResourceCatalog.resource(for: purpose)
    }

    func activate() {
        active = true; pushIfActive()
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if self?.active == true, self?.window != nil { NSCursor.crosshair.set() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in MainActor.assumeIsolated { self?.pushIfActive() } }
    }

    func invalidate() {
        active = false
        while pushCount > 0 { NSCursor.pop(); pushCount -= 1 }
    }

    private func pushIfActive() {
        guard active, window != nil else { return }
        NSCursor.crosshair.push(); pushCount += 1; NSCursor.crosshair.set()
    }
}

@MainActor
final class SnipSelectionView: NSView {
    private let image: CGImage
    private let borderColor: NSColor
    var onComplete: ((CGRect?) -> Void)?
    private var selectionLifecycle = RegionSelectionLifecycle.active()

    init(frame frameRect: CGRect, image: CGImage, borderColor: NSColor = .white) {
        self.image = image; self.borderColor = borderColor; super.init(frame: frameRect)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { NSCursor.crosshair.set() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .cursorUpdate, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawImage(in: ctx)
        ctx.setFillColor(NSColor(white: 0, alpha: 0.45).cgColor); ctx.fill(bounds)
        let r = selectionLifecycle.currentSelection
        guard r.width > 0, r.height > 0 else { return }
        ctx.saveGState(); ctx.clip(to: r); drawImage(in: ctx); ctx.restoreGState()
        ctx.setStrokeColor(borderColor.cgColor); ctx.setLineWidth(1); ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        if let fb = selectionLifecycle.currentFeedback {
            NSColor(white: 0, alpha: 0.72).setFill(); NSBezierPath(roundedRect: fb.frame, xRadius: 4, yRadius: 4).fill()
            NSString(string: fb.text).draw(in: fb.frame.insetBy(dx: 8, dy: 3), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
            ])
        }
    }

    private func drawImage(in ctx: CGContext) {
        ctx.saveGState(); ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: bounds); ctx.restoreGState()
    }

    override func mouseDown(with event: NSEvent) { selectionLifecycle.beginSelection(at: convert(event.locationInWindow, from: nil)); needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        selectionLifecycle.updateSelection(to: convert(event.locationInWindow, from: nil), scale: window?.backingScaleFactor ?? 1, container: bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { onComplete?(selectionLifecycle.finish()) }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onComplete?(selectionLifecycle.cancel()) } }

    func renderForTesting(selection: CGRect) -> NSBitmapImageRep? {
        selectionLifecycle.beginSelection(at: selection.origin)
        selectionLifecycle.updateSelection(to: CGPoint(x: selection.maxX, y: selection.maxY), scale: window?.backingScaleFactor ?? 1, container: bounds)
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep); return rep
    }
}

enum SnipAction {
    case copyImage, saveImage, recognizeText
    var pointerPurpose: PointerPurpose { self == .recognizeText ? .ocr : .screenshot }
}

@MainActor
final class SnipController {
    private let captureService: ScreenCaptureService
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?
    private let screenRecordingPermissionArbiter: PermissionFlowArbiter
    private let windowCaptureService: WindowCaptureService
    private let onPasteboardOutput: ((SnipPasteboardOutput) -> Void)?
    private let onSnipCaptured: ((_ image: CGImage, _ action: SnipAction, _ targetProcessID: pid_t?) -> Void)?

    private var window: NSWindow?
    private var capturedFrame: CapturedFrame?
    private var action: SnipAction = .copyImage
    private var onFinished: (() -> Void)?
    private var cursorLease: CrosshairCursorLease?
    private var previousRegionMemory = PreviousRegionSnipMemory()
    private var windowTargetSelectionController: WindowTargetSelectionController?
    private let backgroundWindowStasher = BackgroundWindowStasher()

    init(captureService: ScreenCaptureService, displayManager: DisplayManager, permissionService: PermissionService,
         settingsStore: SettingsStore, fileAccess: FileAccessService = FileAccessService(),
         permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
         screenRecordingPermissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter(),
         windowCaptureService: WindowCaptureService,
         onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil,
         onSnipCaptured: ((_ image: CGImage, _ action: SnipAction, _ targetProcessID: pid_t?) -> Void)? = nil) {
        self.captureService = captureService; self.displayManager = displayManager; self.permissionService = permissionService
        self.settingsStore = settingsStore; self.fileAccess = fileAccess
        self.permissionRelaunchCoordinator = permissionRelaunchCoordinator
        self.screenRecordingPermissionArbiter = screenRecordingPermissionArbiter
        self.windowCaptureService = windowCaptureService; self.onPasteboardOutput = onPasteboardOutput
        self.onSnipCaptured = onSnipCaptured
    }

    func begin(action: SnipAction, frame providedFrame: CapturedFrame? = nil, onFinished: @escaping () -> Void) {
        self.action = action; self.onFinished = onFinished
        if let providedFrame { show(frame: providedFrame); return }
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator, permissionArbiter: screenRecordingPermissionArbiter) else { finish(); return }
        guard let display = displayManager.activeDisplay() else { AppPresentation.beep(); finish(); return }
        Task { @MainActor in
            do { self.show(frame: try await captureService.captureDisplay(display)) }
            catch { AppPresentation.beep(); self.finish() }
        }
    }

    func beginPreviousRegion(onFinished: @escaping () -> Void) {
        let displays = displayManager.displays()
        guard case .reuse(let plan) = previousRegionMemory.plan(for: displays.map(PreviousRegionDisplay.init)),
              let display = displays.first(where: { $0.id == plan.displayID }) else {
            begin(action: .copyImage, onFinished: onFinished); return
        }
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator, permissionArbiter: screenRecordingPermissionArbiter) else { onFinished(); return }
        action = .copyImage; self.onFinished = onFinished
        Task { @MainActor in
            do {
                let frame = try await captureService.captureDisplay(display)
                if let cropped = frame.image.cropping(to: plan.pixelRect) {
                    let displayBounds = CGDisplayBounds(display.id)
                    let scale = max(1, display.scaleFactor)
                    let centerInQuartz = CGPoint(
                        x: displayBounds.minX + plan.pixelRect.midX / scale,
                        y: displayBounds.minY + plan.pixelRect.midY / scale
                    )
                    let targetPID = PersonalContextStore.externalScene(atScreenCapturePoint: centerInQuartz)?.pid
                    self.executeExport(image: cropped, operations: PreviousRegionSnipMemory.exportOperations, targetProcessID: targetPID)
                }
                self.finish()
            } catch { AppPresentation.beep(); self.finish() }
        }
    }

    func beginWindowAtPointer(onFinished: @escaping () -> Void) {
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator, permissionArbiter: screenRecordingPermissionArbiter) else { onFinished(); return }
        action = .copyImage; self.onFinished = onFinished
        let includeShadow = settingsStore.load().includeWindowShadow
        Task { @MainActor in
            do {
                let candidates = try await windowCaptureService.candidatesFrontToBack()
                guard !candidates.isEmpty else { AppPresentation.beep(); finishWindowSnip(.cancelled); return }
                let sel = WindowTargetSelectionController(
                    candidatesFrontToBack: candidates, ownProcessID: ProcessInfo.processInfo.processIdentifier,
                    includeShadow: includeShadow, displayFrames: displayManager.displays().map(\.frame),
                    pointerProvider: { [windowCaptureService] in windowCaptureService.pointerLocation() },
                    onSelected: { [weak self] in self?.captureSelectedWindow($0) },
                    onCancelled: { [weak self] in self?.finishWindowSnip(.cancelled) }
                )
                windowTargetSelectionController = sel; sel.present()
            } catch { AppPresentation.beep(); finishWindowSnip(.failed) }
        }
    }

    private func captureSelectedWindow(_ plan: WindowSnipRequestPlan) {
        windowTargetSelectionController = nil
        Task { @MainActor in
            do {
                let img = try await windowCaptureService.capture(plan)
                let targetPID: pid_t? = plan.ownerProcessID > 0 ? plan.ownerProcessID : nil
                executeExport(image: img, operations: plan.outputOperations, targetProcessID: targetPID)
                finishWindowSnip(.copied)
            } catch WindowCaptureError.windowDisappeared { finishWindowSnip(.windowDisappeared) }
            catch { AppPresentation.beep(); finishWindowSnip(.failed) }
        }
    }

    private func finishWindowSnip(_: WindowSnipCaptureResult) { windowTargetSelectionController = nil; finish() }

    private func show(frame: CapturedFrame) {
        capturedFrame = frame
        let w = SnipWindow(contentRect: frame.display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.backgroundColor = .clear; w.isOpaque = false; w.isReleasedWhenClosed = false
        let view = SnipSelectionView(frame: CGRect(origin: .zero, size: frame.display.frame.size), image: frame.image)
        view.onComplete = { [weak self] in self?.handleSelection($0) }
        backgroundWindowStasher.stashIfInactive(excluding: w)
        w.contentView = view; AppPresentation.presentWindow(w, activate: true, firstResponder: view)
        let lease = CrosshairCursorLease(window: w, purpose: action.pointerPurpose); lease.activate()
        cursorLease = lease; window = w
    }

    private func handleSelection(_ rect: CGRect?) {
        let frame = capturedFrame
        cursorLease?.invalidate(); cursorLease = nil; window?.orderOut(nil); window = nil
        guard let rect, let frame else { previousRegionMemory.selectionCancelled(); finish(); return }
        let px = MultiDisplayTargetingPolicy.pixelRect(forLocalTopLeftSelection: rect, in: frame.display)
        guard let cropped = frame.image.cropping(to: px) else { finish(); return }
        let settings = settingsStore.load()
        let displays = displayManager.displays().map(PreviousRegionDisplay.init)
        if displays.contains(where: { $0.id == frame.display.id }) {
            previousRegionMemory.remember(selection: rect, displayID: frame.display.id, displays: displays)
        }
        let displayBounds = CGDisplayBounds(frame.display.id)
        let centerInQuartz = CGPoint(x: displayBounds.minX + rect.midX, y: displayBounds.minY + rect.midY)
        let targetPID = PersonalContextStore.externalScene(atScreenCapturePoint: centerInQuartz)?.pid
        executeExport(image: cropped, operations: SnipExportPlan.operations(for: action, settings: settings), targetProcessID: targetPID)
        finish()
    }

    private func executeExport(
        image: CGImage,
        operations: [SnipExportOperation],
        targetProcessID: pid_t? = nil
    ) {
        let isPureSaveDialog = operations.contains(.savePanel)
            && !operations.contains(.pasteboardImage)
            && !operations.contains(.directoryFile)
        if isPureSaveDialog {
            ImageExporter.makeSnipExecutor(
                settings: settingsStore.load(),
                fileAccess: fileAccess,
                presentSavePanel: { [weak self, action = self.action] img in
                    if ImageExporter.presentSavePanel(for: img) != nil {
                        self?.onSnipCaptured?(img, action, targetProcessID)
                    }
                }
            ).execute(image: image, operations: operations, onPasteboardOutput: { [onPasteboardOutput] in onPasteboardOutput?($0) })
            return
        }
        onSnipCaptured?(image, action, targetProcessID)
        ImageExporter.makeSnipExecutor(settings: settingsStore.load(), fileAccess: fileAccess)
            .execute(image: image, operations: operations, onPasteboardOutput: { [onPasteboardOutput] in onPasteboardOutput?($0) })
    }

    private func finish() {
        capturedFrame = nil
        backgroundWindowStasher.restore()
        let cb = onFinished
        onFinished = nil
        cb?()
    }
}
