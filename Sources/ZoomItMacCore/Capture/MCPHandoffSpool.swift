import CoreGraphics
@_exported import DoraZoomContextCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// CoreGraphics / ImageIO PNG encoding bridge over `DoraZoomContextCore.MCPHandoffStore`.
enum MCPHandoffSpool {
    static let maxEntries = MCPHandoffStore.maxEntries

    static var defaultDirectoryURL: URL {
        MCPHandoffStore.defaultDirectoryURL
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
        return try? MCPHandoffStore.write(
            pngData: pngData,
            width: image.width,
            height: image.height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            source: source,
            directoryURL: directoryURL,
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
        try MCPHandoffStore.write(
            pngData: pngData,
            width: width,
            height: height,
            calloutCount: calloutCount,
            privacyCount: privacyCount,
            source: source,
            directoryURL: directoryURL,
            now: now,
            id: id,
            maxEntries: maxEntries
        )
    }
}
