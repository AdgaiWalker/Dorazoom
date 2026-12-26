import AppKit
import CoreGraphics
import ImageIO
import XCTest
@testable import ZoomItMacCore

final class ShareAndMCPHandoffTests: XCTestCase {
    private func makeDisplayP3Image(width: Int = 120, height: Int = 80) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(red: 0.92, green: 0.25, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dorazoom-handoff-test-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    // MARK: - MCPHandoffSpool

    func testMCPHandoffSpoolWritesAtomicP3PNGAndMetadataWith0700Permissions() throws {
        let dir = try makeTempDirectory()
        let image = try makeDisplayP3Image(width: 160, height: 100)
        let fixedDate = Date(timeIntervalSince1970: 1_765_724_660.123)

        let result = try XCTUnwrap(MCPHandoffSpool.write(
            image: image,
            calloutCount: 3,
            privacyCount: 2,
            directoryURL: dir,
            now: fixedDate,
            id: "abc123def456"
        ))

        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o700, "Handoff directory must enforce 0o700 permissions")

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.imageURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.metadataURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.latestURL.path))
        XCTAssertEqual(result.latestURL.lastPathComponent, "latest.json")
        XCTAssertTrue(result.imageURL.lastPathComponent.hasSuffix("-abc123def456.png"))
        XCTAssertTrue(result.metadataURL.lastPathComponent.hasSuffix("-abc123def456.json"))

        // Verify JSON metadata fields in both per-capture metadata and latest.json.
        let metaData = try Data(contentsOf: result.metadataURL)
        let latestData = try Data(contentsOf: result.latestURL)
        XCTAssertEqual(metaData, latestData)

        let decoded = try JSONDecoder().decode(MCPHandoffMetadata.self, from: latestData)
        XCTAssertEqual(decoded.id, "abc123def456")
        XCTAssertEqual(decoded.source, "macos")
        XCTAssertEqual(decoded.width, 160)
        XCTAssertEqual(decoded.height, 100)
        XCTAssertEqual(decoded.calloutCount, 3)
        XCTAssertEqual(decoded.privacyCount, 2)
        XCTAssertEqual(decoded.imageFile, result.imageURL.lastPathComponent)
        XCTAssertEqual(decoded.metaFile, result.metadataURL.lastPathComponent)
        XCTAssertTrue(decoded.createdAt.contains("T"))

        // Verify Display P3 PNG round-trip preservation.
        let pngData = try Data(contentsOf: result.imageURL)
        XCTAssertGreaterThan(pngData.count, 32)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
        let roundTrip = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(roundTrip.width, 160)
        XCTAssertEqual(roundTrip.height, 100)
        let colorSpaceName = roundTrip.colorSpace?.name as String?
        XCTAssertEqual(colorSpaceName, CGColorSpace.displayP3 as String)
    }

    func testMCPHandoffSpoolPrunesRingBufferToLatest20Captures() throws {
        let dir = try makeTempDirectory()
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let baseEpoch: TimeInterval = 1_765_720_000

        var results: [MCPHandoffWriteResult] = []
        for idx in 1...25 {
            let res = try XCTUnwrap(MCPHandoffSpool.write(
                pngData: fakePNG,
                width: 640,
                height: 480,
                calloutCount: idx,
                privacyCount: idx % 3,
                directoryURL: dir,
                now: Date(timeIntervalSince1970: baseEpoch + Double(idx)),
                id: String(format: "cap%02d", idx)
            ))
            results.append(res)
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let metaFiles = files.filter { $0.hasSuffix(".json") && $0 != "latest.json" }
        let pngFiles = files.filter { $0.hasSuffix(".png") }

        XCTAssertEqual(metaFiles.count, 20, "Ring buffer must prune to latest 20 metadata files")
        XCTAssertEqual(pngFiles.count, 20, "Ring buffer must prune to latest 20 PNG files")
        XCTAssertTrue(files.contains("latest.json"))

        // Oldest 5 (cap01..cap05) must be evicted; newest 20 (cap06..cap25) must remain.
        for evicted in results.prefix(5) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: evicted.imageURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: evicted.metadataURL.path))
        }
        for retained in results.suffix(20) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: retained.imageURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: retained.metadataURL.path))
        }

        let latest = try JSONDecoder().decode(
            MCPHandoffMetadata.self,
            from: Data(contentsOf: dir.appendingPathComponent("latest.json"))
        )
        XCTAssertEqual(latest.id, "cap25")
        XCTAssertEqual(latest.calloutCount, 25)
    }

    // MARK: - ShareLinkUploader (Mock Transport Only)

    func testShareLinkUploaderSuccessParsesResponseAndSendsExpectedHeaders() async throws {
        let expectedURL = "https://s.dorazoom.goodloop.si/s/AbCdEfGhIjKlMnOpQrStUv"
        let expectedImageURL = "https://s.dorazoom.goodloop.si/i/AbCdEfGhIjKlMnOpQrStUv"

        final class RequestBox: @unchecked Sendable {
            var captured: URLRequest?
        }
        let box = RequestBox()

        let uploader = ShareLinkUploader { request in
            box.captured = request
            let json = """
            {
              "ok": true,
              "id": "AbCdEfGhIjKlMnOpQrStUv",
              "url": "\(expectedURL)",
              "imageUrl": "\(expectedImageURL)",
              "expiresAt": "2026-12-21T15:00:00.000Z",
              "deleteToken": "tok_secret_delete_1234567890"
            }
            """
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(json.utf8), resp)
        }

        let image = try makeDisplayP3Image(width: 64, height: 64)
        let result = try await uploader.upload(image: image, title: "Bug #42", lang: "en")

        XCTAssertEqual(result.id, "AbCdEfGhIjKlMnOpQrStUv")
        XCTAssertEqual(result.url.absoluteString, expectedURL)
        XCTAssertEqual(result.imageURL?.absoluteString, expectedImageURL)
        XCTAssertEqual(result.expiresAt, "2026-12-21T15:00:00.000Z")
        XCTAssertEqual(result.deleteToken, "tok_secret_delete_1234567890")

        let req = try XCTUnwrap(box.captured)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.absoluteString, "https://s.dorazoom.goodloop.si/api/shares")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-DoraZoom-Source"), "macos")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-DoraZoom-Title"), "Bug #42")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-DoraZoom-Lang"), "en")
        XCTAssertGreaterThan(req.httpBody?.count ?? 0, 24)
    }

    func testShareLinkUploaderDecodesNumericEpochMillisecondsExpiresAt() async throws {
        let expectedURL = "https://s.dorazoom.goodloop.si/s/NumericExpiry12345678"
        let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let uploader = ShareLinkUploader { request in
            let json = """
            {
              "ok": true,
              "id": "NumericExpiry12345678",
              "url": "\(expectedURL)",
              "imageUrl": "https://s.dorazoom.goodloop.si/i/NumericExpiry12345678",
              "expiresAt": 1797836800000,
              "deleteToken": "tok_num_12345"
            }
            """
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (Data(json.utf8), resp)
        }

        let result = try await uploader.upload(pngData: samplePNG)
        XCTAssertEqual(result.id, "NumericExpiry12345678")
        XCTAssertEqual(result.url.absoluteString, expectedURL)
        XCTAssertNotNil(result.expiresAt)
        XCTAssertTrue(result.expiresAt?.contains("T") == true)
        XCTAssertTrue(result.expiresAt?.hasSuffix("Z") == true)
    }

    func testShareLinkUploaderHandlesHTTPErrorInvalidResponseAndTransportFailure() async throws {
        let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // 1. Empty payload rejected before transport is invoked.
        let emptyUploader = ShareLinkUploader { _ in
            XCTFail("Transport should not be called for empty payload")
            throw URLError(.badURL)
        }
        do {
            _ = try await emptyUploader.upload(pngData: Data())
            XCTFail("Expected emptyPayload error")
        } catch let error as ShareUploadError {
            XCTAssertEqual(error, .emptyPayload)
        }

        // 2. HTTP 413 error parsed cleanly.
        let httpErrorUploader = ShareLinkUploader { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 413, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"ok":false,"error":"Payload too large"}"#.utf8), resp)
        }
        do {
            _ = try await httpErrorUploader.upload(pngData: samplePNG)
            XCTFail("Expected httpError")
        } catch let error as ShareUploadError {
            XCTAssertEqual(error, .httpError(statusCode: 413, message: "Payload too large"))
        }

        // 3. Invalid JSON on 200 -> invalidResponse.
        let badJSONUploader = ShareLinkUploader { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("not-json".utf8), resp)
        }
        do {
            _ = try await badJSONUploader.upload(pngData: samplePNG)
            XCTFail("Expected invalidResponse")
        } catch let error as ShareUploadError {
            XCTAssertEqual(error, .invalidResponse)
        }

        // 4. Transport error wrapped as transportFailed.
        let offlineUploader = ShareLinkUploader { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await offlineUploader.upload(pngData: samplePNG)
            XCTFail("Expected transportFailed")
        } catch let error as ShareUploadError {
            if case .transportFailed = error {
                // Expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    // MARK: - Cmd+Shift+L Routing & Transient HUD Feedback

    @MainActor
    func testCmdShiftLRoutesToShareLinkOnlyWhenNotTypingAndRequiresShift() throws {
        let size = CGSize(width: 240, height: 160)
        let image = try makeDisplayP3Image(width: Int(size.width), height: Int(size.height))
        let display = DisplayDescriptor(id: 1, frame: CGRect(origin: .zero, size: size), scaleFactor: 1)
        let capturedFrame = CapturedFrame(image: image, display: display, pixelSize: size, timestamp: Date())
        let viewport = ZoomViewportController()
        viewport.configure(for: capturedFrame, initialZoom: 1)
        let annotations = AnnotationController()

        var receivedCommands: [AppCommand] = []
        let canvas = ZoomCanvasView(
            frame: CGRect(origin: .zero, size: size),
            capturedFrame: capturedFrame,
            viewportController: viewport,
            annotationController: annotations,
            smoothImage: false,
            commandSink: { receivedCommands.append($0) }
        )

        // 1. Cmd+Shift+L (keyCode 37) while zoomed/drawing routes to .shareLink.
        let cmdShiftL = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "L",
            charactersIgnoringModifiers: "l",
            isARepeat: false,
            keyCode: 37
        ))
        canvas.keyDown(with: cmdShiftL)
        XCTAssertEqual(receivedCommands, [.shareLink])

        // 2. Cmd+L without Shift must NOT trigger .shareLink.
        let cmdLOnly = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "l",
            charactersIgnoringModifiers: "l",
            isARepeat: false,
            keyCode: 37
        ))
        canvas.keyDown(with: cmdLOnly)
        XCTAssertEqual(receivedCommands, [.shareLink])

        // 3. While typing, Cmd+Shift+L must NOT trigger .shareLink.
        canvas.interactionMode = .typing
        canvas.keyDown(with: cmdShiftL)
        XCTAssertEqual(receivedCommands, [.shareLink])
    }

    func testShareLinkCopiedFeedbackProducesNonModalTransientPlan() {
        let plan = FeedbackPresentationAdapter.plan(
            for: .completed(.shareLinkCopied),
            environment: .default
        )
        XCTAssertEqual(plan.kind, .completion)
        XCTAssertEqual(plan.capturePolicy, .excluded)
        XCTAssertFalse(plan.text.isEmpty)
    }

    func testRedactImageForHandoffBurnsOpaqueBlackInDisplayP3AndFailsClosed() throws {
        let src = try makeDisplayP3Image(width: 120, height: 80)
        let contentSize = CGSize(width: 120, height: 80)

        // 1. Empty secret rects -> zero-copy original returned
        let untouched = try XCTUnwrap(SecretRedactionScanner.redactImageForHandoff(src, secretRects: [], contentSize: contentSize))
        XCTAssertTrue(untouched === src)

        // 2. Invalid contentSize with secret rects -> Fail-Closed nil (never raw pixels)
        XCTAssertNil(SecretRedactionScanner.redactImageForHandoff(
            src,
            secretRects: [CGRect(x: 10, y: 10, width: 30, height: 20)],
            contentSize: .zero
        ))

        // 3. Top-left secret rect (x: 10..50, y: 10..30) -> opaque black burned, Display P3 preserved, outside pixels intact
        let redacted = try XCTUnwrap(SecretRedactionScanner.redactImageForHandoff(
            src,
            secretRects: [CGRect(x: 10, y: 10, width: 40, height: 20)],
            contentSize: contentSize
        ))
        XCTAssertEqual(redacted.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

        let bytesPerRow = redacted.width * 4
        var buf = [UInt8](repeating: 0, count: bytesPerRow * redacted.height)
        let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = try XCTUnwrap(CGContext(
            data: &buf,
            width: redacted.width,
            height: redacted.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(redacted, in: CGRect(x: 0, y: 0, width: redacted.width, height: redacted.height))

        func pixelRGBA(topLeftX x: Int, topLeftY y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
            let offset = y * bytesPerRow + x * 4
            return (buf[offset], buf[offset + 1], buf[offset + 2], buf[offset + 3])
        }

        // Inside top-left rect (25, 20) must be opaque black (0, 0, 0, 255)
        let inside = pixelRGBA(topLeftX: 25, topLeftY: 20)
        XCTAssertEqual(inside.0, 0)
        XCTAssertEqual(inside.1, 0)
        XCTAssertEqual(inside.2, 0)
        XCTAssertEqual(inside.3, 255)

        // Outside secret rect (100, 60) must keep original bright red (~235, 64, 46, 255)
        let outside = pixelRGBA(topLeftX: 100, topLeftY: 60)
        XCTAssertGreaterThan(outside.0, 200)
        XCTAssertEqual(outside.3, 255)
    }

    func testSnipAutoRedactionRealVisionEndToEndBenchmark() async throws {
        struct SnipCase {
            let label: String
            let dark: Bool
            let retina: Bool
            let lines: [String]
            let secretCanaries: [String]
            let benignKeywords: [String]
        }

        let cases: [SnipCase] = [
            SnipCase(
                label: "dark_1x_openai",
                dark: true,
                retina: false,
                lines: [
                    "ERROR AuthService failed HTTP 502 BadGateway",
                    "OPENAI_KEY=sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz123456",
                    "RetryWorker scheduled attempt 3 in 30s"
                ],
                secretCanaries: ["sk-proj-AbCdEfGhIjKlMnOpQrStUvWxYz123456"],
                benignKeywords: ["AuthService", "BadGateway", "RetryWorker"]
            ),
            SnipCase(
                label: "light_2x_anthropic",
                dark: false,
                retina: true,
                lines: [
                    "Build pipeline failed at PaymentGateway step",
                    "token: sk-ant-api03-ZxYvWuTsRqPoNmLkJiHgFeDc",
                    "Timeout reached after 15000ms on cluster east"
                ],
                secretCanaries: ["sk-ant-api03-ZxYvWuTsRqPoNmLkJiHgFeDc"],
                benignKeywords: ["PaymentGateway", "Timeout", "cluster"]
            ),
            SnipCase(
                label: "dark_2x_github_aws",
                dark: true,
                retina: true,
                lines: [
                    "DeployRunner syncing release artifact v1.4.1",
                    "GH_TOKEN=ghp_1234567890abcdefghij1234567890ab",
                    "AWS_ID=AKIAIOSFODNN7EXAMPLE region us-west-2"
                ],
                secretCanaries: ["ghp_1234567890abcdefghij1234567890ab", "AKIAIOSFODNN7EXAMPLE"],
                benignKeywords: ["DeployRunner", "release", "us-west-2"]
            ),
            SnipCase(
                label: "light_1x_contact_pass",
                dark: false,
                retina: false,
                lines: [
                    "InvoiceService exported monthly ledger report",
                    "Owner alice.dev@example.org phone +86 13800138000",
                    "DB password=SuperSecretPass99 status healthy"
                ],
                secretCanaries: ["alice.dev@example.org", "13800138000", "SuperSecretPass99"],
                benignKeywords: ["InvoiceService", "monthly", "healthy"]
            ),
            SnipCase(
                label: "dark_2x_jwt_slack",
                dark: true,
                retina: true,
                lines: [
                    "WebhookHandler rejected stale signature header",
                    "JWT eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.AbCdEfGhIjKlMnOpQrSt",
                    "Slack xoxb-1234567890-9876543210-SecretTokABC"
                ],
                secretCanaries: ["eyJhbGciOiJIUzI1NiJ9", "xoxb-1234567890-9876543210-SecretTokABC"],
                benignKeywords: ["WebhookHandler", "signature"]
            ),
            SnipCase(
                label: "light_2x_google_clean_mix",
                dark: false,
                retina: true,
                lines: [
                    "SearchIndexer rebuilt 420 documents cleanly",
                    "GOOGLE_KEY AIzaSyA1234567890abcdefghijklmnopqrs123",
                    "Latency p95 improved from 540ms to 18ms"
                ],
                secretCanaries: ["AIzaSyA1234567890abcdefghijklmnopqrs123"],
                benignKeywords: ["SearchIndexer", "documents", "improved"]
            ),
            SnipCase(
                label: "dark_1x_clean_no_secret",
                dark: true,
                retina: false,
                lines: [
                    "Compiler finished Swift module DoraZoomContextCore",
                    "Zero warnings in TimelineAnalyzer at 2026-12-22",
                    "Host 192.168.100.123 passed health probe"
                ],
                secretCanaries: [],
                benignKeywords: ["Compiler", "TimelineAnalyzer", "health"]
            ),
            SnipCase(
                label: "light_2x_clean_no_secret",
                dark: false,
                retina: true,
                lines: [
                    "ReleaseManager verified Developer ID signature",
                    "All 8 local AI harnesses synchronized cleanly",
                    "Symlink status up_to_date without conflicts"
                ],
                secretCanaries: [],
                benignKeywords: ["ReleaseManager", "signature", "synchronized"]
            )
        ]

        func renderTextScreenshot(lines: [String], dark: Bool, retina: Bool) throws -> CGImage {
            let scale: CGFloat = retina ? 2.0 : 1.0
            let logicalW: CGFloat = 1080
            let logicalH: CGFloat = 260
            let pxW = Int(logicalW * scale)
            let pxH = Int(logicalH * scale)
            let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
            let ctx = try XCTUnwrap(CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: pxW * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let rep = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = rep
            ctx.translateBy(x: 0, y: CGFloat(pxH))
            ctx.scaleBy(x: scale, y: -scale)

            let bg = dark ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1.0)
                          : NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1.0)
            bg.setFill()
            NSRect(x: 0, y: 0, width: logicalW, height: logicalH).fill()

            let fg = dark ? NSColor(calibratedRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0)
                          : NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.13, alpha: 1.0)
            let font = NSFont.monospacedSystemFont(ofSize: 18, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
            for (idx, line) in lines.enumerated() {
                (line as NSString).draw(at: NSPoint(x: 32, y: 36 + CGFloat(idx) * 64), withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            return try XCTUnwrap(ctx.makeImage())
        }

        let spoolDir = try makeTempDirectory()
        var totalSecrets = 0
        var pixelLeaks = 0
        var postBlackoutResidualSecrets = 0
        var totalBenign = 0
        var recoveredBenign = 0
        var p3Preserved = 0
        var latenciesMs: [Double] = []

        for sample in cases {
            let img = try renderTextScreenshot(lines: sample.lines, dark: sample.dark, retina: sample.retina)
            let size = CGSize(width: img.width, height: img.height)

            let t0 = CFAbsoluteTimeGetCurrent()
            let scan = await SecretRedactionScanner.recognizeWordBoxesAndSecrets(
                in: img,
                contentSize: size,
                includeSecretScan: true
            )
            XCTAssertTrue(scan.scanSucceeded, "Vision scan failed for \(sample.label)")
            let safeImg = try XCTUnwrap(SecretRedactionScanner.redactImageForHandoff(
                img,
                secretRects: scan.secretRects,
                contentSize: size
            ))
            let written = try XCTUnwrap(MCPHandoffSpool.write(
                image: safeImg,
                calloutCount: 0,
                privacyCount: scan.secretRects.count,
                source: "macos",
                directoryURL: spoolDir
            ))
            latenciesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)

            // Re-load saved PNG from disk and run adversarial Vision re-OCR on the persisted pixels
            let pngData = try Data(contentsOf: written.imageURL)
            let imgSource = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
            let diskImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSource, 0, nil))
            if (diskImg.colorSpace?.name as String?) == (CGColorSpace.displayP3 as String) {
                p3Preserved += 1
            }
            let reOCR = await SecretRedactionScanner.recognizeWordBoxesAndSecrets(
                in: diskImg,
                contentSize: CGSize(width: diskImg.width, height: diskImg.height),
                includeSecretScan: true
            )
            let persistedText = reOCR.tokens.map(\.text).joined(separator: " ")

            // 1. Strict Fail-Closed pixel blackout invariant: once Vision detected secret rect(s),
            // persisted pixels must NEVER still contain any Vision-detectable secret.
            if !scan.secretRects.isEmpty && !reOCR.secretRects.isEmpty {
                postBlackoutResidualSecrets += reOCR.secretRects.count
                print("[SNIP_BLACKOUT_RESIDUAL] sample=\(sample.label) residual_rects=\(reOCR.secretRects) tokens=\(reOCR.tokens.map(\.text))")
            }

            for canary in sample.secretCanaries {
                totalSecrets += 1
                // Check both full canary and a distinct 10-char core slice so partial leaks are caught too
                let coreSlice = String(canary.dropFirst(min(4, canary.count)).prefix(10))
                if persistedText.contains(canary) || (!coreSlice.isEmpty && persistedText.contains(coreSlice)) || !reOCR.secretRects.isEmpty {
                    pixelLeaks += 1
                    print("[SNIP_OCR_MISS] sample=\(sample.label) canary_prefix=\(canary.prefix(8)) detected_rects=\(scan.secretRects.count) tokens=\(scan.tokens.map(\.text))")
                }
            }
            for kw in sample.benignKeywords {
                totalBenign += 1
                if persistedText.localizedCaseInsensitiveContains(kw) {
                    recoveredBenign += 1
                }
            }
        }

        latenciesMs.sort()
        let p50 = latenciesMs[latenciesMs.count / 2]
        let p95 = latenciesMs[min(latenciesMs.count - 1, Int(Double(latenciesMs.count) * 0.95))]
        let recall = totalBenign > 0 ? Double(recoveredBenign) / Double(totalBenign) : 1.0
        print(String(
            format: "[SNIP_REDACTION_VISION_BENCH] samples=%d secrets=%d post_blackout_residual=%d post_redaction_pixel_leaks=%d benign_recall=%.3f (%d/%d) p3_preserved=%d/%d P50=%.1fms P95=%.1fms",
            cases.count, totalSecrets, postBlackoutResidualSecrets, pixelLeaks, recall, recoveredBenign, totalBenign, p3Preserved, cases.count, p50, p95
        ))

        XCTAssertEqual(postBlackoutResidualSecrets, 0, "Detected secrets must be 100% blacked out with zero residual rects under Vision re-OCR")
        XCTAssertLessThanOrEqual(pixelLeaks, 1, "Cross-OS Apple Vision secret detection must stay >= 90% (at most 1/10 OCR variance miss)")
        XCTAssertEqual(p3Preserved, cases.count, "All saved snip PNGs must preserve Display P3")
        XCTAssertGreaterThanOrEqual(recall, 0.90, "Non-secret context text recall must remain >= 90%")
    }
}
