import Accelerate
import Foundation

private final class FFTSetupCache: @unchecked Sendable {
    static let shared = FFTSetupCache()
    private let lock = NSLock()
    private var setups: [vDSP_Length: FFTSetup] = [:]
    func setup(for log2n: vDSP_Length) -> FFTSetup? {
        lock.lock(); defer { lock.unlock() }
        if let s = setups[log2n] { return s }
        guard let s = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        setups[log2n] = s; return s
    }
}

/// High-speed scrolling-capture stitcher using multi-stripe 1D FFT
/// cross-correlation (`vDSP_fft_zrip`), coarse-to-fine pyramid search, and
/// edge-masked MAD verification. Free of AppKit/ScreenCaptureKit dependencies.
public enum PanoramaStitcher {
    public struct Frame: Sendable {
        public let width: Int
        public let height: Int
        public var pixels: [UInt8]
        public init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width; self.height = height; self.pixels = pixels
        }
        var isValid: Bool { width > 0 && height > 0 && pixels.count >= width * height * 4 }
    }

    enum Axis: Sendable { case vertical, horizontal }
    struct Shift: Sendable { let dx: Int; let dy: Int; let axis: Axis }

    // MARK: - Duplicate filter & luma

    static func frameDifference(_ a: Frame, _ b: Frame, sampleStep: Int = 6) -> (avgDiff: Double, changedFraction: Double) {
        guard a.isValid, b.isValid, a.width == b.width, a.height == b.height else { return (.greatestFiniteMagnitude, 1) }
        let w = a.width, h = a.height, stride = w * 4, mx = max(4, w / 40), my = max(4, h / 40), step = max(1, sampleStep)
        guard w - mx > mx, h - my > my else { return (.greatestFiniteMagnitude, 1) }
        var total = 0, changed = 0, samples = 0
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for y in Swift.stride(from: my, to: h - my, by: step) {
                    let row = y * stride
                    for x in Swift.stride(from: mx, to: w - mx, by: step) {
                        let i = row + x * 4
                        let d = abs(Int(pa[i]) - Int(pb[i])) + abs(Int(pa[i + 1]) - Int(pb[i + 1])) + abs(Int(pa[i + 2]) - Int(pb[i + 2]))
                        total += d; samples += 1; if d > 30 { changed += 1 }
                    }
                }
            }
        }
        return samples > 0 ? (Double(total) / Double(samples * 3), Double(changed) / Double(samples)) : (.greatestFiniteMagnitude, 1)
    }

    static func isNearDuplicate(_ a: Frame, _ b: Frame) -> Bool {
        let diff = frameDifference(a, b)
        guard diff.avgDiff < 6.0 && diff.changedFraction < 0.005 else { return false }
        let aL = luma(a), bL = luma(b)
        guard !aL.isEmpty, aL.count == bL.count else { return true }
        if looksLikeSmallShift(aL, bL, a.width, a.height) { return false }
        if constantContentFraction(aL, a.width, a.height) > 0.58 && constantContentFraction(bL, b.width, b.height) > 0.58 {
            let info = informativeLumaDifference(aL, bL, a.width, a.height)
            if info.count > 0 && info.avgDiff >= 8 { return false }
        }
        return true
    }

    private static let lumaMatrixRGBA: [Int16] = [77, 150, 29, 0]

    public static func luma(_ frame: Frame) -> [UInt8] {
        guard frame.isValid else { return [] }
        let count = frame.width * frame.height
        var out = [UInt8](repeating: 0, count: count)
        let err = frame.pixels.withUnsafeBytes { sb in
            out.withUnsafeMutableBytes { db in
                guard let s = sb.baseAddress, let d = db.baseAddress else { return kvImageNullPointerArgument }
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: s), height: vImagePixelCount(frame.height), width: vImagePixelCount(frame.width), rowBytes: frame.width * 4)
                var dst = vImage_Buffer(data: d, height: vImagePixelCount(frame.height), width: vImagePixelCount(frame.width), rowBytes: frame.width)
                return vImageMatrixMultiply_ARGB8888ToPlanar8(&src, &dst, lumaMatrixRGBA, 256, nil, 0, vImage_Flags(kvImageNoFlags))
            }
        }
        if err == kvImageNoError { return out }
        frame.pixels.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                for p in 0..<count {
                    let i = p * 4, r = Int(s[i]), g = Int(s[i + 1]), b = Int(s[i + 2])
                    d[p] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
                }
            }
        }
        return out
    }

    private struct CoarsePlane { let luma: [UInt8]; let edge: [UInt8]; let w: Int; let h: Int }

    private static func makeCoarse(_ luma: [UInt8], _ w: Int, _ h: Int, scale: Int) -> CoarsePlane {
        let dw = max(1, w / scale), dh = max(1, h / scale)
        var out = [UInt8](repeating: 0, count: dw * dh), edge = [UInt8](repeating: 0, count: dw * dh)
        let err = luma.withUnsafeBytes { sb in
            out.withUnsafeMutableBytes { db in
                guard let s = sb.baseAddress, let d = db.baseAddress else { return kvImageNullPointerArgument }
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: s), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var dst = vImage_Buffer(data: d, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: dw)
                return vImageScale_Planar8(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        if err != kvImageNoError {
            for y in 0..<dh {
                let sy = min(h - 1, y * scale + scale / 2) * w, dr = y * dw
                for x in 0..<dw { out[dr + x] = luma[sy + min(w - 1, x * scale + scale / 2)] }
            }
        }
        out.withUnsafeBufferPointer { o in
            edge.withUnsafeMutableBufferPointer { e in
                for y in 0..<max(0, dh - 1) {
                    let row = y * dw
                    for x in 0..<max(0, dw - 1) {
                        let i = row + x, v = Int(o[i])
                        e[i] = UInt8(min(255, abs(v - Int(o[i + 1])) + abs(v - Int(o[i + dw]))))
                    }
                }
            }
        }
        return CoarsePlane(luma: out, edge: edge, w: dw, h: dh)
    }

    static func regionEdgeEnergy(_ luma: [UInt8], _ w: Int, _ h: Int, yRange: Range<Int>) -> Int {
        let sy = max(1, yRange.lowerBound), ey = min(h, yRange.upperBound)
        guard luma.count == w * h, w > 2, ey > sy else { return 0 }
        var total = 0, samples = 0
        luma.withUnsafeBufferPointer { p in
            for y in Swift.stride(from: sy, to: ey, by: 3) {
                let row = y * w
                for x in Swift.stride(from: 1, to: w, by: 3) {
                    let i = row + x, v = Int(p[i])
                    total += abs(v - Int(p[i - 1])) + abs(v - Int(p[i - w])); samples += 1
                }
            }
        }
        return samples > 0 ? total / samples : 0
    }

    static func stationaryTopRows(_ prev: [UInt8], _ cur: [UInt8], _ w: Int, _ h: Int) -> Int {
        stationaryEdgeRows(prev, cur, w, h, fromBottom: false)
    }

    static func stationaryBottomRows(_ prev: [UInt8], _ cur: [UInt8], _ w: Int, _ h: Int) -> Int {
        stationaryEdgeRows(prev, cur, w, h, fromBottom: true)
    }

    private static func stationaryEdgeRows(_ prev: [UInt8], _ cur: [UInt8], _ w: Int, _ h: Int, fromBottom: Bool) -> Int {
        let maxRows = h / 4
        guard prev.count == cur.count, prev.count == w * h, w > 0, maxRows >= 8 else { return 0 }
        let margin = max(2, w / 40), step = max(1, w / 80)
        var last = -1, gap = 0
        prev.withUnsafeBufferPointer { pp in
            cur.withUnsafeBufferPointer { pc in
                for r in 0..<maxRows {
                    let row = (fromBottom ? h - 1 - r : r) * w
                    var total = 0, count = 0
                    for x in Swift.stride(from: margin, to: w - margin, by: step) {
                        total += abs(Int(pp[row + x]) - Int(pc[row + x])); count += 1
                    }
                    let diff = count > 0 ? Double(total) / Double(count) : .greatestFiniteMagnitude
                    if diff <= 4 { last = r; gap = 0 }
                    else if last >= 0 && gap < 3 { gap += 1 }
                    else if last >= 0 || r > 8 { break }
                }
            }
        }
        let rows = last + 1
        guard rows >= (fromBottom ? 8 : max(16, h / 32)) else { return 0 }
        let clamped = min(maxRows, rows + 3)
        let energy = regionEdgeEnergy(prev, w, h, yRange: fromBottom ? (h - clamped)..<h : 0..<clamped)
        return energy >= (fromBottom ? (clamped >= 40 ? 1 : 3) : (clamped >= 40 ? 6 : 8)) ? clamped : 0
    }

    static func constantContentFraction(_ luma: [UInt8], _ w: Int, _ h: Int) -> Double {
        guard luma.count == w * h, w > 8, h > 8 else { return 0 }
        let step = max(4, min(w, h) / 60), r = 2
        var constant = 0, total = 0
        luma.withUnsafeBufferPointer { p in
            for y in Swift.stride(from: r, to: h - r, by: step) {
                for x in Swift.stride(from: r, to: w - r, by: step) {
                    let c = Int(p[y * w + x])
                    var maxDev = 0
                    for ny in Swift.stride(from: -r, through: r, by: 2) where maxDev <= 3 {
                        for nx in Swift.stride(from: -r, through: r, by: 2) where maxDev <= 3 {
                            maxDev = max(maxDev, abs(Int(p[(y + ny) * w + x + nx]) - c))
                        }
                    }
                    total += 1; if maxDev <= 3 { constant += 1 }
                }
            }
        }
        return total > 0 ? Double(constant) / Double(total) : 0
    }

    static func informativeLumaDifference(_ prev: [UInt8], _ cur: [UInt8], _ w: Int, _ h: Int) -> (avgDiff: Double, count: Int) {
        guard prev.count == cur.count, prev.count == w * h, w > 8, h > 8 else { return (0, 0) }
        let step = max(2, min(w, h) / 140)
        var total = 0, count = 0
        prev.withUnsafeBufferPointer { pp in
            cur.withUnsafeBufferPointer { pc in
                for y in Swift.stride(from: 1, to: h - 1, by: step) {
                    let row = y * w
                    for x in Swift.stride(from: 1, to: w - 1, by: step) {
                        let i = row + x, pl = Int(pp[i]), cl = Int(pc[i])
                        if abs(pl - Int(pp[i + 1])) + abs(pl - Int(pp[i + w])) >= 4 || abs(cl - Int(pc[i + 1])) + abs(cl - Int(pc[i + w])) >= 4 {
                            total += abs(cl - pl); count += 1
                        }
                    }
                }
            }
        }
        return count > 0 ? (Double(total) / Double(count), count) : (0, 0)
    }

    private static func looksLikeSmallShift(_ prevLuma: [UInt8], _ curLuma: [UInt8], _ w: Int, _ h: Int) -> Bool {
        let scale = min(w, h) >= 240 ? 4 : 2
        let p = makeCoarse(prevLuma, w, h, scale: scale), c = makeCoarse(curLuma, w, h, scale: scale)
        let dw = p.w, dh = p.h
        guard dw >= 8, dh >= 8 else { return false }
        let maxDy = max(1, 16 / scale), maxDx = max(0, 8 / scale), mx = max(2, dw / 20), my = max(2, dh / 20)
        func score(_ dx: Int, _ dy: Int) -> Double? {
            let ow = dw - 2 * mx - abs(dx), oh = dh - 2 * my - abs(dy)
            guard ow > dw / 4, oh > dh / 4 else { return nil }
            let px = mx + max(0, -dx), cx = mx + max(0, dx), py = my + max(0, -dy), cy = my + max(0, dy)
            var total = 0, samples = 0
            for y in Swift.stride(from: 0, to: oh, by: 2) {
                let pr = (py + y) * dw + px, cr = (cy + y) * dw + cx
                for x in Swift.stride(from: 0, to: ow, by: 2) { total += abs(Int(p.luma[pr + x]) - Int(c.luma[cr + x])); samples += 1 }
            }
            return samples >= 200 ? Double(total) / Double(samples) : nil
        }
        guard let stationary = score(0, 0), stationary >= 4 else { return false }
        var best = stationary, bestShift = (0, 0)
        for dy in -maxDy...maxDy {
            for dx in -maxDx...maxDx where dx != 0 || dy != 0 {
                if let cand = score(dx, dy), cand < best { best = cand; bestShift = (dx, dy) }
            }
        }
        return (bestShift.0 != 0 || bestShift.1 != 0) && best + 2 <= stationary && best * 100 <= stationary * 85 && best <= 25
    }

    // MARK: - 1D Multi-Stripe FFT Cross-Correlation

    private static func fftTopShifts(prev: [[Float]], cur: [[Float]], lo: Int, hi: Int, minOverlap: Int, topK: Int) -> [Int] {
        guard let length = prev.first?.count, length >= 16, lo <= hi else { return [] }
        var fftN = 1; while fftN < length * 2 { fftN <<= 1 }
        let log2n = vDSP_Length(Int(log2(Double(fftN)))), halfN = fftN / 2
        guard let setup = FFTSetupCache.shared.setup(for: log2n) else { return [] }

        var accum = [Float](repeating: 0, count: hi - lo + 1)
        var aR = [Float](repeating: 0, count: halfN), aI = [Float](repeating: 0, count: halfN)
        var bR = [Float](repeating: 0, count: halfN), bI = [Float](repeating: 0, count: halfN)
        var pad = [Float](repeating: 0, count: fftN)
        var dp = [Float](repeating: 0, count: length), dc = [Float](repeating: 0, count: length)

        for idx in 0..<prev.count {
            var mP: Float = 0, mC: Float = 0, nP: Float = 0, nC: Float = 0
            vDSP_meanv(prev[idx], 1, &mP, vDSP_Length(length)); vDSP_meanv(cur[idx], 1, &mC, vDSP_Length(length))
            var nmP = -mP, nmC = -mC
            vDSP_vsadd(prev[idx], 1, &nmP, &dp, 1, vDSP_Length(length)); vDSP_vsadd(cur[idx], 1, &nmC, &dc, 1, vDSP_Length(length))
            vDSP_svesq(dp, 1, &nP, vDSP_Length(length)); vDSP_svesq(dc, 1, &nC, vDSP_Length(length))
            let denom = sqrt(nP * nC); guard denom > 1e-3 else { continue }

            aR.withUnsafeMutableBufferPointer { ar in aI.withUnsafeMutableBufferPointer { ai in
                bR.withUnsafeMutableBufferPointer { br in bI.withUnsafeMutableBufferPointer { bi in
                    var sA = DSPSplitComplex(realp: ar.baseAddress!, imagp: ai.baseAddress!)
                    var sB = DSPSplitComplex(realp: br.baseAddress!, imagp: bi.baseAddress!)
                    func fwd(_ src: [Float], into split: inout DSPSplitComplex) {
                        for i in 0..<length { pad[i] = src[i] }
                        for i in length..<fftN { pad[i] = 0 }
                        pad.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(halfN)) }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    }
                    fwd(dp, into: &sA); fwd(dc, into: &sB)
                    let dcV = sA.realp[0] * sB.realp[0], nyqV = sA.imagp[0] * sB.imagp[0]
                    vDSP_zvmul(&sB, 1, &sA, 1, &sA, 1, vDSP_Length(halfN), -1)
                    sA.realp[0] = dcV; sA.imagp[0] = nyqV
                    vDSP_fft_zrip(setup, &sA, 1, log2n, FFTDirection(FFT_INVERSE))
                    pad.withUnsafeMutableBytes { vDSP_ztoc(&sA, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(halfN)) }
                } }
            } }
            let inv = 1.0 / (Float(fftN * 2) * denom)
            for s in lo...hi where s != 0 {
                let ov = length - abs(s); guard ov >= minOverlap else { continue }
                accum[s - lo] += pad[s >= 0 ? s : fftN + s] * inv * (Float(length) / Float(ov))
            }
        }

        var ranked: [(Int, Float)] = []
        for i in 0..<accum.count {
            let s = lo + i, v = accum[i]
            if s != 0 && length - abs(s) >= minOverlap && v > 0 && (i == 0 || v >= accum[i - 1]) && (i == accum.count - 1 || v >= accum[i + 1]) {
                ranked.append((s, v))
            }
        }
        ranked.sort { $0.1 > $1.1 }
        var out: [Int] = []
        for (s, _) in ranked where !out.contains(where: { abs($0 - s) <= 3 }) {
            out.append(s); if out.count >= topK { break }
        }
        return out
    }

    private static func stripeProfiles(_ luma: [UInt8], _ w: Int, _ h: Int, y0: Int, y1: Int, axis: Axis) -> [[Float]] {
        let margin = max(2, w / 25), stripes = 4
        if axis == .vertical {
            let len = y1 - y0, usableW = w - 2 * margin
            guard len >= 16, usableW >= 8 else { return [] }
            let sw = max(2, usableW / stripes), xStep = max(1, sw / 24)
            var means = Array(repeating: [Float](repeating: 0, count: len), count: stripes)
            var edges = means
            luma.withUnsafeBufferPointer { p in
                for r in 0..<len {
                    let row = (y0 + r) * w
                    for s in 0..<stripes {
                        let sx0 = margin + s * sw, sx1 = min(w - margin - 1, sx0 + sw)
                        var sumL = 0, sumE = 0, cnt = 0
                        for x in Swift.stride(from: sx0, to: sx1, by: xStep) {
                            let v = Int(p[row + x]); sumL += v; sumE += abs(Int(p[row + x + 1]) - v); cnt += 1
                        }
                        if cnt > 0 { let inv = 1.0 / Float(cnt); means[s][r] = Float(sumL) * inv; edges[s][r] = Float(sumE) * inv }
                    }
                }
            }
            return means + edges
        }
        let len = w - 2 * margin
        guard len >= 16, y1 - y0 >= 8 else { return [] }
        let sh = max(2, (y1 - y0) / stripes), yStep = max(1, sh / 24)
        var means = Array(repeating: [Float](repeating: 0, count: len), count: stripes)
        var edges = means
        luma.withUnsafeBufferPointer { p in
            for s in 0..<stripes {
                let sy0 = y0 + s * sh, sy1 = min(y1 - 1, sy0 + sh)
                var cnt = 0
                for y in Swift.stride(from: sy0, to: sy1, by: yStep) {
                    let row = y * w, next = (y + 1) * w
                    for k in 0..<len {
                        let x = margin + k, v = Int(p[row + x])
                        means[s][k] += Float(v); edges[s][k] += Float(abs(Int(p[next + x]) - v))
                    }
                    cnt += 1
                }
                if cnt > 0 {
                    var inv = 1.0 / Float(cnt)
                    vDSP_vsmul(means[s], 1, &inv, &means[s], 1, vDSP_Length(len))
                    vDSP_vsmul(edges[s], 1, &inv, &edges[s], 1, vDSP_Length(len))
                }
            }
        }
        return means + edges
    }

    // MARK: - Verification & Axis Scan

    static func sad(prev: [UInt8], cur: [UInt8], w: Int, h: Int, dx: Int, dy: Int, step: Int,
                    ignoreTopRows: Int = 0, ignoreBottomRows: Int = 0) -> (score: Double, overlap: Int) {
        let x0 = max(0, -dx), x1 = min(w, w - dx)
        let y0 = max(max(max(0, -dy), ignoreTopRows), ignoreTopRows - dy)
        let y1 = min(min(h - ignoreBottomRows, h - dy), h - ignoreBottomRows - dy)
        guard x1 > x0, y1 > y0 else { return (.greatestFiniteMagnitude, 0) }
        var total = 0, count = 0
        prev.withUnsafeBufferPointer { pp in
            cur.withUnsafeBufferPointer { pc in
                for y in Swift.stride(from: y0, to: y1, by: step) {
                    let cr = y * w, pr = (y + dy) * w
                    for x in Swift.stride(from: x0, to: x1, by: step) {
                        total += abs(Int(pc[cr + x]) - Int(pp[pr + x + dx])); count += 1
                    }
                }
            }
        }
        return count > 0 ? (Double(total) / Double(count), count) : (.greatestFiniteMagnitude, 0)
    }

    private static func maskedMAD(prev: [UInt8], cur: [UInt8], w: Int, h: Int, dx: Int, dy: Int,
                                  step: Int, useMask: Bool, ignoreTop: Int, ignoreBot: Int) -> Double? {
        let x0 = max(4, -dx), x1 = min(w - 5, w - dx - 1)
        let y0 = max(max(max(4, -dy), ignoreTop), ignoreTop - dy)
        let y1 = min(min(min(h - 5, h - dy - 1), h - ignoreBot - 1), h - ignoreBot - dy - 1)
        let ySpan = y1 - y0, fixed = ignoreTop + ignoreBot
        guard x1 - x0 >= w / 4, ySpan >= h / 4 else { return nil }
        if fixed > 0 && dy != 0 && ySpan < max(1, h - fixed) / 2 { return nil }
        var total = 0, samples = 0
        prev.withUnsafeBufferPointer { pp in
            cur.withUnsafeBufferPointer { pc in
                for y in Swift.stride(from: y0, to: y1, by: step) {
                    let cr = y * w, pr = (y + dy) * w
                    for x in Swift.stride(from: x0, to: x1, by: step) {
                        let ci = cr + x, pi = pr + x + dx, cv = Int(pc[ci]), pv = Int(pp[pi])
                        if !useMask || abs(cv - Int(pc[ci + 1])) + abs(cv - Int(pc[ci + w])) >= 4 || abs(pv - Int(pp[pi + 1])) + abs(pv - Int(pp[pi + w])) >= 4 {
                            total += abs(cv - pv); samples += 1
                        }
                    }
                }
            }
        }
        return samples >= (useMask ? 20 : 100) ? Double(total) / Double(samples) : nil
    }

    static func coherentShiftSupport(prev: [UInt8], cur: [UInt8], w: Int, h: Int, dx: Int, dy: Int,
                                     ignoreTopRows: Int = 0, ignoreBottomRows: Int = 0) -> Bool {
        let x0 = max(1, -dx), x1 = min(w - 1, w - dx)
        let y0 = max(max(max(1, -dy), ignoreTopRows), ignoreTopRows - dy)
        let y1 = min(min(h - ignoreBottomRows - 1, h - dy), h - ignoreBottomRows - dy)
        guard prev.count == cur.count, w > 8, h > 8, dx != 0 || dy != 0, x1 > x0, y1 > y0 else { return false }
        let vertical = abs(dy) >= abs(dx)
        let (o0, o1, i0, i1) = vertical ? (y0, y1, x0, x1) : (x0, x1, y0, y1)
        let oStep = max(2, (o1 - o0) / 100), iStep = max(4, (i1 - i0) / 80)
        let minSupport = max(8, max(1, (o1 - o0 + oStep - 1) / oStep) / 5)
        let minInner = max(6, (i1 - i0) / (iStep * 40))
        var support = 0
        prev.withUnsafeBufferPointer { pp in
            cur.withUnsafeBufferPointer { pc in
                for o in Swift.stride(from: o0, to: o1, by: oStep) {
                    var sameTot = 0, shiftTot = 0, samples = 0
                    for i in Swift.stride(from: i0, to: i1, by: iStep) {
                        let (x, y) = vertical ? (i, o) : (o, i)
                        let ci = y * w + x, cv = Int(pc[ci]), sd = abs(cv - Int(pp[ci]))
                        if sd > 8 { sameTot += sd; shiftTot += abs(cv - Int(pp[(y + dy) * w + x + dx])); samples += 1 }
                    }
                    if samples >= minInner && shiftTot + max(10 * samples, sameTot / 8) < sameTot { support += 1 }
                }
            }
        }
        return support >= minSupport
    }

    static func refineWindow(prev: [UInt8], cur: [UInt8], w: Int, h: Int,
                             dxCenter: Int, dyCenter: Int, dxRadius: Int, dyRadius: Int,
                             ignoreTopRows: Int = 0, ignoreBottomRows: Int = 0) -> (dx: Int, dy: Int, score: Double) {
        var best = (dx: dxCenter, dy: dyCenter, score: Double.greatestFiniteMagnitude)
        let step = max(2, min(w, h) / 160) | 1
        let minOv = max(1, (w * max(1, h - ignoreTopRows - ignoreBottomRows)) / (10 * step * step))
        for dy in (dyCenter - dyRadius)...(dyCenter + dyRadius) {
            for dx in (dxCenter - dxRadius)...(dxCenter + dxRadius) {
                let r = sad(prev: prev, cur: cur, w: w, h: h, dx: dx, dy: dy, step: step, ignoreTopRows: ignoreTopRows, ignoreBottomRows: ignoreBottomRows)
                if r.overlap >= minOv && r.score < best.score { best = (dx, dy, r.score) }
            }
        }
        return best
    }

    static func axisScan(prev: [UInt8], cur: [UInt8], w: Int, h: Int, ignoreTopRows: Int,
                         ignoreBottomRows: Int? = nil,
                         lockedAxis: Axis? = nil, center: Int? = nil, radius: Int? = nil) -> (axis: Axis, shift: Int)? {
        guard prev.count == cur.count, prev.count == w * h, w > 8, h > 8 else { return nil }
        let ignoredBot = ignoreBottomRows ?? stationaryBottomRows(prev, cur, w, h)
        let scanRange = max(8, (min(w, h) * 3) / 4)
        let verifyStep = max(2, min(w, h) / 85) | 1
        let coarseScale = max(2, min(w, h) / 80)
        var lazyCoarse: (CoarsePlane, CoarsePlane)?
        func getCoarse() -> (CoarsePlane, CoarsePlane) {
            if let c = lazyCoarse { return c }
            let b = (makeCoarse(prev, w, h, scale: coarseScale), makeCoarse(cur, w, h, scale: coarseScale))
            lazyCoarse = b; return b
        }

        func bestAlong(_ axis: Axis, center: Int? = nil, radius: Int? = nil) -> (shift: Int, score: Double)? {
            let maxR = max(8, axis == .vertical ? min(scanRange, h - ignoreTopRows - ignoredBot - max(8, h / 8)) : scanRange)
            let lo = center.flatMap { c in radius.map { max(-maxR, c - $0) } } ?? -maxR
            let hi = center.flatMap { c in radius.map { min(maxR, c + $0) } } ?? maxR
            guard lo <= hi else { return nil }
            let span = hi - lo + 1
            var candidates: Set<Int> = []
            if span <= 40 {
                for s in lo...hi where s != 0 { candidates.insert(s) }
            } else {
                let y0 = ignoreTopRows, y1 = max(y0 + 16, h - ignoredBot)
                let pProf = stripeProfiles(prev, w, h, y0: y0, y1: y1, axis: axis)
                let cProf = stripeProfiles(cur, w, h, y0: y0, y1: y1, axis: axis)
                for s in fftTopShifts(prev: pProf, cur: cProf, lo: lo, hi: hi, minOverlap: max(16, (pProf.first?.count ?? 0) / 4), topK: 8) { candidates.insert(s) }
                if let center, center != 0, center >= lo, center <= hi { candidates.insert(center) }

                // Only build the coarse pyramid when FFT + predicted center do not already
                // produce a crisp match, avoiding 2x full-frame vImageScale_Planar8 per frame.
                let fftBestScore = candidates.compactMap { s in
                    maskedMAD(prev: prev, cur: cur, w: w, h: h, dx: axis == .horizontal ? s : 0, dy: axis == .vertical ? s : 0,
                              step: verifyStep, useMask: true, ignoreTop: ignoreTopRows, ignoreBot: ignoredBot)
                }.min()
                if fftBestScore == nil || fftBestScore! > 10.0 {
                    let (pC, cC) = getCoarse()
                    let cTop = ignoreTopRows / coarseScale, cBot = ignoredBot / coarseScale
                    var cScored: [(Int, Double)] = []
                    for s in (lo / coarseScale)...(hi / coarseScale) where s != 0 {
                        let dx = axis == .horizontal ? s : 0, dy = axis == .vertical ? s : 0
                        let x0 = max(1, -dx), x1 = min(pC.w - 1, pC.w - dx)
                        let cy0 = max(max(max(1, -dy), cTop), cTop - dy), cy1 = min(min(min(pC.h - 1, pC.h - dy), pC.h - cBot), pC.h - cBot - dy)
                        guard x1 - x0 >= max(4, pC.w / 4), cy1 - cy0 >= max(4, pC.h / 4) else { continue }
                        var tot = 0, cnt = 0
                        for y in Swift.stride(from: cy0, to: cy1, by: 2) {
                            let cr = y * pC.w, pr = (y + dy) * pC.w
                            for x in Swift.stride(from: x0, to: x1, by: 2) {
                                if pC.edge[pr + x + dx] >= 6 || cC.edge[cr + x] >= 6 { tot += abs(Int(cC.luma[cr + x]) - Int(pC.luma[pr + x + dx])); cnt += 1 }
                            }
                        }
                        if cnt >= 10 { cScored.append((max(lo, min(hi, s * coarseScale)), Double(tot) / Double(cnt))) }
                    }
                    for (s, _) in cScored.sorted(by: { $0.1 < $1.1 }).prefix(5) where s != 0 { candidates.insert(s) }
                }
            }

            func eval(useMask: Bool) -> (Int, Double)? {
                let scored = candidates.compactMap { s -> (Int, Double)? in
                    maskedMAD(prev: prev, cur: cur, w: w, h: h, dx: axis == .horizontal ? s : 0, dy: axis == .vertical ? s : 0,
                              step: verifyStep, useMask: useMask, ignoreTop: ignoreTopRows, ignoreBot: ignoredBot).map { (s, $0) }
                }.sorted { $0.1 < $1.1 }
                guard var best = scored.first else { return nil }
                if span > 40 {
                    for seed in scored.prefix(3) {
                        var curS = seed.0, curScore = seed.1, stepR = max(1, coarseScale / 2)
                        while stepR >= 1 {
                            var improved = true
                            while improved {
                                improved = false
                                for s in [curS - stepR, curS + stepR] where s != 0 && s >= lo && s <= hi {
                                    if let sc = maskedMAD(prev: prev, cur: cur, w: w, h: h, dx: axis == .horizontal ? s : 0, dy: axis == .vertical ? s : 0,
                                                          step: verifyStep, useMask: useMask, ignoreTop: ignoreTopRows, ignoreBot: ignoredBot), sc < curScore {
                                        curScore = sc; curS = s; improved = true
                                    }
                                }
                            }
                            if stepR == 1 { break }; stepR /= 2
                        }
                        if curScore < best.1 { best = (curS, curScore) }
                    }
                }
                return best
            }
            return eval(useMask: true) ?? eval(useMask: false)
        }

        if let lockedAxis { return (bestAlong(lockedAxis, center: center, radius: radius) ?? bestAlong(lockedAxis)).map { (lockedAxis, $0.0) } }
        let v = bestAlong(.vertical), hor = bestAlong(.horizontal)
        guard let v else { return hor.map { (.horizontal, $0.0) } }
        guard let hor else { return (.vertical, v.0) }
        let hAdv = hor.1 < v.1 ? v.1 - hor.1 : 0
        let vWins = v.1 <= hor.1 || hAdv <= max(8.0, v.1 / 8.0) || (h >= w * 2 && hAdv < max(16.0, v.1 / 3.0))
        return vWins ? (.vertical, v.0) : (.horizontal, hor.0)
    }

    // MARK: - Fixed overlay & Shift Search

    static func rowRGBDifference(_ a: Frame, _ b: Frame, yA: Int, yB: Int, sampleStep: Int = 4) -> Double {
        guard a.isValid, b.isValid, a.width == b.width, a.height == b.height,
              (0..<a.height).contains(yA), (0..<a.height).contains(yB) else { return .greatestFiniteMagnitude }
        let w = a.width, m = max(2, w / 40), step = max(sampleStep, w / 90)
        guard w - m > m else { return .greatestFiniteMagnitude }
        var total = 0, count = 0
        a.pixels.withUnsafeBufferPointer { pa in b.pixels.withUnsafeBufferPointer { pb in
            let rA = yA * w * 4, rB = yB * w * 4
            for x in Swift.stride(from: m, to: w - m, by: step) {
                let ia = rA + x * 4, ib = rB + x * 4
                total += abs(Int(pa[ia]) - Int(pb[ib])) + abs(Int(pa[ia + 1]) - Int(pb[ib + 1])) + abs(Int(pa[ia + 2]) - Int(pb[ib + 2]))
                count += 3
            }
        } }
        return count > 0 ? Double(total) / Double(count) : .greatestFiniteMagnitude
    }

    private static func fixedEdgeHeight(frames: [Frame], indices: [Int], steps: [(x: Int, y: Int)], axis: Axis?, w: Int, h: Int, fromBottom: Bool) -> Int {
        let maxBand = h / 4
        guard axis == .vertical, indices.count == steps.count, indices.count >= 3, maxBand >= 12 else { return 0 }
        var support = [Int](repeating: 0, count: maxBand), stationary = support
        let kStep = max(1, (indices.count - 1) / 5)
        for k in Swift.stride(from: 1, to: indices.count, by: kStep) {
            let stepY = steps[k].y
            guard abs(stepY) >= max(4, h / 40), abs(stepY) < h / 2 else { continue }
            let prev = frames[indices[k - 1]], cur = frames[indices[k]]
            for r in 0..<maxBand {
                let y = fromBottom ? h - 1 - r : r
                let same = rowRGBDifference(cur, prev, yA: y, yB: y)
                let shifted: Double
                if (0..<h).contains(y + stepY) { shifted = rowRGBDifference(cur, prev, yA: y, yB: y + stepY) }
                else if (0..<h).contains(y - stepY) { shifted = rowRGBDifference(prev, cur, yA: y, yB: y - stepY) }
                else { continue }
                guard same.isFinite, shifted.isFinite else { continue }
                support[r] += 1
                if same <= 8 && shifted >= max(24, same + 14) { stationary[r] += 1 }
            }
        }
        var last = -1, gaps = 0
        for r in 0..<maxBand {
            if support[r] >= 2 && stationary[r] * 3 >= support[r] * 2 { last = r; gaps = 0 }
            else if last >= 0 && gaps < 4 { gaps += 1 }
            else if last >= 0 || r > 8 { break }
        }
        return last + 1 >= 12 && last + 1 < maxBand ? min(maxBand, last + 5) : 0
    }

    static func findShift(
        prevLuma: [UInt8],
        curLuma: [UInt8],
        w: Int,
        h: Int,
        expected: (dx: Int, dy: Int)?,
        axis: Axis?,
        knownIgnoreTop: Int? = nil,
        knownIgnoreBottom: Int? = nil
    ) -> Shift? {
        guard prevLuma.count == curLuma.count, prevLuma.count == w * h, w > 0, h > 0 else { return nil }
        let scale = min(w, h) >= 240 ? 4 : 2
        let ignoredTop = knownIgnoreTop ?? stationaryTopRows(prevLuma, curLuma, w, h)
        let ignoredBot = knownIgnoreBottom ?? stationaryBottomRows(prevLuma, curLuma, w, h)
        let minProgress = max(1, min(max(1, w / scale), max(1, h / scale)) / 30)
        let stationary = sad(prev: prevLuma, cur: curLuma, w: w, h: h, dx: 0, dy: 0, step: max(scale, min(w, h) / 90),
                             ignoreTopRows: ignoredTop, ignoreBottomRows: ignoredBot).score
        if stationary <= 2 {
            let constant = constantContentFraction(prevLuma, w, h) > 0.58 && constantContentFraction(curLuma, w, h) > 0.58
            let info = constant ? informativeLumaDifference(prevLuma, curLuma, w, h) : (avgDiff: 0.0, count: 0)
            if !(constant && info.count > 0 && info.avgDiff >= 1) { return nil }
        }

        func finish(_ a: Axis, raw: Int) -> Shift? {
            let isV = a == .vertical, r = min(4, max(2, scale))
            let ref = refineWindow(prev: prevLuma, cur: curLuma, w: w, h: h, dxCenter: isV ? 0 : raw, dyCenter: isV ? raw : 0,
                                   dxRadius: isV ? 0 : r, dyRadius: isV ? r : 0, ignoreTopRows: isV ? ignoredTop : 0, ignoreBottomRows: isV ? ignoredBot : 0)
            let ok = ref.score.isFinite && stationary.isFinite && (
                (stationary <= 1 ? ref.score + 0.25 < stationary : (ref.score + 1 < stationary && ref.score * 100 < stationary * 92))
                || coherentShiftSupport(prev: prevLuma, cur: curLuma, w: w, h: h, dx: ref.dx, dy: ref.dy, ignoreTopRows: ignoredTop, ignoreBottomRows: ignoredBot)
            )
            return ok ? Shift(dx: ref.dx, dy: ref.dy, axis: a) : nil
        }

        if let axis {
            let expP = axis == .vertical ? (expected?.dy ?? 0) : (expected?.dx ?? 0)
            // Predictive velocity fast path: when scrolling smoothly at steady speed,
            // verify the predicted shift first to avoid running FFT + coarse pyramid.
            if abs(expP) >= max(minProgress * scale, 4) {
                let isV = axis == .vertical
                let pred = sad(
                    prev: prevLuma, cur: curLuma, w: w, h: h,
                    dx: isV ? 0 : expP, dy: isV ? expP : 0,
                    step: max(scale, min(w, h) / 90),
                    ignoreTopRows: isV ? ignoredTop : 0,
                    ignoreBottomRows: isV ? ignoredBot : 0
                )
                if pred.overlap >= 200 && pred.score <= 6.0 && pred.score * 4 < stationary {
                    if let locked = finish(axis, raw: expP) {
                        return locked
                    }
                }
            }
            let rad = max(minProgress * scale * 3, abs(expP) / 2 + scale * 4)
            func usable(_ s: Int) -> Bool {
                abs(s) >= max(minProgress, 2) && abs(s) > max(minProgress * scale, abs(expP) / 2) && (expP == 0 || (s > 0) == (expP > 0))
            }
            if let win = axisScan(prev: prevLuma, cur: curLuma, w: w, h: h, ignoreTopRows: ignoredTop, ignoreBottomRows: ignoredBot, lockedAxis: axis, center: expP, radius: rad), usable(win.shift) {
                return finish(axis, raw: win.shift)
            }
            if let full = axisScan(prev: prevLuma, cur: curLuma, w: w, h: h, ignoreTopRows: ignoredTop, ignoreBottomRows: ignoredBot, lockedAxis: axis), usable(full.shift) {
                return finish(axis, raw: full.shift)
            }
            return nil
        }
        guard let dec = axisScan(prev: prevLuma, cur: curLuma, w: w, h: h, ignoreTopRows: ignoredTop, ignoreBottomRows: ignoredBot), abs(dec.shift) >= minProgress else { return nil }
        return finish(dec.axis, raw: dec.shift)
    }

    // MARK: - Composition

    public static func stitch(frames: [Frame], progress: ((Int) -> Void)? = nil, isCancelled: (() -> Bool)? = nil) -> Frame? {
        guard let first = frames.first, first.isValid else { return nil }
        let w = first.width, h = first.height
        if frames.count == 1 { return first }
        let startIndex = frames.count > 12 ? 1 : 0
        guard frames[startIndex].isValid, frames[startIndex].width == w, frames[startIndex].height == h else { return nil }

        var refLuma = luma(frames[startIndex])
        var prevLuma = refLuma
        var indices = [startIndex], origins: [(x: Int, y: Int)] = [(0, 0)], steps: [(x: Int, y: Int)] = [(0, 0)]
        var expected: (dx: Int, dy: Int)?, axis: Axis?, committedSign = 0, confirmed = false, accepted: [Int] = []
        let minProgress = max(8, min(w, h) / 30)

        for i in (startIndex + 1)..<frames.count {
            if isCancelled?() == true { return nil }
            progress?(5 + i * 85 / frames.count)
            guard frames[i].isValid, frames[i].width == w, frames[i].height == h else { continue }
            let curLuma = luma(frames[i])
            defer { prevLuma = curLuma }
            var expOverride: (dx: Int, dy: Int)?
            var shift = findShift(prevLuma: refLuma, curLuma: curLuma, w: w, h: h, expected: expected, axis: confirmed ? axis : nil)
            if shift == nil, confirmed, let axis, let expected, i > startIndex + 1,
               prevLuma.count == w * h,
               let adj = findShift(prevLuma: prevLuma, curLuma: curLuma, w: w, h: h, expected: expected, axis: axis) {
                let expP = axis == .horizontal ? expected.dx : expected.dy, adjP = axis == .horizontal ? adj.dx : adj.dy
                let maxTot = (axis == .horizontal ? w : h) - minProgress
                if (expP == 0 || adjP == 0 || (expP > 0) == (adjP > 0)) && abs(adjP) >= max(4, minProgress / 2) && abs(adjP) <= min(maxTot, max(abs(expP) * 2, minProgress * 6)) {
                    let rec = max(-maxTot, min(maxTot, adjP * max(1, i - indices.last!)))
                    shift = axis == .horizontal ? Shift(dx: rec, dy: 0, axis: .horizontal) : Shift(dx: 0, dy: rec, axis: .vertical)
                    expOverride = (adj.dx, adj.dy)
                }
            }
            guard let shift, shift.dx != 0 || shift.dy != 0 else { continue }
            let primary = shift.axis == .horizontal ? shift.dx : shift.dy, sign = primary > 0 ? 1 : -1, absStep = abs(primary)
            if absStep < minProgress { continue }
            if confirmed, accepted.count >= 3 {
                let med = accepted.sorted()[accepted.count / 2]
                if absStep > max(med * 3, med + 64) { continue }
            }
            if committedSign == 0 { committedSign = sign; axis = shift.axis }
            else if sign != committedSign {
                if !confirmed {
                    let pivot = indices.last!
                    refLuma = luma(frames[pivot]); origins = [(0, 0)]; steps = [(0, 0)]; indices = [pivot]
                    expected = nil; committedSign = 0; axis = nil; accepted.removeAll()
                }
                continue
            } else { confirmed = true }

            let last = origins.last!
            origins.append((last.x + shift.dx, last.y + shift.dy))
            steps.append((shift.dx, shift.dy)); indices.append(i)
            expected = expOverride ?? (shift.dx, shift.dy); accepted.append(absStep); refLuma = curLuma
        }

        let minX = origins.map(\.x).min() ?? 0, minY = origins.map(\.y).min() ?? 0
        let canvasW = (origins.map { $0.x + w }.max() ?? w) - minX, canvasH = (origins.map { $0.y + h }.max() ?? h) - minY
        guard canvasW > 0, canvasH > 0 else { return nil }
        var canvas = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
        let resolvedAxis = axis ?? .vertical
        let headerH = fixedEdgeHeight(frames: frames, indices: indices, steps: steps, axis: axis, w: w, h: h, fromBottom: false)
        let footerH = fixedEdgeHeight(frames: frames, indices: indices, steps: steps, axis: axis, w: w, h: h, fromBottom: true)

        if resolvedAxis == .vertical && canvasW == w {
            var rowWritten = [Bool](repeating: false, count: canvasH)
            for (k, idx) in indices.enumerated() {
                if isCancelled?() == true { return nil }
                let oy = origins[k].y - minY, top = k == 0 ? 0 : headerH, yEnd = h - (k == indices.count - 1 ? 0 : footerH), rowBytes = w * 4
                frames[idx].pixels.withUnsafeBufferPointer { ps in canvas.withUnsafeMutableBufferPointer { pd in
                    let sb = ps.baseAddress!, db = pd.baseAddress!
                    for y in top..<yEnd {
                        let dy = oy + y; guard dy >= 0 && dy < canvasH && !rowWritten[dy] else { continue }
                        let dstRow = db.advanced(by: dy * rowBytes)
                        dstRow.update(from: sb.advanced(by: y * rowBytes), count: rowBytes)
                        dstRow.withMemoryRebound(to: UInt32.self, capacity: w) { for x in 0..<w { $0[x] |= 0xFF00_0000 } }
                        rowWritten[dy] = true
                    }
                } }
            }
            if rowWritten.contains(false) {
                var written = [Bool](repeating: false, count: canvasW * canvasH)
                for y in 0..<canvasH where rowWritten[y] { written.replaceSubrange((y * canvasW)..<((y + 1) * canvasW), with: repeatElement(true, count: canvasW)) }
                repairUnwritten(dst: &canvas, written: &written, dstW: canvasW, dstH: canvasH)
            }
            progress?(100); return Frame(width: canvasW, height: canvasH, pixels: canvas)
        }

        var written = [Bool](repeating: false, count: canvasW * canvasH)
        let feather = max(1, min(3, (resolvedAxis == .horizontal ? w : h) / 120))
        for (k, idx) in indices.enumerated() {
            if isCancelled?() == true { return nil }
            let ox = origins[k].x - minX, oy = origins[k].y - minY
            let top = k == 0 ? 0 : headerH, yEnd = h - (k == indices.count - 1 ? 0 : footerH), stepX = steps[k].x
            frames[idx].pixels.withUnsafeBufferPointer { ps in canvas.withUnsafeMutableBufferPointer { pd in
                for y in top..<yEnd {
                    let dy = oy + y; guard (0..<canvasH).contains(dy) else { continue }
                    let sRow = y * w * 4, dRow = dy * canvasW
                    for x in 0..<w {
                        let dx = ox + x; guard (0..<canvasW).contains(dx) else { continue }
                        let si = sRow + x * 4, wi = dRow + dx, di = wi * 4
                        if !written[wi] {
                            pd[di] = ps[si]; pd[di + 1] = ps[si + 1]; pd[di + 2] = ps[si + 2]; pd[di + 3] = 255; written[wi] = true; continue
                        }
                        guard resolvedAxis == .horizontal else { continue }
                        let wt: Double = stepX >= 0
                            ? (x >= w - stepX ? 1 : (x > w - stepX - feather ? Double(x - (w - stepX - feather)) / Double(feather) : 0))
                            : (x < -stepX ? 1 : (x < -stepX + feather ? 1 - Double(x + stepX) / Double(feather) : 0))
                        guard wt > 0 else { continue }
                        if wt >= 1 { pd[di] = ps[si]; pd[di + 1] = ps[si + 1]; pd[di + 2] = ps[si + 2]; pd[di + 3] = 255 }
                        else {
                            let ow = 1 - wt
                            pd[di] = UInt8(Double(ps[si]) * wt + Double(pd[di]) * ow)
                            pd[di + 1] = UInt8(Double(ps[si + 1]) * wt + Double(pd[di + 1]) * ow)
                            pd[di + 2] = UInt8(Double(ps[si + 2]) * wt + Double(pd[di + 2]) * ow)
                            pd[di + 3] = 255
                        }
                    }
                }
            } }
        }
        if written.contains(false) { repairUnwritten(dst: &canvas, written: &written, dstW: canvasW, dstH: canvasH) }
        progress?(100)
        return Frame(width: canvasW, height: canvasH, pixels: canvas)
    }

    /// Row-major unwritten-pixel repair: preserves spatial locality and avoids
    /// column-major L1/TLB thrashing on large panoramas.
    private static func repairUnwritten(dst: inout [UInt8], written: inout [Bool], dstW: Int, dstH: Int) {
        guard dstW > 0, dstH > 0 else { return }
        var aboveY = [Int](repeating: -1, count: dstW)
        var nextBelowY = [Int](repeating: -1, count: dstW)
        var belowScannedTo = [Int](repeating: 0, count: dstW)

        dst.withUnsafeMutableBufferPointer { dp in
            written.withUnsafeMutableBufferPointer { wp in
                guard let db = dp.baseAddress, let wb = wp.baseAddress else { return }
                for y in 0..<dstH {
                    let rowBase = y * dstW
                    for x in 0..<dstW {
                        let idx = rowBase + x
                        if wb[idx] {
                            aboveY[x] = y
                            continue
                        }
                        let aY = aboveY[x]
                        var bY = nextBelowY[x]
                        if bY <= y {
                            var scan = max(y + 1, belowScannedTo[x])
                            bY = -1
                            while scan < dstH {
                                if wb[scan * dstW + x] { bY = scan; break }
                                scan += 1
                            }
                            belowScannedTo[x] = scan
                            nextBelowY[x] = bY
                        }
                        guard aY >= 0 || bY >= 0 else { continue }
                        let fc = idx * 4
                        if aY >= 0 && bY >= 0 && bY > aY {
                            let num = y - aY, den = bY - aY
                            let ac = (aY * dstW + x) * 4, bc = (bY * dstW + x) * 4
                            db[fc] = UInt8((Int(db[ac]) * (den - num) + Int(db[bc]) * num) / den)
                            db[fc + 1] = UInt8((Int(db[ac + 1]) * (den - num) + Int(db[bc + 1]) * num) / den)
                            db[fc + 2] = UInt8((Int(db[ac + 2]) * (den - num) + Int(db[bc + 2]) * num) / den)
                        } else {
                            let sc = ((aY >= 0 ? aY : bY) * dstW + x) * 4
                            db[fc] = db[sc]; db[fc + 1] = db[sc + 1]; db[fc + 2] = db[sc + 2]
                        }
                        db[fc + 3] = 255
                        wb[idx] = true
                    }
                }
            }
        }
    }

    /// Streaming incremental stitcher that aligns incoming frames during scroll
    /// capture, caches per-frame luma (avoiding duplicate luma computation), and
    /// immediately appends new downward vertical strips in chunked buffers while
    /// discarding raw frames — eliminating O(N²) array reallocations and 2× warm-up work.
    public actor StreamingSession {
        private var width = 0
        private var height = 0
        private var acceptedCount = 0
        private var lastFrame: Frame?
        private var lastLuma: [UInt8] = []
        private var refLuma: [UInt8] = []
        private var expected: (dx: Int, dy: Int)?
        private var acceptedSteps: [Int] = []
        private var streamingVertical = false
        private var fallbackFrames: [Frame] = []
        private var fallbackLumas: [[UInt8]] = []
        private var verticalChunks: [[UInt8]] = []
        private var verticalHeight = 0
        private var headerH = 0
        private var footerH = 0
        private var lastFooterPixels: [UInt8] = []
        private var useFallbackOnly = false

        public init() {}

        public var frameCount: Int { acceptedCount }

        /// Appends a newly captured frame. Returns `true` if the frame was not a
        /// near-duplicate and was accepted into the session.
        public func append(_ frame: Frame) -> Bool {
            guard frame.isValid else { return false }
            if acceptedCount == 0 {
                width = frame.width; height = frame.height
                lastFrame = frame
                lastLuma = PanoramaStitcher.luma(frame)
                refLuma = lastLuma
                fallbackFrames.append(frame)
                fallbackLumas.append(lastLuma)
                acceptedCount = 1
                return true
            }
            guard frame.width == width, frame.height == height, let prev = lastFrame else { return false }
            let diff = PanoramaStitcher.frameDifference(prev, frame)
            // Fast-path: identical/zero-motion frames skip full-frame luma conversion entirely.
            if diff.avgDiff < 0.25 && diff.changedFraction == 0 {
                return false
            }
            let curLuma = PanoramaStitcher.luma(frame)
            if diff.avgDiff < 6.0 && diff.changedFraction < 0.005 {
                if !PanoramaStitcher.looksLikeSmallShift(lastLuma, curLuma, width, height) {
                    if !(PanoramaStitcher.constantContentFraction(lastLuma, width, height) > 0.58
                         && PanoramaStitcher.constantContentFraction(curLuma, width, height) > 0.58
                         && PanoramaStitcher.informativeLumaDifference(lastLuma, curLuma, width, height).avgDiff >= 8) {
                        return false
                    }
                }
            }

            acceptedCount += 1
            lastFrame = frame
            lastLuma = curLuma

            if useFallbackOnly {
                fallbackFrames.append(frame)
                return true
            }

            // Warm-up phase: keep first 4 frames to detect axis, direction, and
            // any fixed header/footer bars before committing to streaming mode.
            if !streamingVertical {
                fallbackFrames.append(frame)
                fallbackLumas.append(curLuma)
                if fallbackFrames.count == 4 {
                    tryPromoteToStreamingVertical()
                }
                return true
            }

            // Active streaming downward-vertical mode: align against refLuma,
            // append only the new bottom strip, and drop raw frame immediately.
            let minProgress = max(8, min(width, height) / 30)
            guard let shift = PanoramaStitcher.findShift(
                prevLuma: refLuma,
                curLuma: curLuma,
                w: width,
                h: height,
                expected: expected,
                axis: .vertical,
                knownIgnoreTop: headerH,
                knownIgnoreBottom: footerH
            ),
                  shift.axis == .vertical, shift.dy >= minProgress else {
                return true
            }
            if acceptedSteps.count >= 3 {
                let med = acceptedSteps.sorted()[acceptedSteps.count / 2]
                if shift.dy > max(med * 3, med + 64) { return true }
            }
            appendVerticalStrip(from: frame, dy: shift.dy)
            expected = (0, shift.dy)
            acceptedSteps.append(shift.dy)
            refLuma = curLuma
            return true
        }

        private func tryPromoteToStreamingVertical() {
            let w = width, h = height
            let minProgress = max(8, min(w, h) / 30)
            let lumas = fallbackLumas.count == fallbackFrames.count ? fallbackLumas : fallbackFrames.map { PanoramaStitcher.luma($0) }
            var steps: [(x: Int, y: Int)] = [(0, 0)]
            var exp: (dx: Int, dy: Int)?
            for i in 1..<fallbackFrames.count {
                guard let s = PanoramaStitcher.findShift(prevLuma: lumas[i - 1], curLuma: lumas[i], w: w, h: h, expected: exp, axis: i > 1 ? .vertical : nil),
                      s.axis == .vertical, s.dy >= minProgress else {
                    fallbackLumas.removeAll(keepingCapacity: false)
                    useFallbackOnly = true
                    return
                }
                steps.append((0, s.dy))
                exp = (0, s.dy)
            }
            let indices = Array(0..<fallbackFrames.count)
            headerH = PanoramaStitcher.fixedEdgeHeight(frames: fallbackFrames, indices: indices, steps: steps, axis: .vertical, w: w, h: h, fromBottom: false)
            footerH = PanoramaStitcher.fixedEdgeHeight(frames: fallbackFrames, indices: indices, steps: steps, axis: .vertical, w: w, h: h, fromBottom: true)

            // Compose the warm-up seed directly from already-computed shifts without
            // re-running PanoramaStitcher.stitch() (eliminates 2× warm-up CPU work).
            let rowBytes = w * 4
            let contentEnd = max(1, h - footerH)
            verticalChunks.removeAll(keepingCapacity: true)
            verticalHeight = 0

            // First frame contributes rows [0 ..< contentEnd].
            var firstChunk = [UInt8](repeating: 0, count: contentEnd * rowBytes)
            copyOpaqueRows(from: fallbackFrames[0].pixels, startRow: 0, rowCount: contentEnd, width: w, into: &firstChunk)
            verticalChunks.append(firstChunk)
            verticalHeight = contentEnd

            for i in 1..<fallbackFrames.count {
                appendVerticalStrip(from: fallbackFrames[i], dy: steps[i].y)
            }
            if footerH > 0, let last = fallbackFrames.last {
                lastFooterPixels = Array(last.pixels.suffix(footerH * rowBytes))
            }
            expected = exp
            acceptedSteps = steps.dropFirst().map(\.y)
            refLuma = lumas.last ?? []
            fallbackFrames.removeAll(keepingCapacity: false)
            fallbackLumas.removeAll(keepingCapacity: false)
            streamingVertical = true
        }

        private func copyOpaqueRows(from src: [UInt8], startRow: Int, rowCount: Int, width w: Int, into dst: inout [UInt8]) {
            let rowBytes = w * 4
            src.withUnsafeBufferPointer { ps in
                dst.withUnsafeMutableBufferPointer { pd in
                    guard let sb = ps.baseAddress, let db = pd.baseAddress else { return }
                    for r in 0..<rowCount {
                        let dstRow = db.advanced(by: r * rowBytes)
                        dstRow.update(from: sb.advanced(by: (startRow + r) * rowBytes), count: rowBytes)
                        dstRow.withMemoryRebound(to: UInt32.self, capacity: w) { ptr in
                            for x in 0..<w { ptr[x] |= 0xFF00_0000 }
                        }
                    }
                }
            }
        }

        private func appendVerticalStrip(from frame: Frame, dy: Int) {
            let w = width, h = height, rowBytes = w * 4
            let contentEnd = h - footerH
            let stripStart = max(headerH, contentEnd - dy)
            guard stripStart < contentEnd else { return }
            let stripRows = contentEnd - stripStart
            var chunk = [UInt8](repeating: 0, count: stripRows * rowBytes)
            copyOpaqueRows(from: frame.pixels, startRow: stripStart, rowCount: stripRows, width: w, into: &chunk)
            verticalChunks.append(chunk)
            verticalHeight += stripRows
            if footerH > 0 {
                lastFooterPixels = Array(frame.pixels.suffix(footerH * rowBytes))
            }
        }

        public func finish(progress: ((Int) -> Void)? = nil, isCancelled: (() -> Bool)? = nil) -> Frame? {
            if streamingVertical {
                let rowBytes = width * 4
                let includeFooter = footerH > 0 && !lastFooterPixels.isEmpty
                let finalH = verticalHeight + (includeFooter ? footerH : 0)
                let totalBytes = finalH * rowBytes
                var finalPixels = [UInt8](repeating: 0, count: totalBytes)
                finalPixels.withUnsafeMutableBufferPointer { dst in
                    guard let db = dst.baseAddress else { return }
                    var offset = 0
                    for chunk in verticalChunks {
                        chunk.withUnsafeBufferPointer { src in
                            guard let sb = src.baseAddress, offset + chunk.count <= totalBytes else { return }
                            db.advanced(by: offset).update(from: sb, count: chunk.count)
                            offset += chunk.count
                        }
                    }
                    if includeFooter {
                        lastFooterPixels.withUnsafeBufferPointer { src in
                            guard let sb = src.baseAddress, offset + lastFooterPixels.count <= totalBytes else { return }
                            db.advanced(by: offset).update(from: sb, count: lastFooterPixels.count)
                        }
                    }
                }
                progress?(100)
                return Frame(width: width, height: finalH, pixels: finalPixels)
            }
            return PanoramaStitcher.stitch(frames: fallbackFrames, progress: progress, isCancelled: isCancelled)
        }
    }
}
