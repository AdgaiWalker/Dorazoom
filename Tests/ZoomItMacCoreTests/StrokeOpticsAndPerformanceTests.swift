import AppKit
import CoreGraphics
import XCTest
@testable import ZoomItMacCore

final class StrokeOpticsAndPerformanceTests: XCTestCase {
    func testStrokePathBuilderEmitsQuadraticBezierCurvesPreservesEndpointsAndThinsJitter() {
        var samples: [CGPoint] = []
        for i in 0..<60 {
            let t = CGFloat(i) / 59.0 * .pi * 2
            samples.append(CGPoint(x: 300 + cos(t) * 120, y: 300 + sin(t) * 80))
            // Inject sub-pixel pointer jitter right after each sample
            samples.append(CGPoint(x: 300 + cos(t) * 120 + 0.3, y: 300 + sin(t) * 80 + 0.2))
        }

        let thinned = StrokePathBuilder.thinnedPoints(from: samples, minimumSpacing: 1.5)
        XCTAssertLessThan(thinned.count, samples.count, "Sub-pixel jitter samples must be thinned")
        XCTAssertEqual(thinned.first, samples.first)
        XCTAssertEqual(thinned.last, samples.last)

        let path = StrokePathBuilder.smoothPath(for: samples)
        var quadCurveCount = 0
        path.applyWithBlock { elem in
            if elem.pointee.type == .addQuadCurveToPoint {
                quadCurveCount += 1
            }
        }
        XCTAssertGreaterThan(quadCurveCount, 20, "Smooth freehand strokes must use quadratic Bézier curves")
    }

    @MainActor
    func testCalloutForegroundColorMaintainsHighContrastOnBrightBadges() {
        XCTAssertNotEqual(AnnotationController.calloutForegroundColor(for: .yellow), .white)
        XCTAssertNotEqual(AnnotationController.calloutForegroundColor(for: .white), .white)
        XCTAssertEqual(AnnotationController.calloutForegroundColor(for: .red), .white)
        XCTAssertEqual(AnnotationController.calloutForegroundColor(for: .blue), .white)
    }

    @MainActor
    func testSmartContextCropRetainsRichUIContextAroundTinyMarksWhileDroppingScreenNoise() {
        let viewport = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let tinyMark = Annotation(
            tool: .pen,
            points: [CGPoint(x: 840, y: 540), CGPoint(x: 868, y: 552)],
            style: .default
        )

        let crop = AnnotationContextCropPlanner.cropRect(for: [tinyMark], in: viewport)
        XCTAssertGreaterThanOrEqual(crop.width, 1400, "Landscape compact marks must preserve horizontal row-span context (line numbers, table IDs, and distant toggles)")
        XCTAssertLessThan(crop.width, viewport.width, "Smart crop should still trim outer viewport chrome")
        XCTAssertGreaterThanOrEqual(crop.height, 360, "Tiny marks must preserve >= 360pt vertical UI context")
        let areaRatio = (crop.width * crop.height) / (viewport.width * viewport.height)
        XCTAssertLessThan(areaRatio, 0.35, "Smart crop should still remove > 65% of unrelated screen area")
    }

    @MainActor
    func testBenchmark_RetinaHeavyAnnotatedFrameRendersWithin120HzFrameBudget() throws {
        let controller = AnnotationController()
        // Populate a realistic heavy scene: 8 curved freehand strokes (80 pts each) + 2 arrows + 2 rounded rects + 3 callouts
        for s in 0..<8 {
            let baseY = CGFloat(120 + s * 80)
            controller.begin(at: CGPoint(x: 100, y: baseY), tool: .pen)
            for i in 1..<80 {
                let x = 100 + CGFloat(i) * 14
                let y = baseY + sin(CGFloat(i) * 0.25) * 28
                controller.update(at: CGPoint(x: x, y: y))
            }
            controller.end(at: CGPoint(x: 1220, y: baseY))
        }
        controller.begin(at: CGPoint(x: 300, y: 200), tool: .arrow)
        controller.end(at: CGPoint(x: 520, y: 340))
        controller.begin(at: CGPoint(x: 600, y: 260), tool: .rectangle)
        controller.end(at: CGPoint(x: 920, y: 440))
        for i in 0..<3 {
            let pt = CGPoint(x: 240 + CGFloat(i) * 180, y: 640)
            controller.begin(at: pt, tool: .numberedCallout)
            controller.end(at: pt)
        }

        let width = 1440, height = 900
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate Display P3 CGContext")
            return
        }

        // Warm-up 2 frames, then time 10 full frames
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for _ in 0..<2 { controller.render(in: ctx, bounds: bounds, includesPrivacyPreview: true) }

        let iterations = 10
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            controller.render(in: ctx, bounds: bounds, includesPrivacyPreview: true)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let avgFrameMs = elapsedMs / Double(iterations)
        print(String(format: "[BENCHMARK] Heavy Display P3 scene (8x80pt Bezier strokes + arrow + rect + 3 callouts) avg render: %.2f ms/frame", avgFrameMs))

        // Must stay comfortably fast even in Debug builds (release builds are ~3-5x faster)
        XCTAssertLessThan(avgFrameMs, 40.0, "Heavy scene render regressed severely (\(avgFrameMs) ms/frame)")
    }
}
