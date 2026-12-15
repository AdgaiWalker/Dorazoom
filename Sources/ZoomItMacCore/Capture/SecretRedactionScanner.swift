import CoreGraphics
import Foundation
import Vision

enum SecretRedactionCategory: String, Equatable, Hashable, Sendable, CaseIterable {
    case apiKey
    case jwt
    case credentialAssignment
    case privateKey
    case email
    case phoneNumber
}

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
    private struct PatternRule: Sendable {
        let category: SecretRedactionCategory
        let pattern: String
        /// Capture group index whose range should be redacted (0 = full match).
        let redactGroup: Int
        /// Optional capture group index for value validation (e.g. credential assignment values).
        let valueGroup: Int?
    }

    private struct CandidateSpan {
        let category: SecretRedactionCategory
        let utf16Range: NSRange
        let matchedText: String
    }

    private static let rules: [PatternRule] = [
        // PEM private key headers
        PatternRule(
            category: .privateKey,
            pattern: #"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // JWT tokens (3 dot-separated base64url segments starting with eyJ)
        PatternRule(
            category: .jwt,
            pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // Anthropic API keys
        PatternRule(
            category: .apiKey,
            pattern: #"\bsk-ant-[A-Za-z0-9_-]{16,}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // OpenAI / Stripe style secret keys
        PatternRule(
            category: .apiKey,
            pattern: #"\bsk-(?:proj-|live-|test-|svcacct-)?[A-Za-z0-9_-]{20,}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // GitHub personal access tokens & fine-grained PATs
        PatternRule(
            category: .apiKey,
            pattern: #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // AWS Access Key IDs
        PatternRule(
            category: .apiKey,
            pattern: #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // Google API keys
        PatternRule(
            category: .apiKey,
            pattern: #"\bAIza[0-9A-Za-z_-]{30,40}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // Slack tokens
        PatternRule(
            category: .apiKey,
            pattern: #"\bxox[baprs]-[0-9A-Za-z-]{10,}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // Bearer tokens
        PatternRule(
            category: .credentialAssignment,
            pattern: #"\bBearer\s+([A-Za-z0-9._~+/=-]{12,})"#,
            redactGroup: 0,
            valueGroup: 1
        ),
        // Credential assignments (api_key=..., token=..., secret=..., password=...)
        PatternRule(
            category: .credentialAssignment,
            pattern: #"(?i)\b(?:api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|client[_-]?secret|token|secret|password|passwd|pwd)\s*[:=]\s*["']?([^\s"',;)}\]]{6,})["']?"#,
            redactGroup: 1,
            valueGroup: 1
        ),
        // Email addresses
        PatternRule(
            category: .email,
            pattern: #"\b[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]+\.[A-Za-z]{2,12}\b"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // Phone numbers (international / North American / formatted mobile)
        PatternRule(
            category: .phoneNumber,
            pattern: #"(?<![\w.])(?:\+\d{1,3}[\s.-]?)?(?:\(\d{2,4}\)[\s.-]?|\d{3}[\s.-])\d{3,4}[\s.-]\d{4}(?![\w.])"#,
            redactGroup: 0,
            valueGroup: nil
        ),
        // 11-digit mobile numbers (e.g. +86 13800138000 or 13800138000)
        PatternRule(
            category: .phoneNumber,
            pattern: #"(?<![\d.])(?:\+86[\s-]?)?1[3-9]\d{2}[\s-]?\d{3}[\s-]?\d{4}(?![\d.])"#,
            redactGroup: 0,
            valueGroup: nil
        )
    ]

    private static let compiledRules: [(PatternRule, NSRegularExpression)] = {
        rules.compactMap { rule in
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: []) else {
                return nil
            }
            return (rule, regex)
        }
    }()

    private static let nonSecretCodeTokens: Set<String> = [
        "true", "false", "nil", "null", "none", "undefined", "nan",
        "string", "int", "integer", "bool", "boolean", "double", "float",
        "data", "any", "object", "void", "error", "optional", "array", "dict",
        "required", "public", "private", "internal", "static", "return", "import"
    ]

    private static let nonEmailAssetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "pdf", "swift", "json", "yaml", "yml"
    ]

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
            let spans = detectSpans(in: observation.text)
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

    /// Pure deterministic fail-closed text redactor reusing the exact same
    /// rule set and overlapping-span merger as visual secret detection.
    static func redactText(_ text: String) -> (redacted: String, count: Int) {
        guard !text.isEmpty else { return (text, 0) }
        let spans = detectSpans(in: text)
        guard !spans.isEmpty else { return (text, 0) }
        let mutable = NSMutableString(string: text)
        for span in spans.reversed() {
            let safeLoc = max(0, min(span.utf16Range.location, mutable.length))
            let safeLen = max(0, min(span.utf16Range.length, mutable.length - safeLoc))
            guard safeLen > 0 else { continue }
            mutable.replaceCharacters(
                in: NSRange(location: safeLoc, length: safeLen),
                with: "[REDACTED:\(span.category.rawValue)]"
            )
        }
        return (mutable as String, spans.count)
    }

    /// Runs Vision `VNRecognizeTextRequest` off the main actor and returns
    /// sub-line token/word bounding boxes in top-left `contentSize` coordinates.
    static func recognizeWordBoxes(in image: CGImage, contentSize: CGSize) async -> [DeicticTokenBox] {
        guard contentSize.width > 0, contentSize.height > 0 else { return [] }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[DeicticTokenBox], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                // Allow small 11-14pt UI labels on 1x displays (default threshold drops small CJK rows).
                request.minimumTextHeight = 0.006
                if #available(macOS 13.0, *) {
                    request.automaticallyDetectsLanguage = true
                }

                // Vision's CJK text detector drops 11-14pt glyphs on 1x displays (<20px tall);
                // upscaling 1x-density images to 2x restores Retina-grade small CJK recall.
                let ocrImage: CGImage = {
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
                }()

                let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                    return
                }

                let observations = request.results ?? []
                var tokens: [DeicticTokenBox] = []
                tokens.reserveCapacity(observations.count * 4)

                for (lineIdx, obs) in observations.enumerated() {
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

                continuation.resume(returning: tokens)
            }
        }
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

                // Vision's CJK text detector drops 11-14pt glyphs on 1x displays (<20px tall);
                // upscaling 1x-density images to 2x restores Retina-grade small CJK recall.
                let ocrImage: CGImage = {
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
                }()

                let handler = VNImageRequestHandler(cgImage: ocrImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                    return
                }

                let observations = request.results ?? []
                var detected: [CGRect] = []
                detected.reserveCapacity(8)

                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let text = candidate.string
                    let spans = detectSpans(in: text)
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

                continuation.resume(returning: detected)
            }
        }
    }

    // MARK: - Internal Detection & Geometry Helpers

    private static func containsASCII(_ bytes: UnsafeBufferPointer<UInt8>, _ needle: StaticString) -> Bool {
        let needleLen = needle.utf8CodeUnitCount
        guard needleLen > 0, bytes.count >= needleLen else { return false }
        let first = needle.utf8Start[0]
        let limit = bytes.count - needleLen
        var i = 0
        while i <= limit {
            if bytes[i] == first {
                var matched = true
                var j = 1
                while j < needleLen {
                    if bytes[i + j] != needle.utf8Start[j] { matched = false; break }
                    j += 1
                }
                if matched { return true }
            }
            i += 1
        }
        return false
    }

    private static func containsASCIICaseInsensitive(_ bytes: UnsafeBufferPointer<UInt8>, _ lowerNeedle: StaticString) -> Bool {
        let needleLen = lowerNeedle.utf8CodeUnitCount
        guard needleLen > 0, bytes.count >= needleLen else { return false }
        let first = lowerNeedle.utf8Start[0]
        let limit = bytes.count - needleLen
        var i = 0
        while i <= limit {
            let b0 = bytes[i]
            let l0 = (b0 >= 0x41 && b0 <= 0x5A) ? (b0 | 0x20) : b0
            if l0 == first {
                var matched = true
                var j = 1
                while j < needleLen {
                    let bj = bytes[i + j]
                    let lj = (bj >= 0x41 && bj <= 0x5A) ? (bj | 0x20) : bj
                    if lj != lowerNeedle.utf8Start[j] { matched = false; break }
                    j += 1
                }
                if matched { return true }
            }
            i += 1
        }
        return false
    }

    private static func ruleCandidateMask(for utf8: UnsafeBufferPointer<UInt8>) -> UInt16 {
        let count = utf8.count
        guard count >= 6 else { return 0 }
        var hasAt = false
        var hasDot = false
        var hasColonOrEq = false
        var hasDash = false
        var hasUnderscore = false
        var digitCount = 0

        for i in 0..<count {
            let b = utf8[i]
            if b >= 0x30 && b <= 0x39 {
                digitCount += 1
            } else {
                switch b {
                case 0x40: hasAt = true             // '@'
                case 0x2E: hasDot = true            // '.'
                case 0x3A, 0x3D: hasColonOrEq = true // ':', '='
                case 0x2D: hasDash = true           // '-'
                case 0x5F: hasUnderscore = true     // '_'
                default: break
                }
            }
        }

        var mask: UInt16 = 0
        // Indices match `rules` order (0...12):
        // 0: PEM private key
        if hasDash && count >= 24 && containsASCII(utf8, "BEGIN ") { mask |= 1 << 0 }
        // 1: JWT
        if hasDot && count >= 28 && containsASCII(utf8, "eyJ") { mask |= 1 << 1 }
        // 2: Anthropic API key
        if hasDash && count >= 23 && containsASCII(utf8, "sk-ant-") { mask |= 1 << 2 }
        // 3: OpenAI / Stripe key
        if hasDash && count >= 23 && containsASCII(utf8, "sk-") { mask |= 1 << 3 }
        // 4: GitHub token
        if hasUnderscore && count >= 24 && (containsASCII(utf8, "gh") || containsASCII(utf8, "github_pat_")) { mask |= 1 << 4 }
        // 5: AWS Access Key ID
        if count >= 20 && (containsASCII(utf8, "AKIA") || containsASCII(utf8, "ASIA")) { mask |= 1 << 5 }
        // 6: Google API key
        if count >= 34 && containsASCII(utf8, "AIza") { mask |= 1 << 6 }
        // 7: Slack token
        if hasDash && count >= 15 && containsASCII(utf8, "xox") { mask |= 1 << 7 }
        // 8: Bearer token
        if count >= 19 && containsASCII(utf8, "Bearer") { mask |= 1 << 8 }
        // 9: Credential assignment (gate on ':'/'=' AND one of the keyword stems: key/tok/sec/pas/pwd)
        if hasColonOrEq && count >= 10 && (
            containsASCIICaseInsensitive(utf8, "key")
            || containsASCIICaseInsensitive(utf8, "tok")
            || containsASCIICaseInsensitive(utf8, "sec")
            || containsASCIICaseInsensitive(utf8, "pas")
            || containsASCIICaseInsensitive(utf8, "pwd")
        ) { mask |= 1 << 9 }
        // 10: Email address
        if hasAt && hasDot { mask |= 1 << 10 }
        // 11: Phone (international / formatted)
        if digitCount >= 10 { mask |= 1 << 11 }
        // 12: Phone (11-digit mobile)
        if digitCount >= 11 { mask |= 1 << 12 }
        return mask
    }

    private static func isISODateASCII(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 0x2D, bytes[7] == 0x2D else { return false }
        for idx in [0, 1, 2, 3, 5, 6, 8, 9] {
            if bytes[idx] < 0x30 || bytes[idx] > 0x39 { return false }
        }
        return true
    }

    private static func detectSpans(in text: String) -> [CandidateSpan] {
        guard text.utf8.count >= 6 else { return [] }
        var mutableText = text
        let candidateMask: UInt16 = mutableText.withUTF8 { ruleCandidateMask(for: $0) }
        guard candidateMask != 0 else { return [] }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var rawSpans: [CandidateSpan] = []

        for (index, pair) in compiledRules.enumerated() {
            guard (candidateMask & (1 << UInt16(index))) != 0 else { continue }
            let (rule, regex) = pair
            let results = regex.matches(in: text, options: [], range: fullRange)
            for result in results {
                let targetRange = result.range(at: rule.redactGroup)
                guard targetRange.location != NSNotFound, targetRange.length > 0 else { continue }
                let matched = nsText.substring(with: targetRange)
                let validationValue: String
                if let valueGroup = rule.valueGroup {
                    let valRange = result.range(at: valueGroup)
                    guard valRange.location != NSNotFound, valRange.length > 0 else { continue }
                    validationValue = nsText.substring(with: valRange)
                } else {
                    validationValue = matched
                }

                guard isValidSecret(category: rule.category, value: validationValue) else { continue }
                rawSpans.append(CandidateSpan(
                    category: rule.category,
                    utf16Range: targetRange,
                    matchedText: matched
                ))
            }
        }

        return mergeOverlappingSpans(rawSpans, in: nsText)
    }

    private static func isValidSecret(category: SecretRedactionCategory, value: String) -> Bool {
        switch category {
        case .credentialAssignment:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 6 else { return false }
            let lower = trimmed.lowercased()
            if nonSecretCodeTokens.contains(lower) { return false }
            // Reject obvious code expressions like `self.token`, `getToken()`, `env.TOKEN`, `props.password`
            if trimmed.contains("(") || trimmed.contains(")") || trimmed.contains("->") {
                return false
            }
            if lower.hasPrefix("self.") || lower.hasPrefix("this.") || lower.hasPrefix("props.") || lower.hasPrefix("process.env.") {
                return false
            }
            // Reject pure type annotations or single camelCase identifiers without digits/symbols
            // unless they look like an actual opaque secret (>= 12 chars with mixed case or symbols/digits).
            let hasDigit = trimmed.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
            let hasSymbol = trimmed.unicodeScalars.contains { !CharacterSet.alphanumerics.contains($0) }
            if !hasDigit && !hasSymbol && trimmed.count < 12 {
                return false
            }
            return true

        case .email:
            guard let dotIndex = value.lastIndex(of: ".") else { return false }
            let ext = String(value[value.index(after: dotIndex)...]).lowercased()
            if nonEmailAssetExtensions.contains(ext) { return false }
            return true

        case .phoneNumber:
            let digits = value.filter(\.isNumber)
            guard (10...15).contains(digits.count) else { return false }
            // Reject IPv4 addresses (four dot-separated numeric octets)
            let dotParts = value.split(separator: ".")
            if dotParts.count == 4 && dotParts.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
                return false
            }
            // Reject ISO dates like 2026-12-14
            if isISODateASCII(value) {
                return false
            }
            return true

        case .apiKey, .jwt, .privateKey:
            return true
        }
    }

    /// Merges overlapping secret spans in O(K log K) so partially overlapping matches
    /// never drop a trailing secret substring (fail-closed redaction).
    private static func mergeOverlappingSpans(_ spans: [CandidateSpan], in nsText: NSString) -> [CandidateSpan] {
        guard spans.count > 1 else { return spans }
        let sorted = spans.sorted { lhs, rhs in
            if lhs.utf16Range.location != rhs.utf16Range.location {
                return lhs.utf16Range.location < rhs.utf16Range.location
            }
            return lhs.utf16Range.length > rhs.utf16Range.length
        }

        var merged: [CandidateSpan] = []
        merged.reserveCapacity(sorted.count)
        for span in sorted {
            let spanStart = span.utf16Range.location
            let spanEnd = spanStart + span.utf16Range.length
            if let last = merged.last {
                let lastStart = last.utf16Range.location
                let lastEnd = lastStart + last.utf16Range.length
                if spanStart < lastEnd {
                    if spanEnd > lastEnd {
                        let unionRange = NSRange(location: lastStart, length: spanEnd - lastStart)
                        merged[merged.count - 1] = CandidateSpan(
                            category: last.category,
                            utf16Range: unionRange,
                            matchedText: nsText.substring(with: unionRange)
                        )
                    }
                    continue
                }
            }
            merged.append(span)
        }
        return merged
    }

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
