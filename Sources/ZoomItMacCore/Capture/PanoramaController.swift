import AppKit
@preconcurrency import ScreenCaptureKit

@MainActor private final class PanoramaBorderView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setStrokeColor(NSColor.systemBlue.cgColor); ctx.setLineWidth(4)
        ctx.stroke(bounds.insetBy(dx: 2, dy: 2))
    }
}

@MainActor private final class PanoramaProgressWindow: NSWindow {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func keyDown(with event: NSEvent) { event.keyCode == 53 ? onCancel?() : super.keyDown(with: event) }
}

@MainActor
final class PanoramaController {
    private let displayManager: DisplayManager
    private let permissionService: PermissionService
    private let settingsStore: SettingsStore
    private let fileAccess: FileAccessService
    private let permissionRelaunchCoordinator: PermissionRelaunchCoordinator?
    private let screenRecordingPermissionArbiter: PermissionFlowArbiter

    private(set) var isCapturing = false
    private var stopRequested = false
    private var captureCancelled = false
    private var isActive = false
    private var escapeGlobalMonitor: Any?
    private var escapeLocalMonitor: Any?
    private var onStateChange: ((Bool) -> Void)?
    var onWillShowSaveDialog: (() -> Void)?

    private var borderWindow: NSWindow?
    private var bannerWindow: NSWindow?
    private var completionWindow: NSWindow?
    private var progressWindow: NSWindow?
    private var progressIndicator: NSProgressIndicator?
    private var stitchTask: Task<PanoramaStitcher.Frame?, Never>?
    private var stitchCancelled = false
    private var captureDisplay: DisplayDescriptor?

    private let maxFrames = 400
    private var captureColorSpace: CGColorSpace?

    init(displayManager: DisplayManager, permissionService: PermissionService, settingsStore: SettingsStore,
         fileAccess: FileAccessService = FileAccessService(),
         permissionRelaunchCoordinator: PermissionRelaunchCoordinator? = nil,
         screenRecordingPermissionArbiter: PermissionFlowArbiter = PermissionFlowArbiter()) {
        self.displayManager = displayManager; self.permissionService = permissionService; self.settingsStore = settingsStore
        self.fileAccess = fileAccess
        self.permissionRelaunchCoordinator = permissionRelaunchCoordinator; self.screenRecordingPermissionArbiter = screenRecordingPermissionArbiter
    }

    func toggle(save: Bool, onStateChange: @escaping (Bool) -> Void) {
        if isCapturing { stopRequested = true; return }
        guard !isActive else { return }
        isActive = true; self.onStateChange = onStateChange
        guard ScreenRecordingPrompt.ensureGranted(permissionService, permissionRelaunchCoordinator: permissionRelaunchCoordinator, permissionArbiter: screenRecordingPermissionArbiter) else {
            isActive = false; return
        }
        guard let display = displayManager.activeDisplay() else { NSSound.beep(); isActive = false; return }
        selectRegion(on: display) { [weak self] rect in
            guard let self else { return }
            guard let rect else { self.isActive = false; return }
            self.beginCapture(display: display, region: rect, save: save)
        }
    }

    private func selectRegion(on display: DisplayDescriptor, completion: @escaping (CGRect?) -> Void) {
        Task { @MainActor in
            guard let (filter, cfg) = await makeRegionCapture(display: display, region: nil),
                  let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
                NSSound.beep(); completion(nil); return
            }
            let w = SnipWindow(contentRect: display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.backgroundColor = .clear; w.isOpaque = false; w.isReleasedWhenClosed = false
            let view = SnipSelectionView(frame: CGRect(origin: .zero, size: display.frame.size), image: image, borderColor: .systemBlue)
            var holder: NSWindow? = w, lease: CrosshairCursorLease?
            view.onComplete = { rect in holder?.orderOut(nil); holder = nil; lease?.invalidate(); lease = nil; completion(rect) }
            w.contentView = view; w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); w.makeFirstResponder(view)
            lease = CrosshairCursorLease(window: w, purpose: .panoramaSelection); lease?.activate()
        }
    }

    private func beginCapture(display: DisplayDescriptor, region: CGRect, save: Bool) {
        captureDisplay = display; showBorder(display: display, region: region)
        isCapturing = true; stopRequested = false; captureCancelled = false
        installEscapeMonitor(); onStateChange?(true)

        Task { @MainActor in
            defer { isCapturing = false; isActive = false; hideOverlays() }
            guard let (filter, cfg) = await makeRegionCapture(display: display, region: region) else {
                onStateChange?(false); NSSound.beep(); return
            }
            let streamingSession = PanoramaStitcher.StreamingSession()
            let dumpEnabled = ProcessInfo.processInfo.environment["ZOOMIT_PANORAMA_DUMP"] != nil
            var dumpedFrames: [PanoramaStitcher.Frame] = []
            var acceptedFrames = 0
            @MainActor func appendIfNew(_ f: PanoramaStitcher.Frame) async {
                if await streamingSession.append(f) {
                    acceptedFrames += 1
                    if dumpEnabled { dumpedFrames.append(f) }
                    updateBanner(captureText(frameCount: acceptedFrames))
                }
            }
            captureColorSpace = nil
            while !stopRequested && acceptedFrames < maxFrames {
                if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                    if captureColorSpace == nil { captureColorSpace = SharedGPUContext.preferredColorSpace(for: img) }
                    if let f = Self.makeFrame(from: img, colorSpace: captureColorSpace) { await appendIfNew(f) }
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            if captureCancelled {
                isCapturing = false; onStateChange?(false)
                showCompletion(message: AppLocalization.string("panorama.capture.cancelled", defaultValue: "Panorama cancelled"))
                return
            }
            if stopRequested && acceptedFrames < maxFrames,
               let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg),
               let f = Self.makeFrame(from: img, colorSpace: captureColorSpace) { await appendIfNew(f) }

            isCapturing = false; borderWindow?.orderOut(nil); borderWindow = nil; onStateChange?(false)
            updateBanner(AppLocalization.string("panorama.stitching.progress", defaultValue: "DoraZoom is stitching the panorama…"))
            if dumpEnabled { Self.dumpFramesIfRequested(dumpedFrames) }
            showCompletion(message: await finishCapture(session: streamingSession, frameCount: acceptedFrames, save: save))
        }
    }

    private static func dumpFramesIfRequested(_ frames: [PanoramaStitcher.Frame]) {
        guard let dir = ProcessInfo.processInfo.environment["ZOOMIT_PANORAMA_DUMP"], !frames.isEmpty else { return }
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        for (i, f) in frames.enumerated() {
            var data = Data("\(f.width) \(f.height)\n".utf8)
            data.append(contentsOf: f.pixels)
            try? data.write(to: base.appendingPathComponent(String(format: "frame_%04d.bin", i)))
        }
    }

    private func captureText(frameCount: Int) -> String {
        AppLocalization.format(
            frameCount == 1 ? "panorama.capture.instruction.one_frame" : "panorama.capture.instruction.many_frames",
            defaultValue: frameCount == 1
                ? "Panorama: scroll the content, then press the shortcut again to finish — %d frame"
                : "Panorama: scroll the content, then press the shortcut again to finish — %d frames",
            frameCount
        )
    }

    private func finishCapture(session: PanoramaStitcher.StreamingSession, frameCount: Int, save: Bool) async -> String {
        guard frameCount > 0 else {
            return AppLocalization.string("panorama.capture.cancelled_empty", defaultValue: "Panorama cancelled — nothing was captured")
        }
        bannerWindow?.orderOut(nil); bannerWindow = nil; stitchCancelled = false
        showStitchingProgress { [weak self] in self?.stitchCancelled = true; self?.stitchTask?.cancel() }
        let onProgress: @Sendable (Int) -> Void = { [weak self] pct in
            Task { @MainActor in self?.progressIndicator?.doubleValue = Double(max(0, min(100, pct))) }
        }
        let task = Task.detached(priority: .userInitiated) { await session.finish(progress: onProgress) { Task.isCancelled } }
        stitchTask = task
        let stitched = await task.value
        stitchTask = nil
        progressWindow?.orderOut(nil); progressWindow = nil; progressIndicator = nil
        if stitchCancelled { return AppLocalization.string("panorama.stitching.cancelled", defaultValue: "Panorama stitching cancelled") }
        guard let stitched, let cgImage = Self.makeCGImage(from: stitched, colorSpace: captureColorSpace) else {
            NSSound.beep()
            return AppLocalization.string("panorama.stitching.failed", defaultValue: "The panorama could not be stitched")
        }
        if save {
            ImageExporter.saveImage(cgImage, settings: settingsStore.load(), fileAccess: fileAccess) { [weak self] in self?.onWillShowSaveDialog?() }
            return AppLocalization.string("panorama.output.ready_to_save", defaultValue: "Panorama ready to save")
        }
        ImageExporter.copyToPasteboard(cgImage)
        return AppLocalization.string("panorama.output.copied_to_clipboard", defaultValue: "Panorama copied to the clipboard")
    }

    private func makeRegionCapture(display: DisplayDescriptor, region: CGRect?) async -> (SCContentFilter, SCStreamConfiguration)? {
        guard let content = try? await DisplayCaptureEngine.shared.shareableContent(excludingDesktopWindows: false),
              let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else { return nil }
        let cfg = SCStreamConfiguration(), s = display.scaleFactor
        if let region { cfg.sourceRect = region; cfg.width = Int(region.width * s); cfg.height = Int(region.height * s) }
        else { cfg.width = Int(display.frame.width * s); cfg.height = Int(display.frame.height * s) }
        cfg.showsCursor = false
        return (SCContentFilter(display: scDisplay, excludingWindows: []), cfg)
    }

    private func showBorder(display: DisplayDescriptor, region: CGRect) {
        let w = makeOverlayWindow(frame: display.frame, ignoresMouse: true)
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let container = Flipped(frame: CGRect(origin: .zero, size: display.frame.size))
        container.addSubview(PanoramaBorderView(frame: region))
        w.contentView = container; w.orderFrontRegardless(); borderWindow = w
        updateBanner(captureText(frameCount: 0))
    }

    private func updateBanner(_ text: String) {
        guard let display = captureDisplay else { return }
        let w = bannerWindow ?? makeOverlayWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 36), ignoresMouse: true)
        let v = makeHUDContent(text: text); w.contentView = v
        let sz = v.frame.size
        w.setFrame(CGRect(x: display.frame.minX + (display.frame.width - sz.width) / 2, y: display.frame.maxY - sz.height - 60, width: sz.width, height: sz.height), display: true)
        w.orderFrontRegardless(); bannerWindow = w
    }

    private func showCompletion(message: String) {
        guard let display = captureDisplay else { return }
        let w = makeOverlayWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 36), ignoresMouse: true)
        let v = makeHUDContent(text: message); w.contentView = v
        let sz = v.frame.size
        w.setFrame(CGRect(x: display.frame.minX + (display.frame.width - sz.width) / 2, y: display.frame.maxY - sz.height - 60, width: sz.width, height: sz.height), display: true)
        w.orderFrontRegardless(); completionWindow?.orderOut(nil); completionWindow = w
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self.completionWindow === w { w.orderOut(nil); self.completionWindow = nil }
        }
    }

    private func showStitchingProgress(onCancel: @escaping () -> Void) {
        guard let display = captureDisplay else { return }
        let w = PanoramaProgressWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 64), styleMask: [.borderless], backing: .buffered, defer: false)
        w.onCancel = onCancel; configureOverlay(w, ignoresMouse: false)
        let label = NSTextField(labelWithString: AppLocalization.string("panorama.stitching.progress", defaultValue: "DoraZoom is stitching the panorama…"))
        label.font = .systemFont(ofSize: 14, weight: .medium); label.textColor = .white; label.sizeToFit()
        let bar = NSProgressIndicator(); bar.style = .bar; bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = 100
        let cw: CGFloat = 280, pad: CGFloat = 16, h = pad * 2 + label.frame.height + 26
        let box = NSView(frame: CGRect(x: 0, y: 0, width: cw + pad * 2, height: h))
        box.wantsLayer = true; box.layer?.backgroundColor = NSColor(white: 0, alpha: 0.78).cgColor; box.layer?.cornerRadius = 10
        bar.frame = CGRect(x: pad, y: pad, width: cw, height: 14); label.frame = CGRect(x: pad, y: pad + 26, width: cw, height: label.frame.height)
        box.addSubview(bar); box.addSubview(label); w.contentView = box
        w.setFrame(CGRect(x: display.frame.minX + (display.frame.width - box.frame.width) / 2, y: display.frame.minY + (display.frame.height - h) / 2, width: box.frame.width, height: h), display: true)
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        progressIndicator = bar; progressWindow = w
    }

    private func makeOverlayWindow(frame: CGRect, ignoresMouse: Bool) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        configureOverlay(w, ignoresMouse: ignoresMouse); return w
    }

    private func configureOverlay(_ w: NSWindow, ignoresMouse: Bool) {
        w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        w.isOpaque = false; w.backgroundColor = .clear; w.ignoresMouseEvents = ignoresMouse; w.sharingType = .none
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]; w.isReleasedWhenClosed = false
    }

    private func makeHUDContent(text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium); label.textColor = .white; label.sizeToFit()
        let pad: CGFloat = 12, box = NSView(frame: CGRect(x: 0, y: 0, width: label.frame.width + pad * 2, height: label.frame.height + pad))
        box.wantsLayer = true; box.layer?.backgroundColor = NSColor(white: 0, alpha: 0.7).cgColor; box.layer?.cornerRadius = 8
        label.frame = CGRect(x: pad, y: pad / 2, width: label.frame.width, height: label.frame.height)
        box.addSubview(label); return box
    }

    private func hideOverlays() {
        removeEscapeMonitor()
        [borderWindow, bannerWindow, progressWindow].forEach { $0?.orderOut(nil) }
        borderWindow = nil; bannerWindow = nil; progressWindow = nil; progressIndicator = nil
        stitchTask?.cancel(); stitchTask = nil
    }

    static func shouldCancelOnEscape(isCapturing: Bool, alreadyCancelled: Bool) -> Bool { isCapturing && !alreadyCancelled }

    private func cancelCapture() {
        guard Self.shouldCancelOnEscape(isCapturing: isCapturing, alreadyCancelled: captureCancelled) else { return }
        captureCancelled = true; stopRequested = true
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
            guard ev.keyCode == 53 else { return }; Task { @MainActor in self?.cancelCapture() }
        }
        escapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
            guard ev.keyCode == 53 else { return ev }; Task { @MainActor in self?.cancelCapture() }; return nil
        }
    }

    private func removeEscapeMonitor() {
        if let m = escapeGlobalMonitor { NSEvent.removeMonitor(m); escapeGlobalMonitor = nil }
        if let m = escapeLocalMonitor { NSEvent.removeMonitor(m); escapeLocalMonitor = nil }
    }

    static func makeFrame(from image: CGImage, colorSpace: CGColorSpace? = nil) -> PanoramaStitcher.Frame? {
        let w = image.width, h = image.height; guard w > 0, h > 0 else { return nil }
        let space = colorSpace ?? SharedGPUContext.preferredColorSpace(for: image)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        return ok ? PanoramaStitcher.Frame(width: w, height: h, pixels: px) : nil
    }

    static func makeCGImage(from frame: PanoramaStitcher.Frame, colorSpace: CGColorSpace? = nil) -> CGImage? {
        guard frame.width > 0, frame.height > 0, let provider = CGDataProvider(data: Data(frame.pixels) as CFData) else { return nil }
        let space = colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
