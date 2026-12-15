import AppKit

/// Temporarily hides DoraZoom's normal-level background windows (e.g. Settings)
/// before a fullscreen capture/zoom overlay calls `NSApp.activate(ignoringOtherApps: true)`
/// so macOS never raises Settings on top of the user's workspace, then quietly
/// re-stacks them behind the previously frontmost app on dismissal.
@MainActor
final class BackgroundWindowStasher {
    private var previousFrontmostApp: NSRunningApplication?
    private var stashedWindows: [NSWindow] = []
    private var suppressFrontmostAppRestore = false

    func stashIfInactive(excluding overlay: NSWindow) {
        suppressFrontmostAppRestore = false
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            previousFrontmostApp = nil
            stashedWindows = []
            return
        }
        previousFrontmostApp = front
        let background = NSApp.windows.filter { $0 !== overlay && $0.isVisible && $0.level == .normal }
        stashedWindows = background
        for win in background { win.orderOut(nil) }
    }

    func suppressAppRestore() {
        suppressFrontmostAppRestore = true
    }

    func restore() {
        let windows = stashedWindows
        stashedWindows = []
        let prevApp = previousFrontmostApp
        previousFrontmostApp = nil
        let suppress = suppressFrontmostAppRestore
        suppressFrontmostAppRestore = false
        for win in windows { win.orderBack(nil) }
        if !suppress {
            prevApp?.activate()
        }
    }
}
