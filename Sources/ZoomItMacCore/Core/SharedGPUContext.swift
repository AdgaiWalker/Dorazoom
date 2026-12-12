import AppKit
import CoreImage
import Metal

/// Shared GPU/Metal resources and process-wide cursor visibility guard.
enum SharedGPUContext {
    /// Single process-wide Metal-backed `CIContext` shared by capture, recording,
    /// webcam, and privacy compositing pipelines to avoid duplicating GPU shader
    /// and intermediate caches.
    static let ciContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    /// Preserves the source image's wide-gamut color space (such as Display P3)
    /// when creating bitmap contexts instead of collapsing to DeviceRGB.
    static func preferredColorSpace(for source: CGImage) -> CGColorSpace {
        if let space = source.colorSpace, space.model == .rgb {
            return space
        }
        return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    }
}

/// Balances process-wide `NSCursor.hide()` / `NSCursor.unhide()` calls using an
/// explicit token lease so multiple overlays, system alerts, or rapid exits can
/// never leave the macOS cursor permanently hidden.
@MainActor
final class CursorVisibilityGuard {
    static let shared = CursorVisibilityGuard()
    private var activeTokens: Set<UUID> = []

    private init() {}

    var isHidden: Bool { !activeTokens.isEmpty }

    @discardableResult
    func acquireHiddenCursor() -> UUID {
        let token = UUID()
        let wasEmpty = activeTokens.isEmpty
        activeTokens.insert(token)
        if wasEmpty {
            NSCursor.hide()
        }
        return token
    }

    func releaseHiddenCursor(_ token: UUID?) {
        guard let token, activeTokens.remove(token) != nil else { return }
        if activeTokens.isEmpty {
            NSCursor.unhide()
        }
    }

    func releaseAll() {
        guard !activeTokens.isEmpty else { return }
        activeTokens.removeAll()
        NSCursor.unhide()
    }
}
