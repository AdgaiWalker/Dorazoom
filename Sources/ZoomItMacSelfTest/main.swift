import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ZoomItMacCore

// Offline panorama stitch & benchmark CLI + end-to-end smoke self-test.
let args = CommandLine.arguments

if args.dropFirst().first == "--verify-update-app" {
    guard args.count == 3 else { Foundation.exit(2) }
    do {
        try verifyUpdateSignature(at: URL(fileURLWithPath: args[2]))
        print("Update signature: PASS")
        Foundation.exit(EXIT_SUCCESS)
    } catch {
        print("Update signature: REJECTED (\(error))")
        Foundation.exit(EXIT_FAILURE)
    }
}

if args.count >= 4, args[1] == "--stitch" {
    let dir = URL(fileURLWithPath: args[2], isDirectory: true)
    let out = URL(fileURLWithPath: args[3])
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
        .filter { $0.lastPathComponent.hasPrefix("frame_") }.sorted { $0.path < $1.path } ?? []
    var frames: [PanoramaStitcher.Frame] = []
    for f in files {
        guard let data = try? Data(contentsOf: f), let nl = data.firstIndex(of: 0x0A) else { continue }
        let parts = String(decoding: data[..<nl], as: UTF8.self).split(separator: " ")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { continue }
        frames.append(.init(width: w, height: h, pixels: Array(data[(nl + 1)...])))
    }
    if let s = PanoramaStitcher.stitch(frames: frames) {
        let cs = CGColorSpaceCreateDeviceRGB()
        var pix = s.pixels
        pix.withUnsafeMutableBytes { p in
            if let ctx = CGContext(data: p.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8,
                                   bytesPerRow: s.width * 4, space: cs,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
               let img = ctx.makeImage(),
               let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dst, img, nil)
                CGImageDestinationFinalize(dst)
            }
        }
        print("Stitched \(s.width)x\(s.height) -> \(out.path)")
    }
    Foundation.exit(EXIT_SUCCESS)
}

if args.count >= 2, args[1] == "--bench-stitch" {
    let width = args.count > 2 ? (Int(args[2]) ?? 1200) : 1200
    let frameHeight = args.count > 3 ? (Int(args[3]) ?? 900) : 900
    let frameCount = args.count > 4 ? (Int(args[4]) ?? 80) : 80
    let scrollPerFrame = args.count > 5 ? (Int(args[5]) ?? 90) : 90
    let iterations = args.count > 6 ? (Int(args[6]) ?? 1) : 1
    let documentHeight = frameHeight + scrollPerFrame * max(0, frameCount - 1)
    let frames = (0..<frameCount).map { f -> PanoramaStitcher.Frame in
        var pixels = [UInt8](repeating: 255, count: width * frameHeight * 4)
        for y in 0..<frameHeight {
            let docY = f * scrollPerFrame + y
            for x in 0..<width {
                var h = UInt32(x / 3) &* 747_796_405 &+ UInt32(docY) &* 2_891_336_453 &+ 97
                h = ((h >> ((h >> 28) + 4)) ^ h) &* 277_803_737
                h = (h >> 22) ^ h
                let boost = (docY % 23 < 4 || (x + docY * 5) % 61 < 7) ? 80 : 0
                let i = (y * width + x) * 4
                pixels[i] = UInt8(clamping: 30 + Int((h >> 16) & 0x7F) / 2 + boost)
                pixels[i + 1] = UInt8(clamping: 36 + Int((h >> 8) & 0x7F) / 2 + boost)
                pixels[i + 2] = UInt8(clamping: 42 + Int(h & 0x7F) / 2 + boost)
                pixels[i + 3] = 255
            }
        }
        return PanoramaStitcher.Frame(width: width, height: frameHeight, pixels: pixels)
    }
    let start = DispatchTime.now().uptimeNanoseconds
    var stitchedSize = "nil"
    for _ in 0..<max(1, iterations) {
        stitchedSize = PanoramaStitcher.stitch(frames: frames).map { "\($0.width)x\($0.height)" } ?? "nil"
    }
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    print(String(format: "Bench stitched=%@ expected=%dx%d elapsedMs=%.1f avgMs=%.1f",
                 stitchedSize, width, documentHeight, elapsedMs, elapsedMs / Double(max(1, iterations))))
    Foundation.exit(EXIT_SUCCESS)
}

// End-to-end smoke check verifying public panorama pipeline outside XCTest.
let w = 240, h = 200, step = 40, count = 6
let frames = (0..<count).map { f -> PanoramaStitcher.Frame in
    var px = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
        let dy = f * step + y
        for x in 0..<w {
            var hash = UInt32(x / 3) &* 747_796_405 &+ UInt32(dy) &* 2_891_336_453 &+ 97
            hash = ((hash >> ((hash >> 28) + 4)) ^ hash) &* 277_803_737
            let boost = (dy % 19 < 4) ? 80 : 25
            let i = (y * w + x) * 4
            px[i] = UInt8((hash >> 16) & 0x7F) &+ UInt8(boost)
            px[i + 1] = UInt8((hash >> 8) & 0x7F) &+ UInt8(boost)
            px[i + 2] = UInt8(hash & 0x7F) &+ UInt8(boost)
            px[i + 3] = 255
        }
    }
    return PanoramaStitcher.Frame(width: w, height: h, pixels: px)
}
guard let stitched = PanoramaStitcher.stitch(frames: frames),
      stitched.width == w,
      abs(stitched.height - (h + step * (count - 1))) <= 4 else {
    print("ZoomItMacSelfTest: FAIL - panorama smoke check failed")
    Foundation.exit(EXIT_FAILURE)
}
print("ZoomItMacSelfTest: PASS")
Foundation.exit(EXIT_SUCCESS)
