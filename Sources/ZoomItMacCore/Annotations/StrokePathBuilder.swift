import CoreGraphics

/// Pure, deterministic stroke geometry smoothing for 120Hz freehand drawing.
/// Thins sub-pixel pointer jitter while preserving exact endpoints, then emits
/// a C¹-continuous quadratic Bézier midpoint spline so fast mouse/trackpad
/// circles render smoothly without polygonal kinks.
enum StrokePathBuilder {
    static func thinnedPoints(from points: [CGPoint], minimumSpacing: CGFloat = 1.5) -> [CGPoint] {
        guard points.count > 2 else { return points }
        let thresholdSq = max(0, minimumSpacing) * max(0, minimumSpacing)
        var result: [CGPoint] = [points[0]]
        result.reserveCapacity(points.count)
        var lastKept = points[0]

        for i in 1..<(points.count - 1) {
            let p = points[i]
            let dx = p.x - lastKept.x
            let dy = p.y - lastKept.y
            if (dx * dx + dy * dy) >= thresholdSq {
                result.append(p)
                lastKept = p
            }
        }
        if let end = points.last {
            result.append(end)
        }
        return result
    }

    static func smoothPath(for points: [CGPoint], minimumSpacing: CGFloat = 1.5) -> CGPath {
        let path = CGMutablePath()
        let filtered = thinnedPoints(from: points, minimumSpacing: minimumSpacing)
        guard let first = filtered.first else { return path }

        path.move(to: first)
        if filtered.count == 1 {
            return path
        }
        if filtered.count == 2 {
            path.addLine(to: filtered[1])
            return path
        }

        // First segment: straight line to first midpoint so the start tangent is clean.
        let firstMid = midpoint(filtered[0], filtered[1])
        path.addLine(to: firstMid)

        for i in 1..<(filtered.count - 1) {
            let control = filtered[i]
            let nextMid = midpoint(filtered[i], filtered[i + 1])
            path.addQuadCurve(to: nextMid, control: control)
        }

        // Final segment reaches the exact last pointer sample.
        if let last = filtered.last {
            path.addLine(to: last)
        }
        return path
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
    }
}
