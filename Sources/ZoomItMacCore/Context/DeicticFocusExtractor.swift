import CoreGraphics
import Foundation

struct DeicticCalloutFocus: Codable, Equatable, Sendable {
    var step: Int
    var targetText: String

    enum CodingKeys: String, CodingKey {
        case step
        case targetText = "target_text"
    }
}

struct DeicticFocusResult: Codable, Equatable, Sendable {
    var emphasizedText: [String]
    var typedNotes: [String]
    var callouts: [DeicticCalloutFocus]
    var gestureKinds: [String]
    var surroundingText: String

    enum CodingKeys: String, CodingKey {
        case emphasizedText = "emphasized_text"
        case typedNotes = "typed_notes"
        case callouts
        case gestureKinds = "gesture_kinds"
        case surroundingText = "surrounding_text"
    }

    static let empty = DeicticFocusResult(
        emphasizedText: [],
        typedNotes: [],
        callouts: [],
        gestureKinds: [],
        surroundingText: ""
    )
}

/// Dual-plane token-level deictic focus extractor.
///
/// 1. Physically paints opaque black over `.blur` and `.redact` regions on the
///    clean unannotated viewport image BEFORE Vision OCR runs (information-theoretic
///    zero-bit leakage while preserving unredacted text on the same row).
/// 2. Solves 4 geometric receptive fields on sub-line token boxes:
///    closed loop/box/ellipse, arrow-tip forward cone, underline/highlighter
///    corridor, and numbered callout neighborhood.
enum DeicticFocusExtractor {
    static let privacyPaddingPt: CGFloat = 6.0
    static let maxSurroundingChars = 360

    static func extract(
        cleanImage: CGImage,
        annotations: [Annotation],
        contentSize: CGSize
    ) async -> DeicticFocusResult {
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0 else { return .empty }
        let safeImage = blackoutPrivacyRegions(
            in: cleanImage,
            annotations: annotations,
            contentSize: contentSize
        )
        let tokens = await SecretRedactionScanner.recognizeWordBoxes(
            in: safeImage,
            contentSize: contentSize
        )
        var focus = extract(from: tokens, annotations: annotations, contentSize: contentSize)
        guard let region = detailRegion(annotations: annotations, contentSize: contentSize),
              focus.emphasizedText.isEmpty || tokens.contains(where: {
                  $0.boundingBox.height <= 18 && region.contains(CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY))
              }),
              let cropped = detailImage(from: safeImage, region: region, contentSize: contentSize)
        else { return focus }

        // Vision can lose short labels in a large desktop image. Use one local pass on
        // already-masked pixels. Keep full-frame context and apply the same geometry and
        // privacy exclusions after mapping the local observations back to canvas points.
        let local = await SecretRedactionScanner.recognizeWordBoxes(in: cropped.image, contentSize: cropped.region.size)
        let mapped = local.map { token in
            var copy = token
            copy.boundingBox = token.boundingBox.offsetBy(dx: cropped.region.minX, dy: cropped.region.minY)
            return copy
        }
        let refined = extract(from: mapped, annotations: annotations, contentSize: contentSize)
        if shouldPreferDetailText(full: focus.emphasizedText, detail: refined.emphasizedText) {
            focus.emphasizedText = refined.emphasizedText
        }
        return focus
    }

    /// Reject empty, whitespace-only, or clipped substring downgrades while keeping
    /// genuine local CJK corrections and newly recovered words.
    static func shouldPreferDetailText(full: [String], detail: [String]) -> Bool {
        let detailNorm = detail.joined().filter { !$0.isWhitespace }
        guard !detailNorm.isEmpty else { return false }
        let fullNorm = full.joined().filter { !$0.isWhitespace }
        guard !fullNorm.isEmpty else { return true }
        guard detailNorm != fullNorm else { return false }
        if fullNorm.count > detailNorm.count, fullNorm.contains(detailNorm) {
            return false
        }
        return true
    }

    /// Bound extra OCR cost to one small target. Larger selections and multiple gestures
    /// rely on the full-frame result so no selected region is silently discarded.
    static func detailRegion(annotations: [Annotation], contentSize: CGSize) -> CGRect? {
        let marks = annotations.filter { $0.tool != .redact && $0.tool != .blur && $0.tool != .text }
        guard marks.count == 1, let mark = marks.first else { return nil }
        let center: CGPoint
        switch mark.tool {
        case .arrow:
            guard let tip = mark.points.last else { return nil }
            center = tip
        case .pen, .rectangle, .ellipse:
            guard let box = boundingRect(of: mark.points), box.width <= 160, box.height <= 64,
                  mark.tool != .pen || isFreehandLoop(points: mark.points, bbox: box) else { return nil }
            center = CGPoint(x: box.midX, y: box.midY)
        default:
            return nil
        }
        guard center.x.isFinite, center.y.isFinite,
              CGRect(origin: .zero, size: contentSize).contains(center) else { return nil }
        let width = min(contentSize.width, 320), height = min(contentSize.height, 128)
        guard width >= 48, height >= 32 else { return nil }
        let x = min(max(0, center.x - width / 2), contentSize.width - width)
        let y = min(max(0, center.y - height / 2), contentSize.height - height)
        return CGRect(x: floor(x), y: floor(y), width: width, height: height)
    }

    private static func detailImage(
        from image: CGImage,
        region: CGRect,
        contentSize: CGSize
    ) -> (image: CGImage, region: CGRect)? {
        guard image.width > 0, image.height > 0 else { return nil }
        let sx = CGFloat(image.width) / contentSize.width
        let sy = CGFloat(image.height) / contentSize.height
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let crop = region.applying(CGAffineTransform(scaleX: sx, y: sy)).integral.intersection(bounds)
        guard !crop.isEmpty, let part = image.cropping(to: crop) else { return nil }
        let actualRegion = CGRect(
            x: crop.minX / sx,
            y: crop.minY / sy,
            width: crop.width / sx,
            height: crop.height / sy
        )
        let w = max(1, Int((actualRegion.width * 3).rounded()))
        let h = max(1, Int((actualRegion.height * 3).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: SharedGPUContext.preferredColorSpace(for: image),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let upscaled = ctx.makeImage() else { return nil }
        return (upscaled, actualRegion)
    }

    /// Fail-closed pixel blackout of all `.blur` and `.redact` regions on a clean
    /// base image prior to OCR. Returns a 1x1 black image if context creation fails.
    static func blackoutPrivacyRegions(
        in cleanImage: CGImage,
        annotations: [Annotation],
        contentSize: CGSize
    ) -> CGImage {
        let rects = privacyMaskRects(from: annotations)
        guard !rects.isEmpty, contentSize.width > 0, contentSize.height > 0 else {
            return cleanImage
        }

        let width = cleanImage.width
        let height = cleanImage.height
        let colorSpace = SharedGPUContext.preferredColorSpace(for: cleanImage)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return failClosedBlackImage()
        }

        ctx.draw(cleanImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let sx = CGFloat(width) / contentSize.width
        let sy = CGFloat(height) / contentSize.height

        // Flip to top-left content coordinates to match Annotation.points
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: sx, y: -sy)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for rect in rects {
            ctx.fill(rect)
        }
        ctx.restoreGState()

        return ctx.makeImage() ?? failClosedBlackImage()
    }

    /// Pure deterministic geometric solver operating on sub-line token boxes.
    static func extract(
        from tokens: [DeicticTokenBox],
        annotations: [Annotation],
        contentSize: CGSize
    ) -> DeicticFocusResult {
        let privacyRects = privacyMaskRects(from: annotations)
        let safeTokens = tokens.filter { token in
            let box = token.boundingBox.standardized
            guard box.width > 0, box.height > 0 else { return false }
            return !privacyRects.contains { $0.intersects(box) }
        }

        var hitTokenIndices = Set<Int>()
        var typedNotes: [String] = []
        var callouts: [DeicticCalloutFocus] = []
        var gestureKindsOrdered: [String] = []
        var seenGestures = Set<String>()

        func recordGesture(_ kind: String) {
            if seenGestures.insert(kind).inserted {
                gestureKindsOrdered.append(kind)
            }
        }

        var numberedAnnotations: [(step: Int, ann: Annotation)] = []

        for ann in annotations {
            switch ann.tool {
            case .blur, .redact:
                continue

            case .text:
                let trimmed = ann.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    typedNotes.append(trimmed)
                    recordGesture("text")
                }

            case .rectangle, .ellipse:
                guard let rect = boundingRect(of: ann.points), rect.width > 2, rect.height > 2 else { continue }
                recordGesture(ann.tool == .rectangle ? "rectangle" : "ellipse")
                for (idx, token) in safeTokens.enumerated() {
                    let tb = token.boundingBox.standardized
                    let inside: Bool
                    if ann.tool == .ellipse {
                        inside = pointInEllipse(CGPoint(x: tb.midX, y: tb.midY), rect: rect)
                            || coverageRatio(token: tb, region: rect) >= 0.30
                    } else {
                        inside = rect.contains(CGPoint(x: tb.midX, y: tb.midY))
                            || coverageRatio(token: tb, region: rect) >= 0.30
                    }
                    if inside { hitTokenIndices.insert(idx) }
                }

            case .pen:
                guard let rect = boundingRect(of: ann.points) else { continue }
                if isFreehandLoop(points: ann.points, bbox: rect) {
                    recordGesture("freehand_loop")
                    for (idx, token) in safeTokens.enumerated() {
                        let tb = token.boundingBox.standardized
                        let center = CGPoint(x: tb.midX, y: tb.midY)
                        if pointInPolygon(center, polygon: ann.points)
                            || coverageRatio(token: tb, region: rect) >= 0.32 {
                            hitTokenIndices.insert(idx)
                        }
                    }
                } else if isHorizontalUnderline(bbox: rect) {
                    recordGesture("underline")
                    for (idx, token) in safeTokens.enumerated() {
                        let tb = token.boundingBox.standardized
                        let corridorTop = rect.minY - max(28, 1.85 * max(token.lineHeight, tb.height))
                        let corridorBottom = rect.maxY + 4
                        let verticalHit = tb.maxY >= corridorTop && tb.minY <= corridorBottom && tb.midY <= rect.maxY + 2
                        let overlapX = max(0, min(tb.maxX, rect.maxX + 6) - max(tb.minX, rect.minX - 6))
                        if verticalHit && overlapX >= 0.35 * tb.width {
                            hitTokenIndices.insert(idx)
                        }
                    }
                } else {
                    recordGesture("pen")
                    let expanded = rect.insetBy(dx: -6, dy: -6)
                    for (idx, token) in safeTokens.enumerated() {
                        if coverageRatio(token: token.boundingBox.standardized, region: expanded) >= 0.35 {
                            hitTokenIndices.insert(idx)
                        }
                    }
                }

            case .highlighter:
                guard let rect = boundingRect(of: ann.points) else { continue }
                recordGesture("highlighter")
                let pad = max(4, ann.style.rootWidth * 1.2)
                let expanded = rect.insetBy(dx: -pad, dy: -pad)
                for (idx, token) in safeTokens.enumerated() {
                    if coverageRatio(token: token.boundingBox.standardized, region: expanded) >= 0.25 {
                        hitTokenIndices.insert(idx)
                    }
                }

            case .line:
                guard let rect = boundingRect(of: ann.points) else { continue }
                recordGesture("line")
                if isHorizontalUnderline(bbox: rect) {
                    for (idx, token) in safeTokens.enumerated() {
                        let tb = token.boundingBox.standardized
                        let corridorTop = rect.minY - max(28, 1.85 * max(token.lineHeight, tb.height))
                        let overlapX = max(0, min(tb.maxX, rect.maxX + 6) - max(tb.minX, rect.minX - 6))
                        if tb.maxY >= corridorTop && tb.midY <= rect.maxY + 4 && overlapX >= 0.35 * tb.width {
                            hitTokenIndices.insert(idx)
                        }
                    }
                }

            case .arrow:
                guard ann.points.count >= 2,
                      let tail = ann.points.first,
                      let tip = ann.points.last else { continue }
                let dx = tip.x - tail.x
                let dy = tip.y - tail.y
                let length = hypot(dx, dy)
                guard length > 4 else { continue }
                recordGesture("arrow")
                let ux = dx / length
                let uy = dy / length
                let nx = -uy
                let ny = ux

                var bestIndex: Int?
                var bestScore = CGFloat.greatestFiniteMagnitude
                let tanCone: CGFloat = 0.781 // tan(38°)

                for (idx, token) in safeTokens.enumerated() {
                    let tb = token.boundingBox.standardized
                    let q = closestPoint(in: tb, to: tip)
                    let rx = q.x - tip.x
                    let ry = q.y - tip.y
                    let dParallel = rx * ux + ry * uy
                    let dPerp = abs(rx * nx + ry * ny)
                    guard dParallel >= -14, dParallel <= 110 else { continue }
                    let maxPerp = max(18, max(0, dParallel) * tanCone + 14)
                    guard dPerp <= maxPerp else { continue }
                    let score = max(0, dParallel) + 1.8 * dPerp
                    if score < bestScore {
                        bestScore = score
                        bestIndex = idx
                    }
                }

                if let hitIdx = bestIndex {
                    let phraseIndices = expandSameLinePhrase(from: hitIdx, in: safeTokens, maxGap: 20)
                    hitTokenIndices.formUnion(phraseIndices)
                }

            case .numberedCallout:
                guard let _ = ann.points.first else { continue }
                numberedAnnotations.append((ann.calloutNumber ?? (numberedAnnotations.count + 1), ann))
            }
        }

        if !numberedAnnotations.isEmpty {
            recordGesture("numbered_callout")
            for item in numberedAnnotations.sorted(by: { $0.step < $1.step }) {
                guard let center = item.ann.points.first else { continue }
                var bestIdx: Int?
                var bestDist = CGFloat.greatestFiniteMagnitude
                for (idx, token) in safeTokens.enumerated() {
                    let tb = token.boundingBox.standardized
                    let q = closestPoint(in: tb, to: center)
                    let rawDist = hypot(q.x - center.x, q.y - center.y)
                    guard rawDist <= 88 else { continue }
                    let directionalFactor: CGFloat = (tb.midX >= center.x - 10) ? 0.8 : 1.0
                    let weighted = rawDist * directionalFactor
                    if weighted < bestDist {
                        bestDist = weighted
                        bestIdx = idx
                    }
                }
                if let hitIdx = bestIdx {
                    let phraseIndices = expandSameLinePhrase(from: hitIdx, in: safeTokens, maxGap: 20)
                    hitTokenIndices.formUnion(phraseIndices)
                    let phrase = assemblePhrases(indices: phraseIndices, from: safeTokens).joined(separator: " ")
                    if !phrase.isEmpty {
                        callouts.append(DeicticCalloutFocus(step: item.step, targetText: phrase))
                    }
                }
            }
        }

        let emphasized = assemblePhrases(indices: hitTokenIndices, from: safeTokens)
        let surrounding = buildSurroundingText(from: safeTokens, maxChars: maxSurroundingChars)

        return DeicticFocusResult(
            emphasizedText: emphasized,
            typedNotes: typedNotes,
            callouts: callouts,
            gestureKinds: gestureKindsOrdered,
            surroundingText: surrounding
        )
    }

    // MARK: - Geometry Helpers

    static func privacyMaskRects(from annotations: [Annotation]) -> [CGRect] {
        var rects: [CGRect] = []
        for ann in annotations where ann.tool == .blur || ann.tool == .redact {
            guard let bbox = boundingRect(of: ann.points) else { continue }
            let extraPad: CGFloat = ann.tool == .blur ? max(privacyPaddingPt, ann.style.rootWidth * 2 + privacyPaddingPt) : privacyPaddingPt
            let expanded = bbox.insetBy(dx: -extraPad, dy: -extraPad).standardized
            if expanded.width > 0, expanded.height > 0 {
                rects.append(expanded)
            }
        }
        return rects
    }

    static func boundingRect(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func isFreehandLoop(points: [CGPoint], bbox: CGRect) -> Bool {
        guard points.count >= 4, let first = points.first, let last = points.last else { return false }
        let area = bbox.width * bbox.height
        guard area > 144, bbox.height >= 14 else { return false }
        var arcLength: CGFloat = 0
        for i in 1..<points.count {
            arcLength += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        let endDist = hypot(last.x - first.x, last.y - first.y)
        if endDist < max(36, 0.30 * arcLength) {
            return true
        }
        let aspect = max(bbox.width, bbox.height) / max(1, min(bbox.width, bbox.height))
        return aspect < 2.6 && arcLength > (bbox.width + bbox.height) * 1.45
    }

    private static func isHorizontalUnderline(bbox: CGRect) -> Bool {
        bbox.width >= 20 && (bbox.width / max(1, bbox.height)) >= 2.5
    }

    private static func coverageRatio(token: CGRect, region: CGRect) -> CGFloat {
        let inter = token.intersection(region)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let tokenArea = max(1, token.width * token.height)
        return (inter.width * inter.height) / tokenArea
    }

    private static func pointInEllipse(_ p: CGPoint, rect: CGRect) -> Bool {
        let rx = rect.width / 2
        let ry = rect.height / 2
        guard rx > 0, ry > 0 else { return false }
        let nx = (p.x - rect.midX) / rx
        let ny = (p.y - rect.midY) / ry
        return nx * nx + ny * ny <= 1.05
    }

    private static func pointInPolygon(_ p: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3, let bbox = boundingRect(of: polygon), bbox.contains(p) else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            let dy = pj.y - pi.y
            if ((pi.y > p.y) != (pj.y > p.y)) && abs(dy) > 1e-6 {
                let xIntersect = (pj.x - pi.x) * (p.y - pi.y) / dy + pi.x
                if p.x < xIntersect { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    private static func closestPoint(in rect: CGRect, to p: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(p.x, rect.minX), rect.maxX),
            y: min(max(p.y, rect.minY), rect.maxY)
        )
    }

    private static func expandSameLinePhrase(from seedIndex: Int, in tokens: [DeicticTokenBox], maxGap: CGFloat) -> Set<Int> {
        let seed = tokens[seedIndex]
        let sameLine = tokens.enumerated()
            .filter { $0.element.lineIndex == seed.lineIndex }
            .sorted { $0.element.boundingBox.minX < $1.element.boundingBox.minX }

        guard let pos = sameLine.firstIndex(where: { $0.offset == seedIndex }) else {
            return [seedIndex]
        }

        var result: Set<Int> = [seedIndex]
        // Walk left
        var cur = pos
        while cur > 0 {
            let prev = sameLine[cur - 1]
            let curr = sameLine[cur]
            let gap = curr.element.boundingBox.minX - prev.element.boundingBox.maxX
            if gap <= maxGap {
                result.insert(prev.offset)
                cur -= 1
            } else {
                break
            }
        }
        // Walk right
        cur = pos
        while cur + 1 < sameLine.count {
            let curr = sameLine[cur]
            let next = sameLine[cur + 1]
            let gap = next.element.boundingBox.minX - curr.element.boundingBox.maxX
            if gap <= maxGap {
                result.insert(next.offset)
                cur += 1
            } else {
                break
            }
        }
        return result
    }

    private static func assemblePhrases(indices: Set<Int>, from tokens: [DeicticTokenBox]) -> [String] {
        guard !indices.isEmpty else { return [] }
        let sorted = indices.map { tokens[$0] }.sorted { a, b in
            if a.lineIndex != b.lineIndex { return a.lineIndex < b.lineIndex }
            return a.boundingBox.minX < b.boundingBox.minX
        }

        var phrases: [String] = []
        var currentLine = -1
        var currentText = ""
        var lastMaxX: CGFloat = 0

        for token in sorted {
            if token.lineIndex == currentLine && (token.boundingBox.minX - lastMaxX) <= 24 {
                currentText += " " + token.text
            } else {
                if !currentText.isEmpty { phrases.append(currentText) }
                currentLine = token.lineIndex
                currentText = token.text
            }
            lastMaxX = token.boundingBox.maxX
        }
        if !currentText.isEmpty { phrases.append(currentText) }

        var seen = Set<String>()
        return phrases.filter { seen.insert($0).inserted }
    }

    private static func buildSurroundingText(from tokens: [DeicticTokenBox], maxChars: Int) -> String {
        guard !tokens.isEmpty else { return "" }
        let sorted = tokens.sorted { a, b in
            if a.lineIndex != b.lineIndex { return a.lineIndex < b.lineIndex }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        var out = ""
        var lastLine = -1
        for token in sorted {
            let sep = out.isEmpty ? "" : (token.lineIndex == lastLine ? " " : " · ")
            if out.count + sep.count + token.text.count > maxChars {
                break
            }
            out += sep + token.text
            lastLine = token.lineIndex
        }
        return out
    }

    private static func failClosedBlackImage() -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        var pixel: [UInt8] = [0, 0, 0, 255]
        let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }
}
