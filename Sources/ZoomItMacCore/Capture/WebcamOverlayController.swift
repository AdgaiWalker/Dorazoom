import AVFoundation
import AppKit
import CoreImage

struct WebcamRecordingFrame: @unchecked Sendable {
    let image: CGImage
    let frame: CGRect
    let cornerRadius: CGFloat
}

@MainActor
private final class WebcamSnapAnimator {
    private weak var window: NSWindow?
    private let clock: DisplaySynchronizedMotionClock
    private let onMoved: (CGRect) -> Void
    private var motion: WebcamSnapMotionState?
    private var isRunning = false

    init(window: NSWindow, clock: DisplaySynchronizedMotionClock, onMoved: @escaping (CGRect) -> Void) {
        self.window = window; self.clock = clock; self.onMoved = onMoved
    }

    func start(target: CGPoint, response: TimeInterval) {
        stop(); guard let window else { return }
        motion = WebcamSnapMotionState(origin: window.frame.origin, target: target, response: response)
        isRunning = true; clock.start { [weak self] in self?.tick($0) }
    }

    func stop() { guard isRunning else { return }; isRunning = false; clock.stop(); motion = nil }

    private func tick(_ ts: TimeInterval) {
        guard isRunning, var m = motion, let window else { return }
        m.advance(to: ts); motion = m
        window.setFrameOrigin(m.origin); onMoved(window.frame)
        if m.isComplete { stop() }
    }
}

@MainActor
private final class DraggableWebcamView: NSView {
    var onMoved: ((CGRect) -> Void)?
    var dragArea: CGRect = .zero
    private var grabOffset: CGSize = .zero
    private var lastMouse: CGPoint?
    private var lastTime: TimeInterval?
    private var velocity = CGVector.zero
    private var snapAnimator: WebcamSnapAnimator?

    override func mouseDown(with event: NSEvent) {
        snapAnimator?.stop()
        grabOffset = CGSize(width: event.locationInWindow.x, height: event.locationInWindow.y)
        lastMouse = NSEvent.mouseLocation; lastTime = event.timestamp; velocity = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation; updateVelocity(mouse: mouse, ts: event.timestamp)
        window.setFrameOrigin(WebcamDirectManipulationPolicy.draggedOrigin(mouseOnScreen: mouse, grabOffset: grabOffset, windowSize: window.frame.size, area: dragArea))
        onMoved?(window.frame)
    }

    override func mouseUp(with event: NSEvent) {
        guard let window else { return }
        updateVelocity(mouse: NSEvent.mouseLocation, ts: event.timestamp)
        let plan = WebcamDirectManipulationPolicy.releasePlan(frame: window.frame, velocity: velocity, area: dragArea,
                                                              reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        switch plan.motion {
        case .immediate: window.setFrameOrigin(plan.targetOrigin); onMoved?(window.frame)
        case .criticallyDamped(let response):
            let anim = WebcamSnapAnimator(window: window, clock: ViewDisplaySynchronizedMotionClock(view: self), onMoved: { [weak self] in self?.onMoved?($0) })
            snapAnimator = anim; anim.start(target: plan.targetOrigin, response: response)
        }
        lastMouse = nil; lastTime = nil; velocity = .zero
    }

    private func updateVelocity(mouse: CGPoint, ts: TimeInterval) {
        defer { lastMouse = mouse; lastTime = ts }
        guard let pm = lastMouse, let pt = lastTime, ts - pt > 0.001 else { return }
        let dt = ts - pt
        velocity = CGVector(dx: velocity.dx * 0.7 + ((mouse.x - pm.x) / dt) * 0.3, dy: velocity.dy * 0.7 + ((mouse.y - pm.y) / dt) * 0.3)
    }
}

private final class WebcamFrameOutput: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var latestPixelBuffer: CVPixelBuffer?
    private var cachedImage: CGImage?
    private var isReady = false

    func waitForFirstFrame(timeoutNanoseconds: UInt64) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.waitForFirstFrame(); return true }
            group.addTask { try? await Task.sleep(nanoseconds: timeoutNanoseconds); return false }
            let ok = await group.next() ?? false; group.cancelAll(); resolve(); return ok
        }
    }

    private func waitForFirstFrame() async {
        await withCheckedContinuation { cont in
            lock.lock(); let ready = isReady; if !ready { continuation = cont }; lock.unlock()
            if ready { cont.resume() }
        }
    }

    private func resolve() {
        lock.lock()
        let cont = isReady ? nil : continuation; isReady = true; continuation = nil
        lock.unlock(); cont?.resume()
    }

    /// Lazily materializes a Display P3-preserving `CGImage` only when recording
    /// actually samples a webcam frame, eliminating 30fps continuous GPU→CPU readbacks.
    func latestFrame() -> CGImage? {
        lock.lock()
        if let cached = cachedImage {
            lock.unlock()
            return cached
        }
        let pb = latestPixelBuffer
        lock.unlock()
        guard let pb else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        let img = SharedGPUContext.renderCGImage(ci, from: ci.extent, colorSpace: SharedGPUContext.preferredColorSpace(for: ci))
        lock.lock()
        if latestPixelBuffer === pb {
            cachedImage = img
        }
        lock.unlock()
        return img
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, let pb = sampleBuffer.imageBuffer else { return }
        lock.lock()
        latestPixelBuffer = pb
        cachedImage = nil
        lock.unlock()
        resolve()
    }
}

@MainActor
final class WebcamOverlayController {
    enum Position: Int { case topLeft, topRight, bottomLeft, bottomRight, center }
    enum Size: Int {
        case small, medium, large, xLarge, fullScreen
        var widthFraction: CGFloat? { [.small: 0.15, .medium: 0.25, .large: 0.33, .xLarge: 0.50][self] }
    }
    enum Shape: Int {
        case rectangle, roundedRectangle, roundedSquare, circle
        var isSquare: Bool { self == .roundedSquare || self == .circle }
    }

    private let permissionService: PermissionService
    private let permissionArbiter: PermissionFlowArbiter
    private var window: NSWindow?
    private var session: AVCaptureSession?
    private var frameOutput: WebcamFrameOutput?
    private var recordingFrame: CGRect?
    private var recordingCornerRadius: CGFloat = 0
    private let readinessQueue = DispatchQueue(label: "com.zoomitmac.webcam.readiness")

    init(permissionService: PermissionService, permissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter()) {
        self.permissionService = permissionService
        self.permissionArbiter = permissionArbiter
    }

    func start(settings: AppSettings, area: CGRect) async {
        guard settings.webcamEnabled else { return }
        if permissionService.cameraStatus() == .notDetermined {
            guard permissionArbiter.beginFlow(.camera) else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                permissionService.requestCameraAccess { [weak permissionArbiter] in
                    permissionArbiter?.endFlow()
                    c.resume()
                }
            }
        }
        guard permissionService.cameraStatus() == .granted, let camera = VideoDevices.camera(forID: settings.webcamDeviceID) else { return }

        let pos = Position(rawValue: settings.webcamPosition) ?? .bottomRight
        let size = Size(rawValue: settings.webcamSize) ?? .medium
        let shape = Shape(rawValue: settings.webcamShape) ?? .rectangle

        let session = AVCaptureSession(); session.sessionPreset = .high
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
        session.addInput(input)

        let output = WebcamFrameOutput(), videoOut = AVCaptureVideoDataOutput()
        videoOut.alwaysDiscardsLateVideoFrames = true; videoOut.setSampleBufferDelegate(output, queue: readinessQueue)
        let canWait = session.canAddOutput(videoOut); if canWait { session.addOutput(videoOut) }

        let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill
        let dims = CMVideoFormatDescriptionGetDimensions(camera.activeFormat.formatDescription)
        let aspect = (dims.width > 0 && dims.height > 0) ? CGFloat(dims.width) / CGFloat(dims.height) : 16.0 / 9.0
        let frame = RecordingWebcamPictureInPicturePlanner.initialFrame(area: area, position: pos, size: size, shape: shape, cameraAspectRatio: aspect)

        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        w.backgroundColor = .clear; w.isOpaque = false; w.ignoresMouseEvents = false; w.hasShadow = false
        w.sharingType = .readOnly; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; w.isReleasedWhenClosed = false

        let view = DraggableWebcamView(frame: CGRect(origin: .zero, size: frame.size))
        view.dragArea = area; view.onMoved = { [weak self] in self?.recordingFrame = $0 }; view.wantsLayer = true
        let cr = cornerRadius(for: shape, size: size, bounds: view.bounds)
        preview.frame = view.bounds; preview.masksToBounds = true; preview.cornerRadius = cr
        view.layer?.addSublayer(preview); w.contentView = view
        AppPresentation.presentFloatingPanel(w); session.startRunning()

        self.window = w; self.session = session; self.frameOutput = output; self.recordingFrame = frame; self.recordingCornerRadius = cr
        if canWait, await output.waitForFirstFrame(timeoutNanoseconds: 2_000_000_000) {
            view.displayIfNeeded(); w.displayIfNeeded(); await Task.yield(); view.displayIfNeeded(); w.displayIfNeeded()
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    func stop() {
        session?.stopRunning(); session = nil; frameOutput = nil; recordingFrame = nil; recordingCornerRadius = 0
        window?.orderOut(nil); window = nil
    }

    var windowNumber: Int? { window?.windowNumber }

    func recordingSnapshot() -> WebcamRecordingFrame? {
        guard let image = frameOutput?.latestFrame(), let recordingFrame else { return nil }
        return WebcamRecordingFrame(image: image, frame: recordingFrame, cornerRadius: recordingCornerRadius)
    }

    static func draggedWindowOrigin(mouseOnScreen: CGPoint, grabOffset: CGSize) -> CGPoint {
        CGPoint(x: mouseOnScreen.x - grabOffset.width, y: mouseOnScreen.y - grabOffset.height)
    }

    private func cornerRadius(for shape: Shape, size: Size, bounds: CGRect) -> CGFloat {
        guard size != .fullScreen else { return 0 }
        return switch shape {
        case .rectangle: 0
        case .roundedRectangle, .roundedSquare: min(bounds.width, bounds.height) * 0.12
        case .circle: min(bounds.width, bounds.height) / 2
        }
    }
}
