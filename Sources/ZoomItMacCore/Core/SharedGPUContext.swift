import AppKit
import CoreImage
import Metal

/// Shared GPU/Metal resources and process-wide cursor visibility guard.
enum SharedGPUContext {
    /// Deterministic CPU/software CoreImage context used when Metal execution is
    /// unavailable or fails inside headless/sandboxed runners.
    /// `CIContext` is thread-safe per Apple documentation; `nonisolated(unsafe)`
    /// keeps Swift 6 strict concurrency compatible with Xcode 16.4 / macOS 15 SDK.
    nonisolated(unsafe) static let softwareCIContext: CIContext = {
        CIContext(options: [
            .useSoftwareRenderer: true,
            .cacheIntermediates: false
        ])
    }()

    /// Single process-wide Metal-backed `CIContext` shared by capture, recording,
    /// webcam, and privacy compositing pipelines to avoid duplicating GPU shader
    /// and intermediate caches. Falls back to `softwareCIContext` if no Metal device exists.
    nonisolated(unsafe) static let ciContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return softwareCIContext
    }()

    /// Preserves the source image's wide-gamut color space (such as Display P3)
    /// when creating bitmap contexts instead of collapsing to DeviceRGB.
    static func preferredColorSpace(for source: CGImage) -> CGColorSpace {
        if let space = source.colorSpace, space.model == .rgb {
            return space
        }
        return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    }

    static func preferredColorSpace(for source: CIImage) -> CGColorSpace {
        if let space = source.colorSpace, space.model == .rgb {
            return space
        }
        return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Renders a `CIImage` explicitly tagged with `colorSpace` (enforced by L16 so
    /// wide-gamut Display P3 captures never silently degrade to untagged DeviceRGB),
    /// automatically falling back to `softwareCIContext` when hardware rendering returns `nil`.
    static func renderCGImage(
        _ image: CIImage,
        from extent: CGRect,
        colorSpace: CGColorSpace,
        useSoftwareRenderer: Bool = false
    ) -> CGImage? {
        if useSoftwareRenderer {
            return softwareCIContext.createCGImage(image, from: extent, format: .RGBA8, colorSpace: colorSpace)
        }
        if let rendered = ciContext.createCGImage(image, from: extent, format: .RGBA8, colorSpace: colorSpace) {
            return rendered
        }
        if softwareCIContext !== ciContext {
            return softwareCIContext.createCGImage(image, from: extent, format: .RGBA8, colorSpace: colorSpace)
        }
        return nil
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
