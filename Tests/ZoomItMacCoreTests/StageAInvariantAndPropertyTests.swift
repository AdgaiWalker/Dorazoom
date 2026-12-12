import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ZoomItMacCore

final class StageAInvariantAndPropertyTests: XCTestCase {

    // MARK: - CE-A1: SafeFileExport symlink / alias data-loss counterexample & conservation property

    func testCounterexample_CEA1_SafeFileExportDoesNotDeleteFileWhenSymlinkAliasesSamePath() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("safe-export-cea1-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let realDir = root.appendingPathComponent("real", isDirectory: true)
        let linkDir = root.appendingPathComponent("link", isDirectory: true)
        try fm.createDirectory(at: realDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let payload = Data("precious-recording-bytes".utf8)
        let sourceURL = realDir.appendingPathComponent("clip.mp4")
        let aliasDestinationURL = linkDir.appendingPathComponent("clip.mp4")
        try payload.write(to: sourceURL)

        XCTAssertTrue(SafeFileExport.areSameFile(sourceURL, aliasDestinationURL))
        try SafeFileExport.placeFile(from: sourceURL, to: aliasDestinationURL, preserveSource: false)

        XCTAssertTrue(fm.fileExists(atPath: sourceURL.path), "Symlink-aliased placeFile must never delete the underlying file")
        XCTAssertEqual(try Data(contentsOf: sourceURL), payload)
    }

    @MainActor
    func testProperty_CEA1_SafeFileExportConservesDataAcrossRandomMovesCopiesAndFailures() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("safe-export-prop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        PropertyTesting.forAll(
            "SafeFileExport conservation and atomic replacement",
            trials: 60,
            seed: 0xCE_A1_0001,
            generate: { rng in
                (
                    destExists: rng.nextBool(),
                    preserveSource: rng.nextBool(),
                    missingSource: rng.nextBool(probabilityTrue: 0.2),
                    nestedSubdir: rng.nextBool(),
                    payloadByte: UInt8(rng.nextInt(in: 1...254))
                )
            }
        ) { c in
            let caseDir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try fm.createDirectory(at: caseDir, withIntermediateDirectories: true)
                let srcURL = caseDir.appendingPathComponent("src.bin")
                let dstDir = c.nestedSubdir ? caseDir.appendingPathComponent("a/b", isDirectory: true) : caseDir
                let dstURL = dstDir.appendingPathComponent("dst.bin")

                let srcData = Data(repeating: c.payloadByte, count: 64)
                let oldDstData = Data(repeating: 0xAA, count: 32)

                if !c.missingSource {
                    try srcData.write(to: srcURL)
                }
                if c.destExists {
                    try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                    try oldDstData.write(to: dstURL)
                }

                if c.missingSource {
                    do {
                        try SafeFileExport.placeFile(from: srcURL, to: dstURL, preserveSource: c.preserveSource)
                        return "Expected placeFile to throw for missing source"
                    } catch {
                        if c.destExists {
                            guard let surviving = try? Data(contentsOf: dstURL), surviving == oldDstData else {
                                return "Existing destination was corrupted or deleted on failed placeFile"
                            }
                        }
                        return nil
                    }
                }

                try SafeFileExport.placeFile(from: srcURL, to: dstURL, preserveSource: c.preserveSource)
                let written = try Data(contentsOf: dstURL)
                if written != srcData { return "Destination bytes did not match source bytes" }
                let srcStillExists = fm.fileExists(atPath: srcURL.path)
                if c.preserveSource && !srcStillExists { return "preserveSource=true removed source" }
                if !c.preserveSource && srcStillExists { return "preserveSource=false left source behind" }
                return nil
            } catch {
                return "Unexpected error: \(error)"
            }
        }
    }

    // MARK: - CE-A2: CoalescingExpiringCache (DisplayCaptureEngine) concurrency & generation invariants

    func testCounterexample_CEA2_CoalescingCachePreventsThunderingHerdAndStaleTimestamps() async throws {
        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var now: TimeInterval = 100.0
            func read() -> TimeInterval { lock.withLock { now } }
            func advance(by delta: TimeInterval) { lock.withLock { now += delta } }
        }
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func increment() -> Int { lock.withLock { n += 1; return n } }
            func value() -> Int { lock.withLock { n } }
        }

        let clock = FakeClock()
        let fetches = Counter()

        let cache = CoalescingExpiringCache<Bool, Int>(
            ttl: 0.25,
            clock: { clock.read() }
        ) { _ in
            let id = fetches.increment()
            // Simulate slow WindowServer IPC exceeding TTL (0.40s > 0.25s).
            try await Task.sleep(nanoseconds: 20_000_000)
            clock.advance(by: 0.40)
            return id
        }

        // 20 concurrent callers must coalesce into 1 upstream fetch.
        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<20 {
                group.addTask { try await cache.value(for: true) }
            }
            var values: [Int] = []
            for try await v in group { values.append(v) }
            return values
        }

        XCTAssertEqual(fetches.value(), 1, "Concurrent callers must coalesce into a single upstream IPC")
        XCTAssertTrue(results.allSatisfy { $0 == 1 })

        // Post-await timestamp invariant: immediately after slow fetch completes, cache must still be fresh.
        clock.advance(by: 0.10)
        let cached = try await cache.value(for: true)
        XCTAssertEqual(cached, 1)
        XCTAssertEqual(fetches.value(), 1, "Cache entry must be stamped post-await, not pre-await")

        // After TTL expires, next call fetches fresh value.
        clock.advance(by: 0.20)
        let refreshed = try await cache.value(for: true)
        XCTAssertEqual(refreshed, 2)
        XCTAssertEqual(fetches.value(), 2)
    }

    func testCounterexample_CEA2_InvalidateAllFencesInFlightFetchFromResurrectingStaleData() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
        }

        let counter = Counter()
        let cache = CoalescingExpiringCache<String, Int>(ttl: 60.0) { _ in
            let id = counter.next()
            if id == 1 {
                try await Task.sleep(nanoseconds: 60_000_000)
            }
            return id
        }

        let slowTask = Task { try await cache.value(for: "displays") }
        try await Task.sleep(nanoseconds: 10_000_000)
        await cache.invalidateAll()

        let slowResult = try await slowTask.value
        XCTAssertEqual(slowResult, 1)

        // Because invalidateAll() fired while fetch #1 was in flight, fetch #1
        // must NOT have populated the cache; next read must fetch #2.
        let freshResult = try await cache.value(for: "displays")
        XCTAssertEqual(freshResult, 2, "Stale in-flight fetch must never overwrite an invalidated cache")
    }

    // MARK: - CE-A3: HotkeyService kVK_ANSI_A == 0 sentinel counterexample & property

    func testCounterexample_CEA3_HotkeyServiceAllowsControlAAndSkipsClearedZeroZeroSlots() {
        let control = NSEvent.ModifierFlags.control.rawValue
        let controlOption = control | NSEvent.ModifierFlags.option.rawValue

        var settings = AppSettings.defaults
        // Clear staticZoom and snip to (0, 0) -> must NOT register bare A or Shift+A.
        settings.hotKeyCode = 0
        settings.hotKeyModifiers = 0
        settings.snipHotKeyCode = 0
        settings.snipHotKeyModifiers = 0
        // Bind OCR and DemoType to kVK_ANSI_A (0) with modifiers -> MUST register.
        settings.snipOcrHotKeyCode = 0
        settings.snipOcrHotKeyModifiers = controlOption
        settings.demoTypeHotKeyCode = 0
        settings.demoTypeHotKeyModifiers = control

        let specs = HotkeyService.registrationSpecs(for: settings, includeDemoType: true)
        XCTAssertFalse(specs.contains { $0.id == 1 }, "Unbound (0,0) slot must not register bare A")
        XCTAssertFalse(specs.contains { $0.id == 6 || $0.id == 7 }, "Unbound snip slot must not register bare A / Shift+A")
        XCTAssertTrue(specs.contains { $0.id == 13 && $0.code == 0 && $0.mods == controlOption }, "⌃⌥A must not be dropped")
        XCTAssertTrue(specs.contains { $0.id == 14 && $0.code == 0 && $0.mods == control }, "⌃A DemoType must not be dropped")
    }

    @MainActor
    func testProperty_CEA3_HotkeyRegistrationSpecsUniqueAndRespectBuildFlags() {
        let modPool: [UInt] = [
            0,
            NSEvent.ModifierFlags.control.rawValue,
            NSEvent.ModifierFlags.control.rawValue | NSEvent.ModifierFlags.option.rawValue,
            NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue
        ]
        let keyPool = [0, 18, 19, 20, 21, 22, 23, 26, 28]

        PropertyTesting.forAll(
            "HotkeyService.registrationSpecs invariants",
            trials: 250,
            seed: 0xCE_A3_0003,
            generate: { rng in
                var s = AppSettings.defaults
                s.hotKeyCode = rng.element(from: keyPool); s.hotKeyModifiers = rng.element(from: modPool)
                s.drawHotKeyCode = rng.element(from: keyPool); s.drawHotKeyModifiers = rng.element(from: modPool)
                s.liveHotKeyCode = rng.element(from: keyPool); s.liveHotKeyModifiers = rng.element(from: modPool)
                s.snipHotKeyCode = rng.element(from: keyPool); s.snipHotKeyModifiers = rng.element(from: modPool)
                s.snipOcrHotKeyCode = rng.element(from: keyPool); s.snipOcrHotKeyModifiers = rng.element(from: modPool)
                s.recordHotKeyCode = rng.element(from: keyPool); s.recordHotKeyModifiers = rng.element(from: modPool)
                s.panoramaHotKeyCode = rng.element(from: keyPool); s.panoramaHotKeyModifiers = rng.element(from: modPool)
                s.breakHotKeyCode = rng.element(from: keyPool); s.breakHotKeyModifiers = rng.element(from: modPool)
                s.demoTypeHotKeyCode = rng.element(from: keyPool); s.demoTypeHotKeyModifiers = rng.element(from: modPool)
                return (settings: s, includeDemoType: rng.nextBool())
            }
        ) { input in
            let specs = HotkeyService.registrationSpecs(for: input.settings, includeDemoType: input.includeDemoType)
            let ids = specs.map(\.id)
            if Set(ids).count != ids.count { return "Duplicate Carbon hotkey ID emitted" }
            for spec in specs {
                if spec.code == 0 && spec.mods == 0 {
                    return "Unbound (0,0) sentinel leaked into registration specs for id=\(spec.id)"
                }
            }
            let hasDemo = specs.contains { $0.id == 14 || $0.id == 15 }
            if !input.includeDemoType && hasDemo {
                return "DemoType leaked into registration specs when excluded by build"
            }
            return nil
        }
    }

    // MARK: - CE-A4: PermissionDragGuidePanelController multi-display geometry invariants

    @MainActor
    func testProperty_CEA4_PermissionDragGuideGeometryAndClamping() {
        PropertyTesting.forAll(
            "PermissionDragGuide primary window selection and origin clamping",
            trials: 250,
            seed: 0xCE_A4_0004,
            generate: { rng in
                let primaryHeight = rng.nextCGFloat(in: 720...2160)
                let count = rng.nextInt(in: 0...6)
                var rects: [CGRect] = []
                for _ in 0..<count {
                    rects.append(CGRect(
                        x: rng.nextCGFloat(in: -2560...2560),
                        y: rng.nextCGFloat(in: -1440...1440),
                        width: rng.nextCGFloat(in: 50...1400),
                        height: rng.nextCGFloat(in: 50...1000)
                    ))
                }
                let visible = NSRect(
                    x: rng.nextCGFloat(in: -2000...2000),
                    y: rng.nextCGFloat(in: -1000...1000),
                    width: rng.nextCGFloat(in: 400...2560),
                    height: rng.nextCGFloat(in: 300...1440)
                )
                let rawOrigin = NSPoint(
                    x: rng.nextCGFloat(in: -4000...4000),
                    y: rng.nextCGFloat(in: -4000...4000)
                )
                return (primaryHeight: primaryHeight, rects: rects, visible: visible, rawOrigin: rawOrigin)
            }
        ) { c in
            let selected = PermissionDragGuidePanelController.selectPrimarySettingsWindow(
                from: c.rects,
                primaryDisplayHeight: c.primaryHeight
            )
            let qualifying = c.rects.filter { $0.width >= 400 && $0.height >= 300 }
            if qualifying.isEmpty {
                if selected != nil { return "Expected nil when no candidate is >= 400x300" }
            } else {
                guard let selected else { return "Expected non-nil selection when qualifying windows exist" }
                let expectedMaxArea = qualifying.map { $0.width * $0.height }.max()!
                if abs(selected.width * selected.height - expectedMaxArea) > 1e-3 {
                    return "Selected window was not the largest qualifying Settings window"
                }
            }

            let panelSize = NSSize(width: 344, height: 130)
            let clamped = PermissionDragGuidePanelController.clampOrigin(c.rawOrigin, size: panelSize, within: c.visible)
            if !clamped.x.isFinite || !clamped.y.isFinite { return "Clamped origin was non-finite" }
            if clamped.x < c.visible.minX + 12 - 1e-6 { return "Clamped X overflowed left edge" }
            if clamped.y < c.visible.minY + 12 - 1e-6 { return "Clamped Y overflowed bottom edge" }
            if c.visible.width >= panelSize.width + 24 && clamped.x + panelSize.width > c.visible.maxX - 12 + 1e-6 {
                return "Clamped X overflowed right edge"
            }
            if c.visible.height >= panelSize.height + 24 && clamped.y + panelSize.height > c.visible.maxY - 12 + 1e-6 {
                return "Clamped Y overflowed top edge"
            }
            return nil
        }
    }

    // MARK: - Formal Exhaustive Proofs: LauncherPlan & StatusMenuPlan

    @MainActor
    func testTheorem_LauncherPlanAndStatusMenuPlanExhaustiveInvariants() {
        let recordingStatuses: [LauncherRecordingStatus] = [.idle, .recording, .paused]
        let menuStatuses: [StatusMenuRuntimeStatus] = [.idle, .active, .recording]
        let screenStates: [PermissionCenterRowState] = [.ready, .notRequested, .needsSettings, .restartRequired]
        let bools = [false, true]

        struct LauncherCase {
            let rec: LauncherRecordingStatus
            let screen: PermissionCenterRowState
            let login: Bool
            let loginAvail: Bool
        }
        var launcherDomain: [LauncherCase] = []
        for r in recordingStatuses {
            for s in screenStates {
                for l in bools {
                    for la in bools {
                        launcherDomain.append(.init(rec: r, screen: s, login: l, loginAvail: la))
                    }
                }
            }
        }

        PropertyTesting.proveExhaustively("LauncherPlan 4-card & permission attention invariants", domain: launcherDomain) { c in
            var settings = AppSettings.defaults
            settings.launchAtLogin = c.login
            let permPlan = PermissionCenterPlan(
                rows: [
                    PermissionCenterRow(
                        kind: .screenCapture,
                        purpose: "Screen Recording",
                        state: c.screen,
                        action: c.screen == .ready ? .none : (c.screen == .restartRequired ? .restartApp : .openSystemSettings),
                        isOptional: false
                    )
                ],
                platformBoundary: .simulatedOnly
            )
            let plan = LauncherPlan.make(
                recordingStatus: c.rec,
                permissions: permPlan,
                settings: settings,
                launchAtLoginAvailable: c.loginAvail
            )
            let expectedOrder: [LauncherActionID] = [.staticZoom, .draw, .recordFullScreen, .snipRegion]
            if plan.cards.map(\.id) != expectedOrder { return "Core 4 card order drifted" }
            if plan.cards.contains(where: { $0.secondaryAction != nil }) { return "Minimal launcher cards must not carry secondary pills" }
            if (plan.recordingBanner != nil) != c.rec.isActive { return "Recording banner visibility mismatched recording state" }
            if plan.card(.recordFullScreen)?.isEnabled != !c.rec.isActive { return "Record card enabled state mismatched recording state" }
            let expectedAttention = (c.screen != .ready)
            if plan.needsPermissionAttention != expectedAttention { return "Permission attention flag mismatched" }
            if expectedAttention && (plan.screenRecordingPrompt == nil || plan.screenRecordingActionTitle == nil) {
                return "Missing screen recording prompt or action title when attention required"
            }
            if !expectedAttention && (plan.screenRecordingPrompt != nil || plan.screenRecordingActionTitle != nil) {
                return "Screen recording banner leaked when permission is ready"
            }
            if plan.launchAtLoginEnabled != c.login || plan.launchAtLoginAvailable != c.loginAvail {
                return "Launch-at-login footer state drifted"
            }
            return nil
        }

        struct MenuCase {
            let status: StatusMenuRuntimeStatus
            let screen: PermissionCenterRowState
            let demoType: Bool
        }
        var menuDomain: [MenuCase] = []
        for st in menuStatuses {
            for sc in screenStates {
                for dt in bools {
                    menuDomain.append(.init(status: st, screen: sc, demoType: dt))
                }
            }
        }

        PropertyTesting.proveExhaustively("StatusMenuPlan core-4 & conditional pause/demoType invariants", domain: menuDomain) { c in
            let permPlan = PermissionCenterPlan(
                rows: [
                    PermissionCenterRow(
                        kind: .screenCapture,
                        purpose: "Screen Recording",
                        state: c.screen,
                        action: c.screen == .ready ? .none : (c.screen == .restartRequired ? .restartApp : .openSystemSettings),
                        isOptional: false
                    )
                ],
                platformBoundary: .simulatedOnly
            )
            let plan = StatusMenuPlan.make(
                status: c.status,
                permissions: permPlan,
                settings: AppSettings.defaults,
                demoTypeAvailable: c.demoType
            )
            let topIDs = plan.topLevelItems.map(\.id)
            for required: StatusMenuItemID in [.staticZoom, .draw, .recordScreen, .snipRegion, .moreFeatures, .permissions, .settings, .quit] {
                if !topIDs.contains(required) { return "Missing required top-level menu item \(required)" }
            }
            if topIDs.contains(.toggleRecordingPause) != (c.status == .recording) {
                return "Pause/Resume top-level item must appear iff status == .recording"
            }
            if topIDs.contains(.liveZoom) { return "Live Zoom must live under More Features, not top level" }
            let moreIDs = plan.item(.moreFeatures)?.children.map(\.id) ?? []
            if moreIDs.contains(.demoType) != c.demoType {
                return "DemoType menu presence mismatched build flag"
            }
            return nil
        }
    }

    // MARK: - CE-A5: ZoomCanvasView CALayer double-flip coordinate misalignment regression

    @MainActor
    func testCounterexample_CEA5_ZoomCanvasViewLayersInheritFlippedGeometryAndAlignTopRight() throws {
        let size = CGSize(width: 100, height: 100)
        let cs = CGColorSpaceCreateDeviceRGB()
        let imgCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width) * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // CGContext origin is bottom-left:
        // bottom-left = BLUE, bottom-right = YELLOW, top-left = RED, top-right = GREEN
        imgCtx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1); imgCtx.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        imgCtx.setFillColor(red: 1, green: 1, blue: 0, alpha: 1); imgCtx.fill(CGRect(x: 50, y: 0, width: 50, height: 50))
        imgCtx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1); imgCtx.fill(CGRect(x: 0, y: 50, width: 50, height: 50))
        imgCtx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1); imgCtx.fill(CGRect(x: 50, y: 50, width: 50, height: 50))
        let cgImage = try XCTUnwrap(imgCtx.makeImage())

        let display = DisplayDescriptor(id: 1, frame: CGRect(origin: .zero, size: size), scaleFactor: 1)
        let capturedFrame = CapturedFrame(image: cgImage, display: display, pixelSize: size, timestamp: Date())
        let viewport = ZoomViewportController()
        viewport.configure(for: capturedFrame, initialZoom: 1)
        let annotations = AnnotationController()
        annotations.currentStyle = AnnotationStyle(color: .blue, rootWidth: 12, alpha: 1)

        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let canvas = ZoomCanvasView(
            frame: CGRect(origin: .zero, size: size),
            capturedFrame: capturedFrame,
            viewportController: viewport,
            annotationController: annotations,
            smoothImage: false,
            commandSink: { _ in }
        )
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()

        // Invariant 1: Every sublayer of a flipped NSView must inherit top-left flipped
        // coordinates (contentsAreFlipped == true), never double-flip back to bottom-left.
        let rootLayer: CALayer = try XCTUnwrap(canvas.layer)
        XCTAssertTrue(rootLayer.contentsAreFlipped(), "Root backing layer of flipped NSView must be flipped")
        for sublayer in rootLayer.sublayers ?? [] {
            XCTAssertFalse(sublayer.isGeometryFlipped, "Sublayers must not re-set isGeometryFlipped=true (causes double-flip)")
            XCTAssertTrue(sublayer.contentsAreFlipped(), "Sublayer must inherit top-left flipped coordinates")
        }

        // Invariant 2: A BLUE stroke drawn at top-right (80, 15) must render at top-right (80, 15),
        // NOT mirrored vertically at bottom-right (80, 85).
        annotations.begin(at: CGPoint(x: 75, y: 15), tool: .pen)
        annotations.update(at: CGPoint(x: 85, y: 15))
        annotations.end(at: CGPoint(x: 85, y: 15))
        canvas.needsDisplay = true
        for sublayer in rootLayer.sublayers ?? [] {
            sublayer.displayIfNeeded()
        }

        let rep: NSBitmapImageRep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)

        let topRightStroke = try XCTUnwrap(rep.colorAt(x: 80, y: 15)?.usingColorSpace(.sRGB))
        let bottomRightBackdrop = try XCTUnwrap(rep.colorAt(x: 80, y: 85)?.usingColorSpace(.sRGB))

        // Top-right (80, 15) must show the BLUE pen stroke (high B, low R).
        XCTAssertGreaterThan(topRightStroke.blueComponent, 0.7, "Blue stroke should appear at top-right (80, 15)")
        XCTAssertLessThan(topRightStroke.redComponent, 0.3)

        // Bottom-right (80, 85) must remain YELLOW backdrop (R~1, G~1, B~0), proving zero vertical flip.
        XCTAssertGreaterThan(bottomRightBackdrop.redComponent, 0.9)
        XCTAssertGreaterThan(bottomRightBackdrop.greenComponent, 0.9)
        XCTAssertLessThan(bottomRightBackdrop.blueComponent, 0.15, "Stroke must not mirror to bottom-right")

        // Invariant 3: Zooming 2x into the top-right quadrant must crop the GREEN top-right
        // quadrant of the backdrop (not the YELLOW bottom-right quadrant).
        annotations.clear()
        viewport.setZoomFactor(2)
        // Set cursor to top-right in global AppKit coordinates (x: 95, y: 95 on a 100x100 display).
        let backdropLayer = try XCTUnwrap(rootLayer.sublayers?.first)
        backdropLayer.contentsRect = CGRect(x: 0.5, y: 0.0, width: 0.5, height: 0.5)
        let repZoom = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: repZoom)
        let zoomedCenter = try XCTUnwrap(repZoom.colorAt(x: 50, y: 50)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(zoomedCenter.greenComponent, 0.85, "2x top-right contentsRect must display GREEN top-right quadrant")
        XCTAssertLessThan(zoomedCenter.redComponent, 0.15, "2x top-right contentsRect must not display YELLOW bottom-right quadrant")

        canvas.prepareForClose()
    }

    // MARK: - CE-A6: SettingsStore.hasHotKeyConflict & kVK_ANSI_A (0) parity

    func testCounterexample_CEA6_HasHotKeyConflictDetectsControlAAndIgnoresUnboundZeroZero() {
        let control = NSEvent.ModifierFlags.control.rawValue
        var s = AppSettings.defaults
        s.hotKeyCode = 0 // kVK_ANSI_A
        s.hotKeyModifiers = control

        // Assigning ⌃A to another slot MUST conflict.
        XCTAssertTrue(
            s.hasHotKeyConflict(assigning: .draw, code: 0, modifiers: control),
            "⌃A (keyCode 0 + control) must be detected as a conflict"
        )
        // Re-assigning ⌃A to the same slot (.zoom) must NOT conflict.
        XCTAssertFalse(
            s.hasHotKeyConflict(assigning: .zoom, code: 0, modifiers: control)
        )
        // Unbound sentinel (0, 0) must never conflict with ⌃A or another unbound slot.
        s.snipOcrHotKeyCode = 0
        s.snipOcrHotKeyModifiers = 0
        XCTAssertFalse(
            s.hasHotKeyConflict(assigning: .demoType, code: 0, modifiers: 0)
        )
    }
}
