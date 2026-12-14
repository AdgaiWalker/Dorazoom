import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ZoomItMacCore

/// Property-based tests encoding every discovered implicit-invariant
/// counterexample (CE-1 through CE-11) and historical regressions.
@MainActor
final class BugAndInvariantPropertyTests: XCTestCase {

    // MARK: - CE-1: RecordingPauseTimeline monotonicity, pre-start pause & lagging samples

    func testProperty_RecordingPauseTimelineMonotonicityAndPauseConservation() {
        enum Event: CustomStringConvertible {
            case frame(dt: Double)
            case laggingAudio(lag: Double)
            case pause(dt: Double)
            case resume(dt: Double)
            var description: String { "\(self)" }
        }

        PropertyTesting.forAll(
            "RecordingPauseTimeline monotonic non-negative PTS & pause conservation",
            trials: 300,
            seed: 0xCE01_0001,
            generate: { rng -> (Double, [Event]) in
                let startUptime = rng.nextDouble(in: 0...10_000)
                let count = rng.nextInt(in: 2...30)
                var events: [Event] = []
                for _ in 0..<count {
                    switch rng.nextInt(in: 0...7) {
                    case 0: events.append(.pause(dt: rng.nextDouble(in: 0...2)))
                    case 1: events.append(.resume(dt: rng.nextDouble(in: 0.05...10)))
                    case 2: events.append(.laggingAudio(lag: rng.nextDouble(in: 0.001...0.25)))
                    default: events.append(.frame(dt: rng.nextDouble(in: 0.005...0.5)))
                    }
                }
                return (startUptime, events)
            }
        ) { input in
            var timeline = RecordingPauseTimeline()
            var clock = input.0
            var lastVideoPTS: TimeInterval?
            var emittedCount = 0

            for event in input.1 {
                switch event {
                case .frame(let dt):
                    clock += dt
                    if let pts = try? timeline.presentationTime(forSourceTime: clock) {
                        if !pts.isFinite || pts < 0 {
                            return "invalid PTS \(pts)"
                        }
                        if let prev = lastVideoPTS, pts < prev - 1e-9 {
                            return "PTS moved backwards from \(prev) to \(pts)"
                        }
                        // Two distinct strictly later frames must NOT both collapse to 0.0!
                        if let prev = lastVideoPTS, dt > 0.001, pts == prev {
                            return "PTS stalled at \(pts) across positive dt=\(dt)"
                        }
                        lastVideoPTS = pts
                        emittedCount += 1
                    }
                case .laggingAudio(let lag):
                    let sampleTime = max(0, clock - lag)
                    if let pts = try? timeline.presentationTime(forSourceTime: sampleTime) {
                        if !pts.isFinite || pts < 0 {
                            return "lagging audio produced invalid PTS \(pts)"
                        }
                        // A lagging sample must NEVER jump backwards by more than the lag itself
                        if let prev = lastVideoPTS, prev - pts > lag + 0.05 {
                            return "lagging audio jumped backwards from \(prev) to \(pts) (lag=\(lag))"
                        }
                    }
                case .pause(let dt):
                    clock += dt
                    _ = timeline.pause(atSourceTime: clock)
                case .resume(let dt):
                    clock += dt
                    _ = timeline.resume(atSourceTime: clock)
                }
            }
            _ = emittedCount
            return nil
        }
    }

    func testCounterexample_CE1_PauseBeforeFirstFrameAndStaticScreenPause() throws {
        // CE-1B: Pause at t=10 before any frame, frame arrives at t=12 while paused, resume at t=20.
        var timeline = RecordingPauseTimeline()
        XCTAssertEqual(timeline.pause(atSourceTime: 10.0), .paused)
        XCTAssertNil(try timeline.presentationTime(forSourceTime: 12.0))
        XCTAssertEqual(timeline.resume(atSourceTime: 20.0), .resumed)
        let first = try XCTUnwrap(try timeline.presentationTime(forSourceTime: 21.0))
        let second = try XCTUnwrap(try timeline.presentationTime(forSourceTime: 21.5))
        XCTAssertGreaterThan(second, first, "Frames after pre-start pause must strictly advance, not stall at 0.0")
        XCTAssertEqual(second - first, 0.5, accuracy: 1e-6)
    }

    // MARK: - CE-3 & CE-4: ZoomViewportController, ZoomScrollInputPolicy & DisplaySynchronizedZoomDriver

    func testProperty_ZoomViewportGeometryAlwaysFiniteAndBounded() {
        let display = DisplayDescriptor(id: 1, frame: CGRect(x: 100, y: 50, width: 1440, height: 900), scaleFactor: 2)
        let dummyImage = Self.makeSolidCGImage(width: 4, height: 4, color: .black)
        let frame = CapturedFrame(image: dummyImage, display: display, pixelSize: CGSize(width: 2880, height: 1800), timestamp: Date())

        PropertyTesting.forAll(
            "ZoomViewportController geometry finiteness & bounds",
            trials: 300,
            seed: 0xCE03_0001,
            generate: { rng -> (CGRect, CGFloat, CGPoint?) in
                let degenerate = rng.nextBool(probabilityTrue: 0.15)
                let w: CGFloat = degenerate ? 0 : rng.nextCGFloat(in: 1...3000)
                let h: CGFloat = degenerate ? 0 : rng.nextCGFloat(in: 1...2000)
                let bounds = CGRect(x: 0, y: 0, width: w, height: h)
                let zoom = rng.nextCGFloat(in: -5...50)
                let cursor: CGPoint? = rng.nextBool(probabilityTrue: 0.85)
                    ? CGPoint(x: rng.nextCGFloat(in: -500...3000), y: rng.nextCGFloat(in: -500...2500))
                    : nil
                return (bounds, zoom, cursor)
            }
        ) { (bounds, zoom, cursor) in
            let vc = ZoomViewportController()
            vc.configure(for: frame, initialZoom: zoom)
            let src = vc.sourceRect(for: bounds, cursorLocation: cursor)
            guard src.origin.x.isFinite, src.origin.y.isFinite, src.width.isFinite, src.height.isFinite else {
                return "non-finite sourceRect \(src)"
            }
            let pt = vc.contentPoint(for: CGPoint(x: bounds.midX, y: bounds.midY), destinationBounds: bounds, cursorLocation: cursor)
            guard pt.x.isFinite, pt.y.isFinite else {
                return "non-finite contentPoint \(pt)"
            }
            let xform = vc.contentToDestinationTransform(source: src, destinationBounds: bounds)
            guard xform.a.isFinite, xform.d.isFinite, xform.tx.isFinite, xform.ty.isFinite else {
                return "non-finite transform \(xform)"
            }
            if bounds.width > 0 && bounds.height > 0 {
                if src.minX < -1e-4 || src.minY < -1e-4 || src.maxX > bounds.width + 1e-4 || src.maxY > bounds.height + 1e-4 {
                    return "sourceRect \(src) escaped bounds \(bounds)"
                }
            }
            return nil
        }
    }

    func testCounterexample_CE3B_BeginZoomInReduceMotionSetsTargetFactor() {
        let display = DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scaleFactor: 2)
        let frame = CapturedFrame(image: Self.makeSolidCGImage(width: 4, height: 4, color: .black), display: display, pixelSize: CGSize(width: 2000, height: 1600), timestamp: Date())
        let vc = ZoomViewportController()
        vc.configure(for: frame, initialZoom: 3.0)
        // Start animated zoom-in (sets zoomFactor = 1.0, target = 3.0), then re-trigger with reduceMotion = true.
        vc.beginZoomInAnimation(reduceMotion: false)
        XCTAssertEqual(vc.zoomFactor, 1.0)
        vc.beginZoomInAnimation(reduceMotion: true)
        XCTAssertFalse(vc.isAnimatingZoom)
        XCTAssertEqual(vc.zoomFactor, 3.0, accuracy: 0.001, "reduceMotion zoom-in must immediately land on targetZoomFactor")
    }

    func testProperty_ZoomScrollInputPolicyMonotonicAndClamped() {
        PropertyTesting.forAll(
            "ZoomScrollInputPolicy clamped & monotonic",
            trials: 400,
            seed: 0xCE03_0002,
            generate: { rng -> (CGFloat, CGFloat, Bool, CGFloat, CGFloat) in
                let special = rng.nextInt(in: 0...15)
                let current: CGFloat
                switch special {
                case 0: current = .nan
                case 1: current = .infinity
                case 2: current = -.infinity
                case 3: current = -10
                case 4: current = 0
                default: current = rng.nextCGFloat(in: 1...32)
                }
                let delta = rng.nextCGFloat(in: -50...50)
                let precise = rng.nextBool()
                let minZ = rng.nextCGFloat(in: 0.5...4)
                let maxZ = minZ + rng.nextCGFloat(in: 0...32)
                return (current, delta, precise, minZ, maxZ)
            }
        ) { (current, delta, precise, minZ, maxZ) in
            let out = ZoomScrollInputPolicy.targetZoomFactor(
                current: current, scrollingDeltaY: delta, isPrecise: precise, minimum: minZ, maximum: maxZ
            )
            guard out.isFinite else { return "non-finite zoom \(out)" }
            guard out >= minZ - 1e-6 && out <= maxZ + 1e-6 else { return "zoom \(out) outside [\(minZ), \(maxZ)]" }
            if current.isFinite && current >= minZ && current <= maxZ {
                if delta > 0 && out < current - 1e-6 { return "positive scroll shrank zoom" }
                if delta < 0 && out > current + 1e-6 { return "negative scroll grew zoom" }
            }
            return nil
        }
    }

    func testCounterexample_CE4_ZoomDriverStartWhileStoppedAnimationCleansState() {
        final class FakeClock: DisplaySynchronizedMotionClock {
            var running = false
            var tick: ((TimeInterval) -> Void)?
            func start(_ tick: @escaping (TimeInterval) -> Void) { running = true; self.tick = tick }
            func stop() { running = false; tick = nil }
        }
        let display = DisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), scaleFactor: 2)
        let frame = CapturedFrame(image: Self.makeSolidCGImage(width: 4, height: 4, color: .black), display: display, pixelSize: CGSize(width: 2000, height: 1600), timestamp: Date())
        let vc = ZoomViewportController()
        vc.configure(for: frame, initialZoom: 2.0)
        vc.beginZoomInAnimation(reduceMotion: false)
        let clock = FakeClock()
        let driver = DisplaySynchronizedZoomDriver(viewportController: vc, clock: clock, redraw: {})

        var firstCompletionCount = 0
        driver.start { firstCompletionCount += 1 }
        XCTAssertTrue(clock.running)

        // Snap animation to finished state, then call start() again.
        vc.setZoomFactor(2.0)
        var secondCompletionCount = 0
        driver.start { secondCompletionCount += 1 }
        XCTAssertFalse(clock.running)
        XCTAssertEqual(secondCompletionCount, 1)
        XCTAssertEqual(firstCompletionCount, 0)

        // Subsequent stop() must be a clean no-op and must not retain old state.
        driver.stop()
        XCTAssertFalse(clock.running)
        // If we start a new animation and finish it, firstCompletion must NEVER fire!
        vc.animateZoom(to: 4.0, reduceMotion: false)
        driver.start()
        for step in 0...60 {
            clock.tick?(Double(step) / 60.0)
        }
        XCTAssertEqual(firstCompletionCount, 0)
    }

    // MARK: - CE-5: PrivacyAnnotationCompositor & AnnotationController invariants

    func testCounterexample_CE5A_BlurAfterRedactionCannotUnredactSecret() throws {
        // Bright white stripe on black background represents secret text.
        let src = Self.makeStripeCGImage(width: 120, height: 120)
        let redactOp = AnnotationRenderOperation(
            kind: .redactionFill,
            points: [CGPoint(x: 20, y: 20), CGPoint(x: 100, y: 100)],
            style: AnnotationStyle(color: .black, rootWidth: 5, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )
        let blurOp = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 30, y: 60), CGPoint(x: 90, y: 60)],
            style: AnnotationStyle(color: .black, rootWidth: 24, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )
        let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
            source: src,
            operations: [redactOp, blurOp],
            contentToImageTransform: .identity
        ))
        // Pixel at (60, 60) was explicitly redacted black; subsequent blur over it MUST NOT leak original white pixels!
        let px = Self.rgbaPixel(in: out, x: 60, y: 60)
        XCTAssertLessThan(px.r, 15, "Blur after redaction leaked original pixels (r=\(px.r)) over black redaction!")
        XCTAssertLessThan(px.g, 15, "Blur after redaction leaked original pixels (g=\(px.g)) over black redaction!")
        XCTAssertLessThan(px.b, 15, "Blur after redaction leaked original pixels (b=\(px.b)) over black redaction!")
    }

    func testCounterexample_CE5B_SinglePointBlurTapModifiesPixels() throws {
        let src = Self.makeStripeCGImage(width: 120, height: 120)
        let before = Self.rgbaPixel(in: src, x: 60, y: 60)
        let singlePointBlur = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 60, y: 60)],
            style: AnnotationStyle(color: .black, rootWidth: 20, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )
        let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
            source: src,
            operations: [singlePointBlur],
            contentToImageTransform: .identity
        ))
        let after = Self.rgbaPixel(in: out, x: 60, y: 60)
        XCTAssertNotEqual(before.r, after.r, "Single-point blur tap silently failed to blur any pixels")
    }

    func testCounterexample_CE5D_OffscreenTextRenderBindsGraphicsContext() throws {
        let controller = AnnotationController()
        controller.setInsertionPoint(CGPoint(x: 10, y: 10))
        controller.currentStyle = AnnotationStyle(color: .red, rootWidth: 5, alpha: 1)
        controller.replaceTypingText("HELLO")

        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 200, height: 80,
            bitsPerComponent: 8, bytesPerRow: 200 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.translateBy(x: 0, y: 80)
        ctx.scaleBy(x: 1, y: -1)
        let saved = NSGraphicsContext.current
        NSGraphicsContext.current = nil
        defer { NSGraphicsContext.current = saved }

        controller.render(in: ctx, bounds: CGRect(x: 0, y: 0, width: 200, height: 80), includesPrivacyPreview: true)
        let img = try XCTUnwrap(ctx.makeImage())
        XCTAssertTrue(Self.hasNonTransparentPixel(in: img), "Offscreen text render drew zero pixels when NSGraphicsContext.current was nil")
    }

    func testProperty_CE5E_NumberedCalloutUniqueAcrossRandomUndoSequences() {
        enum Action { case begin, end, undo, clear, beginPen }
        PropertyTesting.forAll(
            "AnnotationController callout numbers strictly unique",
            trials: 250,
            seed: 0xCE05_000E,
            generate: { rng -> [Action] in
                (0..<rng.nextInt(in: 1...35)).map { _ in
                    rng.element(from: [.begin, .end, .undo, .clear, .beginPen])
                }
            }
        ) { actions in
            let c = AnnotationController()
            let p = CGPoint(x: 50, y: 50)
            for a in actions {
                switch a {
                case .begin: c.begin(at: p, tool: .numberedCallout)
                case .beginPen: c.begin(at: p, tool: .pen)
                case .end: c.end(at: p)
                case .undo: c.undo()
                case .clear: c.clear()
                }
                let nums = c.annotationSnapshot.compactMap(\.calloutNumber)
                if Set(nums).count != nums.count {
                    return "duplicate callout numbers found: \(nums)"
                }
            }
            return nil
        }
    }

    // MARK: - CE-8: SettingsStore corrupted defaults safety & domain invariants

    func testCounterexample_CE8_NegativeColorDefaultsDoNotCrashAndDomainClamped() {
        let suite = "ZoomItMac.PropertyTest.CE8.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(-1, forKey: "breakTextColorRGB")
        defaults.set(-42, forKey: "breakBackgroundColorRGB")
        defaults.set(999, forKey: "breakOpacity")
        defaults.set(-5, forKey: "breakTimerPosition")
        defaults.set(10.0, forKey: "minimumZoomFactor")
        defaults.set(2.0, forKey: "maximumZoomFactor")
        defaults.set(0.0, forKey: "typingFontSize")

        let store = UserDefaultsSettingsStore(defaults: defaults)
        let loaded = store.load()
        XCTAssertLessThanOrEqual(loaded.minimumZoomFactor, loaded.maximumZoomFactor)
        XCTAssertGreaterThanOrEqual(loaded.defaultZoomFactor, loaded.minimumZoomFactor)
        XCTAssertLessThanOrEqual(loaded.defaultZoomFactor, loaded.maximumZoomFactor)
        XCTAssertTrue((10...100).contains(loaded.breakOpacity))
        XCTAssertTrue((0...8).contains(loaded.breakTimerPosition))
        XCTAssertTrue((10...600).contains(loaded.typingFontSize))
    }

    // MARK: - CE-9 & CE-11: PreviousRegionSnipMemory & MultiDisplayTargetingPolicy

    func testProperty_CE9_PreviousRegionStandardizesAndClipsToDisplay() {
        let d1 = PreviousRegionDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scaleFactor: 2)
        PropertyTesting.forAll(
            "PreviousRegionSnipMemory unstandardized drag & bounds clipping",
            trials: 250,
            seed: 0xCE09_0001,
            generate: { rng -> (CGRect, UInt32) in
                let x = rng.nextCGFloat(in: -50...1500)
                let y = rng.nextCGFloat(in: -50...950)
                let w = rng.nextCGFloat(in: -400...400)
                let h = rng.nextCGFloat(in: -400...400)
                let id: UInt32 = rng.nextBool(probabilityTrue: 0.85) ? 1 : 999
                return (CGRect(x: x, y: y, width: w, height: h), id)
            }
        ) { (rawRect, displayID) in
            var mem = PreviousRegionSnipMemory()
            // Pre-seed valid region so we also verify invalid displayID cannot clobber it
            mem.remember(selection: CGRect(x: 10, y: 10, width: 100, height: 80), displayID: 1, displays: [d1])
            mem.remember(selection: rawRect, displayID: displayID, displays: [d1])

            let plan = mem.plan(for: [d1])
            switch plan {
            case .selectNew(let reason):
                return "valid seeded memory was clobbered into selectNew(\(reason)) by rect=\(rawRect), id=\(displayID)"
            case .reuse(let reuse):
                let maxPxW = d1.frame.width * d1.scaleFactor
                let maxPxH = d1.frame.height * d1.scaleFactor
                if reuse.pixelRect.minX < 0 || reuse.pixelRect.minY < 0 ||
                    reuse.pixelRect.maxX > maxPxW + 1 || reuse.pixelRect.maxY > maxPxH + 1 {
                    return "pixelRect \(reuse.pixelRect) escaped display pixel bounds \(maxPxW)x\(maxPxH)"
                }
                // Check negative-dimension drags fully inside display were remembered (not silently dropped!)
                let std = rawRect.standardized
                if displayID == 1 && std.width > 0 && std.height > 0 &&
                    CGRect(origin: .zero, size: d1.frame.size).contains(std) {
                    if reuse.selectionInPoints != std {
                        return "unstandardized drag \(rawRect) was dropped instead of standardized to \(std)"
                    }
                }
                return nil
            }
        }
    }

    func testProperty_CE11_FeedbackOriginNeverOverflowsLeftOfVisibleFrame() {
        PropertyTesting.forAll(
            "MultiDisplayTargetingPolicy.feedbackOrigin stays within visibleFrame",
            trials: 300,
            seed: 0xCE11_0001,
            generate: { rng -> (CGPoint, CGSize, CGRect, CGFloat) in
                let vf = CGRect(
                    x: rng.nextCGFloat(in: -500...500),
                    y: rng.nextCGFloat(in: -500...500),
                    width: rng.nextCGFloat(in: 40...1600),
                    height: rng.nextCGFloat(in: 30...1000)
                )
                let size = CGSize(width: rng.nextCGFloat(in: 20...400), height: rng.nextCGFloat(in: 20...200))
                let ptr = CGPoint(x: rng.nextCGFloat(in: vf.minX - 50...vf.maxX + 50), y: rng.nextCGFloat(in: vf.minY - 50...vf.maxY + 50))
                let margin = rng.nextCGFloat(in: 0...32)
                return (ptr, size, vf, margin)
            }
        ) { (ptr, size, vf, margin) in
            let origin = MultiDisplayTargetingPolicy.feedbackOrigin(
                nearAppKitPointer: ptr, contentSize: size, visibleFrame: vf, margin: margin
            )
            guard origin.x.isFinite && origin.y.isFinite else { return "non-finite origin" }
            if origin.x < vf.minX - 1e-4 { return "origin.x \(origin.x) < visibleFrame.minX \(vf.minX)" }
            if origin.y < vf.minY - 1e-4 { return "origin.y \(origin.y) < visibleFrame.minY \(vf.minY)" }
            return nil
        }
    }

    // MARK: - CE-10: DemoType script safety (overflow, case-insensitive paste, index invalidation)

#if !DORAZOOM_APP_STORE
    func testCounterexample_CE10_DemoTypeCleanTrailingEndAndCaseInsensitivePasteAndPauseBounds() {
        // Trailing \n[end] index invalidation crash test
        let cleaned = DemoTypeController.cleanForTesting("hello\n[end]")
        XCTAssertEqual(cleaned, "hello[end]")

        let cleanedLead = DemoTypeController.cleanForTesting("\n\n[end]")
        XCTAssertEqual(cleanedLead, "[end]")

        // Case-insensitive [PASTE]...[/PASTE]
        let tokens = DemoTypeController.tokensForTesting("[PASTE]abc[/PASTE][PAUSE:999999999999]")
        XCTAssertEqual(tokens.first, .paste("abc"))
        if case let .pause(sec) = tokens.last {
            XCTAssertLessThanOrEqual(sec, 3600, "Unbounded pause seconds would overflow Task.sleep nanoseconds")
        } else {
            XCTFail("Expected clamped pause token, got \(tokens)")
        }
    }
#endif

    // MARK: - CE-2: PanoramaStitcher safety, alpha=255, footer symmetry & randomized scroll stitching

    func testCounterexample_CE2A_PanoramaMalformedFramesNeverCrash() {
        let shortFrame = PanoramaStitcher.Frame(width: 100, height: 100, pixels: [UInt8](repeating: 0, count: 16))
        XCTAssertEqual(PanoramaStitcher.luma(shortFrame).count, 0)
        XCTAssertNil(PanoramaStitcher.stitch(frames: [shortFrame]))
        XCTAssertNil(PanoramaStitcher.stitch(frames: [shortFrame, shortFrame]))

        let zeroFrame = PanoramaStitcher.Frame(width: 0, height: 100, pixels: [])
        XCTAssertNil(PanoramaStitcher.stitch(frames: [zeroFrame]))
    }

    func testProperty_CE2_RandomizedVerticalScrollAndStickyHeaderFooter() {
        PropertyTesting.forAll(
            "PanoramaStitcher randomized vertical scroll accuracy & alpha=255",
            trials: 12,
            seed: 0xCE02_0001,
            generate: { rng -> (Int, Int, Int, Int, Int, Int) in
                let w = rng.nextInt(in: 180...320)
                let h = rng.nextInt(in: 180...260)
                let count = rng.nextInt(in: 4...7)
                let step = rng.nextInt(in: 36...72)
                let header = rng.nextBool() ? rng.nextInt(in: 24...40) : 0
                let footer = rng.nextBool() ? rng.nextInt(in: 24...40) : 0
                return (w, h, count, step, header, footer)
            }
        ) { (w, h, count, step, header, footer) in
            let frames = Self.makeSyntheticScrollFrames(
                width: w, height: h, count: count, stepY: step, headerRows: header, footerRows: footer
            )
            guard let stitched = PanoramaStitcher.stitch(frames: frames) else {
                return "stitch returned nil"
            }
            let expectedH = h + (count - 1) * step
            if abs(stitched.height - expectedH) > 4 {
                return "height \(stitched.height) drifted from expected \(expectedH)"
            }
            if stitched.width != w {
                return "width \(stitched.width) != \(w)"
            }
            if stitched.pixels.count != stitched.width * stitched.height * 4 {
                return "pixel byte count mismatch"
            }
            // Invariant: every alpha channel must be opaque 255
            for i in stride(from: 3, to: stitched.pixels.count, by: 4) {
                if stitched.pixels[i] != 255 {
                    return "non-opaque alpha \(stitched.pixels[i]) at byte \(i)"
                }
            }
            return nil
        }
    }

    // MARK: - CE-6 & CE-7: VideoClipEditor trim/audio invariants & symmetric hotkey conflict matrix

    func testProperty_CE6_VideoEditorTrimAndNonOverlappingAudioFades() {
        PropertyTesting.forAll(
            "VideoClipEditorController.mappedTrimAfterDelete preserves valid trim bounds",
            trials: 400,
            seed: 0xCE06_0001,
            generate: { rng -> (Double, Double, Double, Double, Double) in
                let total = rng.nextDouble(in: 0.2...120)
                let a = rng.nextDouble(in: 0...total)
                let b = rng.nextDouble(in: a...total)
                let delA = rng.nextDouble(in: 0...(total - 0.1))
                let delB = rng.nextDouble(in: delA...(total - 0.05))
                return (total, a, b, delA, delB)
            }
        ) { (total, trimStart, trimEnd, delStart, delEnd) in
            let delDur = max(0, delEnd - delStart)
            let newDur = max(0.05, total - delDur)
            let out = VideoClipEditorController.mappedTrimAfterDelete(
                oldTrimStart: trimStart, oldTrimEnd: trimEnd,
                deleteStart: delStart, deleteEnd: delEnd, newDuration: newDur
            )
            guard out.start.isFinite && out.end.isFinite else { return "non-finite trim" }
            guard out.start >= -1e-9 && out.end <= newDur + 1e-9 else {
                return "trim [\(out.start), \(out.end)] outside [0, \(newDur)]"
            }
            if out.end - out.start < min(0.05, newDur) - 1e-9 {
                return "collapsed trim span \(out.end - out.start) < 0.05"
            }
            return nil
        }

        PropertyTesting.forAll(
            "VideoClipEditorController.nonOverlappingAudioFadeDurations never overlap",
            trials: 400,
            seed: 0xCE06_0002,
            generate: { rng -> (Double, Bool, Bool, Double) in
                (rng.nextDouble(in: 0...10), rng.nextBool(), rng.nextBool(), rng.nextDouble(in: 0...3))
            }
        ) { (segDur, hasIn, hasOut, req) in
            let d = VideoClipEditorController.nonOverlappingAudioFadeDurations(
                segmentDuration: segDur, hasFadeIn: hasIn, hasFadeOut: hasOut, requestedFade: req
            )
            guard d.fadeIn >= 0 && d.fadeOut >= 0 else { return "negative fade" }
            guard d.fadeIn + d.fadeOut <= segDur + 1e-9 else {
                return "overlapping audio fade ramps: fadeIn=\(d.fadeIn) + fadeOut=\(d.fadeOut) > segDur=\(segDur)"
            }
            if !hasIn && d.fadeIn != 0 { return "unexpected fadeIn" }
            if !hasOut && d.fadeOut != 0 { return "unexpected fadeOut" }
            return nil
        }
    }

    func testTheorem_CE7_HotkeyConflictMatrixIsSymmetricAndComplete() {
        let slots = AppSettings.HotKeySlot.allCases
        let pairs = slots.flatMap { a in slots.filter { $0 != a }.map { (a, $0) } }
        XCTAssertTrue(slots.contains(.recordWindow))
        XCTAssertEqual(pairs.count, slots.count * (slots.count - 1))

        PropertyTesting.proveExhaustively("All distinct hotkey slot pairs detect conflicts symmetrically", domain: pairs) { pair in
            var settings = AppSettings.defaults
            // Every default hotkey is distinct; assigning slot B's current hotkey to slot A MUST conflict!
            let existing = settings.hotKey(for: pair.1)
            guard existing.code != 0 else { return nil }
            if !settings.hasHotKeyConflict(assigning: pair.0, code: existing.code, modifiers: existing.modifiers) {
                return "slot \(pair.0) failed to detect conflict with \(pair.1) (code=\(existing.code), mod=\(existing.modifiers))"
            }
            // Assigning a fresh unused shortcut MUST NOT conflict with any slot.
            if settings.hasHotKeyConflict(assigning: pair.0, code: 99, modifiers: 1 << 20) {
                return "false conflict on unused shortcut for \(pair.0)"
            }
            // Re-assigning slot A its OWN current shortcut MUST NOT self-conflict.
            let own = settings.hotKey(for: pair.0)
            if settings.hasHotKeyConflict(assigning: pair.0, code: own.code, modifiers: own.modifiers) {
                return "self-conflict on \(pair.0)"
            }
            settings.setHotKey(pair.0, code: 99, modifiers: 1 << 20)
            return settings.hotKey(for: pair.0).code == 99 ? nil : "setHotKey failed"
        }
    }

    func testProperty_CE8_SettingsStoreRoundTripAndDomainClamping() {
        let suite = "ZoomItMac.PropertyTest.CE8RT.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)

        PropertyTesting.forAll(
            "UserDefaultsSettingsStore round-trip & sanitization idempotence",
            trials: 80,
            seed: 0xCE08_0002,
            generate: { rng -> AppSettings in
                var s = AppSettings.defaults
                s.minimumZoomFactor = rng.nextCGFloat(in: -5...40)
                s.maximumZoomFactor = rng.nextCGFloat(in: -5...40)
                s.defaultZoomFactor = rng.nextCGFloat(in: -5...40)
                s.rootPenWidth = rng.nextCGFloat(in: -10...100)
                s.typingFontSize = rng.nextCGFloat(in: -5...900)
                s.demoTypeSpeed = rng.nextInt(in: -50...200)
                s.breakDurationMinutes = rng.nextInt(in: -5...2000)
                s.breakOpacity = rng.nextInt(in: -20...200)
                s.breakTimerPosition = rng.nextInt(in: -5...20)
                s.breakBackgroundMode = rng.nextInt(in: -5...10)
                s.webcamPosition = rng.nextInt(in: -5...10)
                s.webcamSize = rng.nextInt(in: -5...10)
                s.webcamShape = rng.nextInt(in: -5...10)
                s.animateZoom = rng.nextBool()
                s.smoothImage = rng.nextBool()
                s.recordSystemAudio = rng.nextBool()
                s.webcamEnabled = rng.nextBool()
                return s
            }
        ) { raw in
            store.save(raw)
            let loaded = store.load()
            let sanitized = raw.sanitized()
            guard loaded == sanitized else {
                return "round-trip mismatch: loaded != sanitized"
            }
            guard loaded.sanitized() == loaded else {
                return "sanitized() is not idempotent"
            }
            return nil
        }
    }

    // MARK: - Helpers

    private static func makeSolidCGImage(width: Int, height: Int, color: NSColor) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    private static func makeStripeCGImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2 - 4, width: width, height: 8))
        return ctx.makeImage()!
    }

    private static func rgbaPixel(in image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(
            data: &bytes, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let idx = (y * image.width + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2], bytes[idx + 3])
    }

    private static func hasNonTransparentPixel(in image: CGImage) -> Bool {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(
            data: &bytes, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 0 }
    }

    private static func makeSyntheticScrollFrames(
        width: Int, height: Int, count: Int, stepY: Int, headerRows: Int, footerRows: Int
    ) -> [PanoramaStitcher.Frame] {
        let totalH = height + (count - 1) * stepY
        var page = [UInt8](repeating: 245, count: width * totalH * 4)
        for y in 0..<totalH {
            let block = y / 18
            let inLine = (y % 18) >= 4 && (y % 18) <= 13
            for x in 0..<width {
                let idx = (y * width + x) * 4
                var r: UInt8 = 245, g: UInt8 = 245, b: UInt8 = 248
                if inLine && x > 14 && x < width - 14 {
                    let hval = (block &* 2654435761 ^ (x / 5) &* 40503) & 0xFF
                    if hval < 115 {
                        r = UInt8((block * 41 + x) & 0x7F)
                        g = UInt8((block * 67 + y) & 0x7F)
                        b = UInt8((block * 97) & 0x7F)
                    }
                }
                page[idx] = r; page[idx + 1] = g; page[idx + 2] = b; page[idx + 3] = 255
            }
        }
        return (0..<count).map { i in
            let start = i * stepY * width * 4
            var px = Array(page[start..<(start + width * height * 4)])
            if headerRows > 0 {
                for y in 0..<headerRows {
                    for x in 0..<width {
                        let idx = (y * width + x) * 4
                        let edge = ((x % 12) < 6 && y > 4 && y < headerRows - 4)
                        px[idx] = edge ? 25 : 220; px[idx + 1] = edge ? 30 : 225; px[idx + 2] = edge ? 45 : 235; px[idx + 3] = 255
                    }
                }
            }
            if footerRows > 0 {
                for y in (height - footerRows)..<height {
                    for x in 0..<width {
                        let idx = (y * width + x) * 4
                        let edge = ((x % 10) < 5 && y > height - footerRows + 3 && y < height - 3)
                        px[idx] = edge ? 35 : 215; px[idx + 1] = edge ? 40 : 218; px[idx + 2] = edge ? 50 : 222; px[idx + 3] = 255
                    }
                }
            }
            return PanoramaStitcher.Frame(width: width, height: height, pixels: px)
        }
    }
}
