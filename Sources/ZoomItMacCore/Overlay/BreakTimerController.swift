import AppKit

private final class BreakTimerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum BreakTimerError: LocalizedError {
    case noDisplay
    case backgroundImageUnavailable(String)
    var errorDescription: String? {
        switch self {
        case .noDisplay: AppLocalization.string("break.error.no_display", defaultValue: "The active display could not be found.")
        case .backgroundImageUnavailable(let path):
            AppLocalization.format("break.error.background_image_unavailable", defaultValue: "The break timer background image could not be loaded: %@", path)
        }
    }
}

enum BreakTimerLayout {
    nonisolated static func timerText(for seconds: Int) -> String {
        seconds > 0 ? String(format: "%2d:%02d", seconds / 60, seconds % 60) : "0:00"
    }

    nonisolated static func expiredText(for seconds: Int) -> String {
        let elapsed = max(0, -seconds); return String(format: "(-%2d:%02d)", elapsed / 60, elapsed % 60)
    }

    nonisolated static func timerOrigin(textSize: CGSize, expiredSize: CGSize, bounds: CGRect, position: Int) -> CGPoint {
        let p = min(max(position, 0), 8), row = p / 3, col = p % 3
        let totalH = textSize.height + (expiredSize.height > 0 ? expiredSize.height + 10 : 0)
        let x: CGFloat = col == 0 ? 50 : (col == 1 ? (bounds.width - textSize.width) / 2 : bounds.width - textSize.width - 50)
        let y: CGFloat = row == 0 ? 50 : (row == 1 ? (bounds.height - textSize.height) / 2 : bounds.height - totalH - 50)
        return CGPoint(x: x, y: y)
    }

    @MainActor
    static func drawBackground(_ image: NSImage, in rect: CGRect, fraction: CGFloat) {
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
    }
}

@MainActor
final class BreakTimerController {
    private let displayManager: DisplayManager
    private let captureService: ScreenCaptureService
    private let settingsStore: SettingsStore
    private var window: NSWindow?
    private weak var timerView: BreakTimerView?
    private var onFinished: (() -> Void)?
    private let idleSleepAssertion = IdleSleepAssertion()

    init(displayManager: DisplayManager, captureService: ScreenCaptureService, settingsStore: SettingsStore) {
        self.displayManager = displayManager; self.captureService = captureService; self.settingsStore = settingsStore
    }

    var isActive: Bool { window != nil }

    func begin(settings: AppSettings, onFinished: @escaping () -> Void) async throws {
        close(notify: false)
        guard let display = displayManager.activeDisplay() else { throw BreakTimerError.noDisplay }
        let bg = try await makeBackgroundImage(settings: settings, display: display)
        let w = BreakTimerWindow(contentRect: display.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.backgroundColor = .clear; w.isOpaque = false
        w.alphaValue = CGFloat(min(max(settings.breakOpacity, 10), 100)) / 100
        w.acceptsMouseMovedEvents = true; w.isReleasedWhenClosed = false; w.sharingType = .readOnly

        let view = BreakTimerView(frame: CGRect(origin: .zero, size: display.frame.size), settings: settings, backgroundImage: bg,
                                  onSettingsChanged: { [weak self] in self?.persistRuntimeSettings($0) },
                                  onClose: { [weak self] in self?.close() })
        w.contentView = view; w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); w.makeKey(); w.makeFirstResponder(view)
        window = w; timerView = view; self.onFinished = onFinished
        idleSleepAssertion.begin(reason: "DoraZoom break timer")
        view.start()
    }

    func close() { close(notify: true) }

    private func close(notify: Bool) {
        timerView?.prepareForClose(); idleSleepAssertion.end()
        guard let window else { return }
        window.orderOut(nil); self.window = nil; timerView = nil
        let cb = onFinished; onFinished = nil
        DispatchQueue.main.async { window.close() }
        if notify { cb?() }
    }

    private func makeBackgroundImage(settings: AppSettings, display: DisplayDescriptor) async throws -> NSImage? {
        switch settings.breakBackgroundMode {
        case 1:
            let img = NSImage(cgImage: try await captureService.captureDisplay(display).image, size: display.frame.size)
            img.isTemplate = false; return img
        case 2:
            guard !settings.breakBackgroundFile.isEmpty, let img = NSImage(contentsOfFile: settings.breakBackgroundFile) else {
                throw BreakTimerError.backgroundImageUnavailable(settings.breakBackgroundFile)
            }
            img.isTemplate = false; return img
        default: return nil
        }
    }

    private func persistRuntimeSettings(_ updated: AppSettings) {
        var s = settingsStore.load()
        s.breakTextColorRGB = updated.breakTextColorRGB; s.breakBackgroundColorRGB = updated.breakBackgroundColorRGB
        settingsStore.save(s)
    }
}

@MainActor
private final class BreakTimerView: NSView {
    private var settings: AppSettings
    private let backgroundImage: NSImage?
    private let onSettingsChanged: (AppSettings) -> Void
    private let onClose: () -> Void
    private var timer: Timer?
    private var remainingSeconds: Int
    private var playedSoundAtZero = false

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    init(frame: NSRect, settings: AppSettings, backgroundImage: NSImage?,
         onSettingsChanged: @escaping (AppSettings) -> Void, onClose: @escaping () -> Void) {
        self.settings = settings; self.backgroundImage = backgroundImage
        self.onSettingsChanged = onSettingsChanged; self.onClose = onClose
        self.remainingSeconds = max(1, min(settings.breakDurationMinutes, 99)) * 60
        super.init(frame: frame); wantsLayer = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common); timer = t; needsDisplay = true
    }

    func prepareForClose() { timer?.invalidate(); timer = nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor(rgb: settings.breakBackgroundColorRGB).setFill(); bounds.fill()
        if let bg = backgroundImage {
            if settings.breakBackgroundMode == 1 { BreakTimerLayout.drawBackground(bg, in: bounds, fraction: 0.31) }
            else if settings.breakBackgroundStretch { BreakTimerLayout.drawBackground(bg, in: bounds, fraction: 1) }
            else {
                let sz = bg.size
                BreakTimerLayout.drawBackground(bg, in: CGRect(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height), fraction: 1)
            }
        }
        let color = NSColor(rgb: settings.breakTextColorRGB)
        let main = NSAttributedString(string: BreakTimerLayout.timerText(for: remainingSeconds),
                                      attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: max(24, bounds.height / 5), weight: .regular), .foregroundColor: color])
        let exp: NSAttributedString? = (settings.breakShowExpiredTime && remainingSeconds < 0)
            ? NSAttributedString(string: BreakTimerLayout.expiredText(for: remainingSeconds),
                                 attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: max(18, bounds.height / 8), weight: .regular), .foregroundColor: color])
            : nil
        let mainSz = main.size(), expSz = exp?.size() ?? .zero
        let origin = BreakTimerLayout.timerOrigin(textSize: mainSz, expiredSize: expSz, bounds: bounds, position: settings.breakTimerPosition)
        main.draw(at: origin)
        exp?.draw(at: CGPoint(x: origin.x + (mainSz.width - expSz.width) / 2, y: origin.y + mainSz.height + 10))
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: onClose(); return
        case 126: adjustByMinutes(1); return
        case 125: adjustByMinutes(-1); return
        case 124: adjustBySeconds(10); return
        case 123: adjustBySeconds(-10); return
        default: break
        }
        guard let ch = event.charactersIgnoringModifiers?.uppercased().first else { return }
        if event.modifierFlags.contains(.control), ch == "W" || ch == "K" {
            settings.breakBackgroundColorRGB = ch == "K" ? 0x000000 : 0xFFFFFF
            onSettingsChanged(settings); needsDisplay = true; return
        }
        let colors: [Character: UInt32] = ["R": 0xFF0000, "G": 0x00FF00, "B": 0x0000FF, "Y": 0xFFFF00, "O": 0xFFA500, "P": 0xFF69B4, "W": 0xFFFFFF, "K": 0x000000]
        if let rgb = colors[ch] { settings.breakTextColorRGB = rgb; onSettingsChanged(settings); needsDisplay = true }
    }

    override func rightMouseDown(with event: NSEvent) { onClose() }

    override func scrollWheel(with event: NSEvent) {
        let d = event.scrollingDeltaY == 0 ? event.deltaY : event.scrollingDeltaY
        if d > 0 { adjustByMinutes(1) } else if d < 0 { adjustByMinutes(-1) }
    }

    private func tick() {
        remainingSeconds -= 1
        if remainingSeconds == 0, settings.breakPlaySound, !playedSoundAtZero {
            playedSoundAtZero = true
            if !settings.breakSoundFile.isEmpty { NSSound(contentsOfFile: settings.breakSoundFile, byReference: true)?.play() }
            else { NSSound.beep() }
        }
        needsDisplay = true
    }

    private func adjustByMinutes(_ delta: Int) {
        guard remainingSeconds > 0 || delta > 0 else { return }
        if remainingSeconds < 0 { remainingSeconds = 0 }
        var d = delta
        if remainingSeconds % 60 != 0 { remainingSeconds += 60 - (remainingSeconds % 60); d -= 1 }
        remainingSeconds = max(0, remainingSeconds + d * 60)
        playedSoundAtZero = remainingSeconds != 0 && playedSoundAtZero; needsDisplay = true
    }

    private func adjustBySeconds(_ delta: Int) {
        guard remainingSeconds > 0 || delta > 0 else { return }
        if remainingSeconds < 0 { remainingSeconds = 0 }
        remainingSeconds = max(0, remainingSeconds + delta); remainingSeconds -= remainingSeconds % 10
        playedSoundAtZero = remainingSeconds != 0 && playedSoundAtZero; needsDisplay = true
    }
}

private extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(calibratedRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
