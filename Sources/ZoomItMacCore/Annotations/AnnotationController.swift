import AppKit

@MainActor
final class AnnotationController {
    private struct ClearedCanvasSnapshot {
        let annotations: [Annotation]
        let nextCalloutNumber: Int
        let undoGroupSizes: [Int]
    }

    var currentTool: AnnotationTool = .pen
    var currentStyle: AnnotationStyle = .default
    private(set) var canvasBackground: CanvasBackground = .transparent

    static let defaultFontSize: CGFloat = 20
    var typingFontSize: CGFloat = AnnotationController.defaultFontSize
    var typingRightAligned = false
    var typingFontName = ""

    private var annotations: [Annotation] = [] { didSet { invalidateCommittedCache() } }
    private var undoGroupSizes: [Int] = []
    private var inProgress: Annotation? { didSet { cachedRenderPlan = nil } }
    private var textAnnotationIndex: Int? { didSet { invalidateCommittedCache() } }
    private var clearedSnapshot: ClearedCanvasSnapshot?
    private var insertionPoint = CGPoint(x: 120, y: 120)
    private var nextCalloutNumber = 1
    private var cachedCommittedOps: [AnnotationRenderOperation]?
    private var cachedRenderPlan: [AnnotationRenderOperation]?
    private var cachedSmoothPaths: [Int: CGPath] = [:]
    var isTypingDraftPresentedByNativeEditor = false { didSet { invalidateCommittedCache() } }

    var annotationSnapshot: [Annotation] { annotations }
    var inProgressSnapshot: Annotation? { inProgress }
    var canUndo: Bool { !annotations.isEmpty || clearedSnapshot != nil }
    var hasVisibleContent: Bool { !annotations.isEmpty || inProgress != nil }

    private func invalidateCommittedCache() {
        cachedCommittedOps = nil
        cachedRenderPlan = nil
        cachedSmoothPaths.removeAll(keepingCapacity: true)
    }

    private func committedOperations(excludingNativeDraft: Bool) -> [AnnotationRenderOperation] {
        let shouldExclude = excludingNativeDraft
            && isTypingDraftPresentedByNativeEditor
            && textAnnotationIndex.map { annotations.indices.contains($0) } == true
        if excludingNativeDraft, let cachedCommittedOps {
            return cachedCommittedOps
        }
        let source: [Annotation] = shouldExclude
            ? annotations.enumerated().compactMap { $0.offset == textAnnotationIndex ? nil : $0.element }
            : annotations
        let ops = AnnotationRenderPlan.operations(for: source)
        if excludingNativeDraft {
            cachedCommittedOps = ops
        }
        return ops
    }

    var renderPlanSnapshot: [AnnotationRenderOperation] {
        if let cachedRenderPlan { return cachedRenderPlan }
        let committed = committedOperations(excludingNativeDraft: true)
        let plan: [AnnotationRenderOperation]
        if let inProgress {
            plan = committed + AnnotationRenderPlan.operations(for: [inProgress])
        } else {
            plan = committed
        }
        cachedRenderPlan = plan
        return plan
    }

    var privacyRenderPlanSnapshot: [AnnotationRenderOperation] { renderPlanSnapshot.filter(\.isPrivacy) }

    static func typingFont(named name: String, size: CGFloat) -> NSFont {
        (!name.isEmpty ? NSFont(name: name, size: size) : nil) ?? NSFont.systemFont(ofSize: size, weight: .regular)
    }

    func reset() {
        annotations.removeAll(); undoGroupSizes.removeAll(); inProgress = nil; textAnnotationIndex = nil; clearedSnapshot = nil
        insertionPoint = CGPoint(x: 120, y: 120); currentTool = .pen; currentStyle = .default
        canvasBackground = .transparent; typingFontSize = Self.defaultFontSize
        typingRightAligned = false; isTypingDraftPresentedByNativeEditor = false; nextCalloutNumber = 1
    }

    func setCanvasBackground(_ background: CanvasBackground) { canvasBackground = background }
    func setInsertionPoint(_ point: CGPoint) { insertionPoint = point; textAnnotationIndex = nil }
    func beginTypingSession(rightAligned: Bool) { typingRightAligned = rightAligned; textAnnotationIndex = nil }
    func increaseFontSize() { setTypingFontSize(typingFontSize * 1.1) }
    func decreaseFontSize() { setTypingFontSize(typingFontSize / 1.1) }

    private func setTypingFontSize(_ size: CGFloat) {
        typingFontSize = min(max(size, 10), 600)
        if let i = textAnnotationIndex, annotations.indices.contains(i), annotations[i].tool == .text {
            annotations[i].fontSize = typingFontSize
        }
    }

    var isTypingLocked: Bool {
        if let i = textAnnotationIndex, annotations.indices.contains(i), annotations[i].tool == .text { return true }
        return false
    }

    func typingCaret() -> (origin: CGPoint, height: CGFloat)? {
        let active: Annotation? = (textAnnotationIndex.flatMap { annotations.indices.contains($0) && annotations[$0].tool == .text ? annotations[$0] : nil })
        let font = Self.typingFont(named: active?.fontName ?? typingFontName, size: active?.fontSize ?? typingFontSize)
        let lineH = font.ascender - font.descender + font.leading
        guard let ann = active, let pt = ann.points.first else { return (insertionPoint, lineH) }
        let lines = ann.text.components(separatedBy: "\n")
        let lastW = NSString(string: lines.last ?? "").size(withAttributes: [.font: font]).width
        return (CGPoint(x: ann.rightAligned ? pt.x : pt.x + lastW, y: pt.y + CGFloat(lines.count - 1) * lineH), lineH)
    }

    func begin(at point: CGPoint) { begin(at: point, tool: currentTool) }
    func begin(at point: CGPoint, tool: AnnotationTool) {
        inProgress = Annotation(tool: tool, points: [point], style: currentStyle, calloutNumber: tool == .numberedCallout ? nextCalloutNumber : nil)
    }

    func cancelInProgress() {
        inProgress = nil
    }

    func update(at point: CGPoint) {
        guard let tool = inProgress?.tool else { return }
        if tool == .pen || tool == .highlighter || tool == .blur || inProgress?.points.count == 1 {
            inProgress?.points.append(point)
        } else {
            inProgress?.points[1] = point
        }
    }

    func end(at point: CGPoint) {
        update(at: point)
        guard var ann = inProgress else { return }
        if ann.tool == .numberedCallout {
            let existing = Set(annotations.compactMap(\.calloutNumber))
            let num = ann.calloutNumber.flatMap { existing.contains($0) ? nil : $0 } ?? ((existing.max() ?? 0) + 1)
            ann.calloutNumber = num; nextCalloutNumber = max(nextCalloutNumber, num + 1)
        }
        clearedSnapshot = nil
        annotations.append(ann); undoGroupSizes.append(1); inProgress = nil
    }

    @discardableResult
    func applyBatchRedactions(_ rects: [CGRect], tool: AnnotationTool = .redact) -> Int {
        let validRects = rects.map(\.standardized).filter { rect in
            rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
                && rect.width > 0 && rect.height > 0
        }
        guard !validRects.isEmpty else { return 0 }

        let style = AnnotationStyle(
            color: tool == .redact ? .black : currentStyle.color,
            rootWidth: currentStyle.rootWidth,
            alpha: 1
        )
        let batch = validRects.map { rect in
            Annotation(
                tool: tool,
                points: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)],
                style: style
            )
        }
        clearedSnapshot = nil
        textAnnotationIndex = nil
        annotations.append(contentsOf: batch)
        undoGroupSizes.append(batch.count)
        return batch.count
    }

    func undo() {
        textAnnotationIndex = nil
        if annotations.isEmpty, let snapshot = clearedSnapshot {
            clearedSnapshot = nil
            annotations = snapshot.annotations
            undoGroupSizes = snapshot.undoGroupSizes
            let restoredMax = annotations.compactMap(\.calloutNumber).max() ?? 0
            let restoredNext = max(snapshot.nextCalloutNumber, restoredMax + 1)
            if var active = inProgress, active.tool == .numberedCallout {
                let existing = Set(annotations.compactMap(\.calloutNumber))
                if let activeNum = active.calloutNumber, existing.contains(activeNum) {
                    active.calloutNumber = restoredNext
                    inProgress = active
                }
            }
            let nextFromActive = (inProgress?.calloutNumber).map { $0 + 1 } ?? 0
            nextCalloutNumber = max(restoredNext, nextFromActive)
            return
        }
        clearedSnapshot = nil
        let removeCount = min(max(1, undoGroupSizes.popLast() ?? 1), annotations.count)
        if removeCount > 0 {
            annotations.removeLast(removeCount)
        }
        nextCalloutNumber = max(annotations.compactMap(\.calloutNumber).max() ?? 0, inProgress?.calloutNumber ?? 0) + 1
    }

    func clear() {
        if !annotations.isEmpty {
            let maxExisting = annotations.compactMap(\.calloutNumber).max() ?? 0
            clearedSnapshot = ClearedCanvasSnapshot(
                annotations: annotations,
                nextCalloutNumber: max(nextCalloutNumber, maxExisting + 1),
                undoGroupSizes: undoGroupSizes
            )
        }
        annotations.removeAll(); undoGroupSizes.removeAll(); inProgress = nil; textAnnotationIndex = nil; nextCalloutNumber = 1
    }

    func replaceTypingText(_ text: String) {
        if let i = textAnnotationIndex, annotations.indices.contains(i), annotations[i].tool == .text {
            clearedSnapshot = nil
            if text.isEmpty {
                annotations.remove(at: i)
                if let lastGroup = undoGroupSizes.popLast(), lastGroup > 1 {
                    undoGroupSizes.append(lastGroup - 1)
                }
                textAnnotationIndex = nil
            } else {
                annotations[i].text = text
            }
            return
        }
        guard !text.isEmpty else { return }
        clearedSnapshot = nil
        annotations.append(Annotation(tool: .text, points: [insertionPoint], style: currentStyle, text: text,
                                      fontSize: typingFontSize, fontName: typingFontName, rightAligned: typingRightAligned))
        undoGroupSizes.append(1)
        textAnnotationIndex = annotations.indices.last
    }

    func render(in context: CGContext, bounds: CGRect, includesPrivacyPreview: Bool, includesNativeTypingDraft: Bool = false) {
        let committedOps = committedOperations(excludingNativeDraft: !includesNativeTypingDraft)
        let inProgressOps = inProgress.map { AnnotationRenderPlan.operations(for: [$0]) } ?? []
        let allOps = committedOps + inProgressOps

        var highlightIndices: [Int] = []
        var highlightBounds = CGRect.null
        var nonHighlightIndices: [Int] = []
        nonHighlightIndices.reserveCapacity(allOps.count)

        for (index, op) in allOps.enumerated() {
            if !includesPrivacyPreview && op.isPrivacy { continue }
            if op.isHighlight {
                highlightIndices.append(index)
                let opBounds = Self.boundingRect(for: op)
                if !opBounds.isNull {
                    highlightBounds = highlightBounds.union(opBounds)
                }
            } else {
                nonHighlightIndices.append(index)
            }
        }

        if !highlightIndices.isEmpty {
            context.saveGState()
            context.setAlpha(AnnotationStyle.highlightAlpha)
            if !highlightBounds.isNull && highlightBounds.width > 0 && highlightBounds.height > 0 {
                context.beginTransparencyLayer(in: highlightBounds, auxiliaryInfo: nil)
            } else {
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            for idx in highlightIndices {
                render(allOps[idx], opIndex: idx, committedCount: committedOps.count, in: context, forceOpaque: true)
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        for idx in nonHighlightIndices {
            render(allOps[idx], opIndex: idx, committedCount: committedOps.count, in: context)
        }
    }

    private static func boundingRect(for op: AnnotationRenderOperation) -> CGRect {
        guard let first = op.points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in op.points.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let pad = max(4, op.style.rootWidth * 1.5 + 8)
        return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
    }

    private func smoothPath(for op: AnnotationRenderOperation, opIndex: Int, committedCount: Int) -> CGPath {
        if opIndex < committedCount, let cached = cachedSmoothPaths[opIndex] {
            return cached
        }
        let path = StrokePathBuilder.smoothPath(for: op.points)
        if opIndex < committedCount {
            cachedSmoothPaths[opIndex] = path
        }
        return path
    }

    private func render(_ op: AnnotationRenderOperation, opIndex: Int, committedCount: Int, in ctx: CGContext, forceOpaque: Bool = false) {
        guard let first = op.points.first else { return }
        let color = op.style.color.nsColor.withAlphaComponent(forceOpaque ? 1 : op.style.alpha)
        ctx.setStrokeColor(color.cgColor); ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(op.style.rootWidth); ctx.setLineCap(.round); ctx.setLineJoin(.round)

        switch op.kind {
        case .freehand, .highlightFreehand, .blurFreehand:
            let previewColor = op.kind == .blurFreehand ? NSColor.systemGray.withAlphaComponent(0.55) : color
            let isSolidPen = op.kind == .freehand && !forceOpaque
            if op.points.allSatisfy({ hypot($0.x - first.x, $0.y - first.y) < 0.01 }) {
                let r = op.style.rootWidth * 0.5
                if isSolidPen {
                    let haloR = r + max(1.0, op.style.rootWidth * 0.16)
                    ctx.saveGState()
                    ctx.setFillColor(Self.opticalHaloColor(for: op.style.color).cgColor)
                    ctx.fillEllipse(in: CGRect(x: first.x - haloR, y: first.y - haloR, width: haloR * 2, height: haloR * 2))
                    ctx.restoreGState()
                }
                ctx.setFillColor(previewColor.cgColor)
                ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: op.style.rootWidth, height: op.style.rootWidth))
            } else {
                let path = smoothPath(for: op, opIndex: opIndex, committedCount: committedCount)
                if isSolidPen {
                    strokeWithOpticalHalo(path: path, width: op.style.rootWidth, color: op.style.color, strokeColor: previewColor, in: ctx)
                } else {
                    ctx.setStrokeColor(previewColor.cgColor)
                    ctx.addPath(path); ctx.strokePath()
                }
            }
        case .line, .arrow:
            guard let last = op.points.last else { return }
            if op.kind == .arrow, op.points.count >= 2, hypot(last.x - first.x, last.y - first.y) >= op.style.rootWidth * 3.5 {
                drawArrow(tail: last, tip: first, width: op.style.rootWidth, annotationColor: op.style.color, color: color, in: ctx)
            } else {
                let path = CGMutablePath()
                path.move(to: first); path.addLine(to: last)
                if !forceOpaque {
                    strokeWithOpticalHalo(path: path, width: op.style.rootWidth, color: op.style.color, strokeColor: color, in: ctx)
                } else {
                    ctx.addPath(path); ctx.strokePath()
                }
            }
        case .rectangleOutline, .rectangleFill:
            guard let last = op.points.last else { return }
            let r = CGRect(origin: first, size: CGSize(width: last.x - first.x, height: last.y - first.y)).standardized
            let cornerRadius = min(8, min(r.width, r.height) * 0.18)
            let rounded = CGPath(roundedRect: r, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            if op.kind == .rectangleFill {
                ctx.addPath(rounded); ctx.fillPath()
            } else if !forceOpaque {
                strokeWithOpticalHalo(path: rounded, width: op.style.rootWidth, color: op.style.color, strokeColor: color, in: ctx)
            } else {
                ctx.addPath(rounded); ctx.strokePath()
            }
        case .ellipseOutline, .ellipseFill:
            guard let last = op.points.last else { return }
            let r = CGRect(origin: first, size: CGSize(width: last.x - first.x, height: last.y - first.y)).standardized
            if op.kind == .ellipseFill {
                ctx.fillEllipse(in: r)
            } else if !forceOpaque {
                let ellipse = CGPath(ellipseIn: r, transform: nil)
                strokeWithOpticalHalo(path: ellipse, width: op.style.rootWidth, color: op.style.color, strokeColor: color, in: ctx)
            } else {
                ctx.strokeEllipse(in: r)
            }
        case .redactionFill:
            guard let last = op.points.last else { return }
            ctx.saveGState(); ctx.setAlpha(1)
            ctx.fill(CGRect(origin: first, size: CGSize(width: last.x - first.x, height: last.y - first.y)).standardized)
            ctx.restoreGState()
        case .numberedCallout: drawNumberedCallout(op, in: ctx)
        case .text: drawText(op, in: ctx)
        }
    }

    static func opticalHaloColor(for color: AnnotationColor) -> NSColor {
        switch color {
        case .black, .blue:
            return NSColor.white.withAlphaComponent(0.32)
        case .white, .yellow:
            return NSColor.black.withAlphaComponent(0.34)
        case .red, .green, .orange, .pink:
            return NSColor.black.withAlphaComponent(0.24)
        }
    }

    static func calloutForegroundColor(for badgeColor: AnnotationColor) -> NSColor {
        switch badgeColor {
        case .yellow, .white:
            return NSColor(white: 0.10, alpha: 1.0)
        case .red, .green, .blue, .orange, .pink, .black:
            return .white
        }
    }

    /// Draws a crisp optical contrast halo + primary stroke in 2 fast CoreGraphics
    /// passes without invoking the expensive CPU Gaussian shadow rasterizer.
    private func strokeWithOpticalHalo(
        path: CGPath,
        width: CGFloat,
        color: AnnotationColor,
        strokeColor: NSColor,
        in ctx: CGContext
    ) {
        let haloWidth = width + max(2.2, width * 0.34)
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(Self.opticalHaloColor(for: color).cgColor)
        ctx.setLineWidth(haloWidth)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(width)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func withFlippedNSContext(_ ctx: CGContext, _ body: () -> Void) {
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = prev }
        body()
    }

    private func drawText(_ op: AnnotationRenderOperation, in ctx: CGContext) {
        guard let pt = op.points.first else { return }
        let p = NSMutableParagraphStyle(); p.alignment = op.rightAligned ? .right : .left
        let shadow = NSShadow()
        shadow.shadowColor = (op.style.color == .black ? NSColor.white : NSColor.black).withAlphaComponent(0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Self.typingFont(named: op.fontName, size: op.fontSize),
            .foregroundColor: op.style.color.nsColor.withAlphaComponent(op.style.alpha),
            .paragraphStyle: p,
            .shadow: shadow
        ]
        let str = NSString(string: op.text)
        withFlippedNSContext(ctx) {
            if op.rightAligned {
                let sz = str.size(withAttributes: attrs)
                str.draw(in: CGRect(x: pt.x - sz.width, y: pt.y, width: sz.width, height: sz.height), withAttributes: attrs)
            } else { str.draw(at: pt, withAttributes: attrs) }
        }
    }

    private func drawNumberedCallout(_ op: AnnotationRenderOperation, in ctx: CGContext) {
        guard let center = op.points.last, let num = op.calloutNumber else { return }
        let r = max(12, op.style.rootWidth * 2.4)
        let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setAlpha(1)
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4.5, color: NSColor.black.withAlphaComponent(0.34).cgColor)
        ctx.setFillColor(op.style.color.nsColor.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setAlpha(1)
        let ringColor = op.style.color == .white ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.92)
        ctx.setStrokeColor(ringColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: circle.insetBy(dx: 1.0, dy: 1.0))
        ctx.restoreGState()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: r * 0.96, weight: .bold),
            .foregroundColor: Self.calloutForegroundColor(for: op.style.color)
        ]
        let str = NSString(string: String(num)), sz = str.size(withAttributes: attrs)
        withFlippedNSContext(ctx) { str.draw(at: CGPoint(x: circle.midX - sz.width / 2, y: circle.midY - sz.height / 2), withAttributes: attrs) }
    }

    private func drawArrow(tail: CGPoint, tip: CGPoint, width: CGFloat, annotationColor: AnnotationColor, color: NSColor, in ctx: CGContext) {
        let dx = tip.x - tail.x, dy = tip.y - tail.y, len = hypot(dx, dy)
        let ux: CGFloat = len > 0 ? dx / len : 1, uy: CGFloat = len > 0 ? dy / len : 0
        let headLen = width * 3.5, halfW = width * 2
        let bx = tip.x - ux * headLen, by = tip.y - uy * headLen
        let left = CGPoint(x: bx - uy * halfW, y: by + ux * halfW), right = CGPoint(x: bx + uy * halfW, y: by - ux * halfW)
        let mid = CGPoint(x: tip.x - ux * headLen / 2, y: tip.y - uy * headLen / 2)

        let shaft = CGMutablePath()
        shaft.move(to: tail); shaft.addLine(to: mid)
        let head = CGMutablePath()
        head.move(to: tip); head.addLine(to: left); head.addLine(to: mid); head.addLine(to: right); head.closeSubpath()

        // Dual-tier optical halo without CPU Gaussian shadow pass
        ctx.saveGState()
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let haloDelta = max(2.0, width * 0.32)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(width + haloDelta + 3.0)
        ctx.addPath(shaft); ctx.strokePath()
        ctx.setLineWidth(haloDelta + 3.0)
        ctx.addPath(head); ctx.strokePath()

        ctx.setStrokeColor(Self.opticalHaloColor(for: annotationColor).cgColor)
        ctx.setLineWidth(width + haloDelta)
        ctx.addPath(shaft); ctx.strokePath()
        ctx.setLineWidth(haloDelta)
        ctx.addPath(head); ctx.strokePath()

        // Crisp primary shaft + filled head
        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width)
        ctx.addPath(shaft); ctx.strokePath()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(head); ctx.fillPath()
        ctx.restoreGState()
    }
}
