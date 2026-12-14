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

                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                    return
                }

                let observations = request.results ?? []
                var boxes: [RecognizedTextBox] = []
                boxes.reserveCapacity(observations.count)

                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let text = candidate.string
                    let lineRect = contentRect(fromVisionNormalizedBox: obs.boundingBox, contentSize: contentSize)
                    guard lineRect.width > 0, lineRect.height > 0 else { continue }

                    var exactSubBoxes: [Range<Int>: CGRect] = [:]
                    let spans = detectSpans(in: text)
                    for span in spans {
                        if let swiftRange = Range(span.utf16Range, in: text),
                           let visionSub = try? candidate.boundingBox(for: swiftRange)?.boundingBox {
                            let converted = contentRect(fromVisionNormalizedBox: visionSub, contentSize: contentSize)
                            if converted.width > 0, converted.height > 0 {
                                exactSubBoxes[span.utf16Range.location..<(span.utf16Range.location + span.utf16Range.length)] = converted
                            }
                        }
                    }

                    boxes.append(RecognizedTextBox(text: text, boundingBox: lineRect, subBoxes: exactSubBoxes))
                }

                let detected = detectSecrets(in: boxes).map(\.rect)
                continuation.resume(returning: detected)
            }
        }
    }

    // MARK: - Internal Detection & Geometry Helpers

    private static func detectSpans(in text: String) -> [CandidateSpan] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var rawSpans: [CandidateSpan] = []

        for (rule, regex) in compiledRules {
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

        return deduplicateOverlappingSpans(rawSpans)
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
            if value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
                return false
            }
            return true

        case .apiKey, .jwt, .privateKey:
            return true
        }
    }

    private static func deduplicateOverlappingSpans(_ spans: [CandidateSpan]) -> [CandidateSpan] {
        guard spans.count > 1 else { return spans }
        // Sort by start location ascending, then longer span first so broader/higher-priority matches win.
        let sorted = spans.sorted { lhs, rhs in
            if lhs.utf16Range.location != rhs.utf16Range.location {
                return lhs.utf16Range.location < rhs.utf16Range.location
            }
            return lhs.utf16Range.length > rhs.utf16Range.length
        }

        var accepted: [CandidateSpan] = []
        for span in sorted {
            let spanEnd = span.utf16Range.location + span.utf16Range.length
            let overlaps = accepted.contains { existing in
                let existingStart = existing.utf16Range.location
                let existingEnd = existingStart + existing.utf16Range.length
                return span.utf16Range.location < existingEnd && spanEnd > existingStart
            }
            if !overlaps {
                accepted.append(span)
            }
        }
        return accepted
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
