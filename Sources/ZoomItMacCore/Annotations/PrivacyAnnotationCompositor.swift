import AppKit
import CoreImage

@MainActor
enum PrivacyAnnotationCompositor {
    static func composite(
        source: CGImage,
        operations: [AnnotationRenderOperation],
        contentToImageTransform: CGAffineTransform
    ) -> CGImage? {
        let privacyOperations = operations.filter(\.isPrivacy)
        guard !privacyOperations.isEmpty else { return source }

        let width = source.width
        let height = source.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let colorSpace = SharedGPUContext.preferredColorSpace(for: source)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.draw(source, in: bounds)
        // Apply blurs first and opaque redactions on top so a subsequent blur
        // stroke can NEVER un-redact or bleed adjacent pixels into a redacted area.
        let blurOps = privacyOperations.filter { $0.kind == .blurFreehand }
        let redactOps = privacyOperations.filter { $0.kind == .redactionFill }

        for operation in blurOps {
            applyBlur(operation, in: context, source: source, bounds: bounds, transform: contentToImageTransform)
        }
        for operation in redactOps {
            fillRedaction(operation, in: context, imageHeight: CGFloat(height), transform: contentToImageTransform)
        }
        return context.makeImage()
    }

    private static func applyBlur(
        _ operation: AnnotationRenderOperation,
        in context: CGContext,
        source: CGImage,
        bounds: CGRect,
        transform: CGAffineTransform
    ) {
        let pts = operation.points.map { drawingPoint($0, imageHeight: bounds.height, transform: transform) }
        guard let first = pts.first else { return }

        let lineWidth = transformedWidth(operation.style.rootWidth, by: transform)
        let radius = max(4, lineWidth * 0.9)

        // Compute tight ROI around this stroke (+ blur halo) so 4K/5K images
        // only run CIGaussianBlur on the touched pixels instead of the full frame.
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let pad = ceil(lineWidth * 0.5 + radius * 3)
        let roi = CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
            .integral
            .intersection(bounds)
        guard !roi.isNull, roi.width >= 1, roi.height >= 1 else { return }

        // CGImage.cropping uses top-left origin; convert from CGContext bottom-left ROI.
        let cropRect = CGRect(x: roi.minX, y: bounds.height - roi.maxY, width: roi.width, height: roi.height)
        guard let cropped = source.cropping(to: cropRect),
              let blurred = blurredImage(cropped, radius: radius) else { return }

        context.saveGState()
        defer { context.restoreGState() }
        if pts.count == 1 {
            let r = lineWidth * 0.5
            context.addEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: lineWidth, height: lineWidth))
            context.clip()
        } else {
            let path = CGMutablePath()
            path.move(to: first)
            for point in pts.dropFirst() {
                path.addLine(to: point)
            }
            context.addPath(path)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.replacePathWithStrokedPath()
            context.clip()
        }
        context.draw(blurred, in: roi)
    }

    private static func blurredImage(_ source: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: source)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return SharedGPUContext.ciContext.createCGImage(output, from: input.extent)
    }

    private static func fillRedaction(
        _ operation: AnnotationRenderOperation,
        in context: CGContext,
        imageHeight: CGFloat,
        transform: CGAffineTransform
    ) {
        guard let first = operation.points.first, let last = operation.points.last else { return }
        let sourceRect = CGRect(
            origin: first,
            size: CGSize(width: last.x - first.x, height: last.y - first.y)
        ).standardized
        let corners = [
            CGPoint(x: sourceRect.minX, y: sourceRect.minY),
            CGPoint(x: sourceRect.maxX, y: sourceRect.minY),
            CGPoint(x: sourceRect.maxX, y: sourceRect.maxY),
            CGPoint(x: sourceRect.minX, y: sourceRect.maxY)
        ].map { drawingPoint($0, imageHeight: imageHeight, transform: transform) }
        guard let firstCorner = corners.first else { return }
        let path = CGMutablePath()
        path.move(to: firstCorner)
        for corner in corners.dropFirst() {
            path.addLine(to: corner)
        }
        path.closeSubpath()
        context.saveGState()
        context.setAlpha(1)
        context.setFillColor(operation.style.color.nsColor.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    private static func drawingPoint(
        _ point: CGPoint,
        imageHeight: CGFloat,
        transform: CGAffineTransform
    ) -> CGPoint {
        let transformed = point.applying(transform)
        return CGPoint(x: transformed.x, y: imageHeight - transformed.y)
    }

    private static func transformedWidth(_ width: CGFloat, by transform: CGAffineTransform) -> CGFloat {
        let horizontalScale = hypot(transform.a, transform.b)
        let verticalScale = hypot(transform.c, transform.d)
        return max(1, width * (horizontalScale + verticalScale) / 2)
    }
}
