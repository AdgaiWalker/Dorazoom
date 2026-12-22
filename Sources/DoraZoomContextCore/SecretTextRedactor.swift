import Foundation

public enum SecretRedactionCategory: String, Equatable, Hashable, Sendable, CaseIterable {
    case apiKey
    case jwt
    case credentialAssignment
    case privateKey
    case email
    case phoneNumber
}

public struct SecretTextSpan: Equatable, Sendable {
    public var category: SecretRedactionCategory
    public var utf16Range: NSRange
    public var matchedText: String

    public init(category: SecretRedactionCategory, utf16Range: NSRange, matchedText: String) {
        self.category = category
        self.utf16Range = utf16Range
        self.matchedText = matchedText
    }
}

/// Pure Foundation fail-closed secret detector and text redactor.
/// Single source of truth shared by GUI Vision redaction, personal context
/// timeline storage, CLI output, and native MCP.
public enum SecretTextRedactor {
    private struct PatternRule: Sendable {
        let category: SecretRedactionCategory
        let pattern: String
        /// Capture group index whose range should be redacted (0 = full match).
        let redactGroup: Int
        /// Optional capture group index for value validation (e.g. credential assignment values).
        let valueGroup: Int?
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

    /// Pure deterministic fail-closed text redactor reusing the exact same
    /// rule set and overlapping-span merger as visual secret detection.
    public static func redactText(_ text: String) -> (redacted: String, count: Int) {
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

    /// Detects merged, non-overlapping secret spans in `text` using UTF-16 ranges.
    public static func detectSpans(in text: String) -> [SecretTextSpan] {
        guard text.utf8.count >= 6 else { return [] }
        let scanText = normalizeOCRLookalikesPreservingUTF16(text)
        var mutableScan = scanText
        let candidateMask: UInt16 = mutableScan.withUTF8 { ruleCandidateMask(for: $0) }
        guard candidateMask != 0 else { return [] }

        let nsText = text as NSString
        let nsScan = scanText as NSString
        let fullRange = NSRange(location: 0, length: nsScan.length)
        var rawSpans: [SecretTextSpan] = []

        for (index, pair) in compiledRules.enumerated() {
            guard (candidateMask & (1 << UInt16(index))) != 0 else { continue }
            let (rule, regex) = pair
            let results = regex.matches(in: scanText, options: [], range: fullRange)
            for result in results {
                let targetRange = result.range(at: rule.redactGroup)
                guard targetRange.location != NSNotFound, targetRange.length > 0 else { continue }
                let matched = nsText.substring(with: targetRange)
                let validationValue: String
                if let valueGroup = rule.valueGroup {
                    let valRange = result.range(at: valueGroup)
                    guard valRange.location != NSNotFound, valRange.length > 0 else { continue }
                    validationValue = nsScan.substring(with: valRange)
                } else {
                    validationValue = nsScan.substring(with: targetRange)
                }

                guard isValidSecret(category: rule.category, value: validationValue) else { continue }
                rawSpans.append(SecretTextSpan(
                    category: rule.category,
                    utf16Range: targetRange,
                    matchedText: matched
                ))
            }
        }

        return mergeOverlappingSpans(rawSpans, in: nsText)
    }

    /// Maps common single-UTF16-unit Apple Vision OCR misreads on monospaced developer fonts
    /// (`Ø`/`ø` for slashed zero `0`; en/em/minus dash for `-`) while preserving exact 1:1
    /// UTF-16 indices so regex ranges map identically back to the original string and Vision boxes.
    private static func normalizeOCRLookalikesPreservingUTF16(_ text: String) -> String {
        var needsNormalization = false
        for u in text.utf16 {
            if u == 0x00D8 || u == 0x00F8 || u == 0x2013 || u == 0x2014 || u == 0x2212 {
                needsNormalization = true
                break
            }
        }
        guard needsNormalization else { return text }
        var units = Array(text.utf16)
        for i in units.indices {
            switch units[i] {
            case 0x00D8, 0x00F8: // Ø, ø -> 0
                units[i] = 0x0030
            case 0x2013, 0x2014, 0x2212: // –, —, − -> -
                units[i] = 0x002D
            default:
                break
            }
        }
        return String(utf16CodeUnits: units, count: units.count)
    }

    // MARK: - Internal Fast-Path Prefilters & Validators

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

    private static func isValidSecret(category: SecretRedactionCategory, value: String) -> Bool {
        switch category {
        case .credentialAssignment:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 6 else { return false }
            let lower = trimmed.lowercased()
            if nonSecretCodeTokens.contains(lower) { return false }
            if trimmed.contains("(") || trimmed.contains(")") || trimmed.contains("->") {
                return false
            }
            if lower.hasPrefix("self.") || lower.hasPrefix("this.") || lower.hasPrefix("props.") || lower.hasPrefix("process.env.") {
                return false
            }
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
            let dotParts = value.split(separator: ".")
            if dotParts.count == 4 && dotParts.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
                return false
            }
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
    private static func mergeOverlappingSpans(_ spans: [SecretTextSpan], in nsText: NSString) -> [SecretTextSpan] {
        guard spans.count > 1 else { return spans }
        let sorted = spans.sorted { lhs, rhs in
            if lhs.utf16Range.location != rhs.utf16Range.location {
                return lhs.utf16Range.location < rhs.utf16Range.location
            }
            return lhs.utf16Range.length > rhs.utf16Range.length
        }

        var merged: [SecretTextSpan] = []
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
                        merged[merged.count - 1] = SecretTextSpan(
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
}
