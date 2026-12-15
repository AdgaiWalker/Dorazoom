import Accelerate
import AppKit
import CoreImage

@MainActor
enum PrivacyAnnotationCompositor {
    typealias BlurFilterRenderer = @MainActor (CGImage, CGFloat, CGColorSpace) -> CGImage?

    static func composite(
        source: CGImage,
        operations: [AnnotationRenderOperation],
        contentToImageTransform: CGAffineTransform
    ) -> CGImage? {
        composite(
            source: source,
            operations: operations,
            contentToImageTransform: contentToImageTransform,
            blurRenderer: nil
        )
    }

    static func composite(
        source: CGImage,
        operations: [AnnotationRenderOperation],
        contentToImageTransform: CGAffineTransform,
        blurRenderer: BlurFilterRenderer?
    ) -> CGImage? {
        let privacyOperations = operations.filter(\.isPrivacy)
        guard !privacyOperations.isEmpty else { return source }

        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return source }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let colorSpace = SharedGPUContext.preferredColorSpace(for: source)
        let bytesPerRow = width * 4
        var canvasBytes = [UInt8](repeating: 0, count: height * bytesPerRow)

        return canvasBytes.withUnsafeMutableBytes { rawBuffer -> CGImage? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }

            context.setBlendMode(.copy)
            context.draw(source, in: bounds)
            context.setBlendMode(.normal)

            let blurOps = privacyOperations.filter { $0.kind == .blurFreehand }
            let redactOps = privacyOperations.filter { $0.kind == .redactionFill }

            // 1. Pre-apply opaque redactions BEFORE any blur operation so blur kernels
            //    never sample hidden secret pixels underneath a redaction and bleed them
            //    outside the redaction border.
            for operation in redactOps {
                fillRedaction(operation, in: context, imageHeight: CGFloat(height), transform: contentToImageTransform)
            }

            // 2. Composite each blur operation sequentially by slicing ONLY the ROI directly
            //    out of the running canvas buffer — avoiding O(N) full-frame CGImage snapshots.
            if !blurOps.isEmpty {
                let rawCanvas = baseAddress.assumingMemoryBound(to: UInt8.self)
                for operation in blurOps {
                    applyBlur(
                        operation,
                        in: context,
                        canvasBase: rawCanvas,
                        canvasWidth: width,
                        canvasHeight: height,
                        bounds: bounds,
                        colorSpace: colorSpace,
                        transform: contentToImageTransform,
                        blurRenderer: blurRenderer
                    )
                }
                // 3. Re-assert opaque redactions on top so overlapping blurs can never
                //    soften or lighten an opaque redaction interior.
                for operation in redactOps {
                    fillRedaction(operation, in: context, imageHeight: CGFloat(height), transform: contentToImageTransform)
                }
            }
            return context.makeImage()
        }
    }

    private static func applyBlur(
        _ operation: AnnotationRenderOperation,
        in context: CGContext,
        canvasBase: UnsafePointer<UInt8>,
        canvasWidth: Int,
        canvasHeight: Int,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        transform: CGAffineTransform,
        blurRenderer: BlurFilterRenderer?
    ) {
        let pts = operation.points.map { drawingPoint($0, imageHeight: bounds.height, transform: transform) }
        guard let first = pts.first else { return }

        let lineWidth = max(2.2, transformedWidth(operation.style.rootWidth, by: transform))
        let radius = max(4, lineWidth * 0.9)

        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let strokeBounds = CGRect(
            x: minX - lineWidth * 0.5,
            y: minY - lineWidth * 0.5,
            width: (maxX - minX) + lineWidth,
            height: (maxY - minY) + lineWidth
        )
        guard strokeBounds.intersects(bounds) else { return }

        let pad = ceil(lineWidth * 0.5 + radius * 3)
        let roi = CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
            .integral
            .intersection(bounds)
        guard !roi.isNull, roi.width >= 1, roi.height >= 1 else { return }

        let cropX = max(0, min(canvasWidth - 1, Int(roi.minX)))
        let cropY = max(0, min(canvasHeight - 1, Int(bounds.height - roi.maxY)))
        let cropW = max(1, min(canvasWidth - cropX, Int(roi.width)))
        let cropH = max(1, min(canvasHeight - cropY, Int(roi.height)))

        let sourceBytes = extractROIBytes(
            from: canvasBase,
            canvasBytesPerRow: canvasWidth * 4,
            cropX: cropX,
            cropY: cropY,
            cropW: cropW,
            cropH: cropH
        )

        context.saveGState()
        defer { context.restoreGState() }
        clipToBlurShape(points: pts, lineWidth: lineWidth, in: context)

        if let blurRenderer {
            // Custom/injected renderer path (e.g. unit-test fail-closed fault injection).
            if let cropped = makeImage(fromRGBA8: sourceBytes, width: cropW, height: cropH, colorSpace: colorSpace),
               let blurred = blurRenderer(cropped, radius, colorSpace),
               blurred.width == cropW,
               blurred.height == cropH,
               let blurredBytes = rgba8Bytes(for: blurred, colorSpace: colorSpace),
               isValidBlurBytes(sourceBytes: sourceBytes, renderedBytes: blurredBytes, width: cropW, height: cropH) {
                context.setBlendMode(.copy)
                context.draw(blurred, in: roi)
                return
            }
        } else if let blurredBytes = vImageBlurredBytes(sourceBytes: sourceBytes, width: cropW, height: cropH, radius: radius),
                  isValidBlurBytes(sourceBytes: sourceBytes, renderedBytes: blurredBytes, width: cropW, height: cropH),
                  let blurred = makeImage(fromRGBA8: blurredBytes, width: cropW, height: cropH, colorSpace: colorSpace) {
            // Production fast path: direct SIMD 3-pass vImage box blur on ROI bytes (zero GPU readback).
            context.setBlendMode(.copy)
            context.draw(blurred, in: roi)
            return
        }

        // Fail-closed: deterministically mask protected pixels in target colorSpace
        // using luminance-adaptive opaque fill so both bright and pure-black pixels change.
        let fallbackColor = failSafeMaskColor(for: sourceBytes, colorSpace: colorSpace)
        context.setBlendMode(.copy)
        context.setAlpha(1)
        context.setFillColor(fallbackColor)
        context.fill(roi)
    }

    private static func extractROIBytes(
        from canvasBase: UnsafePointer<UInt8>,
        canvasBytesPerRow: Int,
        cropX: Int,
        cropY: Int,
        cropW: Int,
        cropH: Int
    ) -> [UInt8] {
        let roiBytesPerRow = cropW * 4
        var roiBytes = [UInt8](repeating: 0, count: cropH * roiBytesPerRow)
        roiBytes.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            let srcXOffset = cropX * 4
            for row in 0..<cropH {
                let srcPtr = canvasBase.advanced(by: (cropY + row) * canvasBytesPerRow + srcXOffset)
                let dstPtr = dstBase.advanced(by: row * roiBytesPerRow)
                dstPtr.update(from: srcPtr, count: roiBytesPerRow)
            }
        }
        return roiBytes
    }

    private static func clipToBlurShape(points: [CGPoint], lineWidth: CGFloat, in context: CGContext) {
        guard let first = points.first else { return }
        let diameter = max(2, lineWidth)
        let radius = diameter * 0.5
        var deduped: [CGPoint] = [first]
        for point in points.dropFirst() {
            if let prev = deduped.last, hypot(point.x - prev.x, point.y - prev.y) >= 0.01 {
                deduped.append(point)
            }
        }
        if deduped.count == 1 {
            context.addEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: diameter, height: diameter))
            context.clip()
            return
        }
        let centerline = CGMutablePath()
        centerline.move(to: deduped[0])
        for point in deduped.dropFirst() {
            centerline.addLine(to: point)
        }
        let stroked = centerline.copy(
            strokingWithWidth: diameter,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 4
        )
        if !stroked.isEmpty, !stroked.boundingBoxOfPath.isEmpty {
            context.addPath(stroked)
            context.clip()
        } else {
            let fallback = CGMutablePath()
            for point in deduped {
                fallback.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius, width: diameter, height: diameter))
            }
            context.addPath(fallback)
            context.clip()
        }
    }

    static func blurredImage(_ source: CGImage, radius: CGFloat, colorSpace: CGColorSpace) -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0,
              let sourceBytes = rgba8Bytes(for: source, colorSpace: colorSpace) else { return nil }
        return cpuBlurredImage(
            sourceBytes: sourceBytes,
            width: width,
            height: height,
            radius: radius,
            colorSpace: colorSpace
        )
    }

    /// SIMD/vImage 3-pass box convolution approximating Gaussian blur with premultiplied
    /// alpha clamping. Deterministic, hardware-independent, and 25–60× faster than scalar loops.
    static func vImageBlurredBytes(
        sourceBytes: [UInt8],
        width: Int,
        height: Int,
        radius: CGFloat
    ) -> [UInt8]? {
        guard width > 0, height > 0, sourceBytes.count == width * height * 4 else { return nil }
        if width == 1 && height == 1 {
            return sourceBytes
        }
        let kernelSize = UInt32(min(127, max(5, Int((radius * 1.6).rounded()) | 1)))
        let rowBytes = width * 4
        var bufA = sourceBytes
        var bufB = [UInt8](repeating: 0, count: sourceBytes.count)

        let flags = vImage_Flags(kvImageEdgeExtend)
        let ok: Bool = bufA.withUnsafeMutableBytes { rawA in
            bufB.withUnsafeMutableBytes { rawB in
                guard let ptrA = rawA.baseAddress, let ptrB = rawB.baseAddress else { return false }
                var vA = vImage_Buffer(data: ptrA, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
                var vB = vImage_Buffer(data: ptrB, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)

                let tempSize = vImageBoxConvolve_ARGB8888(
                    &vA, &vB, nil, 0, 0, kernelSize, kernelSize, nil,
                    vImage_Flags(kvImageGetTempBufferSize | kvImageEdgeExtend)
                )
                guard tempSize >= 0 else { return false }
                let tempBuffer = UnsafeMutableRawPointer.allocate(byteCount: max(1, tempSize), alignment: 16)
                defer { tempBuffer.deallocate() }

                // 3-pass box blur converges to Gaussian (Central Limit Theorem) in-place via ping-pong.
                guard vImageBoxConvolve_ARGB8888(&vA, &vB, tempBuffer, 0, 0, kernelSize, kernelSize, nil, flags) == kvImageNoError,
                      vImageBoxConvolve_ARGB8888(&vB, &vA, tempBuffer, 0, 0, kernelSize, kernelSize, nil, flags) == kvImageNoError,
                      vImageBoxConvolve_ARGB8888(&vA, &vB, tempBuffer, 0, 0, kernelSize, kernelSize, nil, flags) == kvImageNoError else {
                    return false
                }
                // Enforce premultiplied-last invariant (R,G,B <= A) in one linear pass.
                let outPtr = ptrB.assumingMemoryBound(to: UInt8.self)
                let byteCount = width * height * 4
                var idx = 0
                while idx < byteCount {
                    let a = outPtr[idx + 3]
                    if outPtr[idx] > a { outPtr[idx] = a }
                    if outPtr[idx + 1] > a { outPtr[idx + 1] = a }
                    if outPtr[idx + 2] > a { outPtr[idx + 2] = a }
                    idx += 4
                }
                return true
            }
        }
        return ok ? bufB : nil
    }

    static func cpuBlurredImage(
        sourceBytes: [UInt8],
        width: Int,
        height: Int,
        radius: CGFloat,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard let blurred = vImageBlurredBytes(sourceBytes: sourceBytes, width: width, height: height, radius: radius) else {
            return nil
        }
        return makeImage(fromRGBA8: blurred, width: width, height: height, colorSpace: colorSpace)
    }

    private static func isValidBlurBytes(
        sourceBytes: [UInt8],
        renderedBytes: [UInt8],
        width: Int,
        height: Int
    ) -> Bool {
        let pixelCount = width * height
        let byteCount = pixelCount * 4
        guard pixelCount > 0,
              sourceBytes.count == byteCount,
              renderedBytes.count == byteCount else {
            return false
        }
        var minR: UInt8 = 255, maxR: UInt8 = 0
        var minG: UInt8 = 255, maxG: UInt8 = 0
        var minB: UInt8 = 255, maxB: UInt8 = 0
        var minA: UInt8 = 255, maxA: UInt8 = 0
        var sourceAlphaSum = 0
        var renderedAlphaSum = 0
        var hasAnyDifference = false

        sourceBytes.withUnsafeBufferPointer { sb in
            renderedBytes.withUnsafeBufferPointer { rb in
                guard let sp = sb.baseAddress, let rp = rb.baseAddress else { return }
                var idx = 0
                while idx < byteCount {
                    let sr = sp[idx], sg = sp[idx + 1], sbv = sp[idx + 2], sa = sp[idx + 3]
                    if sr < minR { minR = sr }; if sr > maxR { maxR = sr }
                    if sg < minG { minG = sg }; if sg > maxG { maxG = sg }
                    if sbv < minB { minB = sbv }; if sbv > maxB { maxB = sbv }
                    if sa < minA { minA = sa }; if sa > maxA { maxA = sa }
                    sourceAlphaSum += Int(sa)
                    let ra = rp[idx + 3]
                    renderedAlphaSum += Int(ra)
                    if !hasAnyDifference,
                       sr != rp[idx] || sg != rp[idx + 1] || sbv != rp[idx + 2] || sa != ra {
                        hasAnyDifference = true
                    }
                    idx += 4
                }
            }
        }

        if sourceAlphaSum > 0 {
            if renderedAlphaSum == 0 {
                return false
            }
            let tolerance = max(sourceAlphaSum / 5, pixelCount * 4)
            if abs(renderedAlphaSum - sourceAlphaSum) > tolerance {
                return false
            }
        }

        let maxSpan = max(
            Int(maxR) - Int(minR),
            Int(maxG) - Int(minG),
            Int(maxB) - Int(minB),
            Int(maxA) - Int(minA)
        )
        if pixelCount > 1 && maxSpan >= 2 && !hasAnyDifference {
            return false
        }
        return true
    }

    private static func failSafeMaskColor(for sourceBytes: [UInt8]?, colorSpace: CGColorSpace) -> CGColor {
        var shade: CGFloat = 0
        if let bytes = sourceBytes, bytes.count >= 4 {
            let pixelCount = bytes.count / 4
            var luminanceSum = 0
            bytes.withUnsafeBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                var idx = 0
                while idx < bytes.count {
                    luminanceSum += (Int(ptr[idx]) + Int(ptr[idx + 1]) + Int(ptr[idx + 2])) / 3
                    idx += 4
                }
            }
            if luminanceSum / max(1, pixelCount) < 32 {
                shade = 48.0 / 255.0
            }
        }
        if colorSpace.numberOfComponents == 3,
           let color = CGColor(colorSpace: colorSpace, components: [shade, shade, shade, 1.0]) {
            return color
        }
        return NSColor(calibratedWhite: shade, alpha: 1.0).cgColor
    }

    private static func rgba8Bytes(for image: CGImage, colorSpace: CGColorSpace) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let succeeded = bytes.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return succeeded ? bytes : nil
    }

    private static func makeImage(
        fromRGBA8 bytes: [UInt8],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, bytes.count == width * height * 4 else { return nil }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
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
        context.setBlendMode(.normal)
        context.setAlpha(1)
        context.setFillColor(operation.style.color.nsColor.withAlphaComponent(1).cgColor)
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
