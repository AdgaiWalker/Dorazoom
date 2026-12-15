import AppKit

/// Centralized window presentation, app activation, and system-beep gateway.
///
/// When running under XCTest (or when `DORAZOOM_SILENT_TESTS=1` is set),
/// windows are ordered invisibly (`alphaValue = 0`, `orderBack(nil)`),
/// `NSApp.activate` is suppressed, and `NSSound.beep()` is silenced so
/// automated tests never steal foreground focus, flash overlays, intercept
/// clicks, or interrupt audio/screen recordings on the user's desktop.
public enum AppPresentation {
    public static var isSilentTestMode: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["DORAZOOM_SILENT_TESTS"] == "1" { return true }
        if env["XCTestConfigurationFilePath"] != nil { return true }
        return NSClassFromString("XCTestCase") != nil
    }

    @MainActor
    public static func activateAppIfInteractive() {
        guard !isSilentTestMode else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    public static func presentWindow(
        _ window: NSWindow,
        activate: Bool = true,
        makeKey: Bool = false,
        firstResponder: NSResponder? = nil
    ) {
        if isSilentTestMode {
            window.alphaValue = 0
            window.orderBack(nil)
            if let firstResponder {
                window.makeFirstResponder(firstResponder)
            }
            return
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        if makeKey {
            window.makeKey()
        }
        if let firstResponder {
            window.makeFirstResponder(firstResponder)
        }
    }

    @MainActor
    public static func presentWindowWithFade(
        _ window: NSWindow,
        activate: Bool = true,
        shouldFade: Bool,
        duration: TimeInterval = 0.16,
        timingFunction: CAMediaTimingFunction? = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    ) {
        if isSilentTestMode {
            window.alphaValue = 0
            window.orderBack(nil)
            return
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
        if shouldFade {
            window.alphaValue = 0
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = timingFunction
                window.animator().alphaValue = 1
            }
        } else {
            window.alphaValue = 1
            window.makeKeyAndOrderFront(nil)
        }
    }

    @MainActor
    public static func presentFloatingPanel(
        _ window: NSWindow,
        shouldFade: Bool = false,
        duration: TimeInterval = 0.14,
        timingFunction: CAMediaTimingFunction? = CAMediaTimingFunction(name: .easeOut)
    ) {
        if isSilentTestMode {
            window.alphaValue = 0
            window.orderBack(nil)
            return
        }
        if shouldFade {
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = timingFunction
                window.animator().alphaValue = 1
            }
        } else {
            window.alphaValue = 1
            window.orderFrontRegardless()
        }
    }

    @MainActor
    public static func orderFrontFontPanel(from sender: Any?, in window: NSWindow) {
        window.makeFirstResponder(window)
        guard !isSilentTestMode else { return }
        NSFontManager.shared.orderFrontFontPanel(sender)
    }

    public static func beep() {
        guard !isSilentTestMode else { return }
        NSSound.beep()
    }
}
