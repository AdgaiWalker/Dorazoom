import Foundation
import XCTest
@testable import ZoomItMacCore

/// All 14 historical PanoramaStitcher regression scenarios (migrated from
/// SelfTestRunner into XCTest so every `swift test` guards them directly).
final class PanoramaRegressionTests: XCTestCase {
    private func makeFrame(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> PanoramaStitcher.Frame {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixel(x, y)
                let i = (y * width + x) * 4
                px[i] = p.0; px[i + 1] = p.1; px[i + 2] = p.2; px[i + 3] = 255
            }
        }
        return PanoramaStitcher.Frame(width: width, height: height, pixels: px)
    }

    private func hashPixel(x: Int, y: Int, lineMod: Int = 19) -> (UInt8, UInt8, UInt8) {
        var h = UInt32(x / 3) &* 747_796_405 &+ UInt32(y) &* 2_891_336_453 &+ 97
        h = ((h >> ((h >> 28) + 4)) ^ h) &* 277_803_737
        h = (h >> 22) ^ h
        let line = y % lineMod < 4 || (x + y * 5) % 53 < 7
        return (
            UInt8((h >> 16) & 0x7F) &+ (line ? 85 : 28),
            UInt8((h >> 8) & 0x7F) &+ (line ? 65 : 34),
            UInt8(h & 0x7F) &+ (line ? 50 : 40)
        )
    }

    func testBasicVerticalStitchingAndPixelAlignment() throws {
        let w = 320, h = 240, step = 40, count = 8
        let docH = h + step * (count - 1)
        let frames = (0..<count).map { f in makeFrame(width: w, height: h) { x, y in self.hashPixel(x: x, y: f * step + y) } }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertEqual(stitched.width, w)
        XCTAssertLessThanOrEqual(abs(stitched.height - docH), 4)
    }

    func testVerticalSeamKeepsSingleFramePixelsWithoutBlending() throws {
        let w = 140, h = 220, step = 44, count = 4
        let docH = h + step * (count - 1)
        let bgs: [UInt8] = [222, 212, 202, 192]
        let bandShade: UInt8 = 24
        func isBand(_ docY: Int) -> Bool {
            var hash = UInt32(truncatingIfNeeded: docY) &* 2_654_435_761
            hash ^= hash >> 15
            return (hash & 0xFF) < 22
        }
        let frames = (0..<count).map { idx in
            makeFrame(width: w, height: h) { _, y in
                let s = isBand(idx * step + y) ? bandShade : bgs[idx]
                return (s, s, s)
            }
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(abs(stitched.height - docH), 6)
        let allowed: Set<Int> = [Int(bandShade), 222, 212, 202, 192]
        for y in 0..<stitched.height {
            let v = Int(stitched.pixels[(y * w + w / 2) * 4])
            XCTAssertTrue(allowed.contains(v), "Blended intermediate pixel \(v) at y=\(y)")
        }
    }

    func testDeferredDirectionCommitRecoversFromPreScrollJitter() throws {
        let w = 160, h = 240, step = 40, realFrames = 6
        let docH = h + step * (realFrames - 1)
        var frames = [makeFrame(width: w, height: h) { x, y in self.hashPixel(x: x, y: 16 + y) }]
        for f in 0..<realFrames {
            frames.append(makeFrame(width: w, height: h) { x, y in self.hashPixel(x: x, y: f * step + y) })
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(abs(stitched.height - docH), 8)
    }

    func testNoHarmonicRepeatsOnPeriodicText() throws {
        let w = 200, h = 240, step = 40, count = 8
        let docH = h + step * (count - 1)
        let frames = (0..<count).map { f in
            makeFrame(width: w, height: h) { x, y in
                let docY = f * step + y
                let line = docY % 16 < 6
                var hash = UInt32(x) &* 2_654_435_761 &+ UInt32(docY / 16) &* 40_503
                hash ^= hash >> 13
                return (line ? 30 : 200, line ? 40 : 205, UInt8(Int(hash & 0x3F) + 180))
            }
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(stitched.height, docH + 16)
    }

    func testFixedHeaderSuppressionPreventsRepeatingHeader() throws {
        let w = 320, h = 240, headerH = 42, step = 40, count = 8
        let expectedH = h + step * (count - 1)
        let frames = (0..<count).map { f in
            makeFrame(width: w, height: h) { x, y in
                if y < headerH {
                    if y == headerH - 1 { return (20, 20, 20) }
                    if x % 53 < 18 || y % 17 < 4 { return (230, 32, 190) }
                    return (32, 34, 40)
                }
                return self.hashPixel(x: x, y: f * step + y - headerH)
            }
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(abs(stitched.height - expectedH), 4)
        var repeated = 0, sampled = 0
        for y in headerH..<stitched.height {
            for x in stride(from: 0, to: w, by: 8) {
                let i = (y * w + x) * 4
                if stitched.pixels[i] > 210 && stitched.pixels[i + 1] < 60 && stitched.pixels[i + 2] > 160 { repeated += 1 }
                sampled += 1
            }
        }
        XCTAssertLessThan(repeated * 100, max(1, sampled))
    }

    func testFixedFooterSuppressionAndMatcherIgnore() throws {
        let w = 320, h = 240, footerH = 48, step = 44, count = 8
        let expectedH = h + step * (count - 1)
        let frames = (0..<count).map { f in
            makeFrame(width: w, height: h) { x, y in
                if y >= h - footerH {
                    let fy = y - (h - footerH)
                    if fy == 0 { return (12, 12, 12) }
                    if x % 59 < 20 || fy % 13 < 4 { return (18, 108, 235) }
                    return (24, 26, 34)
                }
                return self.hashPixel(x: x, y: f * step + y, lineMod: 23)
            }
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(abs(stitched.height - expectedH), 4)
        var repeated = 0, sampled = 0
        for y in 0..<max(0, stitched.height - footerH) {
            for x in stride(from: 0, to: w, by: 8) {
                let i = (y * w + x) * 4
                if stitched.pixels[i] < 45 && stitched.pixels[i + 1] > 80 && stitched.pixels[i + 2] > 180 { repeated += 1 }
                sampled += 1
            }
        }
        XCTAssertLessThan(repeated * 100, max(1, sampled))
    }

    func testSkipsRepeatedCapturesAndRejectsStationaryRepaint() throws {
        let w = 320, h = 240, step = 40
        let positions = [0, 40, 80, 120, 160, 200, 240]
        let docH = h + step * (positions.count - 1)
        func frame(top: Int, variant: Int) -> PanoramaStitcher.Frame {
            makeFrame(width: w, height: h) { x, y in
                if variant > 0 && (260..<292).contains(x) && (32..<56).contains(y) {
                    return variant.isMultiple(of: 2) ? (250, 20, 20) : (20, 180, 250)
                }
                return self.hashPixel(x: x, y: top + y, lineMod: 23)
            }
        }
        var frames: [PanoramaStitcher.Frame] = []
        for (idx, top) in positions.enumerated() {
            frames.append(frame(top: top, variant: 0))
            if idx < positions.count - 1 {
                frames.append(frame(top: top, variant: idx + 1))
                frames.append(frame(top: top, variant: idx + 2))
            }
        }
        let stitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: frames))
        XCTAssertLessThanOrEqual(abs(stitched.height - docH), 4)

        let f0 = PanoramaStitcher.luma(frame(top: 0, variant: 0))
        let fRepaint = PanoramaStitcher.luma(frame(top: 0, variant: 1))
        XCTAssertNil(PanoramaStitcher.findShift(prevLuma: f0, curLuma: fRepaint, w: w, h: h, expected: (0, 40), axis: .vertical))
    }

    func testScrollBesideStaticSidebarAndSparseContentAndPortraitAxis() throws {
        // Static sidebar (63% static right pane, 37% scrolling left pane)
        let sw = 840, sh = 360, movingW = 310, step = 90
        func sidebarFrame(top: Int) -> PanoramaStitcher.Frame {
            makeFrame(width: sw, height: sh) { x, y in
                if x < movingW {
                    let dy = top + y, card = dy / 74, line = dy % 74
                    let left = 24 + (card % 3) * 9, tw = 150 + (card * 31 % 104)
                    let onText = (12...15).contains(line) || (28...31).contains(line) || (44...47).contains(line)
                    let shade: UInt8 = (onText && x >= left && x < min(movingW - 18, left + tw) && ((x * 5 + dy * 7) % 19) < 12)
                        ? UInt8(36 + ((x * 3 + dy * 5) & 0x1F)) : (line >= 3 && line <= 56 && x >= 12 && x < movingW - 12 ? 238 : 248)
                    return (shade, shade, shade)
                }
                let lx = x - movingW, block = (lx / 96 + y / 88) % 4
                let bevel = abs((lx % 96) - 48) / 5 + abs((y % 88) - 44) / 6
                let shade = UInt8(max(116, min(232, 205 - block * 18 - min(36, bevel))))
                return (shade, shade, shade)
            }
        }
        let sShift = PanoramaStitcher.findShift(
            prevLuma: PanoramaStitcher.luma(sidebarFrame(top: 0)),
            curLuma: PanoramaStitcher.luma(sidebarFrame(top: step)),
            w: sw, h: sh, expected: (0, step), axis: .vertical
        )
        XCTAssertLessThanOrEqual(abs((sShift?.dy ?? 0) - step), 4)

        // Locked-axis rejects short harmonic fallback (actual=30 vs expected=90)
        let lw = 260, lh = 300
        let lf0 = makeFrame(width: lw, height: lh) { x, y in self.hashPixel(x: x, y: y, lineMod: 31) }
        let lf1 = makeFrame(width: lw, height: lh) { x, y in self.hashPixel(x: x, y: 30 + y, lineMod: 31) }
        XCTAssertNil(PanoramaStitcher.findShift(
            prevLuma: PanoramaStitcher.luma(lf0), curLuma: PanoramaStitcher.luma(lf1),
            w: lw, h: lh, expected: (0, 90), axis: .vertical
        ))

        // Portrait startup axis rejects horizontal alias
        let pw = 140, ph = 320, pStep = 34
        let pFrames = (0..<6).map { idx in
            makeFrame(width: pw, height: ph) { x, y in
                let dy = idx * pStep + y, para = dy / 47, line = dy % 47
                let left = 18 + (para % 4) * 7, tw = 74 + (para * 19 % 38)
                let onText = (7...9).contains(line) || (18...20).contains(line) || (30...31).contains(line)
                var shade = (onText && x >= left && x < min(pw - 12, left + tw) && ((x + para * 5 + dy) % 13) < 8)
                    ? (36 + ((x * 3 + dy * 5) & 0x1F)) : (line == 0 && x >= left && x < left + 28 ? 94 : 248)
                if (x + (y / 5) * 3) % 24 < 9 { shade = (shade * 3 + 220) / 4 }
                if (x + 6) % 32 < 3 { shade = min(shade, 208) }
                let s = UInt8(shade)
                return (s, s, s)
            }
        }
        let pStitched = try XCTUnwrap(PanoramaStitcher.stitch(frames: pFrames))
        XCTAssertEqual(pStitched.width, pw)
        XCTAssertLessThanOrEqual(abs(pStitched.height - (ph + pStep * 5)), 8)
    }
}
