import CoreGraphics
import XCTest
@testable import ZoomItMacCore

final class RefactorVerificationTests: XCTestCase {
    func testLatestFrameSlotCoalescesBackpressureToSingleLatestValue() {
        let slot = LatestFrameSlot<Int>()
        XCTAssertTrue(slot.store(1), "First store should schedule a drain")
        for i in 2...100 {
            XCTAssertFalse(slot.store(i), "Subsequent stores before drain must coalesce without scheduling extra tasks")
        }
        XCTAssertEqual(slot.take(), 100, "Drain must yield only the newest frame")
        XCTAssertNil(slot.take(), "Second drain must be empty")
        XCTAssertTrue(slot.store(101), "Store after drain must schedule again")
        XCTAssertEqual(slot.take(), 101)
    }

    func testSharedGPUContextPreservesDisplayP3ColorSpace() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let img = try XCTUnwrap(ctx.makeImage())
        let preferred = SharedGPUContext.preferredColorSpace(for: img)
        XCTAssertEqual(preferred.name, CGColorSpace.displayP3)
    }

    @MainActor
    func testCursorVisibilityGuardBalancesMultipleTokens() {
        let guardObj = CursorVisibilityGuard.shared
        guardObj.releaseAll()
        XCTAssertFalse(guardObj.isHidden)

        let t1 = guardObj.acquireHiddenCursor()
        let t2 = guardObj.acquireHiddenCursor()
        XCTAssertTrue(guardObj.isHidden)

        guardObj.releaseHiddenCursor(t1)
        XCTAssertTrue(guardObj.isHidden, "Cursor stays hidden while second token is active")

        guardObj.releaseHiddenCursor(t2)
        XCTAssertFalse(guardObj.isHidden, "Cursor unhides once all tokens are released")

        // Double-release is a safe no-op.
        guardObj.releaseHiddenCursor(t2)
        XCTAssertFalse(guardObj.isHidden)
    }

    func testVirtualKeyCodeSingleSourceOfTruthConsistency() {
        XCTAssertEqual(VirtualKeyCode.displayNames[0], "A")
        XCTAssertEqual(VirtualKeyCode.menuKeyEquivalents[0], "a")
        XCTAssertEqual(ShortcutBadgeFormatter.keyNames[36], "Return")
        XCTAssertEqual(VirtualKeyCode.displayNames.count, VirtualKeyCode.menuKeyEquivalents.count)
    }

    func testStreamingPanoramaSessionMatchesVerticalScrollHeightAndDropsDuplicates() async throws {
        let w = 240, h = 180, totalH = 540, step = 45
        // Deterministic textured vertical strip so FFT & MAD lock accurately.
        func makeStripFrame(offsetY: Int) -> PanoramaStitcher.Frame {
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                let gy = offsetY + y
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    px[i] = UInt8((gy * 7 + x * 3) & 0xFF)
                    px[i + 1] = UInt8(((gy / 12) * 37 + (x / 8) * 19) & 0xFF)
                    px[i + 2] = UInt8(((gy * 13) ^ (x * 5)) & 0xFF)
                    px[i + 3] = 255
                }
            }
            return PanoramaStitcher.Frame(width: w, height: h, pixels: px)
        }

        let session = PanoramaStitcher.StreamingSession()
        var accepted = 0
        for offset in stride(from: 0, through: totalH - h, by: step) {
            let f = makeStripFrame(offsetY: offset)
            if await session.append(f) { accepted += 1 }
            // Feeding an identical duplicate immediately must be rejected.
            let dupAccepted = await session.append(f)
            XCTAssertFalse(dupAccepted)
        }
        XCTAssertEqual(accepted, (totalH - h) / step + 1)

        let t0 = ProcessInfo.processInfo.systemUptime
        let finished = await session.finish()
        let result = try XCTUnwrap(finished)
        let finishMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0

        XCTAssertEqual(result.width, w)
        XCTAssertTrue(abs(result.height - totalH) <= 4, "Expected height ~\(totalH), got \(result.height)")
        XCTAssertLessThan(finishMs, 100.0, "Streaming finish() should complete in <100ms, took \(finishMs)ms")
    }
}
