import CoreImage
import CoreMedia
import IOSurface
@preconcurrency import ScreenCaptureKit

/// Zero-copy live video frame backed directly by the ScreenCaptureKit GPU
/// `IOSurface`. Preview layers bind `surface` directly to `CALayer.contents`
/// with zero GPU→CPU readback; `makeCGImage()` materializes a `CGImage` lazily
/// only when a screenshot or recording snapshot is explicitly requested.
struct LiveVideoFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let surface: IOSurfaceRef

    init?(pixelBuffer: CVPixelBuffer) {
        guard let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            return nil
        }
        self.pixelBuffer = pixelBuffer
        self.surface = ioSurface
    }

    var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    var height: Int { CVPixelBufferGetHeight(pixelBuffer) }

    /// Materializes a Display P3-preserving `CGImage`, optionally cropping to a
    /// top-left-origin pixel rectangle (`y = 0` at top of frame).
    func makeCGImage(croppingToTopLeftRect pixelRect: CGRect? = nil) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let colorSpace = SharedGPUContext.preferredColorSpace(for: ciImage)
        let extent: CGRect
        if let pixelRect {
            let flipped = CGRect(
                x: pixelRect.minX,
                y: ciImage.extent.height - pixelRect.maxY,
                width: pixelRect.width,
                height: pixelRect.height
            )
            let clipped = flipped.intersection(ciImage.extent).integral
            guard !clipped.isNull, !clipped.isEmpty else { return nil }
            extent = clipped
        } else {
            extent = ciImage.extent
        }
        return SharedGPUContext.renderCGImage(ciImage, from: extent, colorSpace: colorSpace)
    }
}

/// Single-slot lock-protected coalescing buffer that drops stale frames under
/// backpressure so at most one frame and one MainActor drain task are in flight.
final class LatestFrameSlot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Value?
    private var drainScheduled = false

    /// Stores the newest value (overwriting any unconsumed previous value).
    /// Returns `true` when the caller should schedule a drain task.
    func store(_ value: Value) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        latest = value
        if drainScheduled { return false }
        drainScheduled = true
        return true
    }

    /// Takes the latest stored value and clears the scheduled flag.
    func take() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        let value = latest
        latest = nil
        drainScheduled = false
        return value
    }

    func clear() {
        lock.lock()
        latest = nil
        drainScheduled = false
        lock.unlock()
    }
}

/// Streams a live, continuously updating display surface via ScreenCaptureKit.
/// Uses zero-copy `IOSurface` delivery, single-slot backpressure coalescing,
/// and `SCStreamDelegate` error handling so display changes or permission
/// revocations never freeze the overlay silently.
final class LiveCaptureSession: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private var isStopped = false
    private let sampleQueue = DispatchQueue(label: "com.zoomitmac.livecapture", qos: .userInteractive)
    private let frameSlot = LatestFrameSlot<LiveVideoFrame>()
    private let frameHandler: @MainActor (LiveVideoFrame) -> Void
    private let onStreamStopped: (@MainActor (Error?) -> Void)?

    init(
        frameHandler: @escaping @MainActor (LiveVideoFrame) -> Void,
        onStreamStopped: (@MainActor (Error?) -> Void)? = nil
    ) {
        self.frameHandler = frameHandler
        self.onStreamStopped = onStreamStopped
        super.init()
    }

    @MainActor
    func start(display: DisplayDescriptor, excludingWindowNumbers: [Int] = []) async throws {
        isStopped = false
        let content = try await DisplayCaptureEngine.shared.shareableContent(excludingDesktopWindows: false)
        if isStopped { return }
        guard let captureDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
            throw ScreenCaptureError.displayNotFound
        }

        let excludedWindowIDs = Set(excludingWindowNumbers.map { CGWindowID($0) })
        let ownWindows = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: captureDisplay, excludingWindows: ownWindows)

        let configuration = SCStreamConfiguration()
        configuration.width = Int(display.frame.width * display.scaleFactor)
        configuration.height = Int(display.frame.height * display.scaleFactor)
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 4
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        if isStopped {
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
    }

    @MainActor
    func stop() async {
        isStopped = true
        frameSlot.clear()
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    // MARK: - SCStreamOutput

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              let pixelBuffer = sampleBuffer.imageBuffer,
              let frame = LiveVideoFrame(pixelBuffer: pixelBuffer) else { return }

        guard frameSlot.store(frame) else { return }
        let slot = frameSlot
        let handler = frameHandler
        Task { @MainActor in
            if let latest = slot.take() {
                handler(latest)
            }
        }
    }

    // MARK: - SCStreamDelegate

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        frameSlot.clear()
        guard let onStreamStopped else { return }
        Task { @MainActor in
            onStreamStopped(error)
        }
    }
}
