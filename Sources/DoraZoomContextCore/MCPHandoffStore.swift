import Foundation

public struct MCPHandoffMetadata: Codable, Equatable, Sendable {
    public let id: String
    public let createdAt: String
    public let source: String
    public let width: Int
    public let height: Int
    public let calloutCount: Int
    public let privacyCount: Int
    public let imageFile: String
    public let metaFile: String
    public let url: String?
    public let title: String?
    public let note: String?
    public let promptMarkdown: String?

    public init(
        id: String,
        createdAt: String,
        source: String,
        width: Int,
        height: Int,
        calloutCount: Int,
        privacyCount: Int,
        imageFile: String,
        metaFile: String,
        url: String? = nil,
        title: String? = nil,
        note: String? = nil,
        promptMarkdown: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.source = source
        self.width = width
        self.height = height
        self.calloutCount = calloutCount
        self.privacyCount = privacyCount
        self.imageFile = imageFile
        self.metaFile = metaFile
        self.url = url
        self.title = title
        self.note = note
        self.promptMarkdown = promptMarkdown
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, source, width, height, calloutCount, privacyCount
        case imageFile, metaFile, jsonFile, url, title, note, promptMarkdown
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        let createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        let source = try c.decodeIfPresent(String.self, forKey: .source) ?? "unknown"
        let width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        let height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        let calloutCount = try c.decodeIfPresent(Int.self, forKey: .calloutCount) ?? 0
        let privacyCount = try c.decodeIfPresent(Int.self, forKey: .privacyCount) ?? 0
        let imageFile = try c.decodeIfPresent(String.self, forKey: .imageFile) ?? ""
        let metaFile = try c.decodeIfPresent(String.self, forKey: .metaFile)
            ?? c.decodeIfPresent(String.self, forKey: .jsonFile)
            ?? ""
        let url = try c.decodeIfPresent(String.self, forKey: .url)
        let title = try c.decodeIfPresent(String.self, forKey: .title)
        let note = try c.decodeIfPresent(String.self, forKey: .note)
        let promptMarkdown = try c.decodeIfPresent(String.self, forKey: .promptMarkdown)

        self.init(
            id: id,
            createdAt: createdAt,
            source: source,
            width: width,
            height: height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            imageFile: imageFile,
            metaFile: metaFile,
            url: url,
            title: title,
            note: note,
            promptMarkdown: promptMarkdown
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(source, forKey: .source)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(calloutCount, forKey: .calloutCount)
        try c.encode(privacyCount, forKey: .privacyCount)
        try c.encode(imageFile, forKey: .imageFile)
        try c.encode(metaFile, forKey: .metaFile)
        try c.encode(metaFile, forKey: .jsonFile)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(promptMarkdown, forKey: .promptMarkdown)
    }
}

public struct MCPHandoffWriteResult: Equatable, Sendable {
    public let metadata: MCPHandoffMetadata
    public let imageURL: URL
    public let metadataURL: URL
    public let latestURL: URL

    public init(metadata: MCPHandoffMetadata, imageURL: URL, metadataURL: URL, latestURL: URL) {
        self.metadata = metadata
        self.imageURL = imageURL
        self.metadataURL = metadataURL
        self.latestURL = latestURL
    }
}

public struct MCPHandoffCaptureRecord: Equatable, Sendable {
    public let metadata: MCPHandoffMetadata
    public let imageURL: URL
    public let metadataURL: URL
    public let sortMs: Double
    public let rawMetadataJSON: Data?

    public init(
        metadata: MCPHandoffMetadata,
        imageURL: URL,
        metadataURL: URL,
        sortMs: Double = 0,
        rawMetadataJSON: Data? = nil
    ) {
        self.metadata = metadata
        self.imageURL = imageURL
        self.metadataURL = metadataURL
        self.sortMs = sortMs
        self.rawMetadataJSON = rawMetadataJSON
    }

    /// Returns the raw JSON dictionary for rich extension metadata (`viewport`, `elements`, `callouts`, etc.).
    public func rawMetadataDictionary() -> [String: Any] {
        guard let rawMetadataJSON,
              let parsed = try? JSONSerialization.jsonObject(with: rawMetadataJSON, options: []),
              let dict = parsed as? [String: Any] else {
            return [:]
        }
        return dict
    }
}

public enum MCPHandoffStoreError: Error, Equatable, Sendable {
    case invalidPNG
    case payloadTooLarge
    case directoryCreationFailed
}

/// Pure Foundation handoff spool for annotated PNG captures (`0700` dir, `0600` files
/// created atomically without umask race, PNG magic/IHDR validation, 20-capture ring buffer).
/// Single source of truth shared by macOS app, headless CLI, and native MCP server.
public enum MCPHandoffStore {
    public static let maxEntries = 20
    public static let maxPNGBytes = 10 * 1024 * 1024
    public static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static let monotonicLock = NSLock()
    private nonisolated(unsafe) static var lastWriteTimestampMs: Int64 = 0

    public static var defaultDirectoryURL: URL {
        if let override = ProcessInfo.processInfo.environment["DORAZOOM_HANDOFF_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return DoraZoomContextInfo.effectiveHomeDirectoryURL
            .appendingPathComponent(".dorazoom", isDirectory: true)
            .appendingPathComponent("handoff", isDirectory: true)
    }

    public static func hasPNGMagic(_ data: Data) -> Bool {
        guard data.count >= pngMagic.count else { return false }
        return data.prefix(pngMagic.count).elementsEqual(pngMagic)
    }

    public static func isValidPNG(_ data: Data) -> Bool {
        data.count >= 24 && hasPNGMagic(data)
    }

    public static func pngDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard isValidPNG(data) else { return nil }
        let start = data.startIndex
        let ihdr: [UInt8] = [0x49, 0x48, 0x44, 0x52] // "IHDR"
        guard data[start + 12 ..< start + 16].elementsEqual(ihdr) else { return nil }
        let width = readBigEndianUInt32(data, offset: 16)
        let height = readBigEndianUInt32(data, offset: 20)
        guard width > 0, height > 0 else { return nil }
        return (Int(width), Int(height))
    }

    public static func nextMonotonicTimestampMs(referenceDate: Date? = nil) -> Int64 {
        let candidate = Int64(((referenceDate ?? Date()).timeIntervalSince1970 * 1000.0).rounded())
        monotonicLock.lock()
        defer { monotonicLock.unlock() }
        if referenceDate != nil {
            if candidate > lastWriteTimestampMs {
                lastWriteTimestampMs = candidate
            }
            return max(0, candidate)
        }
        let next = candidate > lastWriteTimestampMs ? candidate : (lastWriteTimestampMs + 1)
        lastWriteTimestampMs = next
        return max(0, next)
    }

    public static func write(
        pngData: Data,
        width: Int,
        height: Int,
        calloutCount: Int = 0,
        privacyCount: Int = 0,
        source: String = "macos",
        directoryURL: URL? = nil,
        now: Date = Date(),
        id: String? = nil,
        maxEntries: Int = MCPHandoffStore.maxEntries
    ) throws -> MCPHandoffWriteResult? {
#if DORAZOOM_APP_STORE
        _ = (pngData, width, height, calloutCount, privacyCount, source, directoryURL, now, id, maxEntries)
        return nil
#else
        guard hasPNGMagic(pngData) else {
            throw MCPHandoffStoreError.invalidPNG
        }
        guard pngData.count <= maxPNGBytes else {
            throw MCPHandoffStoreError.payloadTooLarge
        }

        let targetDir = directoryURL ?? defaultDirectoryURL
        guard PersonalContextStore.ensurePrivateDirectory(targetDir) else {
            throw MCPHandoffStoreError.directoryCreationFailed
        }

        let captureID = sanitizeID(id ?? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)))
        let timestampMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let stem = String(format: "%013lld-%@", max(0, timestampMs), captureID)
        let imageFilename = "\(stem).png"
        let metaFilename = "\(stem).json"

        let imageURL = targetDir.appendingPathComponent(imageFilename)
        let metadataURL = targetDir.appendingPathComponent(metaFilename)
        let latestURL = targetDir.appendingPathComponent("latest.json")

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let metadata = MCPHandoffMetadata(
            id: captureID,
            createdAt: formatter.string(from: now),
            source: source,
            width: width,
            height: height,
            calloutCount: max(0, calloutCount),
            privacyCount: max(0, privacyCount),
            imageFile: imageFilename,
            metaFile: metaFilename
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metaData = try encoder.encode(metadata)

        try PersonalContextStore.writeAtomicPrivateFile(pngData, to: imageURL, mode: 0o600)
        try PersonalContextStore.writeAtomicPrivateFile(metaData, to: metadataURL, mode: 0o600)
        try PersonalContextStore.writeAtomicPrivateFile(metaData, to: latestURL, mode: 0o600)

        prune(directoryURL: targetDir, maxEntries: max(1, maxEntries))

        return MCPHandoffWriteResult(
            metadata: metadata,
            imageURL: imageURL,
            metadataURL: metadataURL,
            latestURL: latestURL
        )
#endif
    }

    /// Writes a rich capture payload (Chrome extension / HTTP `/handoff`) preserving arbitrary
    /// DOM/CSS/viewport/callouts fields while emitting canonical `metaFile` + `jsonFile` + `privacyCount`
    /// so macOS CLI and native MCP read the exact same record seamlessly.
    public static func writeRichCapture(
        pngData: Data,
        payload: [String: Any],
        effectiveSource: String,
        directoryURL: URL? = nil,
        maxEntries: Int = MCPHandoffStore.maxEntries
    ) throws -> MCPHandoffWriteResult {
        guard isValidPNG(pngData) else {
            throw MCPHandoffStoreError.invalidPNG
        }
        guard pngData.count <= maxPNGBytes else {
            throw MCPHandoffStoreError.payloadTooLarge
        }

        let targetDir = directoryURL ?? defaultDirectoryURL
        guard PersonalContextStore.ensurePrivateDirectory(targetDir) else {
            throw MCPHandoffStoreError.directoryCreationFailed
        }

        let ts = nextMonotonicTimestampMs()
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        let createdAt = isoString(fromMs: ts)
        let stem = String(format: "%013lld-%@", ts, id)
        let pngFilename = "\(stem).png"
        let jsonFilename = "\(stem).json"
        let dims = pngDimensions(pngData)

        let callouts = payload["callouts"] as? [Any]
        let elements = payload["elements"] as? [Any]
        let calloutCount: Int
        if let n = finiteInt(payload["calloutCount"]) {
            calloutCount = max(0, n)
        } else if let callouts {
            calloutCount = callouts.count
        } else {
            calloutCount = 0
        }
        let privacyCount = max(0, finiteInt(payload["privacyCount"]) ?? 0)
        let width = finiteInt(payload["width"]) ?? dims?.width ?? 0
        let height = finiteInt(payload["height"]) ?? dims?.height ?? 0
        let source = effectiveSource.isEmpty ? "unknown" : effectiveSource

        var metadataDict: [String: Any] = [
            "id": id,
            "createdAt": createdAt,
            "source": source,
            "calloutCount": calloutCount,
            "privacyCount": privacyCount,
            "imageFile": pngFilename,
            "metaFile": jsonFilename,
            "jsonFile": jsonFilename
        ]
        if width > 0 { metadataDict["width"] = width }
        if height > 0 { metadataDict["height"] = height }
        if let note = payload["note"] as? String { metadataDict["note"] = note }
        if let url = payload["url"] as? String { metadataDict["url"] = url }
        if let title = payload["title"] as? String { metadataDict["title"] = title }
        if let vp = payload["viewport"], !(vp is NSNull) { metadataDict["viewport"] = vp }
        if let elements { metadataDict["elements"] = elements }
        if let callouts { metadataDict["callouts"] = callouts }
        if let pm = payload["promptMarkdown"] as? String { metadataDict["promptMarkdown"] = pm }

        var jsonBytes = try JSONSerialization.data(
            withJSONObject: metadataDict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        jsonBytes.append(0x0A)

        let imageURL = targetDir.appendingPathComponent(pngFilename)
        let metadataURL = targetDir.appendingPathComponent(jsonFilename)
        let latestURL = targetDir.appendingPathComponent("latest.json")

        try PersonalContextStore.writeAtomicPrivateFile(pngData, to: imageURL, mode: 0o600)
        try PersonalContextStore.writeAtomicPrivateFile(jsonBytes, to: metadataURL, mode: 0o600)
        try PersonalContextStore.writeAtomicPrivateFile(jsonBytes, to: latestURL, mode: 0o600)

        prune(directoryURL: targetDir, maxEntries: max(1, maxEntries))

        let metadata = MCPHandoffMetadata(
            id: id,
            createdAt: createdAt,
            source: source,
            width: width,
            height: height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            imageFile: pngFilename,
            metaFile: jsonFilename,
            url: payload["url"] as? String,
            title: payload["title"] as? String,
            note: payload["note"] as? String,
            promptMarkdown: payload["promptMarkdown"] as? String
        )
        return MCPHandoffWriteResult(
            metadata: metadata,
            imageURL: imageURL,
            metadataURL: metadataURL,
            latestURL: latestURL
        )
    }

    public static func latest(directoryURL: URL? = nil) -> MCPHandoffCaptureRecord? {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return nil }
#endif
        let dir = directoryURL ?? defaultDirectoryURL
        let latestURL = dir.appendingPathComponent("latest.json")
        if let data = try? Data(contentsOf: latestURL),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: Any] {
            if let jsonFile = dict["jsonFile"] as? String, !jsonFile.isEmpty {
                let candidate = URL(fileURLWithPath: jsonFile).lastPathComponent
                if let rec = readRecord(jsonFilename: candidate, in: dir) {
                    return rec
                }
            }
            if let metaFile = dict["metaFile"] as? String, !metaFile.isEmpty {
                let candidate = URL(fileURLWithPath: metaFile).lastPathComponent
                if let rec = readRecord(jsonFilename: candidate, in: dir) {
                    return rec
                }
            }
            if let rawID = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawID.isEmpty {
                if let match = list(limit: max(maxEntries, 100), directoryURL: dir).first(where: { $0.metadata.id == rawID }) {
                    return match
                }
            }
        }
        return list(limit: 1, directoryURL: dir).first
    }

    public static func list(
        limit: Int = MCPHandoffStore.maxEntries,
        directoryURL: URL? = nil
    ) -> [MCPHandoffCaptureRecord] {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return [] }
#endif
        guard limit > 0 else { return [] }
        let dir = directoryURL ?? defaultDirectoryURL
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return []
        }

        var records: [MCPHandoffCaptureRecord] = []
        for name in names {
            guard name.hasSuffix(".json"), name != "latest.json", !name.hasPrefix(".") else {
                continue
            }
            if let rec = readRecord(jsonFilename: name, in: dir) {
                records.append(rec)
            }
        }
        records.sort { lhs, rhs in
            if lhs.sortMs != rhs.sortMs { return lhs.sortMs > rhs.sortMs }
            return lhs.metadataURL.lastPathComponent > rhs.metadataURL.lastPathComponent
        }
        return Array(records.prefix(limit))
    }

    public static func get(id: String, directoryURL: URL? = nil) -> MCPHandoffCaptureRecord? {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return nil }
#endif
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            return nil
        }
        return list(limit: max(maxEntries, 100), directoryURL: directoryURL)
            .first { $0.metadata.id == trimmed }
    }

    /// Removes all captures and spool files in `directoryURL`, returning the number of
    /// logical captures cleared (consistent across CLI and MCP `removedCount`).
    @discardableResult
    public static func clear(directoryURL: URL? = nil) -> Int {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return 0 }
#endif
        let dir = directoryURL ?? defaultDirectoryURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return 0 }
        let removedCaptures = list(limit: Int.max, directoryURL: dir).count
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return 0
        }
        for name in names where name.hasSuffix(".png") || name.hasSuffix(".json") || name.hasSuffix(".tmp") {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        return removedCaptures
    }

    public static func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        let value = String(String.UnicodeScalarView(filtered))
        return value.isEmpty ? "capture" : String(value.prefix(24))
    }

    public static func prune(directoryURL: URL, maxEntries: Int) {
        let records = list(limit: Int.max, directoryURL: directoryURL)
        guard records.count > maxEntries else { return }
        let fm = FileManager.default
        for old in records.dropFirst(maxEntries) {
            try? fm.removeItem(at: old.imageURL)
            try? fm.removeItem(at: old.metadataURL)
        }
    }

    // MARK: - Private Helpers

    private static func readRecord(jsonFilename: String, in dir: URL) -> MCPHandoffCaptureRecord? {
        guard let jsonURL = safeChildURL(filename: jsonFilename, in: dir),
              let data = try? Data(contentsOf: jsonURL),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = parsed as? [String: Any] else {
            return nil
        }

        let fm = FileManager.default
        let stem = jsonFilename.hasSuffix(".json") ? String(jsonFilename.dropLast(5)) : jsonFilename
        var imageFilename = "\(stem).png"
        if let rawImageFile = dict["imageFile"] as? String, !rawImageFile.isEmpty {
            let candidate = URL(fileURLWithPath: rawImageFile).lastPathComponent
            if let candidateURL = safeChildURL(filename: candidate, in: dir),
               fm.fileExists(atPath: candidateURL.path) {
                imageFilename = candidate
            }
        }
        guard let imageURL = safeChildURL(filename: imageFilename, in: dir),
              fm.fileExists(atPath: imageURL.path) else {
            return nil
        }

        let fallbackID: String
        if let dash = stem.firstIndex(of: "-") {
            fallbackID = String(stem[stem.index(after: dash)...])
        } else {
            fallbackID = stem
        }
        let rawMetaID = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = rawMetaID.isEmpty ? fallbackID : rawMetaID
        let sortMs = parseTimestampMs(dict: dict, jsonURL: jsonURL)
        let createdAt = (dict["createdAt"] as? String) ?? isoString(fromMs: Int64(sortMs))
        let source = (dict["source"] as? String) ?? "unknown"

        var width = finiteInt(dict["width"]) ?? 0
        var height = finiteInt(dict["height"]) ?? 0
        if (width <= 0 || height <= 0),
           let pngHeader = try? Data(contentsOf: imageURL, options: [.mappedIfSafe]),
           let dims = pngDimensions(pngHeader) {
            width = dims.width
            height = dims.height
        }

        let calloutCount: Int
        if let n = finiteInt(dict["calloutCount"]) {
            calloutCount = max(0, n)
        } else if let arr = dict["callouts"] as? [Any] {
            calloutCount = arr.count
        } else {
            calloutCount = 0
        }
        let privacyCount = max(0, finiteInt(dict["privacyCount"]) ?? 0)

        let metadata = MCPHandoffMetadata(
            id: id,
            createdAt: createdAt,
            source: source,
            width: width,
            height: height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            imageFile: imageFilename,
            metaFile: jsonFilename,
            url: dict["url"] as? String,
            title: dict["title"] as? String,
            note: dict["note"] as? String,
            promptMarkdown: dict["promptMarkdown"] as? String
        )

        return MCPHandoffCaptureRecord(
            metadata: metadata,
            imageURL: imageURL,
            metadataURL: jsonURL,
            sortMs: sortMs,
            rawMetadataJSON: data
        )
    }

    private static func safeChildURL(filename: String, in dir: URL) -> URL? {
        guard !filename.isEmpty,
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("..") else {
            return nil
        }
        return dir.appendingPathComponent(filename)
    }

    private static func finiteInt(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber else { return nil }
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let d = num.doubleValue
        guard d.isFinite else { return nil }
        return Int(d)
    }

    private static func parseTimestampMs(dict: [String: Any], jsonURL: URL) -> Double {
        if let created = dict["createdAt"] as? String, let ms = parseISO8601Ms(created) {
            return ms
        }
        let stem = jsonURL.deletingPathExtension().lastPathComponent
        if let dash = stem.firstIndex(of: "-"), let prefixMs = Double(stem[..<dash]) {
            return prefixMs
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: jsonURL.path),
           let mdate = attrs[.modificationDate] as? Date {
            return mdate.timeIntervalSince1970 * 1000.0
        }
        return 0
    }

    private static func parseISO8601Ms(_ raw: String) -> Double? {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: raw) { return d.timeIntervalSince1970 * 1000.0 }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: raw) { return d.timeIntervalSince1970 * 1000.0 }
        return nil
    }

    private static func isoString(fromMs ms: Int64) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    private static func readBigEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return (UInt32(data[start]) << 24)
            | (UInt32(data[start + 1]) << 16)
            | (UInt32(data[start + 2]) << 8)
            | UInt32(data[start + 3])
    }
}
