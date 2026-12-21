import AppKit
import CoreGraphics
import QuartzCore

/// Dedicated CALayer delegate for rendering vector annotations and region
/// selection overlays without touching the 5K/6K backdrop layer or cursor layer.
@MainActor
private final class CanvasLayerDelegate: NSObject, CALayerDelegate {
    private let drawHandler: @MainActor (CGContext) -> Void

    init(drawHandler: @escaping @MainActor (CGContext) -> Void) {
        self.drawHandler = drawHandler
        super.init()
    }

    nonisolated func draw(_ layer: CALayer, in ctx: CGContext) {
        nonisolated(unsafe) let unsafeCtx = ctx
        MainActor.assumeIsolated {
            drawHandler(unsafeCtx)
        }
    }
}

@MainActor
final class ZoomCanvasView: NSView {
    private var capturedFrame: CapturedFrame
    private var liveVideoFrame: LiveVideoFrame?
    private let viewportController: ZoomViewportController
    private let annotationController: AnnotationController
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let commandSink: (AppCommand) -> Void

    // 3-layer hardware-composited scene graph:
    // 1. backdropLayer: zero-copy IOSurface / CGImage + hardware contentsRect zoom
    // 2. annotationLayer: vector annotations + typing caret + region selection
    // 3. cursorLayer: tiny pointer indicator updated via O(1) position moves
    private let backdropLayer = CALayer()
    private let annotationLayer = CALayer()
    private let cursorLayer = CALayer()
    private var annotationLayerDelegate: CanvasLayerDelegate?
    private var cursorLayerDelegate: CanvasLayerDelegate?
    private var lastCursorVisualKey: String = ""
    private var lastSourceRect: CGRect = .null

    private var accessibilityEnvironment: FeedbackPresentationEnvironment
    nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?
    private var hiddenCursorToken: UUID?

    private var trackingArea: NSTrackingArea?
    private var latestCursorLocation: CGPoint?
    private var postTypingCursorAnchorOffset: CGPoint?
    private var pointerViewPoint: CGPoint = .zero
    private var isStroking = false
    private var activeStrokeTool: AnnotationTool?
    private var liveZoomClickThrough = false
    private var annotationLayerHasContent = false
    private var liveMouseMonitor: Any?
    private var drawingRightClickMonitor: Any?
    private var drawingGlobalRightClickMonitor: Any?
    private var isSelectingRegion = false
    private var regionAnchor: CGPoint?
    private var regionRect: CGRect = .zero
    private var regionAction: SnipAction = .copyImage
    private var onRegionSnipFinished: (() -> Void)?
    private var onRegionPasteboardOutput: ((SnipPasteboardOutput) -> Void)?
    private var regionCursorLease: CrosshairCursorLease?
    private lazy var textEditingSession = CanvasTextEditingSession(
        onTextChange: { [weak self] text in self?.annotationController.replaceTypingText(text); self?.markAnnotationsDirty() },
        onExitRequested: { [weak self] in self?.commandSink(.toggleTyping(rightAligned: false)) },
        onFontSizeAdjustment: { [weak self] adj in
            guard let self else { return }
            self.commandSink(adj == .increase ? .increaseFontSize : .decreaseFontSize)
            self.updateTextEditingFont()
            self.markAnnotationsDirty()
        }
    )

    var onPasteboardOutput: ((SnipPasteboardOutput) -> Void)?
    var onStrokeActivityChanged: ((Bool) -> Void)?
    var onContextArtifactCaptured: (@MainActor @Sendable (_ cleanImage: CGImage, _ viewportAnnotations: [Annotation], _ viewportSize: CGSize, _ tool: AnnotationTool, _ color: AnnotationColor, _ intent: String, _ artifactRef: String?) -> Void)?
    var onRegionSnipCaptured: ((_ image: CGImage, _ action: SnipAction, _ targetProcessID: pid_t?) -> Void)?
    private(set) var didEmitContextInSession = false
    var isDrawingMode = false
    private var isExternalHUDHovered = false
    private let smoothImage: Bool
    var interactionMode: AppMode = .staticZoom {
        didSet {
            if oldValue == .typing && interactionMode != .typing {
                endTextEditingSession()
                anchorCursorAfterTyping()
            }
            switch interactionMode {
            case .typing:
                let wasDrawing = isDrawingMode
                exitDrawingMode(restoreCursor: false)
                if !wasDrawing, let window {
                    pointerViewPoint = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                }
                annotationController.setInsertionPoint(contentPoint(forViewPoint: pointerViewPoint))
            case .drawOnly:
                enterDrawingMode()
            default: break
            }
            updateLiveZoomInteractivity()
            if oldValue != .typing && interactionMode == .typing { beginTextEditingSession() }
            syncAllLayers(annotationsDirty: true)
        }
    }

    init(frame frameRect: CGRect, capturedFrame: CapturedFrame, viewportController: ZoomViewportController,
         annotationController: AnnotationController, smoothImage: Bool,
         settingsStore: SettingsStore = UserDefaultsSettingsStore(), fileAccess: FileAccessService = FileAccessService(),
         commandSink: @escaping (AppCommand) -> Void, onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil) {
        self.capturedFrame = capturedFrame; self.viewportController = viewportController
        self.annotationController = annotationController; self.smoothImage = smoothImage
        self.settingsStore = settingsStore; self.fileAccess = fileAccess
        self.commandSink = commandSink; self.onPasteboardOutput = onPasteboardOutput
        self.accessibilityEnvironment = Self.readAccessibilityEnvironment()
        super.init(frame: frameRect)
        self.latestCursorLocation = NSEvent.mouseLocation
        self.pointerViewPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        wantsLayer = true
        setupSceneLayers()
        observeAccessibilityChanges()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let obs = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    /// Zero-copy live surface update: binds GPU `IOSurface` directly to
    /// `backdropLayer.contents` with zero `createCGImage` readback.
    func updateLiveFrame(_ frame: LiveVideoFrame) {
        liveVideoFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if annotationController.canvasBackground.renderFill == .none {
            backdropLayer.contents = frame.surface
        }
        CATransaction.commit()
    }

    /// Fallback CGImage update (used by unit tests or non-IOSurface sources).
    func updateLiveImage(_ image: CGImage) {
        liveVideoFrame = nil
        capturedFrame.image = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if annotationController.canvasBackground.renderFill == .none {
            backdropLayer.contents = image
        }
        CATransaction.commit()
    }

    func toggleDrawingMode() {
        isDrawingMode ? exitDrawingMode() : enterDrawingMode()
        syncAllLayers(annotationsDirty: false)
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        // Intercept external `needsDisplay = true` calls (zoom animation, undo,
        // canvas background switch) and route them to the hardware layer tree.
        syncAllLayers(annotationsDirty: true)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
        backdropLayer.frame = bounds
        annotationLayer.frame = bounds
        annotationLayer.contentsScale = scale
        cursorLayer.contentsScale = scale
        CATransaction.commit()
        syncAllLayers(annotationsDirty: true)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); trackingArea = area
    }

    // MARK: - 3-Layer Scene Graph

    private func setupSceneLayers() {
        guard let root = layer else { return }
        let scale = capturedFrame.display.scaleFactor

        // `ZoomCanvasView.isFlipped == true` means AppKit already sets
        // `root.isGeometryFlipped = true`. Because `CALayer.isGeometryFlipped`
        // is cumulative (XOR) down the layer tree, sublayers MUST keep
        // `isGeometryFlipped = false` so they inherit top-left flipped
        // geometry and top-left `CGContext` / `contentsRect` coordinates
        // instead of double-flipping back to bottom-left.
        backdropLayer.frame = bounds
        backdropLayer.isGeometryFlipped = false
        backdropLayer.contentsGravity = .resize
        backdropLayer.magnificationFilter = smoothImage ? .linear : .nearest
        backdropLayer.minificationFilter = smoothImage ? .linear : .nearest
        backdropLayer.backgroundColor = NSColor.black.cgColor
        backdropLayer.contents = capturedFrame.image

        let annDelegate = CanvasLayerDelegate { [weak self] ctx in
            self?.renderAnnotationLayer(in: ctx)
        }
        annotationLayerDelegate = annDelegate
        annotationLayer.frame = bounds
        annotationLayer.isGeometryFlipped = false
        annotationLayer.contentsScale = scale
        annotationLayer.delegate = annDelegate

        let curDelegate = CanvasLayerDelegate { [weak self] ctx in
            self?.renderCursorLayer(in: ctx)
        }
        cursorLayerDelegate = curDelegate
        cursorLayer.bounds = CGRect(x: 0, y: 0, width: 96, height: 96)
        cursorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        cursorLayer.isGeometryFlipped = false
        cursorLayer.contentsScale = scale
        cursorLayer.delegate = curDelegate

        root.addSublayer(backdropLayer)
        root.addSublayer(annotationLayer)
        root.addSublayer(cursorLayer)
        syncAllLayers(annotationsDirty: true)
    }

    private func syncAllLayers(annotationsDirty: Bool) {
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let viewportChanged = source != lastSourceRect
        lastSourceRect = source

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncBackdropLayer(source: source)
        syncCursorLayer(source: source)
        CATransaction.commit()

        let needsAnnotations = annotationController.hasVisibleContent
            || isSelectingRegion
            || (interactionMode == .typing && !textEditingSession.isActive)
        if annotationsDirty || (viewportChanged && (needsAnnotations || annotationLayerHasContent)) {
            annotationLayerHasContent = needsAnnotations
            annotationLayer.setNeedsDisplay()
        }
    }

    private func markAnnotationsDirty() {
        annotationLayerHasContent = annotationController.hasVisibleContent
            || isSelectingRegion
            || (interactionMode == .typing && !textEditingSession.isActive)
        annotationLayer.setNeedsDisplay()
    }

    private func syncBackdropLayer(source: CGRect) {
        switch annotationController.canvasBackground.renderFill {
        case .white:
            backdropLayer.contents = nil
            backdropLayer.backgroundColor = NSColor.white.cgColor
            backdropLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        case .black:
            backdropLayer.contents = nil
            backdropLayer.backgroundColor = NSColor.black.cgColor
            backdropLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        case .none:
            backdropLayer.backgroundColor = NSColor.black.cgColor
            let desiredContents: Any = liveVideoFrame?.surface ?? capturedFrame.image
            if (backdropLayer.contents as AnyObject?) !== (desiredContents as AnyObject) {
                backdropLayer.contents = desiredContents
            }
            let totalW = max(1, bounds.width > 0 ? bounds.width : capturedFrame.display.frame.width)
            let totalH = max(1, bounds.height > 0 ? bounds.height : capturedFrame.display.frame.height)
            let nx = min(max(source.minX / totalW, 0), 1)
            let ny = min(max(source.minY / totalH, 0), 1)
            let nw = min(max(source.width / totalW, 0), 1 - nx)
            let nh = min(max(source.height / totalH, 0), 1 - ny)
            backdropLayer.contentsRect = CGRect(x: nx, y: ny, width: nw, height: nh)
        }
    }

    private func syncCursorLayer(source: CGRect) {
        let visual = currentPointerVisual(source: source)
        if case .hidden = visual {
            cursorLayer.isHidden = true
            return
        }
        cursorLayer.isHidden = false
        cursorLayer.position = pointerViewPoint
        let zoomScale = source.width > 0 ? bounds.width / source.width : 1
        let key = "\(visual)-\(Int(round(zoomScale * 100)))"
        if key != lastCursorVisualKey {
            lastCursorVisualKey = key
            cursorLayer.setNeedsDisplay()
        }
    }

    private func currentPointerVisual(source: CGRect) -> OverlayPointerVisual {
        OverlayPointerPresentation.visual(
            interactionMode: interactionMode, isDrawingMode: isDrawingMode, isSelectingRegion: isSelectingRegion,
            activeStrokeTool: activeStrokeTool, currentTool: annotationController.currentTool,
            style: annotationController.currentStyle, canvas: annotationController.canvasBackground,
            environment: accessibilityEnvironment
        )
    }

    private func renderAnnotationLayer(in ctx: CGContext) {
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        ctx.saveGState()
        ctx.concatenate(viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds))
        annotationController.render(in: ctx, bounds: bounds, includesPrivacyPreview: true)
        if interactionMode == .typing && !textEditingSession.isActive, let caret = annotationController.typingCaret() {
            ctx.setStrokeColor(annotationController.currentStyle.color.nsColor.cgColor)
            ctx.setLineWidth(max(1, caret.height * 0.06)); ctx.setLineCap(.butt)
            ctx.move(to: caret.origin); ctx.addLine(to: CGPoint(x: caret.origin.x, y: caret.origin.y + caret.height))
            ctx.strokePath()
        }
        ctx.restoreGState()
        if isSelectingRegion { drawRegionSelection(in: ctx) }
    }

    private func renderCursorLayer(in ctx: CGContext) {
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let center = CGPoint(x: cursorLayer.bounds.midX, y: cursorLayer.bounds.midY)
        switch currentPointerVisual(source: source) {
        case .hidden: break
        case .magnifier: drawZoomPointerIndicator(in: ctx, at: center)
        case .penRing(let color, let diameter, let hc): drawPenRing(in: ctx, at: center, source: source, color: color, diameter: diameter, highContrast: hc)
        case .highlighterNib(let color, let width, let hc): drawHighlighterNib(in: ctx, at: center, source: source, color: color, width: width, highContrast: hc)
        case .toolCrosshair(let tool, let color, let hc): drawToolCrosshair(in: ctx, at: center, tool: tool, color: color, highContrast: hc)
        case .textCaret(let hc):
            ctx.saveGState(); ctx.setLineWidth(hc ? 3 : 2)
            ctx.setStrokeColor(hc ? NSColor.labelColor.cgColor : NSColor.white.cgColor)
            ctx.move(to: CGPoint(x: center.x, y: center.y - 9))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + 9)); ctx.strokePath(); ctx.restoreGState()
        }
    }

    // MARK: - Accessibility Cache

    private static func readAccessibilityEnvironment() -> FeedbackPresentationEnvironment {
        FeedbackPresentationEnvironment(
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    private func observeAccessibilityChanges() {
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.accessibilityEnvironment = Self.readAccessibilityEnvironment()
                self.lastCursorVisualKey = ""
                self.syncAllLayers(annotationsDirty: false)
            }
        }
    }

    // MARK: - Pointer & Keyboard

    override func mouseMoved(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        let pansViewport = !isDrawingMode && interactionMode != .typing && !isSelectingRegion
        if pansViewport { updateLatestCursorLocationFromMouse() }
        if interactionMode == .typing && !annotationController.isTypingLocked {
            annotationController.setInsertionPoint(contentPoint(for: event))
            textEditingSession.updateFrame(textEditingFrame())
            markAnnotationsDirty()
        }
        // In drawing/typing mode, moving the cursor only updates cursorLayer.position — O(1), zero redraw!
        if pansViewport {
            syncAllLayers(annotationsDirty: false)
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.position = pointerViewPoint
            CATransaction.commit()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.buttonNumber == 1 { rightMouseDown(with: event); return }
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if isSelectingRegion { regionAnchor = pointerViewPoint; regionRect = .zero; markAnnotationsDirty(); return }
        if interactionMode == .typing {
            if annotationController.isTypingLocked {
                endTextEditingSession(); annotationController.setInsertionPoint(contentPoint(for: event)); beginTextEditingSession()
            } else {
                annotationController.setInsertionPoint(contentPoint(for: event)); textEditingSession.updateFrame(textEditingFrame())
            }
            markAnnotationsDirty(); return
        }
        guard isDrawingMode else {
            if interactionMode != .liveZoom { enterDrawingMode(); syncAllLayers(annotationsDirty: false) }
            return
        }
        let tool = gestureTool(for: event) ?? annotationController.currentTool
        let pt = contentPoint(for: event)
        annotationController.setInsertionPoint(pt); annotationController.begin(at: pt, tool: tool)
        isStroking = true; activeStrokeTool = tool; onStrokeActivityChanged?(true); syncAllLayers(annotationsDirty: true)
    }

    override func mouseDragged(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.position = pointerViewPoint
        CATransaction.commit()
        if isSelectingRegion {
            if let a = regionAnchor {
                regionRect = CGRect(x: min(a.x, pointerViewPoint.x), y: min(a.y, pointerViewPoint.y),
                                    width: abs(pointerViewPoint.x - a.x), height: abs(pointerViewPoint.y - a.y))
            }
            markAnnotationsDirty(); return
        }
        if isDrawingMode && isStroking {
            annotationController.update(at: contentPoint(for: event))
            markAnnotationsDirty()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if event.buttonNumber == 1 { rightMouseUp(with: event); return }
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if isSelectingRegion { finishRegionSnip(); return }
        if isDrawingMode && isStroking {
            annotationController.end(at: contentPoint(for: event)); isStroking = false; activeStrokeTool = nil
            onStrokeActivityChanged?(false)
            syncAllLayers(annotationsDirty: true)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if interactionMode == .typing {
            if annotationController.isTypingLocked {
                let ins = annotationController.typingCaret()?.origin ?? contentPoint(forViewPoint: pointerViewPoint)
                endTextEditingSession(); anchorCursor(toContentPoint: ins); annotationController.setInsertionPoint(ins); beginTextEditingSession()
            } else { commandSink(.toggleTyping(rightAligned: false)) }
            markAnnotationsDirty(); return
        }
        if isDrawingMode { leaveDrawingModeFromRightClick() }
    }

    override func rightMouseUp(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }
    override func otherMouseDown(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }
    override func otherMouseUp(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }

    override func scrollWheel(with event: NSEvent) {
        let d = event.scrollingDeltaY
        if interactionMode == .typing {
            if d != 0 { commandSink(d > 0 ? .increaseFontSize : .decreaseFontSize); updateTextEditingFont(); markAnnotationsDirty() }
            return
        }
        if isDrawingMode {
            if d != 0 { commandSink(d > 0 ? .increasePenWidth : .decreasePenWidth); syncAllLayers(annotationsDirty: false) }
            return
        }
        handleZoomScroll(delta: d, isPrecise: event.hasPreciseScrollingDeltas)
    }

    private func handleZoomScroll(delta: CGFloat, isPrecise: Bool) {
        guard delta != 0 else { return }
        commandSink(.adjustZoomFromScroll(scrollingDeltaY: delta, isPrecise: isPrecise))
        syncAllLayers(annotationsDirty: false)
    }

    override func keyDown(with event: NSEvent) {
        if isSelectingRegion { if event.keyCode == 53 { cancelRegionSnip() }; return }
        if interactionMode == .typing { textEditingSession.inputClient.interpretKeyEvents([event]); return }
        switch event.keyCode {
        case 53:
            if interactionMode == .liveZoom && isDrawingMode { exitDrawingMode(); syncAllLayers(annotationsDirty: false) } else { commandSink(.exit) }
        case 48: break
        case 126, 125:
            let up = event.keyCode == 126
            commandSink(event.modifierFlags.contains(.shift) ? (up ? .increasePenWidth : .decreasePenWidth) : (up ? .zoomIn : .zoomOut))
            syncAllLayers(annotationsDirty: false)
        case 36 where !annotationController.annotationSnapshot.isEmpty,
             76 where !annotationController.annotationSnapshot.isEmpty:
            copySmartCroppedContextToPasteboard()
            commandSink(.exit)
        case 6 where event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control): commandSink(.undo)
        case 1 where event.modifierFlags.contains(.command):
            if let img = captureViewportImage(),
               let savedURL = presentSavePanelOverOverlay(img, respectPrefs: true) {
                emitContextSnapshot(intent: "annotate.save_image", artifactRef: savedURL.lastPathComponent)
            }
        case 8 where event.modifierFlags.contains(.command) && event.modifierFlags.contains(.shift):
            copySmartCroppedContextToPasteboard()
        case 8 where event.modifierFlags.contains(.command):
            if let img = captureViewportImage() {
                emitContextSnapshot(intent: "annotate.copy_viewport")
                onPasteboardOutput?(.image(changeCount: ImageExporter.copyToPasteboard(img)))
            }
        case 37 where event.modifierFlags.contains(.command) && event.modifierFlags.contains(.shift):
            commandSink(.shareLink)
        default:
            if let sc = Self.drawingShortcut(for: event), let cmd = DrawingShortcutCommandPolicy.command(for: sc) {
                commandSink(cmd); syncAllLayers(annotationsDirty: true)
            } else { interpretKeyEvents([event]) }
        }
    }

    static func drawingShortcut(for event: NSEvent) -> DrawingShortcut? {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
        var m: Set<KeyboardModifier> = []
        if event.modifierFlags.contains(.shift) { m.insert(.shift) }
        if event.modifierFlags.contains(.control) { m.insert(.control) }
        if event.modifierFlags.contains(.command) { m.insert(.command) }
        return DrawingShortcut(key: key, modifiers: m)
    }

    // MARK: - Typing & Cursor

    private func currentTextEditingFont() -> NSFont {
        let src = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let scale = src.width > 0 ? bounds.width / src.width : 1
        return AnnotationController.typingFont(named: annotationController.typingFontName, size: annotationController.typingFontSize * scale)
    }

    private func textEditingFrame(font explicitFont: NSFont? = nil) -> CGRect {
        let f = explicitFont ?? currentTextEditingFont()
        let right = annotationController.typingRightAligned
        let lh = f.ascender - f.descender + f.leading
        return CGRect(x: right ? 0 : max(0, pointerViewPoint.x), y: max(0, pointerViewPoint.y),
                      width: right ? max(1, pointerViewPoint.x) : max(1, bounds.maxX - pointerViewPoint.x),
                      height: max(lh * 2, bounds.maxY - pointerViewPoint.y))
    }

    private func beginTextEditingSession() {
        let f = currentTextEditingFont()
        annotationController.isTypingDraftPresentedByNativeEditor = true
        textEditingSession.begin(in: self, frame: textEditingFrame(font: f), font: f,
                                 color: annotationController.currentStyle.color.nsColor,
                                 alignment: annotationController.typingRightAligned ? .right : .left)
    }

    private func updateTextEditingFont() {
        guard textEditingSession.isActive else { return }
        let f = currentTextEditingFont(); textEditingSession.updateFont(f); textEditingSession.updateFrame(textEditingFrame(font: f))
    }

    private func endTextEditingSession() {
        guard textEditingSession.isActive else { return }
        let committed = textEditingSession.finish()
        annotationController.isTypingDraftPresentedByNativeEditor = false
        annotationController.replaceTypingText(committed)
        window?.makeFirstResponder(self)
    }

    private func contentPoint(for event: NSEvent) -> CGPoint { contentPoint(forViewPoint: convert(event.locationInWindow, from: nil)) }
    private func contentPoint(forViewPoint vp: CGPoint) -> CGPoint {
        viewportController.contentPoint(for: vp, destinationBounds: bounds, cursorLocation: latestCursorLocation)
    }

    private func gestureTool(for event: NSEvent) -> AnnotationTool? {
        let s = event.modifierFlags.contains(.shift), c = event.modifierFlags.contains(.control)
        if c && s { return .arrow }
        if c { return .rectangle }
        if s { return .line }
        return CGEventSource.keyState(.combinedSessionState, key: 0x30) ? .ellipse : nil
    }

    private func enterDrawingMode() {
        guard !isDrawingMode else { return }
        isDrawingMode = true; isStroking = false
        syncPointerViewPointFromMouse()
        startDrawingRightClickMonitor(); updateLiveZoomInteractivity()
    }

    private func exitDrawingMode(restoreCursor: Bool = true) {
        guard isDrawingMode else { return }
        if isStroking {
            annotationController.cancelInProgress()
            onStrokeActivityChanged?(false)
        }
        isDrawingMode = false; isStroking = false; activeStrokeTool = nil
        stopDrawingRightClickMonitor()
        if restoreCursor, let anchor = latestCursorLocation { warpCursor(toGlobal: anchor) }
        updateLiveZoomInteractivity()
    }

    private func leaveDrawingModeFromRightClick() {
        guard isDrawingMode else { return }
        if isStroking { annotationController.end(at: contentPoint(forViewPoint: pointerViewPoint)); onStrokeActivityChanged?(false) }
        exitDrawingMode(); syncAllLayers(annotationsDirty: true)
    }

    private func startDrawingRightClickMonitor() {
        guard drawingRightClickMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        drawingRightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] ev in
            let wn = ev.window?.windowNumber, loc = ev.locationInWindow
            return MainActor.assumeIsolated { self?.handleDrawingRightClick(windowNumber: wn, locationInWindow: loc) ?? false } ? nil : ev
        }
        drawingGlobalRightClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.handleDrawingRightClick(windowNumber: nil, locationInWindow: nil) }
        }
    }

    private func handleDrawingRightClick(windowNumber: Int?, locationInWindow: CGPoint?) -> Bool {
        guard isDrawingMode else { return false }
        if let loc = locationInWindow, windowNumber == window?.windowNumber { pointerViewPoint = convert(loc, from: nil) }
        else { syncPointerViewPointFromMouse() }
        leaveDrawingModeFromRightClick(); return true
    }

    private func stopDrawingRightClickMonitor() {
        if let m = drawingRightClickMonitor { NSEvent.removeMonitor(m) }; drawingRightClickMonitor = nil
        if let m = drawingGlobalRightClickMonitor { NSEvent.removeMonitor(m) }; drawingGlobalRightClickMonitor = nil
    }

    private func anchorCursorAfterTyping() {
        if annotationController.isTypingLocked, let caret = annotationController.typingCaret() {
            anchorCursor(toContentPoint: caret.origin); return
        }
        syncPointerViewPointFromMouse(); latestCursorLocation = NSEvent.mouseLocation
    }

    private func anchorCursor(toContentPoint point: CGPoint) {
        let src = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        guard src.width > 0, src.height > 0 else { return }
        pointerViewPoint = CGPoint(x: ((point.x - src.minX) / src.width) * bounds.width,
                                   y: ((point.y - src.minY) / src.height) * bounds.height)
        if let win = window {
            let global = win.convertPoint(toScreen: convert(pointerViewPoint, to: nil))
            warpCursor(toGlobal: global)
            if interactionMode == .drawOnly { latestCursorLocation = global; postTypingCursorAnchorOffset = nil }
            else if let a = latestCursorLocation { postTypingCursorAnchorOffset = CGPoint(x: a.x - global.x, y: a.y - global.y) }
        }
    }

    private func updateLatestCursorLocationFromMouse() {
        let m = NSEvent.mouseLocation
        latestCursorLocation = postTypingCursorAnchorOffset.map { CGPoint(x: m.x + $0.x, y: m.y + $0.y) } ?? m
    }

    private func syncPointerViewPointFromMouse() {
        if let w = window { pointerViewPoint = convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) }
    }

    private func warpCursor(toGlobal pt: CGPoint) {
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
        if let h = primaryHeight {
            CGWarpMouseCursorPosition(CGPoint(x: pt.x, y: h - pt.y))
        }
    }

    private func hideSystemCursor() {
        guard hiddenCursorToken == nil else { return }
        hiddenCursorToken = CursorVisibilityGuard.shared.acquireHiddenCursor()
    }

    private func showSystemCursor() {
        guard let token = hiddenCursorToken else { return }
        hiddenCursorToken = nil
        CursorVisibilityGuard.shared.releaseHiddenCursor(token)
    }

    func setExternalHUDHovered(_ hovered: Bool) {
        guard hovered != isExternalHUDHovered else { return }
        isExternalHUDHovered = hovered
        if hovered {
            showSystemCursor()
            cursorLayer.isHidden = true
        } else {
            if window != nil && !liveZoomClickThrough && !isSelectingRegion {
                hideSystemCursor()
            }
            cursorLayer.isHidden = false
            syncAllLayers(annotationsDirty: false)
        }
    }

    func commitActiveTextEditingIfNeeded() {
        endTextEditingSession()
    }

    func triggerCopyToAIAndExit() {
        commitActiveTextEditingIfNeeded()
        if !annotationController.annotationSnapshot.isEmpty {
            copySmartCroppedContextToPasteboard()
        } else if let img = captureViewportImage() {
            emitContextSnapshot(intent: "annotate.copy_viewport")
            onPasteboardOutput?(.image(changeCount: ImageExporter.copyToPasteboard(img)))
        }
        commandSink(.exit)
    }

    func prepareForClose() {
        isExternalHUDHovered = false
        if isSelectingRegion { cancelRegionSnip() }
        endTextEditingSession(); stopLiveMouseTracking(); stopDrawingRightClickMonitor(); showSystemCursor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            syncPointerViewPointFromMouse()
            hideSystemCursor()
            updateLiveZoomInteractivity()
            syncAllLayers(annotationsDirty: false)
        } else {
            if isSelectingRegion { cancelRegionSnip() }
            stopLiveMouseTracking(); stopDrawingRightClickMonitor(); showSystemCursor()
        }
    }

    private func updateLiveZoomInteractivity() {
        guard let window else { return }
        let pres = LiveZoomInteractionPolicy.presentation(interactionMode: interactionMode, isDrawingMode: isDrawingMode, isSelectingRegion: isSelectingRegion)
        let pass = pres.mouseRouting == .passThroughToUnderlyingApp
        guard pass != liveZoomClickThrough else { return }
        liveZoomClickThrough = pass
        if pass {
            window.ignoresMouseEvents = true; showSystemCursor()
            if liveMouseMonitor == nil {
                var mask: NSEvent.EventTypeMask = []
                if pres.globalTrackingEvents.contains(.pointerMovement) { mask.formUnion([.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) }
                if pres.globalTrackingEvents.contains(.scrollWheel) { mask.insert(.scrollWheel) }
                if !mask.isEmpty {
                    liveMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] ev in
                        MainActor.assumeIsolated {
                            if ev.type == .scrollWheel { self?.handleZoomScroll(delta: ev.scrollingDeltaY, isPrecise: ev.hasPreciseScrollingDeltas) }
                            else { self?.latestCursorLocation = NSEvent.mouseLocation; self?.syncAllLayers(annotationsDirty: false) }
                        }
                    }
                }
            }
        } else {
            stopLiveMouseTracking(); window.ignoresMouseEvents = false; hideSystemCursor()
            AppPresentation.presentWindow(window, activate: true, firstResponder: self)
        }
    }

    private func stopLiveMouseTracking() { if let m = liveMouseMonitor { NSEvent.removeMonitor(m) }; liveMouseMonitor = nil }

    // MARK: - Snapshot & Region Snip

    @discardableResult
    private func presentSavePanelOverOverlay(_ image: CGImage, respectPrefs: Bool) -> URL? {
        if respectPrefs {
            let s = settingsStore.load()
            if s.copySnipToClipboardOnSave { ImageExporter.copyToPasteboard(image) }
            if s.saveSnipToDirectory {
                if case .saved(let url) = ImageExporter.writeToDirectory(image, directoryPath: s.snipSaveDirectory, fileAccess: fileAccess) {
                    return url
                }
                return nil
            }
        }
        let saved = window?.level, wasHidden = (hiddenCursorToken != nil)
        window?.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        if wasHidden { showSystemCursor() }
        let savedURL = ImageExporter.presentSavePanel(for: image)
        if let saved { window?.level = saved }
        if wasHidden && window != nil && !liveZoomClickThrough && !isSelectingRegion && !isExternalHUDHovered {
            hideSystemCursor()
        }
        return savedURL
    }

    /// Renders the exact visible viewport (backdrop + annotations + privacy
    /// compositing) into a P3-preserving `CGImage` on demand, without needing
    /// per-frame CPU readbacks during live zoom preview.
    private func captureViewportImage() -> CGImage? {
        let scale = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
        let pixelW = max(1, Int(round(bounds.width * scale)))
        let pixelH = max(1, Int(round(bounds.height * scale)))
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let backingImage: CGImage
        let alreadyCroppedToSource: Bool
        if let liveFrame = liveVideoFrame, annotationController.canvasBackground.renderFill == .none {
            let sx = CGFloat(liveFrame.width) / max(1, capturedFrame.display.frame.width)
            let sy = CGFloat(liveFrame.height) / max(1, capturedFrame.display.frame.height)
            let cropPixels = CGRect(x: source.minX * sx, y: source.minY * sy, width: source.width * sx, height: source.height * sy).integral
            if let cropped = liveFrame.makeCGImage(croppingToTopLeftRect: cropPixels) {
                backingImage = cropped
                alreadyCroppedToSource = true
            } else {
                backingImage = liveFrame.makeCGImage() ?? capturedFrame.image
                alreadyCroppedToSource = false
            }
        } else {
            backingImage = liveVideoFrame?.makeCGImage() ?? capturedFrame.image
            alreadyCroppedToSource = false
        }
        let colorSpace = SharedGPUContext.preferredColorSpace(for: backingImage)
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = smoothImage ? .high : .none
        let pixelBounds = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)

        switch annotationController.canvasBackground.renderFill {
        case .white:
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(pixelBounds)
        case .black:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(pixelBounds)
        case .none:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(pixelBounds)
            if alreadyCroppedToSource {
                ctx.draw(backingImage, in: pixelBounds)
            } else {
                let sx = CGFloat(backingImage.width) / max(1, capturedFrame.display.frame.width)
                let sy = CGFloat(backingImage.height) / max(1, capturedFrame.display.frame.height)
                let scaledSource = CGRect(x: source.minX * sx, y: source.minY * sy, width: source.width * sx, height: source.height * sy)
                ctx.draw(backingImage.cropping(to: scaledSource) ?? backingImage, in: pixelBounds)
            }
        }

        // Flip to top-left view coordinates for AnnotationController rendering,
        // including any actively typed native-editor text draft so snapshots never drop it.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.concatenate(viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds))
        annotationController.render(in: ctx, bounds: bounds, includesPrivacyPreview: false, includesNativeTypingDraft: true)
        ctx.restoreGState()

        guard let base = ctx.makeImage() else { return nil }
        let privacyOps = annotationController.privacyRenderPlanSnapshot
        guard !privacyOps.isEmpty else { return base }
        let c2v = viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds)
        let sx = CGFloat(base.width) / bounds.width, sy = CGFloat(base.height) / bounds.height
        let v2i = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -bounds.minX * sx, ty: -bounds.minY * sy)
        return PrivacyAnnotationCompositor.composite(source: base, operations: privacyOps, contentToImageTransform: c2v.concatenating(v2i))
    }

    func captureRecordingImage(sourceRect: CGRect?) -> CGImage? {
        guard let img = captureViewportImage() else { return nil }
        guard let r = sourceRect else { return img }
        let s = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
        return img.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral)
    }

    /// Captures the P3-preserving viewport image and crops it around current annotations
    /// using `AnnotationContextCropPlanner` for 1-step AI context copy (`Return` / `⌘⇧C`).
    func captureSmartCroppedViewportImage() -> CGImage? {
        guard let fullImage = captureViewportImage(), bounds.width > 0, bounds.height > 0 else { return nil }
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let c2v = viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds)
        let zoomScale = source.width > 0 ? bounds.width / source.width : 1
        let viewportAnnotations = annotationController.annotationSnapshot.map { ann -> Annotation in
            var mapped = ann
            mapped.points = ann.points.map { $0.applying(c2v) }
            mapped.style.rootWidth = ann.style.rootWidth * zoomScale
            mapped.fontSize = ann.fontSize * zoomScale
            return mapped
        }
        let cropRect = AnnotationContextCropPlanner.cropRect(for: viewportAnnotations, in: bounds)
        return AnnotationContextCropPlanner.cropImage(fullImage, cropRect: cropRect, viewportBounds: bounds)
    }

    /// Captures the P3-preserving smart-cropped annotated image, or the full viewport
    /// image when no annotations are present, for 1-click viral share links (`⌘⇧L`).
    func captureShareImage() -> CGImage? {
        commitActiveTextEditingIfNeeded()
        return annotationController.annotationSnapshot.isEmpty
            ? captureViewportImage()
            : captureSmartCroppedViewportImage()
    }

    /// Renders the clean unannotated viewport backdrop (without annotation ink)
    /// into a P3-preserving `CGImage` for pre-ink deictic focus OCR.
    func captureCleanViewportImageForContext() -> (image: CGImage, annotations: [Annotation], viewportSize: CGSize)? {
        let scale = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
        let pixelW = max(1, Int(round(bounds.width * scale)))
        let pixelH = max(1, Int(round(bounds.height * scale)))
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let backingImage = liveVideoFrame?.makeCGImage() ?? capturedFrame.image
        let colorSpace = SharedGPUContext.preferredColorSpace(for: backingImage)
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: pixelW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = smoothImage ? .high : .none
        let pixelBounds = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        switch annotationController.canvasBackground.renderFill {
        case .white:
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(pixelBounds)
        case .black:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(pixelBounds)
        case .none:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(pixelBounds)
            let sx = CGFloat(backingImage.width) / max(1, capturedFrame.display.frame.width)
            let sy = CGFloat(backingImage.height) / max(1, capturedFrame.display.frame.height)
            let scaledSource = CGRect(x: source.minX * sx, y: source.minY * sy, width: source.width * sx, height: source.height * sy)
            ctx.draw(backingImage.cropping(to: scaledSource) ?? backingImage, in: pixelBounds)
        }
        guard let cleanFull = ctx.makeImage() else { return nil }
        let c2v = viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds)
        let zoomScale = source.width > 0 ? bounds.width / source.width : 1
        let viewportAnnotations = annotationController.annotationSnapshot.map { ann -> Annotation in
            var mapped = ann
            mapped.points = ann.points.map { $0.applying(c2v) }
            mapped.style.rootWidth = ann.style.rootWidth * zoomScale
            mapped.fontSize = ann.fontSize * zoomScale
            return mapped
        }
        guard !viewportAnnotations.isEmpty else {
            return (cleanFull, viewportAnnotations, bounds.size)
        }
        let cropRect = AnnotationContextCropPlanner.cropRect(for: viewportAnnotations, in: bounds)
        guard let croppedClean = AnnotationContextCropPlanner.cropImage(cleanFull, cropRect: cropRect, viewportBounds: bounds) else {
            return (cleanFull, viewportAnnotations, bounds.size)
        }
        let croppedAnnotations = viewportAnnotations.map { ann -> Annotation in
            var shifted = ann
            shifted.points = ann.points.map { CGPoint(x: $0.x - cropRect.minX, y: $0.y - cropRect.minY) }
            return shifted
        }
        return (croppedClean, croppedAnnotations, cropRect.size)
    }

    private func emitContextSnapshot(intent: String, artifactRef: String? = nil) {
        commitActiveTextEditingIfNeeded()
        didEmitContextInSession = true
        guard let cleanContext = captureCleanViewportImageForContext(),
              let onContextCapture = onContextArtifactCaptured else { return }
        let snapshotTool = annotationController.currentTool
        let snapshotColor = annotationController.currentStyle.color
        onContextCapture(
            cleanContext.image,
            cleanContext.annotations,
            cleanContext.viewportSize,
            snapshotTool,
            snapshotColor,
            intent,
            artifactRef
        )
    }

    private func copySmartCroppedContextToPasteboard() {
        commitActiveTextEditingIfNeeded()
        guard let img = captureSmartCroppedViewportImage() else { return }
        didEmitContextInSession = true
        let annotations = annotationController.annotationSnapshot
        let calloutCount = annotations.filter { $0.tool == .numberedCallout }.count
        let privacyCount = annotations.filter { $0.tool == .blur || $0.tool == .redact }.count
        let cleanContext = captureCleanViewportImageForContext()
        let snapshotTool = annotationController.currentTool
        let snapshotColor = annotationController.currentStyle.color
        let onContextCapture = onContextArtifactCaptured
        // Encode PNG once and share between pasteboard + background MCP handoff spool.
        let png = ImageExporter.pngData(for: img)
        onPasteboardOutput?(.image(changeCount: ImageExporter.copyToPasteboard(img, preencodedPNG: png)))
        if let png {
            let w = img.width, h = img.height
            Task.detached(priority: .utility) {
                let written = try? MCPHandoffSpool.write(
                    pngData: png,
                    width: w,
                    height: h,
                    calloutCount: calloutCount,
                    privacyCount: privacyCount
                )
                if let cleanContext, let onContextCapture {
                    let ref = written?.metadata.imageFile
                    await MainActor.run {
                        onContextCapture(cleanContext.image, cleanContext.annotations, cleanContext.viewportSize, snapshotTool, snapshotColor, "annotate.copy_to_ai", ref)
                    }
                }
            }
        } else if let cleanContext, let onContextCapture {
            onContextCapture(cleanContext.image, cleanContext.annotations, cleanContext.viewportSize, snapshotTool, snapshotColor, "annotate.copy_to_ai", nil)
        }
    }

    /// Captures the currently visible overlay image alongside a snapshot transform
    /// mapping detected viewport rectangles back into content coordinates for `.redact` insertion.
    func captureImageForSecretScan() -> (image: CGImage, viewportSize: CGSize, mapViewRectToContent: (CGRect) -> CGRect)? {
        guard let img = captureViewportImage(), bounds.width > 0, bounds.height > 0 else { return nil }
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let viewBounds = bounds
        return (
            image: img,
            viewportSize: viewBounds.size,
            mapViewRectToContent: { viewRect in
                let r = viewRect.standardized
                let x1 = source.minX + (r.minX / viewBounds.width) * source.width
                let y1 = source.minY + (r.minY / viewBounds.height) * source.height
                let x2 = source.minX + (r.maxX / viewBounds.width) * source.width
                let y2 = source.minY + (r.maxY / viewBounds.height) * source.height
                return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
            }
        )
    }

    func beginRegionSnip(action: SnipAction, onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil, onFinished: @escaping () -> Void) {
        endTextEditingSession()
        regionAction = action; onRegionSnipFinished = onFinished; onRegionPasteboardOutput = onPasteboardOutput
        regionAnchor = nil; regionRect = .zero; isSelectingRegion = true
        if interactionMode == .liveZoom { updateLiveZoomInteractivity() }
        showSystemCursor()
        if regionCursorLease == nil, let w = window {
            let lease = CrosshairCursorLease(window: w, purpose: regionAction.pointerPurpose); lease.activate(); regionCursorLease = lease
        }
        syncAllLayers(annotationsDirty: true)
    }

    private func finishRegionSnip() {
        let rect = regionRect, action = regionAction
        isSelectingRegion = false; regionRect = .zero; regionAnchor = nil
        regionCursorLease?.invalidate(); regionCursorLease = nil
        if rect.width >= 3, rect.height >= 3, let full = captureViewportImage() {
            let s = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
            if let cropped = full.cropping(to: CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s).integral) {
                let handler = onRegionPasteboardOutput, settings = settingsStore.load()
                let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
                let contentCenter = CGPoint(
                    x: source.minX + (bounds.width > 0 ? (rect.midX / bounds.width) * source.width : rect.midX),
                    y: source.minY + (bounds.height > 0 ? (rect.midY / bounds.height) * source.height : rect.midY)
                )
                let displayBounds = CGDisplayBounds(capturedFrame.display.id)
                let centerInQuartz = CGPoint(x: displayBounds.minX + contentCenter.x, y: displayBounds.minY + contentCenter.y)
                let targetPID = PersonalContextStore.externalScene(atScreenCapturePoint: centerInQuartz)?.pid
                onRegionSnipCaptured?(cropped, action, targetPID)
                ImageExporter.makeSnipExecutor(settings: settings, fileAccess: fileAccess) { [weak self] in
                    self?.presentSavePanelOverOverlay($0, respectPrefs: false)
                }.execute(image: cropped, operations: SnipExportPlan.operations(for: action, settings: settings), onPasteboardOutput: { handler?($0) })
            }
        }
        endRegionSnip()
    }

    private func cancelRegionSnip() {
        isSelectingRegion = false; regionRect = .zero; regionAnchor = nil
        regionCursorLease?.invalidate(); regionCursorLease = nil; endRegionSnip()
    }

    private func endRegionSnip() {
        syncAllLayers(annotationsDirty: true)
        if interactionMode == .liveZoom { updateLiveZoomInteractivity() } else { hideSystemCursor() }
        let cb = onRegionSnipFinished; onRegionSnipFinished = nil; onRegionPasteboardOutput = nil; cb?()
    }

    // MARK: - Pointer & Selection Drawing

    private func drawRegionSelection(in ctx: CGContext) {
        ctx.setFillColor(NSColor(white: 0, alpha: 0.45).cgColor)
        guard regionRect.width > 0, regionRect.height > 0 else { ctx.fill(bounds); return }
        let b = bounds, r = regionRect
        ctx.fill(CGRect(x: 0, y: 0, width: b.width, height: r.minY))
        ctx.fill(CGRect(x: 0, y: r.maxY, width: b.width, height: b.height - r.maxY))
        ctx.fill(CGRect(x: 0, y: r.minY, width: r.minX, height: r.height))
        ctx.fill(CGRect(x: r.maxX, y: r.minY, width: b.width - r.maxX, height: r.height))
        ctx.setStrokeColor(NSColor.white.cgColor); ctx.setLineWidth(1); ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        if let fb = RegionSelectionFeedback.presentation(selection: r, scale: window?.backingScaleFactor ?? capturedFrame.display.scaleFactor, container: bounds) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSColor(white: 0, alpha: 0.72).setFill(); NSBezierPath(roundedRect: fb.frame, xRadius: 4, yRadius: 4).fill()
            NSString(string: fb.text).draw(in: fb.frame.insetBy(dx: 8, dy: 3), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
            ])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawPenRing(in ctx: CGContext, at center: CGPoint, source: CGRect, color: AnnotationColor, diameter: CGFloat, highContrast: Bool) {
        let r = min(42, max(4, diameter * (source.width > 0 ? bounds.width / source.width : 1) / 2))
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setLineWidth(highContrast ? 4 : 3); ctx.setStrokeColor(highContrast ? NSColor.labelColor.cgColor : NSColor(white: 0, alpha: 0.78).cgColor); ctx.strokeEllipse(in: rect)
        ctx.setLineWidth(2); ctx.setStrokeColor(color.nsColor.cgColor); ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawHighlighterNib(in ctx: CGContext, at center: CGPoint, source: CGRect, color: AnnotationColor, width: CGFloat, highContrast: Bool) {
        let z = source.width > 0 ? bounds.width / source.width : 1
        let nw = min(84, max(10, width * z * 1.8)), nh = min(40, max(4, width * z * 0.55))
        let rect = CGRect(x: center.x - nw / 2, y: center.y - nh / 2, width: nw, height: nh)
        ctx.saveGState()
        ctx.setFillColor(color.nsColor.withAlphaComponent(0.5).cgColor); ctx.fill(rect)
        ctx.setLineWidth(highContrast ? 2 : 1); ctx.setStrokeColor(highContrast ? NSColor.labelColor.cgColor : color.nsColor.cgColor); ctx.stroke(rect)
        ctx.restoreGState()
    }

    private func drawToolCrosshair(in ctx: CGContext, at c: CGPoint, tool: AnnotationTool, color: AnnotationColor, highContrast: Bool) {
        let l: CGFloat = 9
        ctx.saveGState(); ctx.setLineCap(.round)
        ctx.setLineWidth(highContrast ? 4 : 3); ctx.setStrokeColor(highContrast ? NSColor.labelColor.cgColor : NSColor(white: 0, alpha: 0.78).cgColor)
        ctx.move(to: CGPoint(x: c.x - l, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + l, y: c.y))
        ctx.move(to: CGPoint(x: c.x, y: c.y - l)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + l)); ctx.strokePath()
        ctx.setLineWidth(1.5); ctx.setStrokeColor(color.nsColor.cgColor)
        let rect = CGRect(x: c.x + 7, y: c.y + 7, width: 10, height: 8)
        switch tool {
        case .line: ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY)); ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        case .rectangle: ctx.addRect(rect)
        case .ellipse: ctx.addEllipse(in: rect)
        case .arrow:
            ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY)); ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            ctx.move(to: CGPoint(x: rect.maxX - 4, y: rect.minY)); ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY)); ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 4))
        case .blur: ctx.addEllipse(in: rect.insetBy(dx: 1, dy: 1)); ctx.move(to: CGPoint(x: rect.minX + 2, y: rect.midY)); ctx.addLine(to: CGPoint(x: rect.maxX - 2, y: rect.midY))
        case .redact: ctx.addRect(rect); ctx.saveGState(); ctx.setFillColor(NSColor.black.cgColor); ctx.fill(rect.insetBy(dx: 1, dy: 1)); ctx.restoreGState()
        case .numberedCallout:
            ctx.addEllipse(in: rect)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSString(string: "1").draw(at: CGPoint(x: rect.midX - 2.5, y: rect.midY - 4.5),
                                       withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 7, weight: .bold), .foregroundColor: color.nsColor])
            NSGraphicsContext.restoreGraphicsState()
        default: ctx.restoreGState(); return
        }
        ctx.strokePath(); ctx.restoreGState()
    }

    private func drawZoomPointerIndicator(in ctx: CGContext, at c: CGPoint) {
        let l: CGFloat = 9, r: CGFloat = 3
        func stroke() {
            ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            ctx.move(to: CGPoint(x: c.x - l, y: c.y)); ctx.addLine(to: CGPoint(x: c.x - r - 2, y: c.y))
            ctx.move(to: CGPoint(x: c.x + r + 2, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + l, y: c.y))
            ctx.move(to: CGPoint(x: c.x, y: c.y - l)); ctx.addLine(to: CGPoint(x: c.x, y: c.y - r - 2))
            ctx.move(to: CGPoint(x: c.x, y: c.y + r + 2)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + l))
            ctx.strokePath()
        }
        ctx.saveGState(); ctx.setLineCap(.round)
        ctx.setLineWidth(3); ctx.setStrokeColor(NSColor(white: 0, alpha: 0.78).cgColor); stroke()
        ctx.setLineWidth(1.4); ctx.setStrokeColor(NSColor.white.cgColor); stroke()
        ctx.restoreGState()
    }
}
