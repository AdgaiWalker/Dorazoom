import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ZoomItMacCore

/// Permanent regression tests covering privacy blur fallbacks, recoverable Clear-All undo,
/// and all 6 recurring failure modes discovered across the 9 blinded ablation replicates.
@MainActor
final class PrivacyBlurAndClearUndoTests: XCTestCase {

    // MARK: - Failure Mode 1: Exterior Secret Bleed Under Opaque Redactions

    func testBlurAdjacentToOpaqueRedactionNeverBleedsHiddenSecretOutsideBorder() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 100, height: 100,
            bitsPerComponent: 8, bytesPerRow: 100 * 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(colorSpace: p3, components: [0, 0, 0, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        ctx.setFillColor(CGColor(colorSpace: p3, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 30, y: 30, width: 40, height: 40))
        let src = try XCTUnwrap(ctx.makeImage())

        let redact = AnnotationRenderOperation(
            kind: .redactionFill,
            points: [CGPoint(x: 28, y: 28), CGPoint(x: 72, y: 72)],
            style: AnnotationStyle(color: .black, rootWidth: 6, alpha: 0.4),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )
        let blur = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)],
            style: AnnotationStyle(color: .black, rootWidth: 26, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )

        for ops in [[redact, blur], [blur, redact]] {
            let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
                source: src, operations: ops, contentToImageTransform: .identity
            ))
            XCTAssertEqual(rgba(out, 50, 50, space: p3), [0, 0, 0, 255])
            XCTAssertEqual(rgba(out, 30, 50, space: p3), [0, 0, 0, 255])
            let exterior = rgba(out, 24, 50, space: p3)
            XCTAssertLessThanOrEqual(exterior[0], 3, "Hidden white secret underneath redaction must never bleed outside border")
            XCTAssertLessThanOrEqual(exterior[1], 3)
            XCTAssertLessThanOrEqual(exterior[2], 3)
        }
    }

    // MARK: - Failure Mode 2: Display P3 Preservation & Luminance-Adaptive Fail-Closed Masking

    func testFailClosedFallbackModifiesBothPureWhiteAndPureBlackDisplayP3Sources() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let whiteP3 = try makeSecretOnBackgroundImage(
            width: 48, height: 48,
            bg: [1, 1, 1, 1],
            secret: [0.8, 0.2, 0.2, 1],
            space: p3
        )
        let blackP3 = try makeSecretOnBackgroundImage(
            width: 48, height: 48,
            bg: [0, 0, 0, 1],
            secret: [24.0 / 255.0, 24.0 / 255.0, 24.0 / 255.0, 1],
            space: p3
        )
        let tap = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 24, y: 24)],
            style: AnnotationStyle(color: .black, rootWidth: 14, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )

        let brokenRenderers: [PrivacyAnnotationCompositor.BlurFilterRenderer] = [
            { _, _, _ in nil },
            { img, _, _ in img }
        ]

        for renderer in brokenRenderers {
            let outWhite = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
                source: whiteP3, operations: [tap], contentToImageTransform: .identity, blurRenderer: renderer
            ))
            XCTAssertEqual(outWhite.colorSpace?.name, p3.name)
            XCTAssertEqual(rgba(outWhite, 24, 24, space: p3), [0, 0, 0, 255])
            XCTAssertEqual(rgba(outWhite, 2, 2, space: p3), rgba(whiteP3, 2, 2, space: p3))

            let outBlack = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
                source: blackP3, operations: [tap], contentToImageTransform: .identity, blurRenderer: renderer
            ))
            XCTAssertEqual(outBlack.colorSpace?.name, p3.name)
            XCTAssertEqual(
                rgba(outBlack, 24, 24, space: p3),
                [48, 48, 48, 255],
                "Fail-closed mask must visibly mask dark/black regions to charcoal (48,48,48) rather than no-oping with [0,0,0,1]"
            )
            XCTAssertEqual(rgba(outBlack, 2, 2, space: p3), rgba(blackP3, 2, 2, space: p3))
        }
    }

    func testDimensionMismatchBlurRendererDegradesFailClosedWithoutLeakingSecret() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let src = try makeSecretOnBackgroundImage(
            width: 48, height: 48,
            bg: [1, 1, 1, 1],
            secret: [0.9, 0.1, 0.1, 1],
            space: p3
        )
        let secretPixel = rgba(src, 24, 24, space: p3)
        let wrongSmall = try makeSecretOnBackgroundImage(
            width: 4, height: 4,
            bg: [0.9, 0.1, 0.1, 1],
            secret: [0.9, 0.1, 0.1, 1],
            space: p3
        )
        let wrongLarge = try makeSecretOnBackgroundImage(
            width: 96, height: 96,
            bg: [0.9, 0.1, 0.1, 1],
            secret: [0.9, 0.1, 0.1, 1],
            space: p3
        )
        let tap = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 24, y: 24)],
            style: AnnotationStyle(color: .black, rootWidth: 14, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )

        for mismatched in [wrongSmall, wrongLarge] {
            let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
                source: src,
                operations: [tap],
                contentToImageTransform: .identity,
                blurRenderer: { _, _, _ in mismatched }
            ))
            XCTAssertEqual(out.colorSpace?.name, p3.name)
            XCTAssertNotEqual(rgba(out, 24, 24, space: p3), secretPixel, "Wrong-dimension renderer must never leak raw secret")
            XCTAssertEqual(rgba(out, 24, 24, space: p3), [0, 0, 0, 255], "Wrong-dimension renderer must degrade fail-closed")
            XCTAssertEqual(rgba(out, 2, 2, space: p3), rgba(src, 2, 2, space: p3))
        }
    }

    func testDeterministicCPUBlurFallbackPreservesDisplayP3AndBlursEdgeClippedStrokes() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let src = makeChecker(width: 64, height: 64, space: p3)
        let edgeStroke = AnnotationRenderOperation(
            kind: .blurFreehand,
            points: [CGPoint(x: 1, y: 1), CGPoint(x: 16, y: 12)],
            style: AnnotationStyle(color: .black, rootWidth: 12, alpha: 1),
            text: "", fontSize: 20, fontName: "", rightAligned: false, calloutNumber: nil
        )

        let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
            source: src,
            operations: [edgeStroke],
            contentToImageTransform: .identity,
            blurRenderer: { crop, radius, space in
                guard let ctx = CGContext(
                    data: nil, width: crop.width, height: crop.height,
                    bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ), let ptr = ctx.data else { return nil }
                ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                let raw = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: crop.width * crop.height * 4))
                return PrivacyAnnotationCompositor.cpuBlurredImage(
                    sourceBytes: raw, width: crop.width, height: crop.height, radius: radius, colorSpace: space
                )
            }
        ))

        XCTAssertEqual(out.colorSpace?.name, p3.name)
        XCTAssertNotEqual(rgba(out, 6, 5, space: p3), rgba(src, 6, 5, space: p3))
        XCTAssertEqual(rgba(out, 60, 60, space: p3), rgba(src, 60, 60, space: p3))
    }

    // MARK: - Failure Mode 6: Single-Point Tap in Both Live Preview & Scaled Privacy Composite

    func testSinglePointTapRendersVisibleLivePreviewAndFinalCompositeUnderScaleTransform() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let controller = AnnotationController()
        controller.currentTool = .blur
        controller.currentStyle = AnnotationStyle(color: .red, rootWidth: 12, alpha: 1)
        controller.begin(at: CGPoint(x: 20, y: 20))
        controller.end(at: CGPoint(x: 20, y: 20))

        let previewCtx = try XCTUnwrap(CGContext(
            data: nil, width: 60, height: 60,
            bitsPerComponent: 8, bytesPerRow: 60 * 4,
            space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        previewCtx.clear(CGRect(x: 0, y: 0, width: 60, height: 60))
        controller.render(in: previewCtx, bounds: CGRect(x: 0, y: 0, width: 60, height: 60), includesPrivacyPreview: true)
        let previewImg = try XCTUnwrap(previewCtx.makeImage())
        XCTAssertGreaterThan(rgba(previewImg, 20, 40, space: p3)[3], 0, "Single-point tap must render visible live preview dot")

        let src = makeChecker(width: 80, height: 80, space: p3)
        let out = try XCTUnwrap(PrivacyAnnotationCompositor.composite(
            source: src,
            operations: controller.privacyRenderPlanSnapshot,
            contentToImageTransform: CGAffineTransform(scaleX: 2.0, y: 2.0)
        ))
        XCTAssertNotEqual(rgba(out, 40, 40, space: p3), rgba(src, 40, 40, space: p3))
        XCTAssertEqual(rgba(out, 2, 2, space: p3), rgba(src, 2, 2, space: p3))
    }

    // MARK: - Failure Modes 3 & 4: Recoverable Clear-All Lifecycle, Aborted Gestures & Callout Continuity

    func testClearUndoRestoresAnnotationsAndPreservesCalloutSequenceEvenAfterPriorUndo() {
        let c = AnnotationController()
        c.begin(at: CGPoint(x: 10, y: 10), tool: .numberedCallout); c.end(at: CGPoint(x: 15, y: 15))
        c.begin(at: CGPoint(x: 30, y: 30), tool: .numberedCallout); c.end(at: CGPoint(x: 35, y: 35))
        c.replaceTypingText("Important note")
        XCTAssertEqual(c.annotationSnapshot.count, 3)

        c.clear()
        c.clear()
        XCTAssertTrue(c.annotationSnapshot.isEmpty)
        XCTAssertTrue(c.canUndo)

        c.undo()
        XCTAssertEqual(c.annotationSnapshot.count, 3)
        XCTAssertEqual(c.annotationSnapshot.compactMap(\.calloutNumber), [1, 2])
        XCTAssertEqual(c.annotationSnapshot.last?.text, "Important note")

        c.begin(at: CGPoint(x: 50, y: 50), tool: .numberedCallout); c.end(at: CGPoint(x: 55, y: 55))
        XCTAssertEqual(c.annotationSnapshot.compactMap(\.calloutNumber), [1, 2, 3])
    }

    func testAbortedInProgressGestureAfterClearPreservesUndoRecovery() {
        let c = AnnotationController()
        c.begin(at: CGPoint(x: 10, y: 10), tool: .pen)
        c.update(at: CGPoint(x: 40, y: 40))
        c.end(at: CGPoint(x: 40, y: 40))
        c.clear()

        c.begin(at: CGPoint(x: 15, y: 15), tool: .pen)
        c.cancelInProgress()
        XCTAssertTrue(c.canUndo, "Aborted in-progress gesture before commit must not destroy clear-undo snapshot")

        c.undo()
        XCTAssertEqual(c.annotationSnapshot.count, 1)
    }

    func testUndoDuringActiveInProgressCalloutAfterClearNeverDuplicatesCalloutNumber() {
        let c = AnnotationController()
        c.begin(at: .zero, tool: .numberedCallout); c.end(at: CGPoint(x: 10, y: 10))
        c.begin(at: .zero, tool: .numberedCallout); c.end(at: CGPoint(x: 20, y: 20))
        c.clear()

        c.begin(at: CGPoint(x: 30, y: 30), tool: .numberedCallout)
        c.undo()
        c.end(at: CGPoint(x: 35, y: 35))
        c.begin(at: CGPoint(x: 50, y: 50), tool: .numberedCallout); c.end(at: CGPoint(x: 55, y: 55))

        XCTAssertEqual(c.annotationSnapshot.compactMap(\.calloutNumber), [1, 2, 3, 4])
    }

    func testNewCommittedStrokeOrTextSupersedesClearSnapshotAndResetPurgesAcrossSessions() {
        let c = AnnotationController()
        c.begin(at: .zero, tool: .numberedCallout); c.end(at: CGPoint(x: 10, y: 10))
        c.clear()

        c.begin(at: .zero, tool: .numberedCallout); c.end(at: CGPoint(x: 25, y: 25))
        XCTAssertEqual(c.annotationSnapshot.compactMap(\.calloutNumber), [1])
        c.undo()
        XCTAssertTrue(c.annotationSnapshot.isEmpty)
        c.undo()
        XCTAssertTrue(c.annotationSnapshot.isEmpty)

        c.begin(at: .zero, tool: .pen); c.end(at: CGPoint(x: 12, y: 12))
        c.clear()
        c.replaceTypingText("Fresh text")
        c.undo()
        XCTAssertTrue(c.annotationSnapshot.isEmpty)

        c.begin(at: .zero, tool: .pen); c.end(at: CGPoint(x: 12, y: 12))
        c.clear()
        c.reset()
        XCTAssertFalse(c.canUndo)
        c.undo()
        XCTAssertTrue(c.annotationSnapshot.isEmpty)
    }

    // MARK: - Helpers

    private func makeSecretOnBackgroundImage(
        width: Int,
        height: Int,
        bg: [CGFloat],
        secret: [CGFloat],
        space: CGColorSpace
    ) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: bg)))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: secret)))
        ctx.fill(CGRect(x: width / 2 - 2, y: height / 2 - 2, width: 4, height: 4))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeChecker(width: Int, height: Int, space: CGColorSpace) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let white = ((x / 2) + (y / 2)) % 2 == 0
                let v: UInt8 = white ? 250 : 12
                let i = (y * width + x) * 4
                bytes[i] = v; bytes[i + 1] = white ? 20 : 240; bytes[i + 2] = v; bytes[i + 3] = 255
            }
        }
        let ctx = CGContext(
            data: &bytes, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }

    private func rgba(_ image: CGImage, _ x: Int, _ y: Int, space: CGColorSpace) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(
            data: &bytes, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let i = (y * image.width + x) * 4
        return [bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]
    }
}
