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

    public init(
        id: String,
        createdAt: String,
        source: String,
        width: Int,
        height: Int,
        calloutCount: Int,
        privacyCount: Int,
        imageFile: String,
        metaFile: String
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

    public init(metadata: MCPHandoffMetadata, imageURL: URL, metadataURL: URL) {
        self.metadata = metadata
        self.imageURL = imageURL
        self.metadataURL = metadataURL
    }
}

public enum MCPHandoffStoreError: Error, Equatable, Sendable {
    case invalidPNG
    case payloadTooLarge
    case directoryCreationFailed
}

/// Pure Foundation handoff spool for annotated PNG captures (`0700` dir, `0600` files,
/// PNG magic check, rolling ring buffer of at most 20 captures).
public enum MCPHandoffStore {
    public static let maxEntries = 20
    public static let maxPNGBytes = 10 * 1024 * 1024
    public static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public static var defaultDirectoryURL: URL {
        if let override = ProcessInfo.processInfo.environment["DORAZOOM_HANDOFF_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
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
        let fm = FileManager.default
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

        try pngData.write(to: imageURL, options: .atomic)
        try metaData.write(to: metadataURL, options: .atomic)
        try metaData.write(to: latestURL, options: .atomic)

        let privateFileMode: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: Int16(0o600))]
        try? fm.setAttributes(privateFileMode, ofItemAtPath: imageURL.path)
        try? fm.setAttributes(privateFileMode, ofItemAtPath: metadataURL.path)
        try? fm.setAttributes(privateFileMode, ofItemAtPath: latestURL.path)

        prune(directoryURL: targetDir, maxEntries: max(1, maxEntries))

        return MCPHandoffWriteResult(
            metadata: metadata,
            imageURL: imageURL,
            metadataURL: metadataURL,
            latestURL: latestURL
        )
#endif
    }

    public static func latest(directoryURL: URL? = nil) -> MCPHandoffCaptureRecord? {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return nil }
#endif
        let dir = directoryURL ?? defaultDirectoryURL
        let latestURL = dir.appendingPathComponent("latest.json")
        guard let data = try? Data(contentsOf: latestURL),
              let meta = try? JSONDecoder().decode(MCPHandoffMetadata.self, from: data) else {
            return nil
        }
        return record(from: meta, in: dir)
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
        guard let contents = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let metaFiles = contents
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "latest.json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        let decoder = JSONDecoder()
        var results: [MCPHandoffCaptureRecord] = []
        results.reserveCapacity(min(limit, metaFiles.count))
        for fileURL in metaFiles {
            guard results.count < limit else { break }
            guard let data = try? Data(contentsOf: fileURL),
                  let meta = try? decoder.decode(MCPHandoffMetadata.self, from: data),
                  let rec = record(from: meta, in: dir) else {
                continue
            }
            results.append(rec)
        }
        return results
    }

    public static func get(id: String, directoryURL: URL? = nil) -> MCPHandoffCaptureRecord? {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return nil }
#endif
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return list(limit: max(maxEntries, 100), directoryURL: directoryURL)
            .first { $0.metadata.id == trimmed }
    }

    @discardableResult
    public static func clear(directoryURL: URL? = nil) -> Int {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return 0 }
#endif
        let dir = directoryURL ?? defaultDirectoryURL
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var removed = 0
        for item in contents where item.pathExtension == "png" || item.pathExtension == "json" {
            if (try? fm.removeItem(at: item)) != nil {
                removed += 1
            }
        }
        return removed
    }

    public static func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        let value = String(String.UnicodeScalarView(filtered))
        return value.isEmpty ? "capture" : String(value.prefix(24))
    }

    public static func prune(directoryURL: URL, maxEntries: Int) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let metaFiles = contents
            .filter { $0.pathExtension == "json" && $0.lastPathComponent != "latest.json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard metaFiles.count > maxEntries else {
            return
        }

        let excessCount = metaFiles.count - maxEntries
        for oldMetaURL in metaFiles.prefix(excessCount) {
            let stem = oldMetaURL.deletingPathExtension().lastPathComponent
            let oldImageURL = directoryURL.appendingPathComponent("\(stem).png")
            try? fm.removeItem(at: oldMetaURL)
            try? fm.removeItem(at: oldImageURL)
        }
    }

    // MARK: - Private Helpers

    private static func record(from meta: MCPHandoffMetadata, in dir: URL) -> MCPHandoffCaptureRecord? {
        let imageURL = safeChildURL(filename: meta.imageFile, in: dir)
        let metadataURL = safeChildURL(filename: meta.metaFile, in: dir)
        guard let imageURL, let metadataURL else { return nil }
        guard FileManager.default.fileExists(atPath: imageURL.path) else { return nil }
        return MCPHandoffCaptureRecord(metadata: meta, imageURL: imageURL, metadataURL: metadataURL)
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

    private static func readBigEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return (UInt32(data[start]) << 24)
            | (UInt32(data[start + 1]) << 16)
            | (UInt32(data[start + 2]) << 8)
            | UInt32(data[start + 3])
    }
}
