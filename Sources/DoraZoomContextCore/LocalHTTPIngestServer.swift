#if !DORAZOOM_APP_STORE
import Darwin
import Foundation

/// Pure Darwin/Foundation loopback (`127.0.0.1`) HTTP/1.1 ingest server for
/// `POST /handoff`, `POST /context/events`, `GET /health`, and CORS preflight.
///
/// Guarantees:
/// - Zero AppKit/CoreGraphics/Vision/ScreenCaptureKit/SwiftUI linkage.
/// - Binds strictly to `127.0.0.1` (loopback only).
/// - Graceful `EADDRINUSE` skip: returns `nil` when another instance already owns the port.
/// - Origin allowlist: empty, `chrome-extension://`, `moz-extension://`, `safari-web-extension://`.
public final class LocalHTTPIngestServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 47831
    public static let maxHandoffBodyBytes = 10 * 1024 * 1024
    public static let maxContextBodyBytes = 64 * 1024

    public let port: UInt16
    private let listenFD: Int32
    private let spoolDir: URL
    private let contextDir: URL
    private let acceptQueue: DispatchQueue
    private let workerQueue: DispatchQueue
    private let connectionSemaphore = DispatchSemaphore(value: 32)
    private let stateLock = NSLock()
    private var isStopped = false

    private init(port: UInt16, listenFD: Int32, spoolDir: URL, contextDir: URL) {
        self.port = port
        self.listenFD = listenFD
        self.spoolDir = spoolDir
        self.contextDir = contextDir
        self.acceptQueue = DispatchQueue(label: "com.duola.dorazoom.mcp.http.accept", qos: .utility)
        self.workerQueue = DispatchQueue(label: "com.duola.dorazoom.mcp.http.worker", qos: .utility, attributes: .concurrent)
    }

    deinit {
        stop()
    }

    /// Starts listening on `127.0.0.1:<port>`.
    /// Returns `nil` silently if the port is already in use (`EADDRINUSE`).
    public static func start(
        port: UInt16,
        spoolDir: URL,
        contextDir: URL
    ) -> LocalHTTPIngestServer? {
        Darwin.signal(SIGPIPE, SIG_IGN)

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var reuse: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            if err == EADDRINUSE {
                return nil
            }
            return nil
        }

        guard Darwin.listen(fd, 64) == 0 else {
            Darwin.close(fd)
            return nil
        }

        var actualPort = port
        if port == 0 {
            var boundAddr = sockaddr_in()
            var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.getsockname(fd, sockPtr, &boundLen)
                }
            }
            if nameRes == 0 {
                actualPort = UInt16(bigEndian: boundAddr.sin_port)
            }
        }

        let server = LocalHTTPIngestServer(
            port: actualPort,
            listenFD: fd,
            spoolDir: spoolDir,
            contextDir: contextDir
        )
        server.beginAcceptLoop()
        return server
    }

    public func stop() {
        stateLock.lock()
        if isStopped {
            stateLock.unlock()
            return
        }
        isStopped = true
        stateLock.unlock()

        _ = Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    private func beginAcceptLoop() {
        acceptQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.stateLock.lock()
                let stopped = self.isStopped
                self.stateLock.unlock()
                if stopped { break }

                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.accept(self.listenFD, sockPtr, &clientLen)
                    }
                }
                if clientFD < 0 {
                    if errno == EINTR { continue }
                    break
                }

                var noSigPipe: Int32 = 1
                _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                var timeout = timeval(tv_sec: 15, tv_usec: 0)
                _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

                self.connectionSemaphore.wait()
                self.workerQueue.async { [weak self] in
                    defer {
                        Darwin.close(clientFD)
                        self?.connectionSemaphore.signal()
                    }
                    self?.handleClient(fd: clientFD)
                }
            }
        }
    }

    // MARK: - HTTP Request Parsing & Routing

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private enum ReadRequestOutcome {
        case request(ParsedHTTPRequest)
        case payloadTooLarge(maxBytes: Int, origin: String)
        case badRequest(String, origin: String)
        case empty
    }

    private func handleClient(fd: Int32) {
        switch readHTTPRequest(fd: fd) {
        case .empty:
            return
        case .badRequest(let msg, let origin):
            let cors = Self.corsHeaders(for: origin)
            sendJSON(fd: fd, status: 400, reason: "Bad Request", object: ["ok": false, "error": msg], extraHeaders: cors)
        case .payloadTooLarge(let maxBytes, let origin):
            let cors = Self.corsHeaders(for: origin)
            let label = maxBytes >= 1024 * 1024 ? "\(maxBytes / (1024 * 1024)) MB" : "\(maxBytes / 1024) KB"
            sendJSON(fd: fd, status: 413, reason: "Payload Too Large", object: ["ok": false, "error": "Payload exceeds \(label) limit"], extraHeaders: cors)
        case .request(let req):
            route(req: req, fd: fd)
        }
    }

    private func route(req: ParsedHTTPRequest, fd: Int32) {
        let method = req.method.uppercased()
        let path = req.path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let origin = req.headers["origin"] ?? ""
        let cors = Self.corsHeaders(for: origin)

        if path == "/health" && method == "GET" {
            sendJSON(
                fd: fd,
                status: 200,
                reason: "OK",
                object: [
                    "ok": true,
                    "service": NativeMCPServer.serviceName,
                    "version": NativeMCPServer.serviceVersion
                ],
                extraHeaders: cors
            )
            return
        }

        if (path == "/handoff" || path == "/context/events") && method == "OPTIONS" {
            if !origin.isEmpty && !Self.isAllowedOrigin(origin) {
                sendJSON(fd: fd, status: 403, reason: "Forbidden", object: ["ok": false, "error": "Forbidden origin"])
                return
            }
            var headers = cors
            headers["Access-Control-Allow-Methods"] = "POST, OPTIONS"
            headers["Access-Control-Allow-Headers"] = "Content-Type"
            headers["Access-Control-Max-Age"] = "600"
            sendEmpty(fd: fd, status: 204, reason: "No Content", extraHeaders: headers)
            return
        }

        if path == "/handoff" && method == "POST" {
            guard Self.isAllowedOrigin(origin) else {
                sendJSON(fd: fd, status: 403, reason: "Forbidden", object: ["ok": false, "error": "Forbidden origin"])
                return
            }
            handlePostHandoff(body: req.body, origin: origin, cors: cors, fd: fd)
            return
        }

        if path == "/context/events" && method == "POST" {
            guard Self.isAllowedOrigin(origin) else {
                sendJSON(fd: fd, status: 403, reason: "Forbidden", object: ["ok": false, "error": "Forbidden origin"])
                return
            }
            handlePostContextEvent(body: req.body, cors: cors, fd: fd)
            return
        }

        sendJSON(fd: fd, status: 404, reason: "Not Found", object: ["ok": false, "error": "Not found"], extraHeaders: cors)
    }

    private func handlePostHandoff(body: Data, origin: String, cors: [String: String], fd: Int32) {
        if body.count > Self.maxHandoffBodyBytes {
            sendJSON(fd: fd, status: 413, reason: "Payload Too Large", object: ["ok": false, "error": "Payload exceeds 10 MB limit"], extraHeaders: cors)
            return
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: []),
              let payload = parsed as? [String: Any] else {
            let isValidJSON = (try? JSONSerialization.jsonObject(with: body, options: [])) != nil
            let errMsg = isValidJSON ? "JSON body must be an object" : "Invalid JSON body"
            sendJSON(fd: fd, status: 400, reason: "Bad Request", object: ["ok": false, "error": errMsg], extraHeaders: cors)
            return
        }

        guard let pngData = NativeMCPServer.decodePNGBase64(payload["imageBase64"] as? String) else {
            sendJSON(fd: fd, status: 400, reason: "Bad Request", object: ["ok": false, "error": "Invalid or missing PNG imageBase64"], extraHeaders: cors)
            return
        }
        guard pngData.count <= Self.maxHandoffBodyBytes else {
            sendJSON(fd: fd, status: 413, reason: "Payload Too Large", object: ["ok": false, "error": "Decoded PNG exceeds 10 MB limit"], extraHeaders: cors)
            return
        }

        let rawSource = (payload["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveSource = !rawSource.isEmpty ? rawSource : (!origin.isEmpty ? "extension" : "http")

        do {
            let saved = try NativeMCPServer.saveCaptureToSpool(
                spoolDir: spoolDir,
                pngData: pngData,
                payload: payload,
                effectiveSource: effectiveSource
            )
            NativeMCPServer.mirrorHandoffToTimeline(
                contextDir: contextDir,
                savedID: saved.id,
                createdAt: saved.createdAt,
                imageFile: saved.imageFile,
                payload: payload,
                effectiveSource: effectiveSource
            )
            sendJSON(
                fd: fd,
                status: 201,
                reason: "Created",
                object: [
                    "ok": true,
                    "id": saved.id,
                    "createdAt": saved.createdAt
                ],
                extraHeaders: cors
            )
        } catch {
            sendJSON(
                fd: fd,
                status: 500,
                reason: "Internal Server Error",
                object: ["ok": false, "error": error.localizedDescription],
                extraHeaders: cors
            )
        }
    }

    private func handlePostContextEvent(body: Data, cors: [String: String], fd: Int32) {
        if body.count > Self.maxContextBodyBytes {
            sendJSON(fd: fd, status: 413, reason: "Payload Too Large", object: ["ok": false, "error": "Payload exceeds 64 KB limit"], extraHeaders: cors)
            return
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: []),
              let payload = parsed as? [String: Any] else {
            let isValidJSON = (try? JSONSerialization.jsonObject(with: body, options: [])) != nil
            let errMsg = isValidJSON ? "JSON body must be an object" : "Invalid JSON body"
            sendJSON(fd: fd, status: 400, reason: "Bad Request", object: ["ok": false, "error": errMsg], extraHeaders: cors)
            return
        }

        let result = NativeMCPServer.appendOpenContextEvent(contextDir: contextDir, payload: payload)
        if let err = result.error {
            sendJSON(fd: fd, status: 400, reason: "Bad Request", object: ["ok": false, "error": err], extraHeaders: cors)
            return
        }
        if let dropped = result.dropped {
            sendJSON(fd: fd, status: 200, reason: "OK", object: ["ok": true, "dropped": dropped], extraHeaders: cors)
            return
        }
        sendJSON(
            fd: fd,
            status: 201,
            reason: "Created",
            object: [
                "ok": true,
                "id": result.id ?? "",
                "redacted_count": result.redactedCount,
                "bytes": result.bytes
            ],
            extraHeaders: cors
        )
    }

    // MARK: - Socket Reading & Framing

    private func readHTTPRequest(fd: Int32) -> ReadRequestOutcome {
        let headerSeparator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let maxHeaderBytes = 64 * 1024
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)

        var headerRange: Range<Data.Index>?
        while headerRange == nil {
            let n = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return .empty
            }
            if n == 0 {
                return .empty
            }
            buffer.append(contentsOf: chunk[0..<n])
            if let r = buffer.range(of: headerSeparator) {
                headerRange = r
            } else if buffer.count > maxHeaderBytes {
                return .badRequest("HTTP headers too large", origin: "")
            }
        }

        guard let sep = headerRange,
              let headerText = String(data: buffer[buffer.startIndex..<sep.lowerBound], encoding: .utf8) else {
            return .badRequest("Malformed HTTP headers", origin: "")
        }

        let headerLines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = headerLines.first else {
            return .badRequest("Missing request line", origin: "")
        }
        let reqParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard reqParts.count >= 2 else {
            return .badRequest("Malformed request line", origin: "")
        }
        let method = String(reqParts[0])
        let rawPath = String(reqParts[1])

        var headers: [String: String] = [:]
        var hasContentLength = false
        for line in headerLines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "content-length" {
                if hasContentLength, headers[key] != val {
                    return .badRequest("Conflicting Content-Length headers", origin: headers["origin"] ?? "")
                }
                hasContentLength = true
            }
            headers[key] = val
        }

        let origin = headers["origin"] ?? ""
        let routePath = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        let maxAllowedBody = routePath == "/context/events" ? Self.maxContextBodyBytes : Self.maxHandoffBodyBytes

        var body = Data(buffer[sep.upperBound...])
        let transferEncoding = headers["transfer-encoding"]?.lowercased() ?? ""
        let isChunked = transferEncoding.contains("chunked")

        if isChunked && hasContentLength {
            return .badRequest("Conflicting Transfer-Encoding and Content-Length headers", origin: origin)
        }

        if isChunked {
            switch readChunkedBody(fd: fd, initial: body, maxBytes: maxAllowedBody, chunk: &chunk) {
            case .ok(let decoded):
                body = decoded
            case .payloadTooLarge:
                return .payloadTooLarge(maxBytes: maxAllowedBody, origin: origin)
            case .badRequest(let msg):
                return .badRequest(msg, origin: origin)
            }
        } else if let lenStr = headers["content-length"] {
            guard let contentLength = Int(lenStr), contentLength >= 0 else {
                return .badRequest("Invalid Content-Length", origin: origin)
            }
            if contentLength > maxAllowedBody {
                return .payloadTooLarge(maxBytes: maxAllowedBody, origin: origin)
            }
            while body.count < contentLength {
                let remaining = contentLength - body.count
                let toRead = min(chunk.count, remaining)
                let n = chunk.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.read(fd, base, toRead)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    return .badRequest("Failed to read request body", origin: origin)
                }
                if n == 0 {
                    return .badRequest("Unexpected EOF reading request body", origin: origin)
                }
                body.append(contentsOf: chunk[0..<n])
            }
            if body.count > contentLength {
                body = Data(body.prefix(contentLength))
            }
        }

        return .request(ParsedHTTPRequest(method: method, path: rawPath, headers: headers, body: body))
    }

    private enum ChunkedReadResult {
        case ok(Data)
        case payloadTooLarge
        case badRequest(String)
    }

    private func readChunkedBody(fd: Int32, initial: Data, maxBytes: Int, chunk: inout [UInt8]) -> ChunkedReadResult {
        var rawBuffer = initial
        var decoded = Data()
        let crlf = Data([0x0D, 0x0A])
        let maxChunkHeaderLineBytes = 4096

        func fillMore() -> Bool {
            while true {
                let n = chunk.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.read(fd, base, raw.count)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                rawBuffer.append(contentsOf: chunk[0..<n])
                return true
            }
        }

        while true {
            var lineRange = rawBuffer.range(of: crlf)
            while lineRange == nil {
                if rawBuffer.count > maxChunkHeaderLineBytes {
                    return .badRequest("Chunk header line too large")
                }
                if !fillMore() { return .badRequest("Unexpected EOF in chunk header") }
                lineRange = rawBuffer.range(of: crlf)
            }
            guard let lr = lineRange else { return .badRequest("Malformed chunk header") }
            let sizeText = String(data: rawBuffer[rawBuffer.startIndex..<lr.lowerBound], encoding: .ascii)?
                .split(separator: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
            rawBuffer.removeSubrange(rawBuffer.startIndex..<lr.upperBound)
            guard !sizeText.isEmpty,
                  let chunkSize = Int(sizeText, radix: 16),
                  chunkSize >= 0 else {
                return .badRequest("Invalid chunk size")
            }
            if chunkSize == 0 {
                return .ok(decoded)
            }
            if chunkSize > maxBytes || decoded.count > maxBytes - chunkSize {
                return .payloadTooLarge
            }
            while rawBuffer.count < chunkSize + 2 {
                if !fillMore() { return .badRequest("Unexpected EOF in chunk payload") }
            }
            let dataEnd = rawBuffer.index(rawBuffer.startIndex, offsetBy: chunkSize)
            let crlfEnd = rawBuffer.index(dataEnd, offsetBy: 2)
            guard rawBuffer[dataEnd..<crlfEnd] == crlf else {
                return .badRequest("Missing CRLF after chunk payload")
            }
            decoded.append(rawBuffer[rawBuffer.startIndex..<dataEnd])
            rawBuffer.removeSubrange(rawBuffer.startIndex..<crlfEnd)
        }
    }

    // MARK: - CORS & Response Helpers

    public static func isAllowedOrigin(_ origin: String) -> Bool {
        if origin.isEmpty { return true }
        return origin.hasPrefix("chrome-extension://")
            || origin.hasPrefix("moz-extension://")
            || origin.hasPrefix("safari-web-extension://")
    }

    private static func corsHeaders(for origin: String) -> [String: String] {
        guard !origin.isEmpty, isAllowedOrigin(origin) else { return [:] }
        return [
            "Access-Control-Allow-Origin": origin,
            "Vary": "Origin"
        ]
    }

    private func sendJSON(
        fd: Int32,
        status: Int,
        reason: String,
        object: [String: Any],
        extraHeaders: [String: String] = [:]
    ) {
        let payload = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(payload.count)",
            "Connection: close"
        ]
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }
        var response = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        response.append(payload)
        writeAll(fd: fd, data: response)
    }

    private func sendEmpty(
        fd: Int32,
        status: Int,
        reason: String,
        extraHeaders: [String: String] = [:]
    ) {
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Length: 0",
            "Connection: close"
        ]
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }
        let response = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        writeAll(fd: fd, data: response)
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(fd, base + offset, data.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if n == 0 { return }
                offset += n
            }
        }
    }
}
#endif
