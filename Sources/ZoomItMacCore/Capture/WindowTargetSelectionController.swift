import AppKit

@MainActor
final class WindowTargetSelectionController {
    private(set) var window: NSWindow?
    private var onSelected: ((WindowSnipRequestPlan) -> Void)?
    private var onCancelled: (() -> Void)?

    init(candidatesFrontToBack: [WindowSnipCandidate], ownProcessID: Int32, includeShadow: Bool,
         displayFrames: [CGRect], pointerProvider: @escaping () -> CGPoint,
         onSelected: @escaping (WindowSnipRequestPlan) -> Void, onCancelled: @escaping () -> Void) {
        self.onSelected = onSelected; self.onCancelled = onCancelled
        let desktop = displayFrames.reduce(CGRect.null) { $0.union($1) }
        guard !desktop.isNull, !desktop.isEmpty else { return }

        let w = SnipWindow(contentRect: desktop, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.backgroundColor = .clear; w.isOpaque = false; w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true; w.sharingType = .none

        let view = WindowTargetSelectionView(frame: CGRect(origin: .zero, size: desktop.size), desktopOrigin: desktop.origin,
                                             candidates: candidatesFrontToBack, ownProcessID: ownProcessID,
                                             includeShadow: includeShadow, displayFrames: displayFrames, pointerProvider: pointerProvider)
        view.onSelected = { [weak self] in self?.select($0) }
        view.onCancelled = { [weak self] in self?.cancel() }
        w.contentView = view; self.window = w
    }

    func present() {
        guard let window else { cancel(); return }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); window.makeFirstResponder(window.contentView)
    }

    func cancel() {
        window?.orderOut(nil); window = nil
        let cb = onCancelled; onCancelled = nil; onSelected = nil; cb?()
    }

    private func select(_ plan: WindowSnipRequestPlan) {
        window?.orderOut(nil); window = nil
        let cb = onSelected; onSelected = nil; onCancelled = nil; cb?(plan)
    }
}

@MainActor
private final class WindowTargetSelectionView: NSView {
    var onSelected: ((WindowSnipRequestPlan) -> Void)?
    var onCancelled: (() -> Void)?
    private let desktopOrigin: CGPoint, candidates: [WindowSnipCandidate], ownProcessID: Int32, includeShadow: Bool
    private let displayFrames: [CGRect], pointerProvider: () -> CGPoint
    private var hoveredPlan: WindowSnipRequestPlan?

    init(frame: CGRect, desktopOrigin: CGPoint, candidates: [WindowSnipCandidate], ownProcessID: Int32,
         includeShadow: Bool, displayFrames: [CGRect], pointerProvider: @escaping () -> CGPoint) {
        self.desktopOrigin = desktopOrigin; self.candidates = candidates; self.ownProcessID = ownProcessID
        self.includeShadow = includeShadow; self.displayFrames = displayFrames; self.pointerProvider = pointerProvider
        super.init(frame: frame); updateHoveredPlan()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseMoved(with event: NSEvent) { updateHoveredPlan() }
    override func mouseDragged(with event: NSEvent) { updateHoveredPlan() }
    override func mouseDown(with event: NSEvent) { updateHoveredPlan(); if let hoveredPlan { onSelected?(hoveredPlan) } else { onCancelled?() } }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onCancelled?() } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.08).cgColor); ctx.fill(bounds)
        if let hoveredPlan, let c = candidates.first(where: { $0.windowID == hoveredPlan.windowID }) {
            var r = MultiDisplayTargetingPolicy.appKitRect(fromScreenCaptureRect: c.frame, displayFrames: displayFrames)
            r.origin.x -= desktopOrigin.x; r.origin.y -= desktopOrigin.y
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor); ctx.fill(r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor); ctx.setLineWidth(3); ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
        }
        let msg = AppLocalization.string("capture.window_selection.instruction", defaultValue: "Point to a window and click · Esc to cancel")
        NSString(string: msg).draw(at: CGPoint(x: 24, y: bounds.height - 48), withAttributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.78)
        ])
    }

    private func updateHoveredPlan() {
        var session = WindowSnipSession()
        hoveredPlan = session.begin(pointer: pointerProvider(), candidatesFrontToBack: candidates, ownProcessID: ownProcessID, includeShadow: includeShadow)
        needsDisplay = true
    }
}
