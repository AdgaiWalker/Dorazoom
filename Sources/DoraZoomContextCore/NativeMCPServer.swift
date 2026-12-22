#if !DORAZOOM_APP_STORE
import Darwin
import Foundation

/// Native Swift MCP server (stdio JSON-RPC 2.0 + loopback HTTP ingest) with
/// 100% protocol and behavior parity with `mcp/dorazoom-mcp.mjs`.
public final class NativeMCPServer: @unchecked Sendable {
    public static let serviceName = "dorazoom-mcp"
    public static let serviceVersion = "1.1.0"
    public static let defaultProtocolVersion = "2024-11-05"
    public static let maxCaptures = MCPHandoffStore.maxEntries
    public static let maxTimelineLineBytes = PersonalContextStore.maxLineBytes

    public enum FramingMode: String, Sendable {
        case ndjson
        case contentLength = "content-length"
    }

    public struct SavedCapture: Equatable, Sendable {
        public let id: String
        public let createdAt: String
        public let imageFile: String
        public let jsonFile: String
    }

    public struct OpenContextAppendResult: Equatable, Sendable {
        public let id: String?
        public let dropped: String?
        public let redactedCount: Int
        public let bytes: Int
        public let error: String?
    }

    private struct CaptureEntry {
        let id: String
        let meta: [String: Any]
        let jsonFilename: String
        let pngFilename: String
        let jsonURL: URL
        let pngURL: URL
        let sortMs: Double
    }

    private static let timestampLock = NSLock()
    nonisolated(unsafe) private static var lastWriteTimestampMs: Int64 = 0

    private let spoolDir: URL
    private let contextDir: URL
    private let writeOutput: (Data) -> Void
    private var framingMode: FramingMode = .ndjson
    private var connectedClientName: String = "unknown"

    public init(
        spoolDir: URL = MCPHandoffStore.defaultDirectoryURL,
        contextDir: URL = PersonalContextStore.defaultDirectoryURL,
        writeOutput: @escaping (Data) -> Void
    ) {
        self.spoolDir = spoolDir
        self.contextDir = contextDir
        self.writeOutput = writeOutput
    }

    // MARK: - CLI Entrypoints

    public static func resolveHTTPPort(args: [String], env: [String: String] = ProcessInfo.processInfo.environment) -> UInt16? {
        if args.contains("--no-http") {
            return nil
        }
        if let idx = args.firstIndex(of: "--port"), idx + 1 < args.count {
            let val = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if val == "off" || val == "false" || val == "none" { return nil }
            if let port = Int(val), port >= 0, port <= 65535 {
                return port == 0 ? nil : UInt16(port)
            }
            return LocalHTTPIngestServer.defaultPort
        }
        guard let raw = env["DORAZOOM_MCP_PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return LocalHTTPIngestServer.defaultPort
        }
        let normalized = raw.lowercased()
        if normalized == "off" || normalized == "false" || normalized == "none" {
            return nil
        }
        guard let port = Int(normalized), port >= 0, port <= 65535 else {
            return LocalHTTPIngestServer.defaultPort
        }
        return port == 0 ? nil : UInt16(port)
    }

    public static func renderPrintConfig(cliPath: String = DoraZoomContextInfo.currentExecutablePath()) -> String {
        let resolvedPath = cliPath.isEmpty ? "/Applications/DoraZoom.app/Contents/Helpers/dorazoom" : cliPath
        let escapedPath = jsonStringLiteral(resolvedPath)
        let jsonSnippet = """
        {
          "mcpServers": {
            "dorazoom": {
              "command": \(escapedPath),
              "args": [
                "mcp"
              ]
            }
          }
        }
        """

        return [
            "# DoraZoom MCP Setup Snippets",
            "",
            "## 1. Cursor (~/.cursor/mcp.json)",
            jsonSnippet,
            "",
            "## 2. Claude Code (CLI)",
            "claude mcp add dorazoom -- \(escapedPath) mcp",
            "",
            "## 3. Codex (~/.codex/config.toml)",
            "[mcp_servers.dorazoom]",
            "command = \(escapedPath)",
            "args = [\"mcp\"]",
            "",
            "## 4. Antigravity (mcp_config.json)",
            jsonSnippet,
            "",
            "## Available MCP Tools",
            "- dorazoom_get_latest_capture / dorazoom_list_captures / dorazoom_get_capture / dorazoom_clear_captures",
            "- dorazoom_get_timeline (reads ~/.personal-context/events.jsonl with 0600 permissions & audit.jsonl read log)",
            ""
        ].joined(separator: "\n")
    }

    public static func renderHelp() -> String {
        [
            "\(serviceName) v\(serviceVersion) — Local MCP bridge & cross-modal personal context kernel",
            "",
            "Usage: dorazoom mcp [--print-config | --stats | --no-http | --port N | --help]",
            "",
            "Tools exposed over stdio MCP:",
            "  dorazoom_get_latest_capture  Latest annotated capture PNG + DOM/CSS Markdown",
            "  dorazoom_list_captures       List recent captures in ~/.dorazoom/handoff",
            "  dorazoom_get_capture         Fetch a specific capture by id",
            "  dorazoom_clear_captures      Clear the local handoff spool",
            "  dorazoom_get_timeline        Query ~/.personal-context/events.jsonl with episode clustering & cross-modal alignment",
            "",
            "Localhost HTTP endpoints (127.0.0.1:47831):",
            "  POST /handoff                Receive browser extension PNG + DOM/CSS handoff",
            "  POST /context/events         Open fail-closed personal-context/v1 ingest for speech & external producers",
            ""
        ].joined(separator: "\n")
    }

    /// Runs the native stdio MCP server + optional loopback HTTP ingest until stdin EOF / SIGINT / SIGTERM.
    public static func runStdio(args: [String]) -> Never {
        let spoolDir = MCPHandoffStore.defaultDirectoryURL
        let contextDir = PersonalContextStore.defaultDirectoryURL
        _ = PersonalContextStore.ensurePrivateDirectory(spoolDir)

        let httpPort = resolveHTTPPort(args: args)
        let httpServer = httpPort.flatMap { LocalHTTPIngestServer.start(port: $0, spoolDir: spoolDir, contextDir: contextDir) }

        Darwin.signal(SIGPIPE, SIG_IGN)
        let signalQueue = DispatchQueue(label: "com.duola.dorazoom.mcp.signals")
        Darwin.signal(SIGINT, SIG_IGN)
        Darwin.signal(SIGTERM, SIG_IGN)

        let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        sigInt.setEventHandler {
            httpServer?.stop()
            Darwin._exit(0)
        }
        sigInt.resume()

        let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        sigTerm.setEventHandler {
            httpServer?.stop()
            Darwin._exit(0)
        }
        sigTerm.resume()

        let stdoutLock = NSLock()
        let server = NativeMCPServer(spoolDir: spoolDir, contextDir: contextDir) { data in
            stdoutLock.lock()
            defer { stdoutLock.unlock() }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var offset = 0
                while offset < data.count {
                    let n = Darwin.write(STDOUT_FILENO, base + offset, data.count - offset)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    if n == 0 { return }
                    offset += n
                }
            }
        }

        var rxBuffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = chunk.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(STDIN_FILENO, base, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                break
            }
            rxBuffer.append(contentsOf: chunk[0..<n])
            server.drain(buffer: &rxBuffer)
        }

        httpServer?.stop()
        Darwin._exit(0)
    }

    // MARK: - Dual-Framing Stdio Buffer Processing

    public func drain(buffer: inout Data) {
        while !buffer.isEmpty {
            // Trim leading CR/LF/space/tab between messages.
            var start = buffer.startIndex
            while start < buffer.endIndex {
                let b = buffer[start]
                if b == 0x0D || b == 0x0A || b == 0x20 || b == 0x09 {
                    start = buffer.index(after: start)
                } else {
                    break
                }
            }
            if start > buffer.startIndex {
                buffer.removeSubrange(buffer.startIndex..<start)
            }
            if buffer.isEmpty { return }

            let prefixLen = min(buffer.count, 32)
            let prefixASCII = String(data: buffer.prefix(prefixLen), encoding: .ascii)?.lowercased() ?? ""

            if prefixASCII.hasPrefix("content-length:") || prefixASCII.hasPrefix("content-type:") {
                let crlfcrlf = Data([0x0D, 0x0A, 0x0D, 0x0A])
                let lflf = Data([0x0A, 0x0A])
                let sepRange: Range<Data.Index>
                if let r = buffer.range(of: crlfcrlf) {
                    sepRange = r
                } else if let r = buffer.range(of: lflf) {
                    sepRange = r
                } else {
                    return
                }

                let headerText = String(data: buffer[buffer.startIndex..<sepRange.lowerBound], encoding: .ascii) ?? ""
                guard let contentLength = Self.extractContentLength(from: headerText) else {
                    buffer.removeSubrange(buffer.startIndex..<sepRange.upperBound)
                    continue
                }
                let availableBodyBytes = buffer.distance(from: sepRange.upperBound, to: buffer.endIndex)
                if availableBodyBytes < contentLength {
                    return
                }
                framingMode = .contentLength
                let bodyEnd = buffer.index(sepRange.upperBound, offsetBy: contentLength)
                let bodyData = Data(buffer[sepRange.upperBound..<bodyEnd])
                buffer.removeSubrange(buffer.startIndex..<bodyEnd)
                processRawMessage(bodyData)
                continue
            }

            guard let nlIndex = buffer.firstIndex(of: 0x0A) else {
                return
            }
            framingMode = .ndjson
            let lineData = Data(buffer[buffer.startIndex..<nlIndex])
            buffer.removeSubrange(buffer.startIndex...nlIndex)
            processRawMessage(lineData)
        }
    }

    public func processRawMessage(_ data: Data) {
        let trimmedText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedText.isEmpty { return }
        guard let trimmedData = trimmedText.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: trimmedData, options: [.fragmentsAllowed]) else {
            sendMessage([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"]
            ])
            return
        }
        handleJSONRPCObject(parsed)
    }

    private func handleJSONRPCObject(_ raw: Any) {
        guard let req = raw as? [String: Any] else {
            sendMessage([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32600, "message": "Invalid Request"]
            ])
            return
        }

        let hasID = req.keys.contains("id")
        let id = req["id"] ?? NSNull()
        guard let method = req["method"] as? String else {
            if hasID {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": ["code": -32600, "message": "Invalid Request: missing method"]
                ])
            }
            return
        }

        // Notifications (no `id` key) never receive a JSON-RPC response.
        guard hasID else { return }

        let params = req["params"] as? [String: Any]

        switch method {
        case "initialize":
            if let clientInfo = params?["clientInfo"] as? [String: Any],
               let name = clientInfo["name"] as? String {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    connectedClientName = trimmed
                }
            }
            let protocolVersion = (params?["protocolVersion"] as? String) ?? Self.defaultProtocolVersion
            sendMessage([
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": protocolVersion,
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": [
                        "name": Self.serviceName,
                        "version": Self.serviceVersion
                    ]
                ]
            ])

        case "ping":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id,
                "result": [String: Any]()
            ])

        case "tools/list":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id,
                "result": ["tools": Self.toolDefinitions]
            ])

        case "tools/call":
            let toolName = (params?["name"] as? String) ?? ""
            let toolArgs = (params?["arguments"] as? [String: Any]) ?? [:]
            let result = handleToolCall(name: toolName, args: toolArgs)
            sendMessage([
                "jsonrpc": "2.0",
                "id": id,
                "result": result
            ])

        default:
            sendMessage([
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": -32601,
                    "message": "Method not found: \(method)"
                ]
            ])
        }
    }

    private func sendMessage(_ obj: [String: Any]) {
        guard let payload = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            return
        }
        var frame = Data()
        if framingMode == .contentLength {
            frame.append(Data("Content-Length: \(payload.count)\r\n\r\n".utf8))
            frame.append(payload)
        } else {
            frame.append(payload)
            frame.append(0x0A)
        }
        writeOutput(frame)
    }

    // MARK: - Tool Schemas & Dispatch

    public static var toolDefinitions: [[String: Any]] { [
        [
            "name": "dorazoom_get_latest_capture",
            "description": "Retrieve the most recent annotated DoraZoom capture (PNG image + structured Markdown context with note, URL, viewport, callouts, and DOM/CSS metadata) from the local handoff spool.",
            "inputSchema": [
                "type": "object",
                "properties": [String: Any](),
                "additionalProperties": false
            ]
        ],
        [
            "name": "dorazoom_list_captures",
            "description": "List recent DoraZoom captures stored in the local handoff spool with id, timestamp, source, note, URL, and callout count.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of recent captures to return (1-20, default 10).",
                        "minimum": 1,
                        "maximum": maxCaptures,
                        "default": 10
                    ]
                ],
                "additionalProperties": false
            ]
        ],
        [
            "name": "dorazoom_get_capture",
            "description": "Retrieve a specific DoraZoom capture by its id, returning both the annotated PNG image and structured Markdown metadata.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": [
                        "type": "string",
                        "description": "Capture ID returned by dorazoom_list_captures or POST /handoff."
                    ]
                ],
                "required": ["id"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "dorazoom_clear_captures",
            "description": "Remove all captures from the local DoraZoom handoff spool and return the number of captures removed.",
            "inputSchema": [
                "type": "object",
                "properties": [String: Any](),
                "additionalProperties": false
            ]
        ],
        [
            "name": "dorazoom_get_timeline",
            "description": "Retrieve the user's chronological, redacted local personal interaction timeline (scenes, emphasized focus text inside red circles/arrows/underlines/callouts, typed notes, and surrounding context) from ~/.personal-context/events.jsonl. Logs every read to audit.jsonl.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "since_hours": [
                        "type": "number",
                        "description": "Lookback window in hours (1-720, default 24).",
                        "minimum": 1,
                        "maximum": 720,
                        "default": 24
                    ],
                    "query": [
                        "type": "string",
                        "description": "Optional case-insensitive filter across app name, window title, emphasized focus text, notes, and context."
                    ],
                    "app_id": [
                        "type": "string",
                        "description": "Optional case-insensitive filter matching scene.app_id or scene.app_name (e.g. 'cursor', 'com.apple.Safari')."
                    ],
                    "modality": [
                        "type": "string",
                        "description": "Optional exact modality filter (e.g. 'visual_focus', 'speech')."
                    ],
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of recent timeline events to return (1-50, default 20).",
                        "minimum": 1,
                        "maximum": 50,
                        "default": 20
                    ],
                    "group_episodes": [
                        "type": "boolean",
                        "description": "Group contiguous events into working episodes with Scene Flow summary (default true).",
                        "default": true
                    ],
                    "episode_gap_minutes": [
                        "type": "number",
                        "description": "Idle gap in minutes that splits working episodes (1-60, default 5).",
                        "minimum": 1,
                        "maximum": 60,
                        "default": 5
                    ],
                    "align_window_seconds": [
                        "type": "number",
                        "description": "Temporal window in seconds for cross-modal alignment e.g. speech <-> visual_focus (0-120, default 15).",
                        "minimum": 0,
                        "maximum": 120,
                        "default": 15
                    ]
                ],
                "additionalProperties": false
            ]
        ]
    ]
    }

    public func handleToolCall(name: String, args: [String: Any]) -> [String: Any] {
        switch name {
        case "dorazoom_get_latest_capture":
            guard let latest = Self.resolveLatestCapture(spoolDir: spoolDir) else {
                return [
                    "content": [
                        [
                            "type": "text",
                            "text": "No DoraZoom captures found in local handoff spool (\(spoolDir.path)). Capture a screenshot in DoraZoom or the DoraZoom browser extension and press Enter to hand it off."
                        ]
                    ]
                ]
            }
            return Self.buildCaptureToolResult(entry: latest)

        case "dorazoom_list_captures":
            var limit = 10
            if let num = Self.asFiniteDouble(args["limit"]) {
                limit = max(1, min(Self.maxCaptures, Int(num)))
            }
            let captures = Self.scanCaptures(spoolDir: spoolDir)
                .prefix(limit)
                .map(Self.summarizeCapture)
            let obj: [String: Any] = [
                "count": captures.count,
                "captures": captures
            ]
            return [
                "content": [
                    [
                        "type": "text",
                        "text": Self.prettyJSONString(obj)
                    ]
                ]
            ]

        case "dorazoom_get_capture":
            let rawID = (args["id"] as? String) ?? ""
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty || id.contains("/") || id.contains("\\") || id.contains("..") {
                return [
                    "isError": true,
                    "content": [
                        [
                            "type": "text",
                            "text": "Invalid capture id: \(rawID)"
                        ]
                    ]
                ]
            }
            guard let found = Self.scanCaptures(spoolDir: spoolDir).first(where: { $0.id == id }) else {
                return [
                    "isError": true,
                    "content": [
                        [
                            "type": "text",
                            "text": "Capture not found: \(id)"
                        ]
                    ]
                ]
            }
            return Self.buildCaptureToolResult(entry: found)

        case "dorazoom_clear_captures":
            let removedCount = Self.clearSpool(spoolDir: spoolDir)
            let obj: [String: Any] = [
                "ok": true,
                "removedCount": removedCount
            ]
            return [
                "content": [
                    [
                        "type": "text",
                        "text": Self.prettyJSONString(obj)
                    ]
                ]
            ]

        case "dorazoom_get_timeline":
            let sinceHours: Double
            if let h = Self.asFiniteDouble(args["since_hours"]) {
                sinceHours = max(1, min(720, h))
            } else {
                sinceHours = 24
            }
            let limit: Int
            if let l = Self.asFiniteDouble(args["limit"]) {
                limit = max(1, min(50, Int(l)))
            } else {
                limit = 20
            }
            let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let appID = (args["app_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let modality = (args["modality"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let groupEpisodes: Bool
            if let b = args["group_episodes"] as? Bool {
                groupEpisodes = b
            } else {
                groupEpisodes = true
            }
            let episodeGapMinutes: Double
            if let g = Self.asFiniteDouble(args["episode_gap_minutes"]) {
                episodeGapMinutes = max(1, min(60, g))
            } else {
                episodeGapMinutes = 5
            }
            let alignWindowSeconds: Double
            if let w = Self.asFiniteDouble(args["align_window_seconds"]) {
                alignWindowSeconds = max(0, min(120, w))
            } else {
                alignWindowSeconds = 15
            }

            let events = Self.readPersonalTimeline(
                contextDir: contextDir,
                sinceHours: sinceHours,
                query: query,
                appID: appID,
                modality: modality,
                limit: limit
            )

            Self.appendAuditEntry(
                contextDir: contextDir,
                client: connectedClientName,
                sinceHours: sinceHours,
                query: query.isEmpty ? nil : query,
                appID: appID.isEmpty ? nil : appID,
                modality: modality.isEmpty ? nil : modality,
                returnedCount: events.count
            )

            let text = Self.formatTimelineMarkdown(
                events: events,
                contextDir: contextDir,
                sinceHours: sinceHours,
                query: query,
                appID: appID,
                modality: modality,
                groupEpisodes: groupEpisodes,
                episodeGapMinutes: episodeGapMinutes,
                alignWindowSeconds: alignWindowSeconds
            )
            return [
                "content": [
                    [
                        "type": "text",
                        "text": text
                    ]
                ]
            ]

        default:
            return [
                "isError": true,
                "content": [
                    [
                        "type": "text",
                        "text": "Unknown tool: \(name)"
                    ]
                ]
            ]
        }
    }

    // MARK: - Spool Storage (Rich Extension + Native Drop Parity)

    public static func decodePNGBase64(_ input: String?) -> Data? {
        guard let input else { return nil }
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased().hasPrefix("data:image/png;base64,") {
            let start = raw.index(raw.startIndex, offsetBy: "data:image/png;base64,".count)
            raw = String(raw[start...])
        }
        raw = raw.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !raw.isEmpty else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard let data = Data(base64Encoded: raw, options: []),
              MCPHandoffStore.isValidPNG(data) else {
            return nil
        }
        return data
    }

    public static func saveCaptureToSpool(
        spoolDir: URL,
        pngData: Data,
        payload: [String: Any],
        effectiveSource: String
    ) throws -> SavedCapture {
        guard PersonalContextStore.ensurePrivateDirectory(spoolDir) else {
            throw MCPHandoffStoreError.directoryCreationFailed
        }
        let ts = nextMonotonicTimestampMs()
        let id = randomHexID(bytes: 6)
        let createdAt = isoString(fromMs: ts)
        let stem = String(format: "%013lld-%@", ts, id)
        let pngFilename = "\(stem).png"
        let jsonFilename = "\(stem).json"
        let dims = MCPHandoffStore.pngDimensions(pngData)

        let callouts = payload["callouts"] as? [Any]
        let elements = payload["elements"] as? [Any]
        let calloutCount: Int
        if let n = asFiniteDouble(payload["calloutCount"]) {
            calloutCount = Int(n)
        } else if let callouts {
            calloutCount = callouts.count
        } else {
            calloutCount = 0
        }

        var metadata: [String: Any] = [
            "id": id,
            "createdAt": createdAt,
            "source": effectiveSource.isEmpty ? "unknown" : effectiveSource,
            "calloutCount": calloutCount,
            "imageFile": pngFilename,
            "jsonFile": jsonFilename
        ]
        if let note = payload["note"] as? String { metadata["note"] = note }
        if let url = payload["url"] as? String { metadata["url"] = url }
        if let title = payload["title"] as? String { metadata["title"] = title }
        if let vp = payload["viewport"], !(vp is NSNull) { metadata["viewport"] = vp }
        if let elements { metadata["elements"] = elements }
        if let callouts { metadata["callouts"] = callouts }
        if let priv = asFiniteDouble(payload["privacyCount"]) { metadata["privacyCount"] = Int(priv) }
        if let w = asFiniteDouble(payload["width"]) {
            metadata["width"] = Int(w)
        } else if let dims {
            metadata["width"] = dims.width
        }
        if let h = asFiniteDouble(payload["height"]) {
            metadata["height"] = Int(h)
        } else if let dims {
            metadata["height"] = dims.height
        }
        if let pm = payload["promptMarkdown"] as? String { metadata["promptMarkdown"] = pm }

        var jsonBytes = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        jsonBytes.append(0x0A)

        try writeFileAtomic(data: pngData, to: spoolDir.appendingPathComponent(pngFilename), mode: 0o600)
        try writeFileAtomic(data: jsonBytes, to: spoolDir.appendingPathComponent(jsonFilename), mode: 0o600)
        try writeFileAtomic(data: jsonBytes, to: spoolDir.appendingPathComponent("latest.json"), mode: 0o600)

        pruneSpool(spoolDir: spoolDir, maxEntries: maxCaptures)
        return SavedCapture(id: id, createdAt: createdAt, imageFile: pngFilename, jsonFile: jsonFilename)
    }

    private static func scanCaptures(spoolDir: URL) -> [CaptureEntry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: spoolDir.path) else {
            return []
        }
        var captures: [CaptureEntry] = []
        for name in names {
            guard name.hasSuffix(".json"), name != "latest.json", !name.hasPrefix(".") else {
                continue
            }
            if let entry = readCaptureEntry(spoolDir: spoolDir, jsonFilename: name) {
                captures.append(entry)
            }
        }
        captures.sort { lhs, rhs in
            if lhs.sortMs != rhs.sortMs { return lhs.sortMs > rhs.sortMs }
            return lhs.jsonFilename > rhs.jsonFilename
        }
        return captures
    }

    private static func readCaptureEntry(spoolDir: URL, jsonFilename: String) -> CaptureEntry? {
        let jsonURL = spoolDir.appendingPathComponent(jsonFilename)
        guard let data = try? Data(contentsOf: jsonURL),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let meta = parsed as? [String: Any] else {
            return nil
        }

        let fm = FileManager.default
        var pngFilename = String(jsonFilename.dropLast(5)) + ".png"
        if let imageFile = meta["imageFile"] as? String, !imageFile.isEmpty {
            let candidate = URL(fileURLWithPath: imageFile).lastPathComponent
            if fm.fileExists(atPath: spoolDir.appendingPathComponent(candidate).path) {
                pngFilename = candidate
            }
        }
        let pngURL = spoolDir.appendingPathComponent(pngFilename)
        guard fm.fileExists(atPath: pngURL.path) else { return nil }

        let stem = String(jsonFilename.dropLast(5))
        let fallbackID: String
        if let dash = stem.firstIndex(of: "-") {
            fallbackID = String(stem[stem.index(after: dash)...])
        } else {
            fallbackID = stem
        }
        let rawMetaID = (meta["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = rawMetaID.isEmpty ? fallbackID : rawMetaID
        let sortMs = parseTimestampMs(meta: meta, jsonURL: jsonURL)

        return CaptureEntry(
            id: id,
            meta: meta,
            jsonFilename: jsonFilename,
            pngFilename: pngFilename,
            jsonURL: jsonURL,
            pngURL: pngURL,
            sortMs: sortMs
        )
    }

    private static func resolveLatestCapture(spoolDir: URL) -> CaptureEntry? {
        let latestURL = spoolDir.appendingPathComponent("latest.json")
        if let data = try? Data(contentsOf: latestURL),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let latest = parsed as? [String: Any] {
            if let jsonFile = latest["jsonFile"] as? String, !jsonFile.isEmpty {
                let candidate = URL(fileURLWithPath: jsonFile).lastPathComponent
                if let entry = readCaptureEntry(spoolDir: spoolDir, jsonFilename: candidate) {
                    return entry
                }
            }
            if let metaFile = latest["metaFile"] as? String, !metaFile.isEmpty {
                let candidate = URL(fileURLWithPath: metaFile).lastPathComponent
                if let entry = readCaptureEntry(spoolDir: spoolDir, jsonFilename: candidate) {
                    return entry
                }
            }
            if let rawID = (latest["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawID.isEmpty {
                if let match = scanCaptures(spoolDir: spoolDir).first(where: { $0.id == rawID }) {
                    return match
                }
            }
        }
        return scanCaptures(spoolDir: spoolDir).first
    }

    private static func pruneSpool(spoolDir: URL, maxEntries: Int) {
        let captures = scanCaptures(spoolDir: spoolDir)
        guard captures.count > maxEntries else { return }
        let fm = FileManager.default
        for item in captures.dropFirst(maxEntries) {
            try? fm.removeItem(at: item.pngURL)
            try? fm.removeItem(at: item.jsonURL)
        }
    }

    private static func clearSpool(spoolDir: URL) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: spoolDir.path) else { return 0 }
        let removedCount = scanCaptures(spoolDir: spoolDir).count
        guard let names = try? fm.contentsOfDirectory(atPath: spoolDir.path) else { return 0 }
        for name in names where name.hasSuffix(".png") || name.hasSuffix(".json") || name.hasSuffix(".tmp") {
            try? fm.removeItem(at: spoolDir.appendingPathComponent(name))
        }
        return removedCount
    }

    private static func buildCaptureToolResult(entry: CaptureEntry) -> [String: Any] {
        guard let pngData = try? Data(contentsOf: entry.pngURL) else {
            return [
                "isError": true,
                "content": [["type": "text", "text": "Failed to read PNG file for capture \(entry.id)"]]
            ]
        }
        return [
            "content": [
                [
                    "type": "image",
                    "data": pngData.base64EncodedString(),
                    "mimeType": "image/png"
                ],
                [
                    "type": "text",
                    "text": formatCaptureMarkdown(entry: entry)
                ]
            ]
        ]
    }

    private static func summarizeCapture(_ entry: CaptureEntry) -> [String: Any] {
        let m = entry.meta
        let calloutCount: Int
        if let n = asFiniteDouble(m["calloutCount"]) {
            calloutCount = Int(n)
        } else if let arr = m["callouts"] as? [Any] {
            calloutCount = arr.count
        } else {
            calloutCount = 0
        }
        return [
            "id": entry.id,
            "createdAt": (m["createdAt"] as? String) ?? isoString(fromMs: Int64(entry.sortMs)),
            "source": (m["source"] as? String) ?? "unknown",
            "note": (m["note"] as? String) ?? "",
            "url": (m["url"] as? String) ?? "",
            "calloutCount": calloutCount
        ]
    }

    private static func formatCaptureMarkdown(entry: CaptureEntry) -> String {
        let m = entry.meta
        var lines: [String] = []
        lines.append("# DoraZoom Capture (\(entry.id))")
        lines.append("")
        let createdAt = (m["createdAt"] as? String) ?? isoString(fromMs: Int64(entry.sortMs))
        lines.append("- **Timestamp**: \(createdAt)")
        if let source = m["source"] as? String, !source.isEmpty {
            lines.append("- **Source**: \(source)")
        }
        if let title = m["title"] as? String, !title.isEmpty {
            lines.append("- **Title**: \(title)")
        }
        if let url = m["url"] as? String, !url.isEmpty {
            lines.append("- **URL**: \(url)")
        }
        if let vp = formatViewport(m["viewport"]) {
            lines.append("- **Viewport**: \(vp)")
        }
        if let w = asFiniteDouble(m["width"]), let h = asFiniteDouble(m["height"]), w > 0, h > 0 {
            lines.append("- **Image Dimensions**: \(formatCompactNumber(w))x\(formatCompactNumber(h))")
        }
        if let priv = asFiniteDouble(m["privacyCount"]), priv > 0 {
            lines.append("- **Privacy Redactions**: \(Int(priv))")
        }
        if let note = (m["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            lines.append("")
            lines.append("## Note")
            lines.append(note)
        }
        if let callouts = m["callouts"] as? [Any], !callouts.isEmpty {
            lines.append("")
            lines.append("## Callouts")
            for (idx, item) in callouts.enumerated() {
                if let str = item as? String {
                    lines.append("\(idx + 1). \(str)")
                } else if let obj = item as? [String: Any] {
                    let num = asFiniteDouble(obj["number"]).map { Int($0) }
                        ?? asFiniteDouble(obj["index"]).map { Int($0) }
                        ?? (idx + 1)
                    let label = nonEmptyString(obj["text"])
                        ?? nonEmptyString(obj["label"])
                        ?? nonEmptyString(obj["note"])
                        ?? nonEmptyString(obj["selector"])
                        ?? compactJSONString(obj)
                    var extras: [String] = []
                    if let sel = nonEmptyString(obj["selector"]), sel != label {
                        extras.append("`\(sel)`")
                    }
                    if let x = asFiniteDouble(obj["x"]), let y = asFiniteDouble(obj["y"]) {
                        extras.append("(\(Int(x.rounded())), \(Int(y.rounded())))")
                    }
                    let suffix = extras.isEmpty ? "" : " — \(extras.joined(separator: " "))"
                    lines.append("\(num). \(label)\(suffix)")
                }
            }
        } else if let count = asFiniteDouble(m["calloutCount"]), count > 0 {
            lines.append("")
            lines.append("## Callouts")
            lines.append("- \(Int(count)) numbered callout(s) annotated on image.")
        }

        if let elements = m["elements"] as? [Any], !elements.isEmpty {
            lines.append("")
            lines.append("## DOM / CSS Context")
            for (idx, item) in elements.enumerated() {
                if let str = item as? String {
                    lines.append("\(idx + 1). \(str)")
                    continue
                }
                guard let el = item as? [String: Any] else { continue }
                let tag = nonEmptyString(el["tag"])
                let selector = nonEmptyString(el["selector"])
                let header = selector ?? tag.map { "<\($0.lowercased())>" } ?? "Element #\(idx + 1)"
                var details: [String] = []
                if let tag, let selector, !selector.hasPrefix(tag.lowercased()) {
                    details.append("tag=`\(tag)`")
                }
                if let text = nonEmptyString(el["text"]) {
                    details.append("text=\"\(String(text.prefix(120)))\"")
                }
                if let rect = el["rect"] as? [String: Any],
                   let w = asFiniteDouble(rect["width"]),
                   let h = asFiniteDouble(rect["height"]) {
                    var box = "box=\(Int(w.rounded()))x\(Int(h.rounded()))"
                    if let x = asFiniteDouble(rect["x"]), let y = asFiniteDouble(rect["y"]) {
                        box += "@(\(Int(x.rounded())),\(Int(y.rounded())))"
                    }
                    details.append(box)
                }
                if let styles = el["styles"] as? [String: Any], !styles.isEmpty {
                    let pairs = styles.sorted(by: { $0.key < $1.key }).prefix(12).map { "\($0.key): \($0.value)" }
                    if !pairs.isEmpty {
                        details.append("css={ \(pairs.joined(separator: "; ")) }")
                    }
                }
                let suffix = details.isEmpty ? "" : " — \(details.joined(separator: " | "))"
                lines.append("\(idx + 1). `\(header)`\(suffix)")
            }
        }

        if let pm = (m["promptMarkdown"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !pm.isEmpty {
            lines.append("")
            lines.append("## Prompt Context")
            lines.append(pm)
        }
        return lines.joined(separator: "\n")
    }

    private static func formatViewport(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let str = raw as? String { return str }
        if let obj = raw as? [String: Any] {
            var parts: [String] = []
            if let w = asFiniteDouble(obj["width"]), let h = asFiniteDouble(obj["height"]) {
                parts.append("\(formatCompactNumber(w))x\(formatCompactNumber(h))")
            }
            if let dpr = asFiniteDouble(obj["devicePixelRatio"]) ?? asFiniteDouble(obj["dpr"]) {
                parts.append("@\(formatCompactNumber(dpr))x")
            }
            if !parts.isEmpty { return parts.joined(separator: " ") }
            return compactJSONString(obj)
        }
        return String(describing: raw)
    }

    // MARK: - Open Context Events & Extension Mirroring

    public static func appendOpenContextEvent(contextDir: URL, payload: [String: Any]) -> OpenContextAppendResult {
        let modality = (payload["modality"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let producer = (payload["producer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !modality.isEmpty, !producer.isEmpty else {
            return OpenContextAppendResult(
                id: nil,
                dropped: nil,
                redactedCount: 0,
                bytes: 0,
                error: "Missing required non-empty 'modality' and 'producer' fields"
            )
        }

        let rawScene = (payload["scene"] as? [String: Any]) ?? [:]
        let rawAppID = (rawScene["app_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appID = rawAppID.isEmpty ? "unknown" : rawAppID
        if PersonalContextStore.isBlacklisted(bundleID: appID) {
            return OpenContextAppendResult(id: nil, dropped: "blacklisted_app", redactedCount: 0, bytes: 0, error: nil)
        }

        let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        let startMs = (payload["t_start"] as? String).flatMap(parseISO8601Ms)
        let endMs = (payload["t_end"] as? String).flatMap(parseISO8601Ms)
        let effStartMs = startMs ?? Double(nowMs)
        let effEndMs = (endMs.map { $0 >= effStartMs ? $0 : effStartMs }) ?? effStartMs
        let tStart = startMs != nil ? isoString(fromMs: Int64(effStartMs.rounded())) : isoString(fromMs: nowMs)
        let tEnd = isoString(fromMs: Int64(effEndMs.rounded()))

        var redactionCount = max(0, asFiniteDouble(payload["redacted_count"]).map(Int.init) ?? 0)

        let rawAppName = (rawScene["app_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appNameInput = rawAppName.isEmpty ? appID : String(rawAppName.prefix(80))
        let appNameR = SecretTextRedactor.redactText(appNameInput)
        redactionCount += appNameR.count

        let rawTitle = (rawScene["window_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleR = SecretTextRedactor.redactText(String(rawTitle.prefix(140)))
        redactionCount += titleR.count

        let rawFocus = (payload["focus"] as? [String: Any]) ?? [:]
        var emphasized: [String] = []
        if let arr = rawFocus["emphasized_text"] as? [Any] {
            for item in arr.prefix(12) {
                guard let s = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { continue }
                let r = SecretTextRedactor.redactText(String(s.prefix(200)))
                redactionCount += r.count
                if !r.redacted.isEmpty { emphasized.append(r.redacted) }
            }
        }
        var typedNotes: [String] = []
        if let arr = rawFocus["typed_notes"] as? [Any] {
            for item in arr.prefix(8) {
                guard let s = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { continue }
                let r = SecretTextRedactor.redactText(String(s.prefix(240)))
                redactionCount += r.count
                if !r.redacted.isEmpty { typedNotes.append(r.redacted) }
            }
        }
        var callouts: [DeicticCalloutFocus] = []
        if let arr = rawFocus["callouts"] as? [Any] {
            for (idx, item) in arr.prefix(12).enumerated() {
                guard let c = item as? [String: Any],
                      let rawTarget = (c["target_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawTarget.isEmpty else { continue }
                let step = asFiniteDouble(c["step"]).map(Int.init) ?? (idx + 1)
                let r = SecretTextRedactor.redactText(String(rawTarget.prefix(140)))
                redactionCount += r.count
                if !r.redacted.isEmpty {
                    callouts.append(DeicticCalloutFocus(step: step, targetText: r.redacted))
                }
            }
        }
        let gestureKinds: [String]
        if let arr = rawFocus["gesture_kinds"] as? [Any] {
            gestureKinds = arr.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(8)
                .map { $0 }
        } else {
            gestureKinds = []
        }

        let rawSurrounding = (rawFocus["surrounding_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let surroundingR = SecretTextRedactor.redactText(String(rawSurrounding.prefix(360)))
        redactionCount += surroundingR.count

        let candidateID = (payload["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = isValidEventID(candidateID) ? candidateID : "evt_\(randomHexID(bytes: 6))"

        let rawIntent = (payload["intent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let intent = rawIntent.isEmpty ? "\(modality).event" : String(rawIntent.prefix(80))

        let rawArtifact = (payload["artifact_ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artifactRef = rawArtifact.isEmpty ? nil : String(rawArtifact.prefix(200))

        var event = PersonalContextEvent(
            schema: PersonalContextStore.schemaVersion,
            id: id,
            tStart: tStart,
            tEnd: tEnd,
            modality: modality,
            producer: producer,
            scene: PersonalContextScene(
                appID: appID,
                appName: appNameR.redacted.isEmpty ? appID : appNameR.redacted,
                windowTitle: titleR.redacted.isEmpty ? nil : titleR.redacted
            ),
            intent: intent,
            focus: DeicticFocusResult(
                emphasizedText: emphasized,
                typedNotes: typedNotes,
                callouts: callouts,
                gestureKinds: gestureKinds,
                surroundingText: surroundingR.redacted
            ),
            habit: nil,
            redactedCount: redactionCount,
            artifactRef: artifactRef
        )

        guard let bytes = writeBoundedTimelineEvent(contextDir: contextDir, event: &event) else {
            return OpenContextAppendResult(
                id: nil,
                dropped: nil,
                redactedCount: redactionCount,
                bytes: 0,
                error: "Event exceeds maximum atomic line size (\(maxTimelineLineBytes) bytes)"
            )
        }
        return OpenContextAppendResult(
            id: event.id,
            dropped: nil,
            redactedCount: event.redactedCount,
            bytes: bytes,
            error: nil
        )
    }

    public static func mirrorHandoffToTimeline(
        contextDir: URL,
        savedID: String,
        createdAt: String,
        imageFile: String?,
        payload: [String: Any],
        effectiveSource: String
    ) {
        if effectiveSource == "macos" {
            return
        }
        var redactionCount = max(0, asFiniteDouble(payload["privacyCount"]).map(Int.init) ?? 0)
        let rawTitle = (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawURL = (payload["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combinedTitle = String([rawTitle, rawURL].filter { !$0.isEmpty }.joined(separator: " — ").prefix(140))
        let titleR = SecretTextRedactor.redactText(combinedTitle)
        redactionCount += titleR.count

        var emphasized: [String] = []
        if let elements = payload["elements"] as? [Any] {
            for el in elements {
                if emphasized.count >= 6 { break }
                var snippet = ""
                if let s = el as? String {
                    snippet = s.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let obj = el as? [String: Any] {
                    snippet = nonEmptyString(obj["text"]) ?? nonEmptyString(obj["selector"]) ?? ""
                }
                if !snippet.isEmpty {
                    let r = SecretTextRedactor.redactText(String(snippet.prefix(120)))
                    redactionCount += r.count
                    if !r.redacted.isEmpty && !emphasized.contains(r.redacted) {
                        emphasized.append(r.redacted)
                    }
                }
            }
        }

        var typedNotes: [String] = []
        if let note = (payload["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            let r = SecretTextRedactor.redactText(String(note.prefix(240)))
            redactionCount += r.count
            if !r.redacted.isEmpty { typedNotes.append(r.redacted) }
        }

        var callouts: [DeicticCalloutFocus] = []
        if let rawCallouts = payload["callouts"] as? [Any] {
            for (idx, item) in rawCallouts.prefix(12).enumerated() {
                var label = ""
                var step = idx + 1
                if let s = item as? String {
                    label = s.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let obj = item as? [String: Any] {
                    step = asFiniteDouble(obj["number"]).map(Int.init)
                        ?? asFiniteDouble(obj["index"]).map(Int.init)
                        ?? (idx + 1)
                    label = nonEmptyString(obj["text"])
                        ?? nonEmptyString(obj["label"])
                        ?? nonEmptyString(obj["note"])
                        ?? nonEmptyString(obj["selector"])
                        ?? ""
                }
                if !label.isEmpty {
                    let r = SecretTextRedactor.redactText(String(label.prefix(120)))
                    redactionCount += r.count
                    if !r.redacted.isEmpty {
                        callouts.append(DeicticCalloutFocus(step: step, targetText: r.redacted))
                    }
                }
            }
        }

        var surroundingParts: [String] = []
        if !rawURL.isEmpty { surroundingParts.append(rawURL) }
        if !rawTitle.isEmpty { surroundingParts.append(rawTitle) }
        if let elements = payload["elements"] as? [Any] {
            for el in elements.prefix(4) {
                if let obj = el as? [String: Any], let sel = nonEmptyString(obj["selector"]) {
                    surroundingParts.append(sel)
                }
            }
        }
        let surroundingR = SecretTextRedactor.redactText(String(surroundingParts.joined(separator: " · ").prefix(360)))
        redactionCount += surroundingR.count

        let isExtension = effectiveSource.lowercased().contains("extension")
        var event = PersonalContextEvent(
            schema: PersonalContextStore.schemaVersion,
            id: "evt_\(savedID)",
            tStart: createdAt,
            tEnd: createdAt,
            modality: "visual_focus",
            producer: isExtension ? "dorazoom.extension" : "dorazoom.\(effectiveSource)",
            scene: PersonalContextScene(
                appID: isExtension ? "com.dorazoom.extension" : "com.dorazoom.cli",
                appName: isExtension ? "Chrome Extension" : "DoraZoom CLI",
                windowTitle: titleR.redacted.isEmpty ? nil : titleR.redacted
            ),
            intent: isExtension ? "web.annotate_handoff" : "handoff.capture",
            focus: DeicticFocusResult(
                emphasizedText: emphasized,
                typedNotes: typedNotes,
                callouts: callouts,
                gestureKinds: callouts.isEmpty ? ["web_capture"] : ["numbered_callout"],
                surroundingText: surroundingR.redacted
            ),
            habit: nil,
            redactedCount: redactionCount,
            artifactRef: imageFile
        )
        _ = writeBoundedTimelineEvent(contextDir: contextDir, event: &event)
    }

    // MARK: - Timeline Reading & Formatting (Parity + Zero-Oracle Guard)

    public static func readPersonalTimeline(
        contextDir: URL,
        sinceHours: Double,
        query: String,
        appID: String,
        modality: String,
        limit: Int
    ) -> [PersonalContextEvent] {
        let eventsURL = PersonalContextStore.eventsFileURL(in: contextDir)
        guard let raw = try? String(contentsOf: eventsURL, encoding: .utf8), !raw.isEmpty else {
            return []
        }
        let cutoffMs = Date().timeIntervalSince1970 * 1000.0 - sinceHours * 3_600_000.0
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let appFilter = appID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let modFilter = modality.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var matched: [PersonalContextEvent] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
                  let evt = parseFlexibleEvent(dict) else {
                continue
            }
            if PersonalContextStore.isBlacklisted(bundleID: evt.scene.appID) {
                continue
            }
            let tsStr = !evt.tEnd.isEmpty ? evt.tEnd : evt.tStart
            if let tMs = parseISO8601Ms(tsStr), tMs < cutoffMs {
                continue
            }
            if !modFilter.isEmpty && evt.modality.lowercased() != modFilter {
                continue
            }
            if !appFilter.isEmpty {
                let idLower = evt.scene.appID.lowercased()
                let nameLower = evt.scene.appName.lowercased()
                if !idLower.contains(appFilter) && !nameLower.contains(appFilter) {
                    continue
                }
            }
            if !q.isEmpty {
                // Zero-oracle guard: match strictly against redacted text so probing secrets yields 0 hits.
                let haystackObj: [String: Any] = [
                    "scene": dict["scene"] ?? [:],
                    "intent": dict["intent"] ?? "",
                    "focus": dict["focus"] ?? [:],
                    "modality": dict["modality"] ?? ""
                ]
                let haystackRaw = compactJSONString(haystackObj)
                let haystackRedacted = SecretTextRedactor.redactText(haystackRaw).redacted.lowercased()
                if !haystackRedacted.contains(q) {
                    continue
                }
            }
            matched.append(evt)
        }
        return Array(matched.suffix(max(1, limit)))
    }

    public static func formatTimelineMarkdown(
        events: [PersonalContextEvent],
        contextDir: URL,
        sinceHours: Double,
        query: String,
        appID: String,
        modality: String,
        groupEpisodes: Bool,
        episodeGapMinutes: Double,
        alignWindowSeconds: Double
    ) -> String {
        var filterParts = ["last \(formatCompactNumber(sinceHours))h"]
        if !appID.isEmpty { filterParts.append("app_id: \"\(appID)\"") }
        if !modality.isEmpty { filterParts.append("modality: \"\(modality)\"") }
        if !query.isEmpty { filterParts.append("query: \"\(query)\"") }
        let filterDesc = filterParts.joined(separator: ", ")

        guard !events.isEmpty else {
            return "No personal context timeline events found in \(contextDir.path) (window: \(filterDesc))."
        }

        let opts = TimelineQueryOptions(
            sinceMinutes: nil,
            sinceHours: sinceHours,
            query: query.isEmpty ? nil : query,
            appID: appID.isEmpty ? nil : appID,
            modality: modality.isEmpty ? nil : modality,
            limit: events.count,
            groupEpisodes: groupEpisodes,
            episodeGapMinutes: episodeGapMinutes,
            alignWindowSeconds: alignWindowSeconds,
            rawEvents: !groupEpisodes
        )
        let md = TimelineAnalyzer.formatMarkdown(events: events, contextDir: contextDir, options: opts)
        return md.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseFlexibleEvent(_ dict: [String: Any]) -> PersonalContextEvent? {
        let sceneDict = (dict["scene"] as? [String: Any]) ?? [:]
        let focusDict = (dict["focus"] as? [String: Any]) ?? [:]
        let calloutsRaw = (focusDict["callouts"] as? [[String: Any]]) ?? []
        let callouts = calloutsRaw.enumerated().compactMap { idx, obj -> DeicticCalloutFocus? in
            guard let target = obj["target_text"] as? String else { return nil }
            let step = asFiniteDouble(obj["step"]).map(Int.init) ?? (idx + 1)
            return DeicticCalloutFocus(step: step, targetText: target)
        }
        let emphasized = (focusDict["emphasized_text"] as? [String]) ?? []
        let typedNotes = (focusDict["typed_notes"] as? [String]) ?? []
        let gestures = (focusDict["gesture_kinds"] as? [String]) ?? []
        let surrounding = (focusDict["surrounding_text"] as? String) ?? ""

        let habit: PersonalContextHabit?
        if let h = dict["habit"] as? [String: Any],
           let tool = h["tool"] as? String,
           let color = h["color"] as? String {
            habit = PersonalContextHabit(
                tool: tool,
                color: color,
                overrodePreset: (h["overrode_preset"] as? Bool) ?? false
            )
        } else {
            habit = nil
        }

        let appID = (sceneDict["app_id"] as? String) ?? ""
        let appName = (sceneDict["app_name"] as? String) ?? (appID.isEmpty ? "Unknown" : appID)
        let windowTitle = sceneDict["window_title"] as? String

        return PersonalContextEvent(
            schema: (dict["schema"] as? String) ?? PersonalContextStore.schemaVersion,
            id: (dict["id"] as? String) ?? "evt_\(randomHexID(bytes: 6))",
            tStart: (dict["t_start"] as? String) ?? "",
            tEnd: (dict["t_end"] as? String) ?? "",
            modality: (dict["modality"] as? String) ?? "visual_focus",
            producer: (dict["producer"] as? String) ?? "unknown",
            scene: PersonalContextScene(appID: appID, appName: appName, windowTitle: windowTitle),
            intent: (dict["intent"] as? String) ?? "",
            focus: DeicticFocusResult(
                emphasizedText: emphasized,
                typedNotes: typedNotes,
                callouts: callouts,
                gestureKinds: gestures,
                surroundingText: surrounding
            ),
            habit: habit,
            redactedCount: max(0, asFiniteDouble(dict["redacted_count"]).map(Int.init) ?? 0),
            artifactRef: dict["artifact_ref"] as? String
        )
    }

    // MARK: - Atomic Writes & Audit Logging

    private static func writeBoundedTimelineEvent(contextDir: URL, event: inout PersonalContextEvent) -> Int? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        func encodeLine(_ value: PersonalContextEvent) -> Data? {
            guard var data = try? encoder.encode(value) else { return nil }
            data.append(0x0A)
            return data
        }

        var lineData = encodeLine(event)
        if let d = lineData, d.count > maxTimelineLineBytes {
            event.focus.surroundingText = String(event.focus.surroundingText.prefix(120))
            lineData = encodeLine(event)
        }
        if let d = lineData, d.count > maxTimelineLineBytes {
            event.focus.surroundingText = ""
            event.focus.emphasizedText = event.focus.emphasizedText.prefix(4).map { String($0.prefix(80)) }
            event.focus.typedNotes = event.focus.typedNotes.prefix(2).map { String($0.prefix(80)) }
            event.focus.callouts = Array(event.focus.callouts.prefix(6))
            if let title = event.scene.windowTitle {
                event.scene.windowTitle = String(title.prefix(60))
            }
            lineData = encodeLine(event)
        }
        guard let finalData = lineData, finalData.count <= maxTimelineLineBytes else {
            return nil
        }
        guard appendPOSIX(data: finalData, to: PersonalContextStore.eventsFileURL(in: contextDir), in: contextDir) else {
            return nil
        }
        return finalData.count
    }

    private static func appendAuditEntry(
        contextDir: URL,
        client: String,
        sinceHours: Double,
        query: String?,
        appID: String?,
        modality: String?,
        returnedCount: Int
    ) {
        let entry: [String: Any] = [
            "ts": isoString(fromMs: Int64((Date().timeIntervalSince1970 * 1000.0).rounded())),
            "client": client,
            "tool": "dorazoom_get_timeline",
            "since_hours": sinceHours,
            "query": query ?? NSNull(),
            "app_id": appID ?? NSNull(),
            "modality": modality ?? NSNull(),
            "returned_count": returnedCount
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return
        }
        data.append(0x0A)
        _ = appendPOSIX(data: data, to: PersonalContextStore.auditFileURL(in: contextDir), in: contextDir)
    }

    private static func appendPOSIX(data: Data, to fileURL: URL, in dir: URL) -> Bool {
        guard PersonalContextStore.ensurePrivateDirectory(dir) else { return false }
        let fd = fileURL.path.withCString { cPath in
            Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        _ = Darwin.fchmod(fd, mode_t(0o600))
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            return Darwin.write(fd, base, data.count) == data.count
        }
    }

    private static func writeFileAtomic(data: Data, to targetURL: URL, mode: Int16) throws {
        let dir = targetURL.deletingLastPathComponent()
        let tmpURL = dir.appendingPathComponent(".\(targetURL.lastPathComponent).\(Darwin.getpid()).\(randomHexID(bytes: 4)).tmp")
        do {
            try data.write(to: tmpURL, options: [])
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: tmpURL.path)
            let res = tmpURL.path.withCString { src in
                targetURL.path.withCString { dst in
                    Darwin.rename(src, dst)
                }
            }
            if res != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
    }

    // MARK: - Small Pure Utilities

    private static func extractContentLength(from headerText: String) -> Int? {
        for line in headerText.components(separatedBy: CharacterSet.newlines) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "content-length" {
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if let n = Int(val), n >= 0 {
                    return n
                }
            }
        }
        return nil
    }

    private static func nextMonotonicTimestampMs() -> Int64 {
        timestampLock.lock()
        defer { timestampLock.unlock() }
        let now = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        if now <= lastWriteTimestampMs {
            lastWriteTimestampMs += 1
        } else {
            lastWriteTimestampMs = now
        }
        return lastWriteTimestampMs
    }

    private static func parseTimestampMs(meta: [String: Any], jsonURL: URL) -> Double {
        if let created = meta["createdAt"] as? String, let ms = parseISO8601Ms(created) {
            return ms
        }
        let stem = jsonURL.deletingPathExtension().lastPathComponent
        if let dash = stem.firstIndex(of: "-"), let prefix = Double(stem[..<dash]), prefix > 0 {
            return prefix
        }
        if let mtime = (try? FileManager.default.attributesOfItem(atPath: jsonURL.path)[.modificationDate] as? Date) {
            return mtime.timeIntervalSince1970 * 1000.0
        }
        return 0
    }

    private static func parseISO8601Ms(_ raw: String) -> Double? {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: raw) { return d.timeIntervalSince1970 * 1000.0 }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: raw) { return d.timeIntervalSince1970 * 1000.0 }
        return nil
    }

    private static func isoString(fromMs ms: Int64) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    private static func randomHexID(bytes: Int) -> String {
        var raw = [UInt8](repeating: 0, count: bytes)
        Darwin.arc4random_buf(&raw, bytes)
        return raw.map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidEventID(_ s: String) -> Bool {
        guard s.hasPrefix("evt_"), (8...44).contains(s.count) else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122) ||
            scalar.value == 95 || scalar.value == 45
        }
    }

    private static func asFiniteDouble(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let n = value as? NSNumber {
            // Exclude booleans encoded as NSNumber
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        return nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func formatCompactNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    private static func prettyJSONString(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func compactJSONString(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]),
              var str = String(data: data, encoding: .utf8),
              str.hasPrefix("["), str.hasSuffix("]") else {
            return "\"\(value)\""
        }
        str.removeFirst()
        str.removeLast()
        return str
    }
}
#endif
