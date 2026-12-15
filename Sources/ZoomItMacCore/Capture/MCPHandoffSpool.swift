import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct MCPHandoffMetadata: Codable, Equatable, Sendable {
    let id: String
    let createdAt: String
    let source: String
    let width: Int
    let height: Int
    let calloutCount: Int
    let privacyCount: Int
    let imageFile: String
    let metaFile: String
}

struct MCPHandoffWriteResult: Equatable, Sendable {
    let metadata: MCPHandoffMetadata
    let imageURL: URL
    let metadataURL: URL
    let latestURL: URL
}

enum MCPHandoffSpool {
    static let maxEntries = 20

    static var defaultDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".dorazoom", isDirectory: true)
            .appendingPathComponent("handoff", isDirectory: true)
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    @discardableResult
    static func write(
        image: CGImage,
        calloutCount: Int = 0,
        privacyCount: Int = 0,
        source: String = "macos",
        directoryURL: URL? = nil,
        now: Date = Date(),
        id: String? = nil,
        maxEntries: Int = MCPHandoffSpool.maxEntries
    ) -> MCPHandoffWriteResult? {
#if DORAZOOM_APP_STORE
        _ = (image, calloutCount, privacyCount, source, directoryURL, now, id, maxEntries)
        return nil
#else
        guard let pngData = encodePNG(image) else {
            return nil
        }
        return try? write(
            pngData: pngData,
            width: image.width,
            height: image.height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            source: source,
            directoryURL: directoryURL ?? defaultDirectoryURL,
            now: now,
            id: id,
            maxEntries: maxEntries
        )
#endif
    }

    static func write(
        pngData: Data,
        width: Int,
        height: Int,
        calloutCount: Int = 0,
        privacyCount: Int = 0,
        source: String = "macos",
        directoryURL: URL? = nil,
        now: Date = Date(),
        id: String? = nil,
        maxEntries: Int = MCPHandoffSpool.maxEntries
    ) throws -> MCPHandoffWriteResult? {
#if DORAZOOM_APP_STORE
        _ = (pngData, width, height, calloutCount, privacyCount, source, directoryURL, now, id, maxEntries)
        return nil
#else
        let targetDir = directoryURL ?? defaultDirectoryURL
        let fm = FileManager.default
        try fm.createDirectory(
            at: targetDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        try? fm.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: targetDir.path
        )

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

#if !DORAZOOM_APP_STORE
    private static func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        let value = String(String.UnicodeScalarView(filtered))
        return value.isEmpty ? "capture" : String(value.prefix(24))
    }

    private static func prune(directoryURL: URL, maxEntries: Int) {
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
#endif
}
