import AppKit
import CoreGraphics
import CoreText

@MainActor
final class RecordingInputOverlayController {
    private var options = RecordingInputOverlayOptions(showClicks: false, showShortcuts: false)
    private var timeline = RecordingInputOverlayTimeline()
    private var globalMonitor: Any?
    private var recordingArea: CGRect = .zero
    var onPresentationStarted: (() -> Void)?

    func start(settings: AppSettings, recordingArea: CGRect) {
        stop()
        options = RecordingInputOverlayOptions(showClicks: settings.recordMouseClicks, showShortcuts: settings.recordShortcutKeys)
        self.recordingArea = recordingArea
        var mask: NSEvent.EventTypeMask = []
        if options.showClicks { mask.formUnion([.leftMouseDown, .rightMouseDown, .otherMouseDown]) }
        if options.showShortcuts { mask.insert(.keyDown) }
        guard !mask.isEmpty, CGPreflightListenEventAccess() else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] ev in Task { @MainActor in self?.accept(ev) } }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil; timeline = RecordingInputOverlayTimeline(); onPresentationStarted = nil
    }

    func hasActivePresentation(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        !timeline.activePresentations(at: uptime).isEmpty
    }

    func compositeIfActive(over image: CGImage, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CGImage? {
        let p = timeline.activePresentations(at: uptime)
        return p.isEmpty ? nil : RecordingInputOverlayRenderer.render(presentations: p, over: image, recordingArea: recordingArea)
    }

    private func accept(_ event: NSEvent) {
        guard let input = inputEvent(from: event), timeline.accept(input, options: options) else { return }
        onPresentationStarted?()
    }

    private func inputEvent(from event: NSEvent) -> RecordingInputEvent? {
        let auth = CGPreflightListenEventAccess(), t = event.timestamp
        switch event.type {
        case .leftMouseDown: return .click(point: NSEvent.mouseLocation, button: .primary, uptime: t, isAuthorized: auth)
        case .rightMouseDown: return .click(point: NSEvent.mouseLocation, button: .secondary, uptime: t, isAuthorized: auth)
        case .otherMouseDown: return .click(point: NSEvent.mouseLocation, button: .other, uptime: t, isAuthorized: auth)
        case .keyDown:
            guard let key = recordingKey(for: event) else { return nil }
            var mods: RecordingInputModifiers = []
            if event.modifierFlags.contains(.control) { mods.insert(.control) }
            if event.modifierFlags.contains(.option) { mods.insert(.option) }
            if event.modifierFlags.contains(.shift) { mods.insert(.shift) }
            if event.modifierFlags.contains(.command) { mods.insert(.command) }
            return .keyDown(key: key, modifiers: mods, uptime: t, isAuthorized: auth)
        default: return nil
        }
    }

    private func recordingKey(for event: NSEvent) -> RecordingInputKey? {
        let specials: [UInt16: RecordingSpecialKey] = [36: .enter, 48: .tab, 51: .delete, 53: .escape, 123: .leftArrow, 124: .rightArrow, 125: .downArrow, 126: .upArrow]
        if let s = specials[event.keyCode] { return .special(s) }
        guard let ch = event.charactersIgnoringModifiers?.first, !ch.isWhitespace && !ch.isNewline else { return nil }
        return .character(String(ch).uppercased())
    }
}

enum RecordingInputOverlayRenderer {
    static func render(presentations: [RecordingInputOverlayPresentation], over image: CGImage, recordingArea: CGRect) -> CGImage {
        let w = image.width, h = image.height
        guard recordingArea.width > 0, recordingArea.height > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return image }
        ctx.interpolationQuality = .high; ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = CGFloat(w) / recordingArea.width, sy = CGFloat(h) / recordingArea.height, s = min(sx, sy)

        for p in presentations {
            switch p {
            case .clickHighlight(let pt, _):
                guard recordingArea.contains(pt) else { continue }
                let c = CGPoint(x: (pt.x - recordingArea.minX) * sx, y: (pt.y - recordingArea.minY) * sy), r = max(14, 18 * s)
                let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.22).cgColor); ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.95).cgColor); ctx.setLineWidth(max(3, 3 * s)); ctx.strokeEllipse(in: rect.insetBy(dx: 2, dy: 2))
            case .shortcut(let label, _):
                let fs = max(18, 22 * s), font = CTFontCreateWithName(".AppleSystemUIFont" as CFString, fs, nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                    kCTFontAttributeName as NSAttributedString.Key: font, kCTForegroundColorAttributeName as NSAttributedString.Key: NSColor.white.cgColor
                ]))
                let tw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), pad = 18 * s, ch = 44 * s, cw = tw + pad * 2
                let rect = CGRect(x: (CGFloat(w) - cw) / 2, y: 24 * s, width: cw, height: ch)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: ch / 2, cornerHeight: ch / 2, transform: nil))
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.78).cgColor); ctx.fillPath()
                ctx.textPosition = CGPoint(x: rect.minX + pad, y: rect.midY - fs * 0.36); CTLineDraw(line, ctx)
            }
        }
        return ctx.makeImage() ?? image
    }
}
