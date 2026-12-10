import AppKit
import CoreGraphics

@MainActor
final class ZoomCanvasView: NSView {
    private var capturedFrame: CapturedFrame
    private let viewportController: ZoomViewportController
    private let annotationController: AnnotationController
    private let commandSink: (AppCommand) -> Void

    private var trackingArea: NSTrackingArea?
    private var latestCursorLocation: CGPoint?
    private var postTypingCursorAnchorOffset: CGPoint?
    private var pointerViewPoint: CGPoint = .zero
    private var isStroking = false
    private var activeStrokeTool: AnnotationTool?
    private var cursorHidden = false
    private var isCapturingPrivacyBase = false
    private var liveZoomClickThrough = false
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
        onTextChange: { [weak self] text in self?.annotationController.replaceTypingText(text); self?.needsDisplay = true },
        onExitRequested: { [weak self] in self?.commandSink(.toggleTyping(rightAligned: false)) },
        onFontSizeAdjustment: { [weak self] adj in
            guard let self else { return }
            self.commandSink(adj == .increase ? .increaseFontSize : .decreaseFontSize)
            self.updateTextEditingFont()
            self.needsDisplay = true
        }
    )

    var onPasteboardOutput: ((SnipPasteboardOutput) -> Void)?
    var isDrawingMode = false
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
            needsDisplay = true
        }
    }

    init(frame frameRect: CGRect, capturedFrame: CapturedFrame, viewportController: ZoomViewportController,
         annotationController: AnnotationController, smoothImage: Bool,
         commandSink: @escaping (AppCommand) -> Void, onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil) {
        self.capturedFrame = capturedFrame; self.viewportController = viewportController
        self.annotationController = annotationController; self.smoothImage = smoothImage
        self.commandSink = commandSink; self.onPasteboardOutput = onPasteboardOutput
        super.init(frame: frameRect)
        self.latestCursorLocation = NSEvent.mouseLocation
        self.pointerViewPoint = CGPoint(x: bounds.midX, y: bounds.midY)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    func updateLiveImage(_ image: CGImage) { capturedFrame.image = image; needsDisplay = true }

    func toggleDrawingMode() {
        isDrawingMode ? exitDrawingMode() : enterDrawingMode()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = smoothImage ? .high : .none
        let source = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)

        switch annotationController.canvasBackground.renderFill {
        case .white:
            ctx.setFillColor(NSColor.white.cgColor); ctx.fill(bounds)
        case .black:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(bounds)
        case .none:
            ctx.setFillColor(NSColor.black.cgColor); ctx.fill(bounds)
            let scaledSource = source.applying(CGAffineTransform(scaleX: capturedFrame.display.scaleFactor, y: capturedFrame.display.scaleFactor))
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(capturedFrame.image.cropping(to: scaledSource) ?? capturedFrame.image, in: bounds)
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.concatenate(viewportController.contentToDestinationTransform(source: source, destinationBounds: bounds))
        annotationController.render(in: ctx, bounds: bounds, includesPrivacyPreview: !isCapturingPrivacyBase)
        if interactionMode == .typing && !textEditingSession.isActive, let caret = annotationController.typingCaret() {
            ctx.setStrokeColor(annotationController.currentStyle.color.nsColor.cgColor)
            ctx.setLineWidth(max(1, caret.height * 0.06)); ctx.setLineCap(.butt)
            ctx.move(to: caret.origin); ctx.addLine(to: CGPoint(x: caret.origin.x, y: caret.origin.y + caret.height))
            ctx.strokePath()
        }
        ctx.restoreGState()

        if !isCapturingPrivacyBase {
            let env = FeedbackPresentationEnvironment(
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            )
            switch OverlayPointerPresentation.visual(
                interactionMode: interactionMode, isDrawingMode: isDrawingMode, isSelectingRegion: isSelectingRegion,
                activeStrokeTool: activeStrokeTool, currentTool: annotationController.currentTool,
                style: annotationController.currentStyle, canvas: annotationController.canvasBackground, environment: env
            ) {
            case .hidden: break
            case .magnifier: drawZoomPointerIndicator(in: ctx)
            case .penRing(let color, let diameter, let hc): drawPenRing(in: ctx, source: source, color: color, diameter: diameter, highContrast: hc)
            case .highlighterNib(let color, let width, let hc): drawHighlighterNib(in: ctx, source: source, color: color, width: width, highContrast: hc)
            case .toolCrosshair(let tool, let color, let hc): drawToolCrosshair(in: ctx, tool: tool, color: color, highContrast: hc)
            case .textCaret(let hc):
                ctx.saveGState(); ctx.setLineWidth(hc ? 3 : 2)
                ctx.setStrokeColor(hc ? NSColor.labelColor.cgColor : NSColor.white.cgColor)
                ctx.move(to: CGPoint(x: pointerViewPoint.x, y: pointerViewPoint.y - 9))
                ctx.addLine(to: CGPoint(x: pointerViewPoint.x, y: pointerViewPoint.y + 9)); ctx.strokePath(); ctx.restoreGState()
            }
        }
        if isSelectingRegion { drawRegionSelection(in: ctx) }
    }

    // MARK: - Pointer & Keyboard

    override func mouseMoved(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if !isDrawingMode && interactionMode != .typing && !isSelectingRegion { updateLatestCursorLocationFromMouse() }
        if interactionMode == .typing && !annotationController.isTypingLocked {
            annotationController.setInsertionPoint(contentPoint(for: event))
            textEditingSession.updateFrame(textEditingFrame())
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.buttonNumber == 1 { rightMouseDown(with: event); return }
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if isSelectingRegion { regionAnchor = pointerViewPoint; regionRect = .zero; needsDisplay = true; return }
        if interactionMode == .typing {
            if annotationController.isTypingLocked {
                endTextEditingSession(); annotationController.setInsertionPoint(contentPoint(for: event)); beginTextEditingSession()
            } else {
                annotationController.setInsertionPoint(contentPoint(for: event)); textEditingSession.updateFrame(textEditingFrame())
            }
            needsDisplay = true; return
        }
        guard isDrawingMode else {
            if interactionMode != .liveZoom { enterDrawingMode(); needsDisplay = true }
            return
        }
        let tool = gestureTool(for: event) ?? annotationController.currentTool
        let pt = contentPoint(for: event)
        annotationController.setInsertionPoint(pt); annotationController.begin(at: pt, tool: tool)
        isStroking = true; activeStrokeTool = tool; needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if isSelectingRegion {
            if let a = regionAnchor {
                regionRect = CGRect(x: min(a.x, pointerViewPoint.x), y: min(a.y, pointerViewPoint.y),
                                    width: abs(pointerViewPoint.x - a.x), height: abs(pointerViewPoint.y - a.y))
            }
            needsDisplay = true; return
        }
        if isDrawingMode && isStroking { annotationController.update(at: contentPoint(for: event)) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if event.buttonNumber == 1 { rightMouseUp(with: event); return }
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if isSelectingRegion { finishRegionSnip(); return }
        if isDrawingMode && isStroking { annotationController.end(at: contentPoint(for: event)); isStroking = false; activeStrokeTool = nil }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        pointerViewPoint = convert(event.locationInWindow, from: nil)
        if interactionMode == .typing {
            if annotationController.isTypingLocked {
                let ins = annotationController.typingCaret()?.origin ?? contentPoint(forViewPoint: pointerViewPoint)
                endTextEditingSession(); anchorCursor(toContentPoint: ins); annotationController.setInsertionPoint(ins); beginTextEditingSession()
            } else { commandSink(.toggleTyping(rightAligned: false)) }
            needsDisplay = true; return
        }
        if isDrawingMode { leaveDrawingModeFromRightClick() }
    }

    override func rightMouseUp(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }
    override func otherMouseDown(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }
    override func otherMouseUp(with event: NSEvent) { pointerViewPoint = convert(event.locationInWindow, from: nil); leaveDrawingModeFromRightClick() }

    override func scrollWheel(with event: NSEvent) {
        let d = event.scrollingDeltaY
        if interactionMode == .typing {
            if d != 0 { commandSink(d > 0 ? .increaseFontSize : .decreaseFontSize); updateTextEditingFont(); needsDisplay = true }
            return
        }
        if isDrawingMode {
            if d != 0 { commandSink(d > 0 ? .increasePenWidth : .decreasePenWidth); needsDisplay = true }
            return
        }
        handleZoomScroll(delta: d, isPrecise: event.hasPreciseScrollingDeltas)
    }

    private func handleZoomScroll(delta: CGFloat, isPrecise: Bool) {
        guard delta != 0 else { return }
        commandSink(.adjustZoomFromScroll(scrollingDeltaY: delta, isPrecise: isPrecise))
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if isSelectingRegion { if event.keyCode == 53 { cancelRegionSnip() }; return }
        if interactionMode == .typing { textEditingSession.inputClient.interpretKeyEvents([event]); return }
        switch event.keyCode {
        case 53:
            if interactionMode == .liveZoom && isDrawingMode { exitDrawingMode(); needsDisplay = true } else { commandSink(.exit) }
        case 48: break
        case 126, 125:
            let up = event.keyCode == 126
            commandSink(event.modifierFlags.contains(.shift) ? (up ? .increasePenWidth : .decreasePenWidth) : (up ? .zoomIn : .zoomOut))
            needsDisplay = true
        case 6 where event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control): commandSink(.undo)
        case 1 where event.modifierFlags.contains(.command): if let img = captureViewportImage() { presentSavePanelOverOverlay(img, respectPrefs: true) }
        case 8 where event.modifierFlags.contains(.command):
            if let img = captureViewportImage() { onPasteboardOutput?(.image(changeCount: ImageExporter.copyToPasteboard(img))) }
        default:
            if let sc = Self.drawingShortcut(for: event), let cmd = DrawingShortcutCommandPolicy.command(for: sc) {
                commandSink(cmd); needsDisplay = true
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
        startDrawingRightClickMonitor(); updateLiveZoomInteractivity()
    }

    private func exitDrawingMode(restoreCursor: Bool = true) {
        guard isDrawingMode else { return }
        isDrawingMode = false; isStroking = false; activeStrokeTool = nil
        stopDrawingRightClickMonitor()
        if restoreCursor, let anchor = latestCursorLocation { warpCursor(toGlobal: anchor) }
        updateLiveZoomInteractivity()
    }

    private func leaveDrawingModeFromRightClick() {
        guard isDrawingMode else { return }
        if isStroking { annotationController.end(at: contentPoint(forViewPoint: pointerViewPoint)) }
        exitDrawingMode(); needsDisplay = true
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
        if let h = NSScreen.screens.first?.frame.height { CGWarpMouseCursorPosition(CGPoint(x: pt.x, y: h - pt.y)) }
    }

    private func hideSystemCursor() { if !cursorHidden { NSCursor.hide(); cursorHidden = true } }
    private func showSystemCursor() { if cursorHidden { NSCursor.unhide(); cursorHidden = false } }

    func prepareForClose() {
        endTextEditingSession(); stopLiveMouseTracking(); stopDrawingRightClickMonitor(); showSystemCursor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { syncPointerViewPointFromMouse(); hideSystemCursor(); updateLiveZoomInteractivity() }
        else { stopLiveMouseTracking(); stopDrawingRightClickMonitor(); showSystemCursor() }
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
                            else { self?.latestCursorLocation = NSEvent.mouseLocation; self?.needsDisplay = true }
                        }
                    }
                }
            }
        } else {
            stopLiveMouseTracking(); window.ignoresMouseEvents = false; hideSystemCursor()
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(self)
        }
    }

    private func stopLiveMouseTracking() { if let m = liveMouseMonitor { NSEvent.removeMonitor(m) }; liveMouseMonitor = nil }

    // MARK: - Snapshot & Region Snip

    private func presentSavePanelOverOverlay(_ image: CGImage, respectPrefs: Bool) {
        if respectPrefs {
            let s = UserDefaultsSettingsStore().load()
            if s.copySnipToClipboardOnSave { ImageExporter.copyToPasteboard(image) }
            if s.saveSnipToDirectory { ImageExporter.writeToDirectory(image, directoryPath: s.snipSaveDirectory); return }
        }
        let saved = window?.level, wasHidden = cursorHidden
        window?.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        if wasHidden { showSystemCursor() }
        ImageExporter.presentSavePanel(for: image)
        if let saved { window?.level = saved }
        if wasHidden { hideSystemCursor() }
    }

    private func captureViewportImage() -> CGImage? {
        let wasTyping = textEditingSession.isActive
        if wasTyping { textEditingSession.inputClient.isHidden = true; annotationController.isTypingDraftPresentedByNativeEditor = false }
        isCapturingPrivacyBase = true
        defer {
            isCapturingPrivacyBase = false
            if wasTyping { annotationController.isTypingDraftPresentedByNativeEditor = true; textEditingSession.inputClient.isHidden = false }
            needsDisplay = true
        }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        guard let base = rep.cgImage else { return nil }
        let privacyOps = annotationController.privacyRenderPlanSnapshot
        guard !privacyOps.isEmpty, bounds.width > 0, bounds.height > 0 else { return base }
        let src = viewportController.sourceRect(for: bounds, cursorLocation: latestCursorLocation)
        let c2v = viewportController.contentToDestinationTransform(source: src, destinationBounds: bounds)
        let sx = CGFloat(base.width) / bounds.width, sy = CGFloat(base.height) / bounds.height
        let v2i = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -bounds.minX * sx, ty: -bounds.minY * sy)
        return PrivacyAnnotationCompositor.composite(source: base, operations: privacyOps, contentToImageTransform: c2v.concatenating(v2i))
    }

    func captureRecordingImage(sourceRect: CGRect?) -> CGImage? {
        displayIfNeeded()
        guard let img = captureViewportImage() else { return nil }
        guard let r = sourceRect else { return img }
        let s = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
        return img.cropping(to: CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral)
    }

    func beginRegionSnip(action: SnipAction, onPasteboardOutput: ((SnipPasteboardOutput) -> Void)? = nil, onFinished: @escaping () -> Void) {
        regionAction = action; onRegionSnipFinished = onFinished; onRegionPasteboardOutput = onPasteboardOutput
        regionAnchor = nil; regionRect = .zero; isSelectingRegion = true
        if interactionMode == .liveZoom { updateLiveZoomInteractivity() }
        showSystemCursor()
        if regionCursorLease == nil, let w = window {
            let lease = CrosshairCursorLease(window: w, purpose: regionAction.pointerPurpose); lease.activate(); regionCursorLease = lease
        }
        needsDisplay = true
    }

    private func finishRegionSnip() {
        let rect = regionRect, action = regionAction
        isSelectingRegion = false; regionRect = .zero; regionAnchor = nil
        regionCursorLease?.invalidate(); regionCursorLease = nil
        if rect.width >= 3, rect.height >= 3, let full = captureViewportImage() {
            let s = window?.backingScaleFactor ?? capturedFrame.display.scaleFactor
            if let cropped = full.cropping(to: CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s).integral) {
                let handler = onRegionPasteboardOutput, settings = UserDefaultsSettingsStore().load()
                SnipExportExecutor<CGImage>(
                    copyToPasteboard: { ImageExporter.copyToPasteboard($0) },
                    writeToDirectory: { ImageExporter.writeToDirectory($0, directoryPath: settings.snipSaveDirectory) },
                    presentSavePanel: { [weak self] in self?.presentSavePanelOverOverlay($0, respectPrefs: false) },
                    copyOCR: { OcrService.recognizeAndCopy($0, completion: $1) }
                ).execute(image: cropped, operations: SnipExportPlan.operations(for: action, settings: settings), onPasteboardOutput: { handler?($0) })
            }
        }
        endRegionSnip()
    }

    private func cancelRegionSnip() {
        isSelectingRegion = false; regionRect = .zero; regionAnchor = nil
        regionCursorLease?.invalidate(); regionCursorLease = nil; endRegionSnip()
    }

    private func endRegionSnip() {
        needsDisplay = true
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
            NSColor(white: 0, alpha: 0.72).setFill(); NSBezierPath(roundedRect: fb.frame, xRadius: 4, yRadius: 4).fill()
            NSString(string: fb.text).draw(in: fb.frame.insetBy(dx: 8, dy: 3), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white
            ])
        }
    }

    private func drawPenRing(in ctx: CGContext, source: CGRect, color: AnnotationColor, diameter: CGFloat, highContrast: Bool) {
        let r = max(4, diameter * (source.width > 0 ? bounds.width / source.width : 1) / 2)
        let rect = CGRect(x: pointerViewPoint.x - r, y: pointerViewPoint.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setLineWidth(highContrast ? 4 : 3); ctx.setStrokeColor(highContrast ? NSColor.labelColor.cgColor : NSColor(white: 0, alpha: 0.78).cgColor); ctx.strokeEllipse(in: rect)
        ctx.setLineWidth(2); ctx.setStrokeColor(color.nsColor.cgColor); ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawHighlighterNib(in ctx: CGContext, source: CGRect, color: AnnotationColor, width: CGFloat, highContrast: Bool) {
        let z = source.width > 0 ? bounds.width / source.width : 1
        let nw = max(10, width * z * 1.8), nh = max(4, width * z * 0.55)
        let rect = CGRect(x: pointerViewPoint.x - nw / 2, y: pointerViewPoint.y - nh / 2, width: nw, height: nh)
        ctx.saveGState()
        ctx.setFillColor(color.nsColor.withAlphaComponent(0.5).cgColor); ctx.fill(rect)
        ctx.setLineWidth(highContrast ? 2 : 1); ctx.setStrokeColor(highContrast ? NSColor.labelColor.cgColor : color.nsColor.cgColor); ctx.stroke(rect)
        ctx.restoreGState()
    }

    private func drawToolCrosshair(in ctx: CGContext, tool: AnnotationTool, color: AnnotationColor, highContrast: Bool) {
        let c = pointerViewPoint, l: CGFloat = 9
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
            NSString(string: "1").draw(at: CGPoint(x: rect.midX - 2.5, y: rect.midY - 4.5),
                                       withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 7, weight: .bold), .foregroundColor: color.nsColor])
        default: ctx.restoreGState(); return
        }
        ctx.strokePath(); ctx.restoreGState()
    }

    private func drawZoomPointerIndicator(in ctx: CGContext) {
        let c = pointerViewPoint, l: CGFloat = 9, r: CGFloat = 3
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
