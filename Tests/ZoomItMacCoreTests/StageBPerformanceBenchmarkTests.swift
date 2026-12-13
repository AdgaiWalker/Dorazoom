import Foundation
import XCTest
@testable import ZoomItMacCore

final class StageBPerformanceBenchmarkTests: XCTestCase {

    /// Proves that stationary frames during panorama capture bypass full-frame
    /// luma conversion and coarse pyramid allocation (orders-of-magnitude faster).
    func testBenchmark_StationaryPanoramaFramesRejectedInSubMillisecondAverage() async {
        let w = 1280, h = 800
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                pixels[i] = UInt8((x * 3 + y) & 0xFF)
                pixels[i + 1] = UInt8((x + y * 5) & 0xFF)
                pixels[i + 2] = UInt8((x ^ y) & 0xFF)
            }
        }
        let frame = PanoramaStitcher.Frame(width: w, height: h, pixels: pixels)
        let session = PanoramaStitcher.StreamingSession()
        let firstAccepted = await session.append(frame)
        XCTAssertTrue(firstAccepted)

        let t0 = CFAbsoluteTimeGetCurrent()
        var acceptedDupes = 0
        for _ in 0..<60 {
            if await session.append(frame) { acceptedDupes += 1 }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        XCTAssertEqual(acceptedDupes, 0)
        // 60 stationary 1280x800 frames bypass full-frame luma/pyramid work (which takes
        // >20,000ms in debug builds); allow headroom on shared virtualized CI runners.
        let budgetMs = ProcessInfo.processInfo.environment["CI"] != nil ? 3000.0 : 500.0
        XCTAssertLessThan(elapsedMs, budgetMs, "Stationary frame rejection took \(elapsedMs)ms for 60 frames")
    }

    /// Proves 100 concurrent WindowServer shareable-content requests coalesce
    /// into exactly 1 upstream IPC call (100x reduction).
    func testBenchmark_DisplayCaptureCoalescingReduces100ConcurrentIPCsToOne() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func inc() -> Int { lock.withLock { n += 1; return n } }
            func val() -> Int { lock.withLock { n } }
        }
        let calls = Counter()
        let cache = CoalescingExpiringCache<Bool, Int>(ttl: 0.25) { _ in
            try await Task.sleep(nanoseconds: 15_000_000)
            return calls.inc()
        }

        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<100 {
                group.addTask { try await cache.value(for: true) }
            }
            var out: [Int] = []
            for try await v in group { out.append(v) }
            return out
        }

        XCTAssertEqual(calls.val(), 1, "100 concurrent callers must coalesce into 1 upstream call")
        XCTAssertEqual(results.count, 100)
        XCTAssertTrue(results.allSatisfy { $0 == 1 })
    }
}
