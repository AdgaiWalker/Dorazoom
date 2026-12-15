import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import ZoomItMacCore

final class PerformanceOverhaulBenchmarkTests: XCTestCase {
    @MainActor
    func testBenchmark_AllHotPaths() async {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        // 1. CPU Fail-Closed Privacy Blur (1200x600 Display P3 ROI)
        let roiW = 1200, roiH = 600
        var roiBytes = [UInt8](repeating: 255, count: roiW * roiH * 4)
        for i in stride(from: 0, to: roiBytes.count, by: 4) {
            let p = i >> 2
            roiBytes[i] = UInt8((p * 7) & 0xFF)
            roiBytes[i + 1] = UInt8((p * 13) & 0xFF)
            roiBytes[i + 2] = UInt8((p * 29) & 0xFF)
            roiBytes[i + 3] = 255
        }
        _ = PrivacyAnnotationCompositor.cpuBlurredImage(sourceBytes: roiBytes, width: roiW, height: roiH, radius: 14, colorSpace: p3)
        let tBlur0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5 {
            let out = PrivacyAnnotationCompositor.cpuBlurredImage(sourceBytes: roiBytes, width: roiW, height: roiH, radius: 14, colorSpace: p3)
            XCTAssertNotNil(out)
        }
        let cpuBlurMs = (CFAbsoluteTimeGetCurrent() - tBlur0) * 1000.0 / 5.0

        // 2. Multi-stroke PrivacyAnnotationCompositor on 3456x2234 Display P3 (8 blur strokes)
        let bigW = 3456, bigH = 2234
        let bigCtx = CGContext(
            data: nil, width: bigW, height: bigH, bitsPerComponent: 8, bytesPerRow: 0,
            space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        bigCtx.setFillColor(NSColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1).cgColor)
        bigCtx.fill(CGRect(x: 0, y: 0, width: bigW, height: bigH))
        bigCtx.setFillColor(NSColor.white.cgColor)
        for i in 0..<8 {
            bigCtx.fill(CGRect(x: 200, y: 200 + i * 220, width: 420, height: 36))
        }
        let bigImg = bigCtx.makeImage()!
        let blurController = AnnotationController()
        blurController.currentStyle.rootWidth = 24
        for i in 0..<8 {
            let y = CGFloat(218 + i * 220)
            blurController.begin(at: CGPoint(x: 200, y: y), tool: .blur)
            blurController.update(at: CGPoint(x: 410, y: y))
            blurController.end(at: CGPoint(x: 620, y: y))
        }
        let blurOps = blurController.renderPlanSnapshot
        let tComp0 = CFAbsoluteTimeGetCurrent()
        let compOut = PrivacyAnnotationCompositor.composite(
            source: bigImg,
            operations: blurOps,
            contentToImageTransform: .identity
        )
        let multiBlurMs = (CFAbsoluteTimeGetCurrent() - tComp0) * 1000.0
        XCTAssertNotNil(compOut)

        // 3. 120Hz AnnotationController heavy scene with Highlighter + 16 Bezier strokes
        let drawCtrl = AnnotationController()
        for s in 0..<16 {
            let y = CGFloat(60 + s * 50)
            drawCtrl.begin(at: CGPoint(x: 80, y: y), tool: .pen)
            for i in 1..<70 {
                drawCtrl.update(at: CGPoint(x: 80 + CGFloat(i) * 18, y: y + sin(CGFloat(i) * 0.25) * 18))
            }
            drawCtrl.end(at: CGPoint(x: 1340, y: y))
        }
        drawCtrl.currentStyle.color = .yellow
        drawCtrl.currentStyle.rootWidth = 22
        drawCtrl.begin(at: CGPoint(x: 200, y: 300), tool: .highlighter)
        drawCtrl.end(at: CGPoint(x: 420, y: 300))

        let drawBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let drawCtx = CGContext(
            data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
            space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        drawCtrl.render(in: drawCtx, bounds: drawBounds, includesPrivacyPreview: true)
        let tDraw0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<10 {
            drawCtrl.render(in: drawCtx, bounds: drawBounds, includesPrivacyPreview: true)
        }
        let drawFrameMs = (CFAbsoluteTimeGetCurrent() - tDraw0) * 1000.0 / 10.0

        // 4. SecretRedactionScanner on 600 realistic IDE/config lines
        var observations: [RecognizedTextBox] = []
        observations.reserveCapacity(600)
        for i in 0..<600 {
            let line: String
            switch i % 60 {
            case 10: line = "OPENAI_API_KEY=sk-proj-9kLmN2pQrStUvWxYz4567890AbCdEf"
            case 25: line = "Contact support@acme-corp.io for billing invoice #\(i)"
            case 40: line = "let token = self.getToken(for: userId) // safe code expression"
            default: line = "    func processOrderRow_\(i)(amount: Int, retry: Bool) -> Bool { return amount > \(i) }"
            }
            observations.append(RecognizedTextBox(text: line, boundingBox: CGRect(x: 40, y: CGFloat(i * 20), width: 640, height: 18)))
        }
        _ = SecretRedactionScanner.detectSecrets(in: observations)
        let tScan0 = CFAbsoluteTimeGetCurrent()
        var foundCount = 0
        for _ in 0..<5 {
            foundCount = SecretRedactionScanner.detectSecrets(in: observations).count
        }
        let secretScanMs = (CFAbsoluteTimeGetCurrent() - tScan0) * 1000.0 / 5.0
        XCTAssertEqual(foundCount, 20)

        // 5. PanoramaStitcher StreamingSession 20 scrolling frames (960x640) + finish()
        let pw = 960, ph = 640
        let totalH = ph + 20 * 120
        var world = [UInt8](repeating: 255, count: pw * totalH * 4)
        for y in 0..<totalH {
            let band = (y / 24)
            for x in 0..<pw {
                let idx = (y * pw + x) * 4
                let v = UInt8(((x * 5 + y * 3 + band * 41) ^ (y >> 2)) & 0xFF)
                world[idx] = v
                world[idx + 1] = UInt8((Int(v) + band * 17) & 0xFF)
                world[idx + 2] = UInt8((Int(v) ^ (x >> 1)) & 0xFF)
                world[idx + 3] = 255
            }
        }
        let frames: [PanoramaStitcher.Frame] = (0..<20).map { i in
            let startRow = i * 120
            let startByte = startRow * pw * 4
            let slice = Array(world[startByte..<(startByte + ph * pw * 4)])
            return PanoramaStitcher.Frame(width: pw, height: ph, pixels: slice)
        }
        let tPano0 = CFAbsoluteTimeGetCurrent()
        let panoSession = PanoramaStitcher.StreamingSession()
        for f in frames { _ = await panoSession.append(f) }
        let stitched = await panoSession.finish()
        let panoMs = (CFAbsoluteTimeGetCurrent() - tPano0) * 1000.0
        XCTAssertNotNil(stitched)

        print(String(format: "[OVERHAUL-BENCH] 1. cpuBlurredImage(1200x600 P3): %.2f ms", cpuBlurMs))
        print(String(format: "[OVERHAUL-BENCH] 2. PrivacyCompositor(8 blurs on 3456x2234 P3): %.2f ms", multiBlurMs))
        print(String(format: "[OVERHAUL-BENCH] 3. AnnotationController.render(16 Bezier + highlight): %.2f ms/frame", drawFrameMs))
        print(String(format: "[OVERHAUL-BENCH] 4. SecretRedactionScanner(600 lines): %.2f ms", secretScanMs))
        print(String(format: "[OVERHAUL-BENCH] 5. PanoramaStitcher(20x 960x640 stream+finish): %.2f ms", panoMs))
    }
}
