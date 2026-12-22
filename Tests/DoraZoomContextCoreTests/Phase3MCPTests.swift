import Darwin
import Foundation
import XCTest
@testable import DoraZoomContextCore

final class Phase3MCPTests: XCTestCase {
    private static let tinyPNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func parseNDJSONLines(_ data: Data) throws -> [[String: Any]] {
        let text = String(decoding: data, as: UTF8.self)
        return try text.split(separator: "\n", omittingEmptySubsequences: true).map { line in
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8), options: [])
            return try XCTUnwrap(obj as? [String: Any])
        }
    }

    func testDualFramingAndErrorCodes() throws {
        let tmp = try makeTempDir("dz-mcp-framing")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let spool = tmp.appendingPathComponent("handoff", isDirectory: true)
        let context = tmp.appendingPathComponent("personal-context", isDirectory: true)

        var outbound = Data()
        let server = NativeMCPServer(spoolDir: spool, contextDir: context) { data in
            outbound.append(data)
        }

        // NDJSON initialize + notification + ping + invalid method + malformed JSON
        var rx = Data([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","clientInfo":{"name":"unit-test"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"does/not/exist"}"#,
            "{not-json",
            "[]"
        ].joined(separator: "\n").appending("\n").utf8)
        server.drain(buffer: &rx)

        let msgs = try parseNDJSONLines(outbound)
        XCTAssertEqual(msgs.count, 5, "notification must emit zero response")
        XCTAssertEqual((msgs[0]["result"] as? [String: Any])?["protocolVersion"] as? String, "2024-11-05")
        XCTAssertEqual(((msgs[0]["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String, "dorazoom-mcp")
        XCTAssertEqual(((msgs[0]["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["version"] as? String, "1.1.0")
        XCTAssertEqual((msgs[2]["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual((msgs[3]["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertEqual((msgs[4]["error"] as? [String: Any])?["code"] as? Int, -32600)

        // Content-Length framing auto-detection with multi-byte UTF-8
        outbound.removeAll()
        let clBody = Data(#"{"jsonrpc":"2.0","id":9,"method":"tools/list"}"#.utf8)
        var clFrame = Data("Content-Length: \(clBody.count)\r\n\r\n".utf8)
        clFrame.append(clBody)
        server.drain(buffer: &clFrame)

        let outText = String(decoding: outbound, as: UTF8.self)
        XCTAssertTrue(outText.hasPrefix("Content-Length: "))
        let sepRange = try XCTUnwrap(outbound.range(of: Data("\r\n\r\n".utf8)))
        let bodyData = outbound[sepRange.upperBound...]
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let tools = try XCTUnwrap((parsed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "dorazoom_get_latest_capture",
            "dorazoom_list_captures",
            "dorazoom_get_capture",
            "dorazoom_clear_captures",
            "dorazoom_get_timeline"
        ])
    }

    func testPrintConfigHasZeroNodeAndZeroGitClone() throws {
        let output = NativeMCPServer.renderPrintConfig(
            cliPath: "/Applications/DoraZoom.app/Contents/Helpers/dorazoom"
        )
        XCTAssertTrue(output.contains("~/.cursor/mcp.json"))
        XCTAssertTrue(output.contains("claude mcp add"))
        XCTAssertTrue(output.contains("~/.codex/config.toml"))
        XCTAssertTrue(output.contains("Antigravity"))
        XCTAssertTrue(output.contains("/Applications/DoraZoom.app/Contents/Helpers/dorazoom"))
        XCTAssertFalse(output.contains("dorazoom-mcp.mjs"))
        XCTAssertFalse(output.lowercased().contains("git clone"))
        let nodeRegex = try NSRegularExpression(pattern: #"\bnode\b"#, options: [.caseInsensitive])
        let matches = nodeRegex.numberOfMatches(in: output, range: NSRange(location: 0, length: output.utf16.count))
        XCTAssertEqual(matches, 0, "native --print-config must not mention 'node':\n\(output)")
    }

    func testHTTPOriginCORSPNGBlacklistAndEADDRINUSE() throws {
        let tmp = try makeTempDir("dz-mcp-http")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let spool = tmp.appendingPathComponent("handoff", isDirectory: true)
        let context = tmp.appendingPathComponent("personal-context", isDirectory: true)

        let server = try XCTUnwrap(LocalHTTPIngestServer.start(port: 0, spoolDir: spool, contextDir: context))
        defer { server.stop() }
        let port = server.port

        // Second server on same port must fail gracefully (nil) instead of crashing.
        XCTAssertNil(LocalHTTPIngestServer.start(port: port, spoolDir: spool, contextDir: context))

        // Origin allowlist checks
        XCTAssertTrue(LocalHTTPIngestServer.isAllowedOrigin(""))
        XCTAssertTrue(LocalHTTPIngestServer.isAllowedOrigin("chrome-extension://abc"))
        XCTAssertTrue(LocalHTTPIngestServer.isAllowedOrigin("moz-extension://xyz"))
        XCTAssertTrue(LocalHTTPIngestServer.isAllowedOrigin("safari-web-extension://def"))
        XCTAssertFalse(LocalHTTPIngestServer.isAllowedOrigin("https://evil.example"))

        func request(_ method: String, _ path: String, origin: String? = nil, body: [String: Any]? = nil) throws -> (Int, [String: String], [String: Any]?) {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)"))
            var req = URLRequest(url: url)
            req.httpMethod = method
            if let origin { req.setValue(origin, forHTTPHeaderField: "Origin") }
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let sem = DispatchSemaphore(value: 0)
            final class ResponseBox: @unchecked Sendable {
                var status = 0
                var headers: [String: String] = [:]
                var data = Data()
            }
            let box = ResponseBox()
            URLSession(configuration: .ephemeral).dataTask(with: req) { data, resp, _ in
                if let http = resp as? HTTPURLResponse {
                    box.status = http.statusCode
                    for (k, v) in http.allHeaderFields {
                        box.headers[String(describing: k).lowercased()] = String(describing: v)
                    }
                }
                if let data { box.data = data }
                sem.signal()
            }.resume()
            XCTAssertEqual(sem.wait(timeout: .now() + 5), .success)
            let json = box.data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: box.data) as? [String: Any])
            return (box.status, box.headers, json)
        }

        let (hStatus, _, hJSON) = try request("GET", "/health")
        XCTAssertEqual(hStatus, 200)
        XCTAssertEqual(hJSON?["service"] as? String, "dorazoom-mcp")
        XCTAssertEqual(hJSON?["version"] as? String, "1.1.0")

        let (optSafariStatus, optSafariHeaders, _) = try request("OPTIONS", "/context/events", origin: "safari-web-extension://test")
        XCTAssertEqual(optSafariStatus, 204)
        XCTAssertEqual(optSafariHeaders["access-control-allow-origin"], "safari-web-extension://test")

        let (optEvilStatus, _, _) = try request("OPTIONS", "/handoff", origin: "https://evil.example")
        XCTAssertEqual(optEvilStatus, 403)

        let (badPngStatus, _, _) = try request("POST", "/handoff", origin: "chrome-extension://ext", body: [
            "imageBase64": Data("not-png".utf8).base64EncodedString()
        ])
        XCTAssertEqual(badPngStatus, 400)

        let (blStatus, _, blJSON) = try request("POST", "/context/events", body: [
            "modality": "speech",
            "producer": "voice.local",
            "scene": ["app_id": "com.agilebits.onepassword7", "app_name": "1Password"]
        ])
        XCTAssertEqual(blStatus, 200)
        XCTAssertEqual(blJSON?["dropped"] as? String, "blacklisted_app")
        XCTAssertFalse(FileManager.default.fileExists(atPath: PersonalContextStore.eventsFileURL(in: context).path))

        let (okEvtStatus, _, okEvtJSON) = try request("POST", "/context/events", body: [
            "modality": "speech",
            "producer": "voice.local",
            "scene": ["app_id": "com.todesktop.cursor", "app_name": "Cursor"],
            "focus": [
                "emphasized_text": ["hello"],
                "surrounding_text": "sk-live-secret1234567890abcdef1234 bob@example.com password=TopSecret88"
            ]
        ])
        XCTAssertEqual(okEvtStatus, 201)
        XCTAssertGreaterThanOrEqual((okEvtJSON?["redacted_count"] as? Int) ?? 0, 3)
        XCTAssertLessThanOrEqual((okEvtJSON?["bytes"] as? Int) ?? 9999, 3800)

        let rawEvents = try String(contentsOf: PersonalContextStore.eventsFileURL(in: context), encoding: .utf8)
        XCTAssertFalse(rawEvents.contains("sk-live-secret1234567890abcdef1234"))
        XCTAssertFalse(rawEvents.contains("bob@example.com"))
        XCTAssertFalse(rawEvents.contains("TopSecret88"))
    }

    func testAC28Concurrent4Writer1000EventsZeroTear() throws {
        let tmp = try makeTempDir("dz-mcp-ac28")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let spool = tmp.appendingPathComponent("handoff", isDirectory: true)
        let context = tmp.appendingPathComponent("personal-context", isDirectory: true)

        let server = try XCTUnwrap(LocalHTTPIngestServer.start(port: 0, spoolDir: spool, contextDir: context))
        defer { server.stop() }
        let port = server.port

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "ac28.writers", attributes: .concurrent)
        final class ErrorCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ message: String) {
                lock.lock()
                items.append(message)
                lock.unlock()
            }
            func snapshot() -> [String] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }
        let errors = ErrorCollector()
        let perWriter = 250

        // 2 HTTP writers via POST /context/events
        for writerIdx in 0..<2 {
            group.enter()
            queue.async {
                defer { group.leave() }
                let session = URLSession(configuration: .ephemeral)
                let url = URL(string: "http://127.0.0.1:\(port)/context/events")!
                for i in 0..<perWriter {
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let payload: [String: Any] = [
                        "modality": "speech",
                        "producer": "ac28.http.\(writerIdx)",
                        "scene": ["app_id": "com.apple.Terminal", "app_name": "Terminal"],
                        "intent": "speech.utterance",
                        "focus": ["emphasized_text": ["http-\(writerIdx)-\(i)"]]
                    ]
                    req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
                    let sem = DispatchSemaphore(value: 0)
                    final class StatusBox: @unchecked Sendable { var code = 0 }
                    let statusBox = StatusBox()
                    session.dataTask(with: req) { _, resp, _ in
                        statusBox.code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        sem.signal()
                    }.resume()
                    _ = sem.wait(timeout: .now() + 5)
                    if statusBox.code != 201 {
                        errors.append("http-\(writerIdx)-\(i) status=\(statusBox.code)")
                    }
                }
            }
        }

        // 2 direct PersonalContextStore.append writers
        for writerIdx in 0..<2 {
            group.enter()
            queue.async {
                defer { group.leave() }
                for i in 0..<perWriter {
                    let evt = PersonalContextStore.append(
                        tStart: Date(),
                        modality: "visual_focus",
                        producer: "ac28.store.\(writerIdx)",
                        scene: PersonalContextScene(appID: "com.todesktop.cursor", appName: "Cursor"),
                        intent: "annotate.copy_to_ai",
                        focus: DeicticFocusResult(
                            emphasizedText: ["store-\(writerIdx)-\(i)"],
                            typedNotes: [],
                            callouts: [],
                            gestureKinds: ["arrow"],
                            surroundingText: "Concurrent line \(i)"
                        ),
                        directoryURL: context
                    )
                    if evt == nil {
                        errors.append("store-\(writerIdx)-\(i) returned nil")
                    }
                }
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        let collectedErrors = errors.snapshot()
        XCTAssertTrue(collectedErrors.isEmpty, "Unexpected writer errors: \(collectedErrors.prefix(5))")

        let eventsURL = PersonalContextStore.eventsFileURL(in: context)
        let attrs = try FileManager.default.attributesOfItem(atPath: eventsURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(mode & 0o777, 0o600)

        let rawData = try Data(contentsOf: eventsURL)
        let lines = rawData.split(separator: 0x0A, omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 1000)
        for line in lines {
            XCTAssertLessThanOrEqual(line.count + 1, 3800)
            let parsed = try JSONSerialization.jsonObject(with: Data(line), options: [])
            XCTAssertTrue(parsed is [String: Any])
        }
    }

    // MARK: - Cross-Channel Extension Handoff -> MCPHandoffStore SSOT & HTTP Hardening

    func testExtensionHandoffReadableByMCPHandoffStoreAndLegacyJsonFileFormat() throws {
        let spool = try makeTempDir("dz-ext-spool")
        let context = try makeTempDir("dz-ext-ctx")
        defer {
            try? FileManager.default.removeItem(at: spool)
            try? FileManager.default.removeItem(at: context)
        }
        guard let server = LocalHTTPIngestServer.start(port: 0, spoolDir: spool, contextDir: context) else {
            XCTFail("Failed to bind loopback server")
            return
        }
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(server.port)/handoff")!
        let payload: [String: Any] = [
            "imageBase64": Self.tinyPNGBase64,
            "source": "chrome-extension",
            "title": "Checkout Page — token=ExtSecretVal99",
            "url": "https://shop.example/checkout",
            "note": "Fix padding sk-proj-ExtNoteSecret1234567890abcd",
            "callouts": [["number": 1, "text": "Pay button", "selector": "#pay-btn"]]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("chrome-extension://abcdefghijklmnop", forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        final class ResponseBox: @unchecked Sendable {
            var status = 0
            var body: [String: Any] = [:]
        }
        let box = ResponseBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession(configuration: .ephemeral).dataTask(with: req) { data, resp, _ in
            box.status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let data, let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                box.body = parsed
            }
            sem.signal()
        }.resume()
        XCTAssertEqual(sem.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(box.status, 201)
        let savedID = (box.body["id"] as? String) ?? ""
        XCTAssertFalse(savedID.isEmpty)

        // P0 regression: CLI's MCPHandoffStore MUST read extension captures directly!
        let latest = try XCTUnwrap(MCPHandoffStore.latest(directoryURL: spool))
        XCTAssertEqual(latest.metadata.id, savedID)
        XCTAssertEqual(latest.metadata.source, "chrome-extension")
        XCTAssertEqual(latest.metadata.url, "https://shop.example/checkout")
        XCTAssertEqual(latest.metadata.calloutCount, 1)
        XCTAssertEqual(latest.metadata.width, 1)
        XCTAssertEqual(latest.metadata.height, 1)
        XCTAssertEqual(MCPHandoffStore.list(directoryURL: spool).count, 1)
        XCTAssertEqual(MCPHandoffStore.get(id: savedID, directoryURL: spool)?.metadata.id, savedID)

        // Also verify legacy extension JSON (only "jsonFile", NO "metaFile" or "privacyCount") decodes cleanly!
        let legacySpool = try makeTempDir("dz-legacy-ext")
        defer { try? FileManager.default.removeItem(at: legacySpool) }
        let pngData = try XCTUnwrap(Data(base64Encoded: Self.tinyPNGBase64))
        try PersonalContextStore.writeAtomicPrivateFile(pngData, to: legacySpool.appendingPathComponent("1700000000001-legacy123.png"))
        let legacyJSON = """
        {"id":"legacy123","createdAt":"2026-12-22T10:00:00.000Z","source":"extension","calloutCount":2,"imageFile":"1700000000001-legacy123.png","jsonFile":"1700000000001-legacy123.json","url":"https://legacy.example"}
        """
        try PersonalContextStore.writeAtomicPrivateFile(Data(legacyJSON.utf8), to: legacySpool.appendingPathComponent("1700000000001-legacy123.json"))
        try PersonalContextStore.writeAtomicPrivateFile(Data(legacyJSON.utf8), to: legacySpool.appendingPathComponent("latest.json"))

        let legacyLatest = try XCTUnwrap(MCPHandoffStore.latest(directoryURL: legacySpool))
        XCTAssertEqual(legacyLatest.metadata.id, "legacy123")
        XCTAssertEqual(legacyLatest.metadata.url, "https://legacy.example")
        XCTAssertEqual(legacyLatest.metadata.width, 1)
        XCTAssertEqual(legacyLatest.metadata.height, 1)
        XCTAssertEqual(MCPHandoffStore.clear(directoryURL: legacySpool), 1)
    }

    func testHTTPParserRejectsMalformedContentLengthAndBrokenChunkedBodies() throws {
        let spool = try makeTempDir("dz-http-hard-spool")
        let context = try makeTempDir("dz-http-hard-ctx")
        defer {
            try? FileManager.default.removeItem(at: spool)
            try? FileManager.default.removeItem(at: context)
        }
        guard let server = LocalHTTPIngestServer.start(port: 0, spoolDir: spool, contextDir: context) else {
            XCTFail("Failed to bind loopback server")
            return
        }
        defer { server.stop() }

        func sendRawHTTP(_ raw: String) throws -> String {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            XCTAssertGreaterThanOrEqual(fd, 0)
            defer { Darwin.close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = server.port.bigEndian
            addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
            let rc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            XCTAssertEqual(rc, 0)
            let data = Data(raw.utf8)
            _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, data.count) }
            _ = Darwin.shutdown(fd, SHUT_WR)
            var out = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n <= 0 { break }
                out.append(contentsOf: buf[0..<n])
            }
            return String(data: out, encoding: .utf8) ?? ""
        }

        // 1. Non-numeric Content-Length -> 400
        let badCL = try sendRawHTTP("POST /context/events HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: abc\r\n\r\n{}")
        XCTAssertTrue(badCL.hasPrefix("HTTP/1.1 400 "), "Expected 400 for non-numeric Content-Length, got: \(badCL)")

        // 2. Simultaneous Transfer-Encoding + Content-Length -> 400
        let dualTE = try sendRawHTTP("POST /context/events HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n0\r\n\r\n")
        XCTAssertTrue(dualTE.hasPrefix("HTTP/1.1 400 "), "Expected 400 for dual TE+CL, got: \(dualTE)")

        // 3. Truncated / malformed chunked body -> 400 (never processed silently)
        let badChunk = try sendRawHTTP("POST /context/events HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello")
        XCTAssertTrue(badChunk.hasPrefix("HTTP/1.1 400 "), "Expected 400 for truncated chunked body, got: \(badChunk)")

        // 4. Valid chunked POST /context/events -> 201
        let body = "{\"modality\":\"speech\",\"producer\":\"chunk.test\",\"focus\":{\"emphasized_text\":[\"chunked ok\"]}}"
        let hexLen = String(body.utf8.count, radix: 16)
        let goodChunk = try sendRawHTTP("POST /context/events HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nContent-Type: application/json\r\n\r\n\(hexLen)\r\n\(body)\r\n0\r\n\r\n")
        XCTAssertTrue(goodChunk.hasPrefix("HTTP/1.1 201 "), "Expected 201 for valid chunked POST, got: \(goodChunk)")
    }
}
