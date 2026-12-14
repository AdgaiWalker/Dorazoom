import AppKit
import CoreGraphics

enum AnnotationContextCropPlanner {
    /// Computes a smart context crop rectangle around `annotations` inside `viewportBounds`.
    /// Accounts for stroke widths, arrowheads, callout circle radii, and text metrics,
    /// adds adaptive proportional `padding` so small marks keep surrounding UI context
    /// for AI models and teammates, enforces `minimumSize`, clamps to `viewportBounds`,
    /// and returns `viewportBounds` unchanged if annotations are empty or cover >= 75% of area.
    @MainActor
    static func cropRect(
        for annotations: [Annotation],
        in viewportBounds: CGRect,
        padding: CGFloat? = nil,
        minimumSize: CGSize? = nil
    ) -> CGRect {
        let viewport = viewportBounds.standardized
        guard viewport.width > 0, viewport.height > 0 else { return viewport }
        guard !annotations.isEmpty else { return viewport }

        var union = CGRect.null
        for annotation in annotations {
            guard let bounds = boundingRect(for: annotation) else { continue }
            union = union.isNull ? bounds : union.union(bounds)
        }
        guard !union.isNull, union.width.isFinite, union.height.isFinite else {
            return viewport
        }

        let resolvedPadding = padding ?? max(144, min(viewport.width, viewport.height) * 0.14)
        let safePadding = max(0, resolvedPadding)
        var padded = union.insetBy(dx: -safePadding, dy: -safePadding)

        // Desktop UIs organize semantic identity horizontally along rows (line numbers on the left,
        // table IDs on the left, action buttons & settings toggles on the right), while unrelated
        // screen noise stacks vertically. For compact-height marks on landscape displays, preserve a
        // wide horizontal row-span context window (up to 90% width / 1560pt) while keeping vertical
        // height tight (~360pt) — dropping ~65-70% of screen pixels without amputating row labels.
        let resolvedMin: CGSize
        if let minimumSize {
            resolvedMin = minimumSize
        } else {
            let isLandscape = viewport.width > viewport.height
            let isCompactVertically = padded.height <= viewport.height * 0.55
            let defaultMinWidth = (isLandscape && isCompactVertically)
                ? min(1560, viewport.width * 0.90)
                : min(560, viewport.width * 0.48)
            let defaultMinHeight = min(360, viewport.height * 0.45)
            resolvedMin = CGSize(width: defaultMinWidth, height: defaultMinHeight)
        }
        let targetMinW = min(max(0, resolvedMin.width), viewport.width)
        let targetMinH = min(max(0, resolvedMin.height), viewport.height)
        if padded.width < targetMinW {
            let delta = (targetMinW - padded.width) / 2
            padded = padded.insetBy(dx: -delta, dy: 0)
        }
        if padded.height < targetMinH {
            let delta = (targetMinH - padded.height) / 2
            padded = padded.insetBy(dx: 0, dy: -delta)
        }

        // Shift inside viewport bounds while preserving size where possible, then clamp.
        if padded.minX < viewport.minX {
            padded.origin.x = viewport.minX
        }
        if padded.maxX > viewport.maxX {
            padded.origin.x = viewport.maxX - padded.width
        }
        if padded.minY < viewport.minY {
            padded.origin.y = viewport.minY
        }
        if padded.maxY > viewport.maxY {
            padded.origin.y = viewport.maxY - padded.height
        }

        let clamped = padded.intersection(viewport)
        guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else {
            return viewport
        }

        let viewportArea = viewport.width * viewport.height
        let croppedArea = clamped.width * clamped.height
        if viewportArea > 0, (croppedArea / viewportArea) >= 0.75 {
            return viewport
        }

        return clamped
    }

    /// Crops `image` to `cropRect` (expressed in `viewportBounds` coordinates) while
    /// preserving the source `CGImage`'s `CGColorSpace` (e.g. Display P3).
    static func cropImage(
        _ image: CGImage,
        cropRect: CGRect,
        viewportBounds: CGRect
    ) -> CGImage? {
        let viewport = viewportBounds.standardized
        let crop = cropRect.standardized
        guard viewport.width > 0, viewport.height > 0,
              image.width > 0, image.height > 0 else {
            return nil
        }
        if crop.equalTo(viewport) {
            return image
        }

        let scaleX = CGFloat(image.width) / viewport.width
        let scaleY = CGFloat(image.height) / viewport.height
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixelRect = CGRect(
            x: (crop.minX - viewport.minX) * scaleX,
            y: (crop.minY - viewport.minY) * scaleY,
            width: crop.width * scaleX,
            height: crop.height * scaleY
        ).integral.intersection(imageBounds)

        guard !pixelRect.isNull, pixelRect.width >= 1, pixelRect.height >= 1 else {
            return image
        }
        return image.cropping(to: pixelRect) ?? image
    }

    // MARK: - Per-Annotation Bounds

    @MainActor
    static func boundingRect(for annotation: Annotation) -> CGRect? {
        guard let first = annotation.points.first else { return nil }
        let halfStroke = max(0.5, annotation.style.rootWidth * 0.5)

        switch annotation.tool {
        case .pen, .highlighter, .blur:
            var rect = CGRect(origin: first, size: .zero)
            for point in annotation.points.dropFirst() {
                rect = rect.union(CGRect(origin: point, size: .zero))
            }
            return rect.insetBy(dx: -halfStroke, dy: -halfStroke)

        case .line:
            let last = annotation.points.last ?? first
            return CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(last.x - first.x),
                height: abs(last.y - first.y)
            ).insetBy(dx: -halfStroke, dy: -halfStroke)

        case .arrow:
            let last = annotation.points.last ?? first
            var rect = CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(last.x - first.x),
                height: abs(last.y - first.y)
            ).insetBy(dx: -halfStroke, dy: -halfStroke)

            // Account for arrowhead wings at `first` (tip) per AnnotationController.drawArrow.
            let width = annotation.style.rootWidth
            let dx = first.x - last.x
            let dy = first.y - last.y
            let len = hypot(dx, dy)
            if len >= width * 3.5, len > 0 {
                let ux = dx / len
                let uy = dy / len
                let headLen = width * 3.5
                let halfW = width * 2
                let bx = first.x - ux * headLen
                let by = first.y - uy * headLen
                let left = CGPoint(x: bx - uy * halfW, y: by + ux * halfW)
                let right = CGPoint(x: bx + uy * halfW, y: by - ux * halfW)
                rect = rect.union(CGRect(origin: left, size: .zero))
                rect = rect.union(CGRect(origin: right, size: .zero))
            }
            return rect

        case .rectangle, .ellipse:
            let last = annotation.points.last ?? first
            let base = CGRect(
                origin: first,
                size: CGSize(width: last.x - first.x, height: last.y - first.y)
            ).standardized
            let isFill = AnnotationRenderPlan.isHighlight(annotation)
            return isFill ? base : base.insetBy(dx: -halfStroke, dy: -halfStroke)

        case .redact:
            let last = annotation.points.last ?? first
            return CGRect(
                origin: first,
                size: CGSize(width: last.x - first.x, height: last.y - first.y)
            ).standardized

        case .numberedCallout:
            let center = annotation.points.last ?? first
            let radius = max(12, annotation.style.rootWidth * 2.4)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        case .text:
            let font = AnnotationController.typingFont(named: annotation.fontName, size: annotation.fontSize)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let size = NSString(string: annotation.text).size(withAttributes: attrs)
            let lineHeight = max(size.height, font.ascender - font.descender + font.leading)
            let width = max(size.width, 1)
            let originX = annotation.rightAligned ? (first.x - width) : first.x
            return CGRect(x: originX, y: first.y, width: width, height: lineHeight)
        }
    }
}
