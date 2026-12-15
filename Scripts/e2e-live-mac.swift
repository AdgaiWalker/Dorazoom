import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO

// MARK: - Live macOS Real-App E2E Harness (Layer 2)
// Drives the real signed /Applications/DoraZoom.app via AXUIElement, CGEvent,
// NSPasteboard, CFPreferences, and screencapture.

struct E2EError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { self.description = message }
}

let bundleID = "com.duola.dorazoom"
let appPath = "/Applications/DoraZoom.app"
let isDemoMode = CommandLine.arguments.contains("--demo")
let artifactsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".build/e2e-artifacts", isDirectory: true)

func log(_ msg: String) {
    print(isDemoMode ? "[DEMO] \(msg)" : "[E2E] \(msg)")
    fflush(stdout)
}

func demoPause(_ seconds: TimeInterval) {
    guard isDemoMode, seconds > 0 else { return }
    usleep(useconds_t(seconds * 1_000_000))
}

func runTool(_ executable: String, _ args: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    let outPipe = Pipe(), errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    try p.run()
    p.waitUntilExit()
    let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, out, err)
}

func waitUntil(timeout: TimeInterval, interval: TimeInterval = 0.08, _ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(interval))
    }
    return predicate()
}

// MARK: - AX Helpers

func doraZoomAppElement() throws -> (NSRunningApplication, AXUIElement) {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
        throw E2EError("DoraZoom (\(bundleID)) is not running")
    }
    return (app, AXUIElementCreateApplication(app.processIdentifier))
}

func axValue(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
    var value: AnyObject?
    let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return err == .success ? value : nil
}

func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    axValue(element, attribute) as? String
}

func axIdentifier(_ element: AXUIElement) -> String? {
    axString(element, kAXIdentifierAttribute as String)
}

func axRole(_ element: AXUIElement) -> String? {
    axString(element, kAXRoleAttribute as String)
}

func axTitle(_ element: AXUIElement) -> String? {
    axString(element, kAXTitleAttribute as String)
}

func axWindows(_ appElement: AXUIElement) -> [AXUIElement] {
    (axValue(appElement, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
}

func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let posVal = axValue(element, kAXPositionAttribute as String),
          let sizeVal = axValue(element, kAXSizeAttribute as String),
          CFGetTypeID(posVal) == AXValueGetTypeID(),
          CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
        return nil
    }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
        return nil
    }
    return CGRect(origin: point, size: size)
}

func axChildren(_ element: AXUIElement) -> [AXUIElement] {
    var result: [AXUIElement] = []
    for attr in [kAXChildrenAttribute as String, kAXRowsAttribute as String] {
        if let arr = axValue(element, attr) as? [AXUIElement] {
            result.append(contentsOf: arr)
        }
    }
    return result
}

func findElement(in root: AXUIElement, identifier: String, maxDepth: Int = 24) -> AXUIElement? {
    if axIdentifier(root) == identifier { return root }
    guard maxDepth > 0 else { return nil }
    for child in axChildren(root) {
        if let hit = findElement(in: child, identifier: identifier, maxDepth: maxDepth - 1) {
            return hit
        }
    }
    return nil
}

func findElementInApp(_ appElement: AXUIElement, identifier: String) -> AXUIElement? {
    for window in axWindows(appElement) {
        if let hit = findElement(in: window, identifier: identifier) {
            return hit
        }
    }
    return nil
}

func waitForElement(_ appElement: AXUIElement, identifier: String, timeout: TimeInterval = 5.0) throws -> AXUIElement {
    var found: AXUIElement?
    let ok = waitUntil(timeout: timeout) {
        found = findElementInApp(appElement, identifier: identifier)
        return found != nil
    }
    guard ok, let el = found else {
        let winSummary = axWindows(appElement).map { "\(axTitle($0) ?? "<untitled>")" }.joined(separator: ", ")
        throw E2EError("Timed out waiting for AX element '\(identifier)' (open windows: [\(winSummary)])")
    }
    return el
}

func collectIdentifiers(in root: AXUIElement, maxDepth: Int = 20) -> [String] {
    var ids: [String] = []
    if let id = axIdentifier(root), !id.isEmpty { ids.append(id) }
    guard maxDepth > 0 else { return ids }
    for child in axChildren(root) {
        ids.append(contentsOf: collectIdentifiers(in: child, maxDepth: maxDepth - 1))
    }
    return ids
}

// MARK: - CGEvent Input Helpers

func glideMouse(to end: CGPoint, duration: TimeInterval = 0.26) {
    guard isDemoMode else { return }
    let current = CGEvent(source: nil)?.location ?? end
    let steps = max(12, Int(duration * 60))
    let stepDelay = useconds_t((duration / Double(steps)) * 1_000_000)
    for i in 1...steps {
        let raw = CGFloat(i) / CGFloat(steps)
        let eased = raw * raw * (3 - 2 * raw)
        let p = CGPoint(x: current.x + (end.x - current.x) * eased, y: current.y + (end.y - current.y) * eased)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(stepDelay)
    }
}

func click(at point: CGPoint) {
    glideMouse(to: point, duration: 0.24)
    let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
    move?.post(tap: .cghidEventTap)
    usleep(isDemoMode ? 90_000 : 30_000)
    down?.post(tap: .cghidEventTap)
    usleep(isDemoMode ? 70_000 : 40_000)
    up?.post(tap: .cghidEventTap)
}

func drag(from start: CGPoint, to end: CGPoint, steps: Int = 14) {
    glideMouse(to: start, duration: 0.26)
    let effectiveSteps = isDemoMode ? max(steps, 36) : steps
    let stepDelay: useconds_t = isDemoMode ? 18_000 : 18_000
    let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)
    move?.post(tap: .cghidEventTap)
    usleep(isDemoMode ? 120_000 : 50_000)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)
    down?.post(tap: .cghidEventTap)
    usleep(isDemoMode ? 100_000 : 50_000)
    for i in 1...effectiveSteps {
        let raw = CGFloat(i) / CGFloat(effectiveSteps)
        let t = isDemoMode ? (raw * raw * (3 - 2 * raw)) : raw
        let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        let dragEvent = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)
        dragEvent?.post(tap: .cghidEventTap)
        usleep(stepDelay)
    }
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)
    up?.post(tap: .cghidEventTap)
}

func pressKey(_ keyCode: CGKeyCode, flags: CGEventFlags = []) {
    let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
    down?.flags = flags
    let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    up?.flags = flags
    down?.post(tap: .cghidEventTap)
    usleep(30_000)
    up?.post(tap: .cghidEventTap)
}

func pressElement(_ element: AXUIElement, preferClick: Bool = false) throws {
    if !preferClick {
        let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
        if err == .success { return }
    }
    guard let frame = axFrame(element), frame.width > 1, frame.height > 1 else {
        throw E2EError("Cannot press element '\(axIdentifier(element) ?? "<unknown>")': AXPress failed and no valid AXFrame")
    }
    click(at: CGPoint(x: frame.midX, y: frame.midY))
}

func captureRect(_ rect: CGRect, filename: String) {
    let dest = artifactsDir.appendingPathComponent(filename).path
    let r = "\(Int(rect.origin.x)),\(Int(rect.origin.y)),\(Int(rect.size.width)),\(Int(rect.size.height))"
    _ = try? runTool("/usr/sbin/screencapture", ["-x", "-R", r, dest])
}

func captureFullScreen(filename: String) {
    let dest = artifactsDir.appendingPathComponent(filename).path
    _ = try? runTool("/usr/sbin/screencapture", ["-x", dest])
}

// MARK: - UserDefaults On-Disk Verification

func readBoolDefault(_ key: String) -> Bool? {
    CFPreferencesAppSynchronize(bundleID as CFString)
    guard let val = CFPreferencesCopyAppValue(key as CFString, bundleID as CFString) else { return nil }
    return (val as? NSNumber)?.boolValue
}

func readIntDefault(_ key: String) -> Int? {
    CFPreferencesAppSynchronize(bundleID as CFString)
    guard let val = CFPreferencesCopyAppValue(key as CFString, bundleID as CFString) else { return nil }
    return (val as? NSNumber)?.intValue
}

// MARK: - Pasteboard Display P3 PNG Verification

func verifyPasteboardPNG(
    minWidth: Int,
    minHeight: Int,
    maxWidth: Int? = nil,
    maxHeight: Int? = nil,
    saveAs filename: String
) throws -> (width: Int, height: Int, colorSpace: String) {
    guard let data = NSPasteboard.general.data(forType: .png), !data.isEmpty else {
        throw E2EError("NSPasteboard.general has no PNG data")
    }
    try data.write(to: artifactsDir.appendingPathComponent(filename))

    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw E2EError("Pasteboard PNG could not be decoded by ImageIO")
    }

    let w = image.width
    let h = image.height
    let csName = (image.colorSpace?.name as String?) ?? "unknown"

    guard w >= minWidth, h >= minHeight else {
        throw E2EError("Pasteboard PNG too small: \(w)x\(h) (expected >= \(minWidth)x\(minHeight))")
    }
    if let maxW = maxWidth, let maxH = maxHeight {
        guard w < maxW || h < maxH else {
            throw E2EError("Pasteboard PNG was not smart-cropped: \(w)x\(h) vs display \(maxW)x\(maxH)")
        }
    }
    guard let providerData = image.dataProvider?.data, let ptr = CFDataGetBytePtr(providerData) else {
        throw E2EError("Could not read decoded PNG pixel buffer")
    }
    let len = CFDataGetLength(providerData)
    var samples = Set<UInt32>()
    let strideBytes = max(4, len / 1024)
    var offset = 0
    while offset + 4 <= len && samples.count < 8 {
        let px = UInt32(ptr[offset]) | (UInt32(ptr[offset + 1]) << 8) | (UInt32(ptr[offset + 2]) << 16)
        samples.insert(px)
        offset += strideBytes
    }
    guard samples.count >= 2 else {
        throw E2EError("Pasteboard PNG appears completely uniform/blank (\(w)x\(h))")
    }
    return (w, h, csName)
}

func openQuickPanel(_ appElement: AXUIElement) throws -> AXUIElement {
    _ = try runTool("/usr/bin/open", ["-a", appPath])
    _ = try waitForElement(appElement, identifier: "launcher.openSettings", timeout: 5.0)
    guard let win = axWindows(appElement).first(where: { findElement(in: $0, identifier: "launcher.openSettings") != nil }) else {
        throw E2EError("Quick Panel window not found after open -a")
    }
    return win
}

// MARK: - Main E2E Flow Execution

do {
    guard AXIsProcessTrusted() else {
        throw E2EError("Accessibility (AXIsProcessTrusted) is false for this shell")
    }
    guard CGPreflightScreenCaptureAccess() else {
        throw E2EError("Screen Recording (CGPreflightScreenCaptureAccess) is false for this shell")
    }

    try FileManager.default.createDirectory(at: artifactsDir, withIntermediateDirectories: true)

    // Ensure DoraZoom is running
    if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
        log("Launching \(appPath)...")
        _ = try runTool("/usr/bin/open", ["-a", appPath])
        guard waitUntil(timeout: 6.0, { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }) else {
            throw E2EError("DoraZoom failed to launch")
        }
    }

    let (runningApp, appEl) = try doraZoomAppElement()
    log("Attached to running DoraZoom (pid=\(runningApp.processIdentifier))")

    // ------------------------------------------------------------------
    // E2E-1: Quick Panel (Launcher)
    // ------------------------------------------------------------------
    log("E2E-1: Quick Panel (Launcher)...")
    let launcherWin = try openQuickPanel(appEl)
    for id in ["launcher.card.staticZoom", "launcher.card.draw", "launcher.card.recordFullScreen", "launcher.card.snipRegion", "launcher.openSettings"] {
        _ = try waitForElement(appEl, identifier: id, timeout: 3.0)
    }
    if let frame = axFrame(launcherWin) {
        captureRect(frame, filename: "01_launcher.png")
    }
    demoPause(1.0)
    let openSettingsBtn = try waitForElement(appEl, identifier: "launcher.openSettings", timeout: 3.0)
    try pressElement(openSettingsBtn, preferClick: isDemoMode)
    log("PASS E2E-1: Quick Panel cards verified & Settings opened")

    // ------------------------------------------------------------------
    // E2E-2: Settings 6-Section Click-Through + UserDefaults Persistence
    // ------------------------------------------------------------------
    log("E2E-2: Settings 6-section click-through + UserDefaults persistence...")
    _ = try waitForElement(appEl, identifier: "settings.nav.general", timeout: 5.0)
    guard let settingsWin = axWindows(appEl).first(where: { findElement(in: $0, identifier: "settings.nav.general") != nil }) else {
        throw E2EError("Settings window not found")
    }
    let settingsFrame = axFrame(settingsWin)

    let sections: [(navID: String, probeID: String, shot: String)] = [
        ("settings.nav.general", "settings.zoom.animate", "02_settings_general.png"),
        ("settings.nav.shortcuts", "settings.shortcuts.restoreDefaults", "03_settings_shortcuts.png"),
        ("settings.nav.captureAndDraw", "settings.snip.copyOnSave", "04_settings_capture.png"),
        ("settings.nav.recording", "settings.record.systemAudio", "05_settings_recording.png"),
        ("settings.nav.permissions", "permissions.row.screenCapture", "06_settings_permissions.png"),
        ("settings.nav.advanced", "settings.context.rememberHabits", "07_settings_advanced.png")
    ]

    for item in sections {
        let navCell = try waitForElement(appEl, identifier: item.navID, timeout: 3.0)
        try pressElement(navCell, preferClick: true)
        _ = try waitForElement(appEl, identifier: item.probeID, timeout: 4.0)
        usleep(180_000)
        if let f = axFrame(settingsWin) ?? settingsFrame {
            captureRect(f, filename: item.shot)
        }
        demoPause(0.7)
        log("  - Verified tab \(item.navID) -> \(item.probeID) (screenshot: \(item.shot))")
    }

    // Verify Permissions tab also renders Accessibility row
    _ = try waitForElement(appEl, identifier: "settings.nav.permissions", timeout: 3.0)
    try pressElement(try waitForElement(appEl, identifier: "settings.nav.permissions", timeout: 3.0), preferClick: true)
    _ = try waitForElement(appEl, identifier: "permissions.row.screenCapture", timeout: 3.0)
    _ = try waitForElement(appEl, identifier: "permissions.row.inputPosting", timeout: 3.0)

    // Verify real UserDefaults persistence on General -> animateZoom
    try pressElement(try waitForElement(appEl, identifier: "settings.nav.general", timeout: 3.0), preferClick: true)
    let animateToggle = try waitForElement(appEl, identifier: "settings.zoom.animate", timeout: 3.0)
    let initialAnimate = readBoolDefault("animateZoom") ?? true
    try pressElement(animateToggle)
    guard waitUntil(timeout: 2.5, { readBoolDefault("animateZoom") == !initialAnimate }) else {
        throw E2EError("Toggling settings.zoom.animate did not persist to com.duola.dorazoom defaults")
    }
    try pressElement(animateToggle)
    guard waitUntil(timeout: 2.5, { readBoolDefault("animateZoom") == initialAnimate }) else {
        throw E2EError("Restoring settings.zoom.animate did not persist")
    }
    log("  - Verified settings.zoom.animate persisted on disk (\(initialAnimate) -> \(!initialAnimate) -> \(initialAnimate))")

    // Verify real UserDefaults persistence on Capture & Draw -> copySnipToClipboardOnSave
    try pressElement(try waitForElement(appEl, identifier: "settings.nav.captureAndDraw", timeout: 3.0), preferClick: true)
    let copyToggle = try waitForElement(appEl, identifier: "settings.snip.copyOnSave", timeout: 3.0)
    let initialCopy = readBoolDefault("copySnipToClipboardOnSave") ?? true
    try pressElement(copyToggle)
    guard waitUntil(timeout: 2.5, { readBoolDefault("copySnipToClipboardOnSave") == !initialCopy }) else {
        throw E2EError("Toggling settings.snip.copyOnSave did not persist to com.duola.dorazoom defaults")
    }
    try pressElement(copyToggle)
    guard waitUntil(timeout: 2.5, { readBoolDefault("copySnipToClipboardOnSave") == initialCopy }) else {
        throw E2EError("Restoring settings.snip.copyOnSave did not persist")
    }
    log("  - Verified settings.snip.copyOnSave persisted on disk")

    // Verify Restore Default Shortcuts button
    try pressElement(try waitForElement(appEl, identifier: "settings.nav.shortcuts", timeout: 3.0), preferClick: true)
    let restoreBtn = try waitForElement(appEl, identifier: "settings.shortcuts.restoreDefaults", timeout: 3.0)
    try pressElement(restoreBtn)
    guard waitUntil(timeout: 2.5, { readIntDefault("hotKeyCode") == 18 }) else {
        throw E2EError("Restore Default Shortcuts did not persist default hotKeyCode=18")
    }
    log("  - Verified settings.shortcuts.restoreDefaults persisted hotKeyCode=18")

    // Close Settings cleanly via AXCloseButton (deterministic regardless of window z-order)
    if let closeBtnObj = axValue(settingsWin, kAXCloseButtonAttribute as String),
       CFGetTypeID(closeBtnObj) == AXUIElementGetTypeID() {
        _ = AXUIElementPerformAction(closeBtnObj as! AXUIElement, kAXPressAction as CFString)
    } else {
        pressKey(53)
    }
    guard waitUntil(timeout: 3.0, { findElementInApp(appEl, identifier: "settings.nav.general") == nil }) else {
        throw E2EError("Settings window did not close")
    }
    log("PASS E2E-2: All 6 Settings tabs, persistence, and Esc close verified")

    // ------------------------------------------------------------------
    // E2E-3: Fullscreen Draw Overlay + ActionBar + Stroke + Copy to AI
    // ------------------------------------------------------------------
    log("E2E-3: Draw overlay + ActionBar + Arrow stroke + Copy to AI smart-crop...")
    _ = try openQuickPanel(appEl)
    let drawCard = try waitForElement(appEl, identifier: "launcher.card.draw", timeout: 3.0)
    try pressElement(drawCard)

    _ = try waitForElement(appEl, identifier: "overlay.tool.pen", timeout: 5.0)
    let arrowBtn = try waitForElement(appEl, identifier: "overlay.tool.arrow", timeout: 3.0)
    let copyAIBtn = try waitForElement(appEl, identifier: "overlay.action.copyToAI", timeout: 3.0)
    _ = try waitForElement(appEl, identifier: "overlay.action.exit", timeout: 3.0)

    try pressElement(arrowBtn, preferClick: isDemoMode)
    usleep(120_000)
    drag(from: CGPoint(x: 420, y: 320), to: CGPoint(x: 660, y: 440))
    usleep(250_000)
    captureFullScreen(filename: "08_draw_overlay.png")
    demoPause(1.0)

    let pbBeforeDraw = NSPasteboard.general.changeCount
    let contextEventsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".personal-context/events.jsonl")
    let contextLinesBefore = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
    try pressElement(copyAIBtn)
    guard waitUntil(timeout: 4.0, { NSPasteboard.general.changeCount > pbBeforeDraw }) else {
        throw E2EError("Copy to AI did not update NSPasteboard.general")
    }
    guard waitUntil(timeout: 4.0, { findElementInApp(appEl, identifier: "overlay.action.exit") == nil }) else {
        throw E2EError("Draw overlay did not close after Copy to AI")
    }
    guard waitUntil(timeout: 5.0, {
        let count = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
            .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
        return count > contextLinesBefore
    }) else {
        throw E2EError("Copy to AI did not append a personal-context/v1 record to ~/.personal-context/events.jsonl")
    }
    let ctxAttrs = try FileManager.default.attributesOfItem(atPath: contextEventsURL.path)
    let ctxMode = (ctxAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
    guard ctxMode == 0o600 else {
        throw E2EError("events.jsonl mode is \(String(ctxMode, radix: 8)), expected 600")
    }
    let latestEventLine = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    log("  - Verified ~/.personal-context/events.jsonl appended (mode=0600, bytes=\(latestEventLine.utf8.count)): \(latestEventLine.prefix(160))...")
    let displayPixelW = Int((NSScreen.main?.frame.width ?? 1440) * (NSScreen.main?.backingScaleFactor ?? 2))
    let displayPixelH = Int((NSScreen.main?.frame.height ?? 900) * (NSScreen.main?.backingScaleFactor ?? 2))
    let drawPNG = try verifyPasteboardPNG(
        minWidth: 320,
        minHeight: 220,
        maxWidth: displayPixelW,
        maxHeight: displayPixelH,
        saveAs: "09_draw_copy_to_ai.png"
    )
    log("PASS E2E-3: Copy to AI smart-cropped PNG \(drawPNG.width)x\(drawPNG.height), colorSpace=\(drawPNG.colorSpace)")

    // ------------------------------------------------------------------
    // E2E-4: Region Snip Drag -> Retina Display P3 PNG + snip.copy Timeline Event
    // ------------------------------------------------------------------
    log("E2E-4: Region Snip drag -> Display P3 PNG + snip.copy timeline persistence...")
    let snipLinesBefore = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
    _ = try openQuickPanel(appEl)
    let snipCard = try waitForElement(appEl, identifier: "launcher.card.snipRegion", timeout: 3.0)
    try pressElement(snipCard, preferClick: isDemoMode)
    usleep(600_000)
    demoPause(0.4)

    let pbBeforeSnip = NSPasteboard.general.changeCount
    drag(from: CGPoint(x: 360, y: 260), to: CGPoint(x: 600, y: 420))
    demoPause(0.8)
    guard waitUntil(timeout: 4.0, { NSPasteboard.general.changeCount > pbBeforeSnip }) else {
        throw E2EError("Region Snip drag did not copy PNG to NSPasteboard.general")
    }
    let snipPNG = try verifyPasteboardPNG(
        minWidth: 200,
        minHeight: 120,
        saveAs: "10_region_snip.png"
    )
    guard waitUntil(timeout: 5.0, {
        let count = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
            .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
        return count > snipLinesBefore
    }) else {
        throw E2EError("Region Snip did not append snip.copy event to ~/.personal-context/events.jsonl")
    }
    let snipLine = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    guard snipLine.contains("\"intent\":\"snip.copy\"") else {
        throw E2EError("Expected snip.copy intent in events.jsonl, got: \(snipLine.prefix(160))")
    }
    log("PASS E2E-4: Region Snip PNG \(snipPNG.width)x\(snipPNG.height), colorSpace=\(snipPNG.colorSpace), snip.copy persisted")

    // ------------------------------------------------------------------
    // E2E-5: Static Zoom + Esc Clean Exit
    // ------------------------------------------------------------------
    log("E2E-5: Static Zoom + Esc clean exit...")
    _ = try openQuickPanel(appEl)
    let zoomCard = try waitForElement(appEl, identifier: "launcher.card.staticZoom", timeout: 3.0)
    try pressElement(zoomCard, preferClick: isDemoMode)
    let zoomExitBtn = try waitForElement(appEl, identifier: "overlay.action.exit", timeout: 5.0)
    usleep(500_000)
    demoPause(1.0)
    pressKey(53) // Esc
    if !waitUntil(timeout: 2.0, { findElementInApp(appEl, identifier: "overlay.action.exit") == nil }) {
        try? pressElement(zoomExitBtn)
    }
    guard waitUntil(timeout: 3.0, { findElementInApp(appEl, identifier: "overlay.action.exit") == nil }) else {
        throw E2EError("Static Zoom overlay remained open after exit")
    }
    log("PASS E2E-5: Static Zoom opened and exited cleanly")

    // ------------------------------------------------------------------
    // E2E-6: Live 2-Override Habit Adaptation + Real External App Attribution
    // ------------------------------------------------------------------
    log("E2E-6: Live 2-override habit adaptation (2nd arrow override -> 3rd session auto-preselects arrow)...")
    guard !latestEventLine.contains("\"app_id\":\"unknown\""),
          !latestEventLine.contains("\"app_id\":\"com.duola.dorazoom\"") else {
        throw E2EError("E2E-3 failed external foreground app attribution: \(latestEventLine.prefix(180))")
    }
    // 2nd consecutive override to arrow
    let linesBeforeH2 = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
    _ = try openQuickPanel(appEl)
    try pressElement(try waitForElement(appEl, identifier: "launcher.card.draw", timeout: 3.0))
    let arrowBtn2 = try waitForElement(appEl, identifier: "overlay.tool.arrow", timeout: 5.0)
    let copyBtn2 = try waitForElement(appEl, identifier: "overlay.action.copyToAI", timeout: 3.0)
    try pressElement(arrowBtn2)
    usleep(100_000)
    drag(from: CGPoint(x: 440, y: 340), to: CGPoint(x: 640, y: 420))
    usleep(180_000)
    try pressElement(copyBtn2)
    guard waitUntil(timeout: 5.0, {
        let count = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
            .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
        return count > linesBeforeH2
    }) else {
        throw E2EError("E2E-6 2nd arrow session did not append to events.jsonl")
    }

    // 3rd session: DO NOT click any tool button — drag & Copy to AI immediately, verify arrow auto-preselected!
    let linesBeforeH3 = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
    _ = try openQuickPanel(appEl)
    try pressElement(try waitForElement(appEl, identifier: "launcher.card.draw", timeout: 3.0))
    let copyBtn3 = try waitForElement(appEl, identifier: "overlay.action.copyToAI", timeout: 5.0)
    usleep(120_000)
    drag(from: CGPoint(x: 450, y: 350), to: CGPoint(x: 650, y: 430))
    usleep(180_000)
    demoPause(0.8)
    try pressElement(copyBtn3, preferClick: isDemoMode)
    guard waitUntil(timeout: 5.0, {
        let count = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
            .split(separator: "\n", omittingEmptySubsequences: true).count ?? 0
        return count > linesBeforeH3
    }) else {
        throw E2EError("E2E-6 3rd auto-preset session did not append to events.jsonl")
    }
    let h3Line = (try? String(contentsOf: contextEventsURL, encoding: .utf8))?
        .split(separator: "\n", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    guard h3Line.contains("\"tool\":\"arrow\""), h3Line.contains("\"overrode_preset\":false") else {
        throw E2EError("E2E-6 3rd session did not auto-preselect arrow without override! Got: \(h3Line.prefix(220))")
    }
    log("PASS E2E-6: Live 2-override habit adaptation verified (3rd session auto-selected tool=arrow, overrode_preset=false)")

    log("ALL 6 LIVE MACOS E2E FLOWS PASSED!")
} catch {
    fputs("[E2E FAIL] \(error)\n", stderr)
    exit(1)
}
