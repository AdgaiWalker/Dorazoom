import AppKit

@MainActor
final class HoverButton: NSButton {
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || hovering {
            NSColor(white: 0.5, alpha: isHighlighted ? 0.45 : 0.28).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

@MainActor
protocol VideoTimelineViewDelegate: AnyObject {
    func timelineDidChangeSelection(start: Double, end: Double)
    func timelineDidScrub(to position: Double, scrubbing: Bool)
    func timelineDidChangePendingDelete(start: Double, end: Double)
    func timelineDidCommitDeleteSelection()
    func timelineDidRequestUndo()
}

@MainActor
final class VideoTimelineView: NSView {
    weak var delegate: VideoTimelineViewDelegate?
    var duration: Double = 1 { didSet { needsDisplay = true } }
    var trimStart: Double = 0 { didSet { needsDisplay = true } }
    var trimEnd: Double = 1 { didSet { needsDisplay = true } }
    var position: Double = 0 { didSet { needsDisplay = true } }
    var clipBoundaries: [Double] = [] { didSet { needsDisplay = true } }
    var deleteJoinMarkers: [Double] = [] { didSet { needsDisplay = true } }

    private enum Drag { case none, start, end, playhead, deleteStart, deleteEnd }
    private var drag: Drag = .none
    private var pendingDeleteStart: Double?
    private var pendingDeleteEnd: Double?
    private let pad: CGFloat = 14, trackHeight: CGFloat = 10, gripHalf: CGFloat = 7, gripHeight: CGFloat = 26

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var trackRect: CGRect { CGRect(x: pad, y: bounds.midY - trackHeight / 2, width: bounds.width - pad * 2, height: trackHeight) }
    private func x(for t: Double) -> CGFloat { duration > 0 ? trackRect.minX + CGFloat(t / duration) * trackRect.width : trackRect.minX }
    private func time(forX px: CGFloat) -> Double {
        let tr = trackRect; guard tr.width > 0 else { return 0 }
        return max(0, min(1, (px - tr.minX) / tr.width)) * duration
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let track = trackRect, startX = x(for: trimStart), endX = x(for: trimEnd), r = trackHeight / 2
        ctx.setFillColor(NSColor(white: 0.28, alpha: 1).cgColor)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: r, cornerHeight: r, transform: nil)); ctx.fillPath()
        let active = CGRect(x: startX, y: track.minY, width: max(0, endX - startX), height: track.height)
        ctx.setFillColor(NSColor.controlAccentColor.cgColor)
        ctx.addPath(CGPath(roundedRect: active, cornerWidth: r, cornerHeight: r, transform: nil)); ctx.fillPath()

        if let s = pendingDeleteStart, let e = pendingDeleteEnd {
            let sx = x(for: min(s, e)), ex = x(for: max(s, e)), top = track.minY - 12, bot = track.maxY + 12
            ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.28).cgColor)
            ctx.fill(CGRect(x: sx, y: top, width: max(1, ex - sx), height: bot - top))
            strokeVerticalLines(ctx, xs: [sx, ex], y0: top, y1: bot, color: .systemRed)
        }
        strokeVerticalLines(ctx, xs: clipBoundaries.filter { $0 > 0 && $0 < duration }.map(x(for:)), y0: track.minY, y1: track.maxY, color: NSColor(white: 0.05, alpha: 0.9))
        strokeVerticalLines(ctx, xs: deleteJoinMarkers.filter { $0 > 0 && $0 < duration }.map(x(for:)), y0: track.minY - 10, y1: track.maxY + 10, color: .systemRed)

        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]
        for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let t = frac * duration, text = Self.format(t) as NSString, sz = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: max(0, min(bounds.width - sz.width, x(for: t) - sz.width / 2)), y: track.maxY + 16), withAttributes: attrs)
        }

        drawGrip(ctx, at: startX, in: track, fill: NSColor(white: 0.78, alpha: 1), line: NSColor(white: 0.4, alpha: 1))
        drawGrip(ctx, at: endX, in: track, fill: NSColor(white: 0.78, alpha: 1), line: NSColor(white: 0.4, alpha: 1))
        if let s = pendingDeleteStart, let e = pendingDeleteEnd {
            drawGrip(ctx, at: x(for: s), in: track, fill: .systemRed, line: NSColor.white.withAlphaComponent(0.85))
            drawGrip(ctx, at: x(for: e), in: track, fill: .systemRed, line: NSColor.white.withAlphaComponent(0.85))
        }

        let px = x(for: position)
        strokeVerticalLines(ctx, xs: [px], y0: track.minY - 12, y1: track.maxY + 12, color: .systemBlue)
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.fillEllipse(in: CGRect(x: px - 6, y: track.maxY + 8, width: 12, height: 12))
    }

    private func strokeVerticalLines(_ ctx: CGContext, xs: [CGFloat], y0: CGFloat, y1: CGFloat, color: NSColor) {
        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(2)
        for mx in xs { ctx.move(to: CGPoint(x: mx, y: y0)); ctx.addLine(to: CGPoint(x: mx, y: y1)); ctx.strokePath() }
    }

    private func drawGrip(_ ctx: CGContext, at gx: CGFloat, in track: CGRect, fill: NSColor, line: NSColor) {
        let rect = CGRect(x: gx - gripHalf, y: track.midY - gripHeight / 2, width: gripHalf * 2, height: gripHeight)
        ctx.setFillColor(fill.cgColor); ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
        strokeVerticalLines(ctx, xs: [gx], y0: rect.minY + 6, y1: rect.maxY - 6, color: line)
    }

    static func format(_ seconds: Double) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d.%02d", Int(s) / 60, Int(s) % 60, Int((s - floor(s)) * 100))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let s = pendingDeleteStart, let e = pendingDeleteEnd {
            let ds = abs(p.x - x(for: s)), de = abs(p.x - x(for: e))
            if ds <= gripHalf + 5 || de <= gripHalf + 5 { drag = ds <= de ? .deleteStart : .deleteEnd; handleDrag(p); return }
        }
        let dStart = abs(p.x - x(for: trimStart)), dEnd = abs(p.x - x(for: trimEnd)), dPos = abs(p.x - x(for: position))
        if dPos <= 8 { drag = .playhead }
        else if dStart <= gripHalf + 4 || dEnd <= gripHalf + 4 { drag = dStart <= dEnd ? .start : .end }
        else { drag = .playhead; position = time(forX: p.x); delegate?.timelineDidScrub(to: position, scrubbing: true) }
        handleDrag(p)
    }

    override func mouseDragged(with event: NSEvent) { handleDrag(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        if drag == .playhead { delegate?.timelineDidScrub(to: position, scrubbing: false) }
        normalizePendingDelete(); drag = .none
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let t = time(forX: convert(event.locationInWindow, from: nil).x)
        drag = .deleteEnd; pendingDeleteStart = t; pendingDeleteEnd = t; position = t
        delegate?.timelineDidScrub(to: t, scrubbing: true); delegate?.timelineDidChangePendingDelete(start: t, end: t)
        needsDisplay = true
    }

    override func rightMouseDragged(with event: NSEvent) { handleDrag(convert(event.locationInWindow, from: nil)) }
    override func rightMouseUp(with event: NSEvent) {
        handleDrag(convert(event.locationInWindow, from: nil)); normalizePendingDelete()
        if let s = pendingDeleteStart, let e = pendingDeleteEnd, e - s < 0.05 { clearPendingDeleteSelection() }
        drag = .none
        if let e = pendingDeleteEnd { delegate?.timelineDidScrub(to: e, scrubbing: false) }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            delegate?.timelineDidRequestUndo(); return
        }
        if event.keyCode == 51 || event.keyCode == 117 { delegate?.timelineDidCommitDeleteSelection(); return }
        super.keyDown(with: event)
    }

    func clearPendingDeleteSelection() { pendingDeleteStart = nil; pendingDeleteEnd = nil; needsDisplay = true }

    private func handleDrag(_ p: CGPoint) {
        let t = time(forX: p.x)
        switch drag {
        case .start: trimStart = min(t, trimEnd - 0.05); position = trimStart; delegate?.timelineDidChangeSelection(start: trimStart, end: trimEnd); delegate?.timelineDidScrub(to: position, scrubbing: true)
        case .end: trimEnd = max(t, trimStart + 0.05); position = trimEnd; delegate?.timelineDidChangeSelection(start: trimStart, end: trimEnd); delegate?.timelineDidScrub(to: position, scrubbing: true)
        case .playhead: position = t; delegate?.timelineDidScrub(to: position, scrubbing: true)
        case .deleteStart: pendingDeleteStart = t; position = t; delegate?.timelineDidScrub(to: t, scrubbing: true); sendPendingDeleteChange(); needsDisplay = true
        case .deleteEnd: pendingDeleteEnd = t; position = t; delegate?.timelineDidScrub(to: t, scrubbing: true); sendPendingDeleteChange(); needsDisplay = true
        case .none: break
        }
    }

    private func normalizePendingDelete() {
        guard let s = pendingDeleteStart, let e = pendingDeleteEnd else { return }
        pendingDeleteStart = min(s, e); pendingDeleteEnd = max(s, e); sendPendingDeleteChange()
    }

    private func sendPendingDeleteChange() {
        guard let s = pendingDeleteStart, let e = pendingDeleteEnd else { return }
        delegate?.timelineDidChangePendingDelete(start: min(s, e), end: max(s, e))
    }
}
