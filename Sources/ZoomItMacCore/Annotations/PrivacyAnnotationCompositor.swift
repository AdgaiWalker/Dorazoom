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
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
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

        // 2. Composite each blur operation sequentially against the running canvas snapshot.
        if !blurOps.isEmpty {
            let renderer: BlurFilterRenderer = blurRenderer ?? { image, radius, space in
                blurredImage(image, radius: radius, colorSpace: space)
            }
            for operation in blurOps {
                let currentSnapshot = context.makeImage() ?? source
                applyBlur(
                    operation,
                    in: context,
                    source: currentSnapshot,
                    bounds: bounds,
                    colorSpace: colorSpace,
                    transform: contentToImageTransform,
                    blurRenderer: renderer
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

    private static func applyBlur(
        _ operation: AnnotationRenderOperation,
        in context: CGContext,
        source: CGImage,
        bounds: CGRect,
        colorSpace: CGColorSpace,
        transform: CGAffineTransform,
        blurRenderer: BlurFilterRenderer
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

        let cropRect = CGRect(x: roi.minX, y: bounds.height - roi.maxY, width: roi.width, height: roi.height).integral

        context.saveGState()
        defer { context.restoreGState() }
        clipToBlurShape(points: pts, lineWidth: lineWidth, in: context)

        let cropped = source.cropping(to: cropRect)
        let croppedBytes = cropped.flatMap { rgba8Bytes(for: $0, colorSpace: colorSpace) }

        if let cropped,
           let sourceBytes = croppedBytes,
           let blurred = blurRenderer(cropped, radius, colorSpace),
           blurred.width == cropped.width,
           blurred.height == cropped.height,
           let blurredBytes = rgba8Bytes(for: blurred, colorSpace: colorSpace),
           isValidBlurBytes(sourceBytes: sourceBytes, renderedBytes: blurredBytes, width: cropped.width, height: cropped.height) {
            context.setBlendMode(.copy)
            context.draw(blurred, in: roi)
        } else {
            // Fail-closed: deterministically mask protected pixels in target colorSpace
            // using luminance-adaptive opaque fill so both bright and pure-black pixels change.
            let fallbackColor = failSafeMaskColor(for: croppedBytes, colorSpace: colorSpace)
            context.setBlendMode(.copy)
            context.setAlpha(1)
            context.setFillColor(fallbackColor)
            context.fill(roi)
        }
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

        let input = CIImage(cgImage: source, options: [.colorSpace: colorSpace])
        if input.extent.width >= 1, input.extent.height >= 1,
           let filter = CIFilter(name: "CIGaussianBlur") {
            filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(radius, forKey: kCIInputRadiusKey)
            if let output = filter.outputImage?.cropped(to: input.extent) {
                if let gpuOutput = SharedGPUContext.renderCGImage(
                    output,
                    from: input.extent,
                    colorSpace: colorSpace,
                    useSoftwareRenderer: false
                ),
                   gpuOutput.width == width,
                   gpuOutput.height == height,
                   let gpuBytes = rgba8Bytes(for: gpuOutput, colorSpace: colorSpace),
                   isValidBlurBytes(sourceBytes: sourceBytes, renderedBytes: gpuBytes, width: width, height: height) {
                    return gpuOutput
                }

                if SharedGPUContext.softwareCIContext !== SharedGPUContext.ciContext,
                   let swOutput = SharedGPUContext.renderCGImage(
                    output,
                    from: input.extent,
                    colorSpace: colorSpace,
                    useSoftwareRenderer: true
                ),
                   swOutput.width == width,
                   swOutput.height == height,
                   let swBytes = rgba8Bytes(for: swOutput, colorSpace: colorSpace),
                   isValidBlurBytes(sourceBytes: sourceBytes, renderedBytes: swBytes, width: width, height: height) {
                    return swOutput
                }
            }
        }

        return cpuBlurredImage(
            sourceBytes: sourceBytes,
            width: width,
            height: height,
            radius: radius,
            colorSpace: colorSpace
        )
    }

    static func cpuBlurredImage(
        sourceBytes: [UInt8],
        width: Int,
        height: Int,
        radius: CGFloat,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, sourceBytes.count == width * height * 4 else { return nil }
        if width == 1 && height == 1 {
            return makeImage(fromRGBA8: sourceBytes, width: width, height: height, colorSpace: colorSpace)
        }
        let kernelRadius = max(2, min(128, Int((radius * 0.8).rounded())))
        let windowSize = kernelRadius * 2 + 1
        let halfWindow = windowSize / 2
        var bufA = sourceBytes
        var bufB = [UInt8](repeating: 0, count: sourceBytes.count)
        let strideBytes = width * 4

        for _ in 0..<3 {
            for y in 0..<height {
                let rowOffset = y * strideBytes
                var sumR = 0, sumG = 0, sumB = 0, sumA = 0
                for k in -kernelRadius...kernelRadius {
                    let clampedX = min(max(k, 0), width - 1)
                    let idx = rowOffset + clampedX * 4
                    sumR += Int(bufA[idx])
                    sumG += Int(bufA[idx + 1])
                    sumB += Int(bufA[idx + 2])
                    sumA += Int(bufA[idx + 3])
                }
                for x in 0..<width {
                    let outIdx = rowOffset + x * 4
                    let aVal = min(255, (sumA + halfWindow) / windowSize)
                    bufB[outIdx] = UInt8(min(aVal, (sumR + halfWindow) / windowSize))
                    bufB[outIdx + 1] = UInt8(min(aVal, (sumG + halfWindow) / windowSize))
                    bufB[outIdx + 2] = UInt8(min(aVal, (sumB + halfWindow) / windowSize))
                    bufB[outIdx + 3] = UInt8(aVal)
                    let removeX = min(max(x - kernelRadius, 0), width - 1)
                    let addX = min(max(x + kernelRadius + 1, 0), width - 1)
                    let removeIdx = rowOffset + removeX * 4
                    let addIdx = rowOffset + addX * 4
                    sumR += Int(bufA[addIdx]) - Int(bufA[removeIdx])
                    sumG += Int(bufA[addIdx + 1]) - Int(bufA[removeIdx + 1])
                    sumB += Int(bufA[addIdx + 2]) - Int(bufA[removeIdx + 2])
                    sumA += Int(bufA[addIdx + 3]) - Int(bufA[removeIdx + 3])
                }
            }
            for x in 0..<width {
                let colOffset = x * 4
                var sumR = 0, sumG = 0, sumB = 0, sumA = 0
                for k in -kernelRadius...kernelRadius {
                    let clampedY = min(max(k, 0), height - 1)
                    let idx = clampedY * strideBytes + colOffset
                    sumR += Int(bufB[idx])
                    sumG += Int(bufB[idx + 1])
                    sumB += Int(bufB[idx + 2])
                    sumA += Int(bufB[idx + 3])
                }
                for y in 0..<height {
                    let outIdx = y * strideBytes + colOffset
                    let aVal = min(255, (sumA + halfWindow) / windowSize)
                    bufA[outIdx] = UInt8(min(aVal, (sumR + halfWindow) / windowSize))
                    bufA[outIdx + 1] = UInt8(min(aVal, (sumG + halfWindow) / windowSize))
                    bufA[outIdx + 2] = UInt8(min(aVal, (sumB + halfWindow) / windowSize))
                    bufA[outIdx + 3] = UInt8(aVal)
                    let removeY = min(max(y - kernelRadius, 0), height - 1)
                    let addY = min(max(y + kernelRadius + 1, 0), height - 1)
                    let removeIdx = removeY * strideBytes + colOffset
                    let addIdx = addY * strideBytes + colOffset
                    sumR += Int(bufB[addIdx]) - Int(bufB[removeIdx])
                    sumG += Int(bufB[addIdx + 1]) - Int(bufB[removeIdx + 1])
                    sumB += Int(bufB[addIdx + 2]) - Int(bufB[removeIdx + 2])
                    sumA += Int(bufB[addIdx + 3]) - Int(bufB[removeIdx + 3])
                }
            }
        }
        return makeImage(fromRGBA8: bufA, width: width, height: height, colorSpace: colorSpace)
    }

    private static func isValidBlurBytes(
        sourceBytes: [UInt8],
        renderedBytes: [UInt8],
        width: Int,
        height: Int
    ) -> Bool {
        let pixelCount = width * height
        guard pixelCount > 0,
              sourceBytes.count == pixelCount * 4,
              renderedBytes.count == sourceBytes.count else {
            return false
        }
        var minR: UInt8 = 255, maxR: UInt8 = 0
        var minG: UInt8 = 255, maxG: UInt8 = 0
        var minB: UInt8 = 255, maxB: UInt8 = 0
        var minA: UInt8 = 255, maxA: UInt8 = 0
        var sourceAlphaSum = 0
        var renderedAlphaSum = 0
        var hasAnyDifference = false

        for idx in stride(from: 0, to: sourceBytes.count, by: 4) {
            let sr = sourceBytes[idx], sg = sourceBytes[idx + 1], sb = sourceBytes[idx + 2], sa = sourceBytes[idx + 3]
            minR = min(minR, sr); maxR = max(maxR, sr)
            minG = min(minG, sg); maxG = max(maxG, sg)
            minB = min(minB, sb); maxB = max(maxB, sb)
            minA = min(minA, sa); maxA = max(maxA, sa)
            sourceAlphaSum += Int(sa)
            renderedAlphaSum += Int(renderedBytes[idx + 3])
            if !hasAnyDifference,
               sr != renderedBytes[idx]
                || sg != renderedBytes[idx + 1]
                || sb != renderedBytes[idx + 2]
                || sa != renderedBytes[idx + 3] {
                hasAnyDifference = true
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
            for idx in stride(from: 0, to: bytes.count, by: 4) {
                luminanceSum += (Int(bytes[idx]) + Int(bytes[idx + 1]) + Int(bytes[idx + 2])) / 3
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
        var mutableBytes = bytes
        return mutableBytes.withUnsafeMutableBytes { rawBuffer -> CGImage? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            return ctx.makeImage()
        }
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
