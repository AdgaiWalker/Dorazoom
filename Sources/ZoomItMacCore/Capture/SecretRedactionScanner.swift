import CoreGraphics
@_exported import DoraZoomContextCore
import Foundation
import Vision

struct RecognizedTextBox: Equatable, Sendable {
    var text: String
    /// Top-left origin rectangle in target canvas/viewport coordinates.
    var boundingBox: CGRect
    /// Optional exact sub-range bounding boxes (keyed by UTF-16 offset ranges)
    /// supplied by Vision when available; falls back to proportional sub-line interpolation.
    var subBoxes: [Range<Int>: CGRect]

    init(text: String, boundingBox: CGRect, subBoxes: [Range<Int>: CGRect] = [:]) {
        self.text = text
        self.boundingBox = boundingBox
        self.subBoxes = subBoxes
    }
}

struct SecretRedactionMatch: Equatable, Sendable {
    var category: SecretRedactionCategory
    var matchedText: String
    var rect: CGRect
}

struct DeicticTokenBox: Equatable, Sendable {
    var text: String
    var boundingBox: CGRect
    var lineIndex: Int
    var lineHeight: CGFloat
}

enum SecretRedactionScanner {
    /// Converts a Vision bottom-left normalized bounding box (`[0, 1] x [0, 1]`)
    /// into a top-left origin rectangle in `contentSize` coordinates.
    static func contentRect(fromVisionNormalizedBox box: CGRect, contentSize: CGSize) -> CGRect {
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0,
              box.width.isFinite, box.height.isFinite,
              box.minX.isFinite, box.minY.isFinite else {
            return .zero
        }
        let x = box.minX * contentSize.width
        let y = (1.0 - box.maxY) * contentSize.height
        let width = box.width * contentSize.width
        let height = box.height * contentSize.height
        return CGRect(x: x, y: y, width: width, height: height).standardized
    }

    /// Pure deterministic secret detector operating on recognized text observations.
    static func detectSecrets(in observations: [RecognizedTextBox]) -> [SecretRedactionMatch] {
        var matches: [SecretRedactionMatch] = []
        for observation in observations {
            let spans = SecretTextRedactor.detectSpans(in: observation.text)
            for span in spans {
                let rawRect = subBox(for: span.utf16Range, in: observation)
                let padded = paddedRedactionRect(rawRect, lineHeight: observation.boundingBox.height)
                guard padded.width > 0, padded.height > 0 else { continue }
                matches.append(SecretRedactionMatch(
                    category: span.category,
                    matchedText: span.matchedText,
                    rect: padded
                ))
            }
        }
        return matches
    }

    /// Delegates to the single source of truth `SecretTextRedactor` in `DoraZoomContextCore`.
    static func redactText(_ text: String) -> (redacted: String, count: Int) {
        SecretTextRedactor.redactText(text)
    }

    /// Runs Vision `VNRecognizeTextRequest` off the main actor and returns
    /// sub-line token/word bounding boxes in top-left `contentSize` coordinates.
    static func recognizeWordBoxes(in image: CGImage, contentSize: CGSize) async -> [DeicticTokenBox] {
        await recognizeWordBoxesAndSecrets(in: image, contentSize: contentSize, includeSecretScan: false).tokens
    }

    /// Runs Vision OCR off the main actor and returns both sub-line token boxes
    /// and padded top-left rectangles for any detected secrets. When `includeSecretScan`
    /// is true, runs an additional exact-character (`usesLanguageCorrection = false`)
    /// pass in the same `VNImageRequestHandler` so API keys/tokens are never missed,
    /// and returns `scanSucceeded == false` if Vision throws (Fail-Closed).
    static func recognizeWordBoxesAndSecrets(
        in image: CGImage,
        contentSize: CGSize,
        includeSecretScan: Bool = true
    ) async -> (tokens: [DeicticTokenBox], secretRects: [CGRect], scanSucceeded: Bool) {
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0 else {
            return ([], [], false)
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tokenRequest = VNRecognizeTextRequest()
                tokenRequest.recognitionLevel = .accurate
                tokenRequest.usesLanguageCorrection = true
                // Allow small 11-14pt UI labels on 1x displays (default threshold drops small CJK rows).
                tokenRequest.minimumTextHeight = 0.006
                if #available(macOS 13.0, *) {
                    tokenRequest.automaticallyDetectsLanguage = true
                }

                var requests: [VNRequest] = [tokenRequest]
                let secretRequest: VNRecognizeTextRequest?
                if includeSecretScan {
                    let exact = VNRecognizeTextRequest()
                    exact.recognitionLevel = .accurate
                    // Keep exact characters for API keys/tokens instead of autocorrecting them.
                    exact.usesLanguageCorrection = false
                    exact.minimumTextHeight = 0.006
                    requests.append(exact)
                    secretRequest = exact
                } else {
                    secretRequest = nil
                }

                let ocrImage = upscaledForOCRIfNeeded(image, contentSize: contentSize)
                let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
                do {
                    try handler.perform(requests)
                } catch {
                    continuation.resume(returning: ([], [], false))
                    return
                }

                let tokenObservations = tokenRequest.results ?? []
                var tokens: [DeicticTokenBox] = []
                tokens.reserveCapacity(tokenObservations.count * 4)

                for (lineIdx, obs) in tokenObservations.enumerated() {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let text = candidate.string
                    guard !text.isEmpty else { continue }
                    let lineRect = contentRect(fromVisionNormalizedBox: obs.boundingBox, contentSize: contentSize)
                    guard lineRect.width > 0, lineRect.height > 0 else { continue }

                    let tokenRanges = whitespaceTokenRanges(in: text)
                    let nsText = text as NSString
                    let totalUTF16 = max(1, nsText.length)

                    for swiftRange in tokenRanges {
                        let tokenText = String(text[swiftRange])
                        guard !tokenText.isEmpty else { continue }
                        let box: CGRect
                        if let visionSub = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
                            let converted = contentRect(fromVisionNormalizedBox: visionSub, contentSize: contentSize)
                            box = (converted.width > 0 && converted.height > 0) ? converted : lineRect
                        } else {
                            let nsRange = NSRange(swiftRange, in: text)
                            let startFrac = CGFloat(nsRange.location) / CGFloat(totalUTF16)
                            let widthFrac = CGFloat(nsRange.length) / CGFloat(totalUTF16)
                            box = CGRect(
                                x: lineRect.minX + lineRect.width * startFrac,
                                y: lineRect.minY,
                                width: max(1, lineRect.width * widthFrac),
                                height: lineRect.height
                            )
                        }
                        tokens.append(DeicticTokenBox(
                            text: tokenText,
                            boundingBox: box,
                            lineIndex: lineIdx,
                            lineHeight: lineRect.height
                        ))
                    }
                }

                var secretRects: [CGRect] = []
                if includeSecretScan {
                    secretRects.append(contentsOf: extractSecretRects(from: secretRequest?.results ?? [], contentSize: contentSize))
                    secretRects.append(contentsOf: extractSecretRects(from: tokenObservations, contentSize: contentSize))
                }

                continuation.resume(returning: (tokens, secretRects, true))
            }
        }
    }

    /// Fail-Closed Display-P3 pixel redaction for background handoff PNGs.
    /// Returns `image` untouched (zero-copy) when `secretRects` is empty; otherwise paints
    /// opaque black over every detected secret rect and returns `nil` on any rendering failure
    /// so raw unredacted pixels can never be written to disk.
    static func redactImageForHandoff(
        _ image: CGImage,
        secretRects: [CGRect],
        contentSize: CGSize
    ) -> CGImage? {
        if secretRects.isEmpty {
            return image
        }
        guard image.width > 0, image.height > 0,
              contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0 else {
            return nil
        }

        let width = image.width
        let height = image.height
        let colorSpace = SharedGPUContext.preferredColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let sx = CGFloat(width) / contentSize.width
        let sy = CGFloat(height) / contentSize.height

        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: sx, y: -sy)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for rawRect in secretRects {
            let rect = rawRect.standardized
            if rect.width > 0, rect.height > 0 {
                ctx.fill(rect)
            }
        }
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private static func upscaledForOCRIfNeeded(_ image: CGImage, contentSize: CGSize) -> CGImage {
        // Vision's CJK text detector drops 11-14pt glyphs on 1x displays (<20px tall);
        // upscaling 1x-density images to 2x restores Retina-grade small CJK recall.
        let scaleX = CGFloat(image.width) / max(1, contentSize.width)
        guard scaleX < 1.5, image.width <= 2600, image.height <= 1600 else { return image }
        let upW = image.width * 2, upH = image.height * 2
        let cs = SharedGPUContext.preferredColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: upW, height: upH, bitsPerComponent: 8, bytesPerRow: upW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: upW, height: upH))
        return ctx.makeImage() ?? image
    }

    private static func extractSecretRects(
        from observations: [VNRecognizedTextObservation],
        contentSize: CGSize
    ) -> [CGRect] {
        var detected: [CGRect] = []
        detected.reserveCapacity(8)
        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let text = candidate.string
            let spans = SecretTextRedactor.detectSpans(in: text)
            guard !spans.isEmpty else { continue }
            let lineRect = contentRect(fromVisionNormalizedBox: obs.boundingBox, contentSize: contentSize)
            guard lineRect.width > 0, lineRect.height > 0 else { continue }

            var exactSubBoxes: [Range<Int>: CGRect] = [:]
            for span in spans {
                if let swiftRange = Range(span.utf16Range, in: text),
                   let visionSub = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
                    let converted = contentRect(fromVisionNormalizedBox: visionSub, contentSize: contentSize)
                    if converted.width > 0, converted.height > 0 {
                        exactSubBoxes[span.utf16Range.location..<(span.utf16Range.location + span.utf16Range.length)] = converted
                    }
                }
            }

            let observation = RecognizedTextBox(text: text, boundingBox: lineRect, subBoxes: exactSubBoxes)
            for span in spans {
                let rawRect = subBox(for: span.utf16Range, in: observation)
                let padded = paddedRedactionRect(rawRect, lineHeight: lineRect.height)
                if padded.width > 0, padded.height > 0 {
                    detected.append(padded)
                }
            }
        }
        return detected
    }

    private static func whitespaceTokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var tokenStart: String.Index?
        var idx = text.startIndex
        while idx < text.endIndex {
            let isSpace = text[idx].isWhitespace
            if isSpace {
                if let start = tokenStart {
                    ranges.append(start..<idx)
                    tokenStart = nil
                }
            } else if tokenStart == nil {
                tokenStart = idx
            }
            idx = text.index(after: idx)
        }
        if let start = tokenStart {
            ranges.append(start..<text.endIndex)
        }
        return ranges
    }

    /// Runs Vision `VNRecognizeTextRequest` off the main actor and returns
    /// top-left canvas content rectangles covering every detected secret.
    @MainActor
    static func scanImage(_ image: CGImage, contentSize: CGSize) async -> [CGRect] {
        guard contentSize.width > 0, contentSize.height > 0 else { return [] }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[CGRect], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // Keep exact characters for API keys/tokens instead of autocorrecting them.
                request.usesLanguageCorrection = false

                let ocrImage = upscaledForOCRIfNeeded(image, contentSize: contentSize)

                let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                    return
                }

                let detected = extractSecretRects(from: request.results ?? [], contentSize: contentSize)
                continuation.resume(returning: detected)
            }
        }
    }

    // MARK: - Geometry Helpers

    private static func subBox(for utf16Range: NSRange, in observation: RecognizedTextBox) -> CGRect {
        let key = utf16Range.location..<(utf16Range.location + utf16Range.length)
        if let exact = observation.subBoxes[key], exact.width > 0, exact.height > 0 {
            return exact
        }
        let totalLength = max(1, (observation.text as NSString).length)
        let box = observation.boundingBox.standardized
        guard box.width > 0, box.height > 0 else { return .zero }

        let startFraction = CGFloat(max(0, min(utf16Range.location, totalLength))) / CGFloat(totalLength)
        let endFraction = CGFloat(max(0, min(utf16Range.location + utf16Range.length, totalLength))) / CGFloat(totalLength)
        let widthFraction = max(0, endFraction - startFraction)

        return CGRect(
            x: box.minX + box.width * startFraction,
            y: box.minY,
            width: box.width * widthFraction,
            height: box.height
        )
    }

    private static func paddedRedactionRect(_ rect: CGRect, lineHeight: CGFloat) -> CGRect {
        let standardized = rect.standardized
        guard standardized.width > 0, standardized.height > 0 else { return .zero }
        let padX = max(3, min(10, lineHeight * 0.2))
        let padY = max(2, min(6, lineHeight * 0.12))
        return standardized.insetBy(dx: -padX, dy: -padY)
    }
}
