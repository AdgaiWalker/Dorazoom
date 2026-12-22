import Darwin
import Foundation

/// Lock-free POSIX `O_APPEND` local-first personal interaction timeline store.
///
/// Guarantees:
/// - Directory mode `0700`, file mode `0600` (`events.jsonl`, `audit.jsonl`).
/// - Single-line UTF-8 payload strictly `<= 3800` bytes (`< PIPE_BUF` 4096B) written
///   in one `Darwin.write` syscall so concurrent writers never tear JSON lines.
/// - Fail-closed pre-write secret redaction and password-manager blacklist drop.
public enum PersonalContextStore {
    public static let schemaVersion = "personal-context/v1"
    public static let maxLineBytes = 3800

    private static let blacklistedBundlePrefixes: [String] = [
        "com.agilebits.onepassword",
        "com.apple.keychainaccess",
        "com.apple.passwords",
        "com.bitwarden.desktop",
        "com.lastpass.lastpass",
        "com.dashlane.",
        "com.keepassxc.",
        "org.keepassx."
    ]

    public static var defaultDirectoryURL: URL {
        if let override = ProcessInfo.processInfo.environment["PERSONAL_CONTEXT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".personal-context", isDirectory: true)
    }

    public static func eventsFileURL(in directoryURL: URL? = nil) -> URL {
        (directoryURL ?? defaultDirectoryURL).appendingPathComponent("events.jsonl")
    }

    public static func auditFileURL(in directoryURL: URL? = nil) -> URL {
        (directoryURL ?? defaultDirectoryURL).appendingPathComponent("audit.jsonl")
    }

    public static func isBlacklisted(bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return blacklistedBundlePrefixes.contains { lower == $0 || lower.hasPrefix($0) }
    }

    /// Builds a clean `DeicticFocusResult` for plain region/window/OCR snips.
    /// Keeps OCR lines solely in `surroundingText` so `emphasizedText` remains
    /// strictly reserved for explicit user deictic marks (circles/arrows/callouts).
    public static func snipFocus(fromOrderedLines lines: [String], isOCR: Bool) -> DeicticFocusResult {
        DeicticFocusResult(
            emphasizedText: [],
            typedNotes: [],
            callouts: [],
            gestureKinds: [isOCR ? "snip_ocr" : "snip_region"],
            surroundingText: String(lines.joined(separator: " · ").prefix(DeicticFocusResult.maxSurroundingChars))
        )
    }

    /// Sanitizes and atomically appends a `personal-context/v1` event.
    /// Returns `nil` if the foreground app is blacklisted or blocked by App Store sandbox default.
    @discardableResult
    public static func append(
        tStart: Date,
        tEnd: Date = Date(),
        modality: String = "visual_focus",
        producer: String = "dorazoom.macos",
        scene: PersonalContextScene,
        intent: String,
        focus: DeicticFocusResult,
        habit: PersonalContextHabit? = nil,
        visualPrivacyCount: Int = 0,
        artifactRef: String? = nil,
        directoryURL: URL? = nil,
        id: String? = nil
    ) -> PersonalContextEvent? {
#if DORAZOOM_APP_STORE
        if directoryURL == nil {
            return nil
        }
#endif
        guard !isBlacklisted(bundleID: scene.appID) else {
            return nil
        }

        let (sanitizedScene, sceneRedactions) = redactScene(scene)
        let (sanitizedFocus, focusRedactions) = redactFocus(focus)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let clampedEnd = tEnd >= tStart ? tEnd : tStart

        let eventID = id ?? "evt_\(String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)))"
        var event = PersonalContextEvent(
            schema: schemaVersion,
            id: eventID,
            tStart: formatter.string(from: tStart),
            tEnd: formatter.string(from: clampedEnd),
            modality: modality,
            producer: producer,
            scene: sanitizedScene,
            intent: intent,
            focus: sanitizedFocus,
            habit: habit,
            redactedCount: max(0, visualPrivacyCount) + sceneRedactions + focusRedactions,
            artifactRef: artifactRef
        )

        guard let lineData = encodeBoundedLine(&event) else {
            return nil
        }

        let dir = directoryURL ?? defaultDirectoryURL
        let fileURL = eventsFileURL(in: dir)
        guard appendAtomicPOSIX(lineData, to: fileURL, in: dir) else {
            return nil
        }
        return event
    }

    /// Appends a single read-audit entry to `audit.jsonl` with mode `0600` in a `0700` directory.
    @discardableResult
    public static func appendAudit(
        _ entry: PersonalContextAuditEntry,
        directoryURL: URL? = nil
    ) -> Bool {
#if DORAZOOM_APP_STORE
        if directoryURL == nil {
            return false
        }
#endif
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(entry) else { return false }
        data.append(0x0A)
        let dir = directoryURL ?? defaultDirectoryURL
        let fileURL = auditFileURL(in: dir)
        return appendAtomicPOSIX(data, to: fileURL, in: dir)
    }

    public static func loadRecentEvents(limit: Int = 200, directoryURL: URL? = nil) -> [PersonalContextEvent] {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return [] }
#endif
        let fileURL = eventsFileURL(in: directoryURL)
        let data: Data
        var droppedPartialFirstLine = false
        if limit > 0 {
            let maxTailBytes: UInt64 = 65_536
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
            defer { try? handle.close() }
            let fileSize = (try? handle.seekToEnd()) ?? 0
            guard fileSize > 0 else { return [] }
            if fileSize > maxTailBytes {
                try? handle.seek(toOffset: fileSize - maxTailBytes)
                droppedPartialFirstLine = true
            } else {
                try? handle.seek(toOffset: 0)
            }
            guard let tailData = try? handle.readToEnd(), !tailData.isEmpty else { return [] }
            data = tailData
        } else {
            guard let full = try? Data(contentsOf: fileURL), !full.isEmpty else { return [] }
            data = full
        }

        guard let content = String(data: data, encoding: .utf8) else { return [] }
        var lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        if droppedPartialFirstLine && !lines.isEmpty {
            lines.removeFirst()
        }
        let slice = limit > 0 ? lines.suffix(limit) : lines[...]
        let decoder = JSONDecoder()
        var events: [PersonalContextEvent] = []
        events.reserveCapacity(slice.count)
        for line in slice {
            guard let raw = line.data(using: .utf8),
                  let event = try? decoder.decode(PersonalContextEvent.self, from: raw) else {
                continue
            }
            events.append(event)
        }
        return events
    }

    /// Scans `events.jsonl` backward in UTF-8-safe 64KB chunks (capped at 2 MB) to
    /// collect up to `limit` most recent drawing-habit events for `appID`.
    public static func loadRecentHabitEvents(
        forAppID appID: String,
        limit: Int = 20,
        directoryURL: URL? = nil
    ) -> [PersonalContextEvent] {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return [] }
#endif
        guard !appID.isEmpty, !isBlacklisted(bundleID: appID), limit > 0 else { return [] }
        let fileURL = eventsFileURL(in: directoryURL)
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize > 0 else { return [] }

        let chunkSize: UInt64 = 65_536
        let maxScanBytes: UInt64 = 2 * 1024 * 1024
        let stopOffset: UInt64 = fileSize > maxScanBytes ? (fileSize - maxScanBytes) : 0
        var cursor = fileSize
        var trailingCarry = Data()
        var collected: [PersonalContextEvent] = []
        collected.reserveCapacity(limit)
        let decoder = JSONDecoder()
        let habitNeedle = Data("\"habit\":{".utf8)
        let encodedAppID = (try? JSONEncoder().encode(appID)) ?? Data("\"\(appID)\"".utf8)
        var appIDNeedle = Data("\"app_id\":".utf8)
        appIDNeedle.append(encodedAppID)

        func processLineData(_ lineData: Data) {
            guard !lineData.isEmpty, collected.count < limit else { return }
            guard lineData.range(of: habitNeedle) != nil,
                  lineData.range(of: appIDNeedle) != nil else {
                return
            }
            guard let event = try? decoder.decode(PersonalContextEvent.self, from: lineData),
                  event.habit != nil,
                  event.scene.appID == appID else {
                return
            }
            collected.append(event)
        }

        while cursor > stopOffset && collected.count < limit {
            let readStart = cursor > chunkSize ? max(stopOffset, cursor - chunkSize) : stopOffset
            let readLength = Int(cursor - readStart)
            try? handle.seek(toOffset: readStart)
            guard let chunk = try? handle.read(upToCount: readLength), !chunk.isEmpty else { break }

            var buffer = chunk
            if !trailingCarry.isEmpty {
                buffer.append(trailingCarry)
            }

            var lineEnd = buffer.endIndex
            var i = buffer.endIndex
            var firstNewlineIndex: Data.Index? = nil
            while i > buffer.startIndex {
                i = buffer.index(before: i)
                if buffer[i] == 0x0A {
                    let lineStart = buffer.index(after: i)
                    if lineStart < lineEnd {
                        processLineData(Data(buffer[lineStart..<lineEnd]))
                        if collected.count >= limit { break }
                    }
                    lineEnd = i
                    firstNewlineIndex = i
                }
            }

            if collected.count >= limit { break }

            if readStart == 0 {
                let prefixEnd = firstNewlineIndex ?? buffer.endIndex
                if buffer.startIndex < prefixEnd {
                    processLineData(Data(buffer[buffer.startIndex..<prefixEnd]))
                }
                trailingCarry = Data()
            } else if let firstNL = firstNewlineIndex {
                trailingCarry = Data(buffer[buffer.startIndex..<firstNL])
            } else {
                trailingCarry = buffer
            }

            cursor = readStart
        }

        return collected.reversed()
    }

    public static func stats(directoryURL: URL? = nil) -> PersonalContextStats {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return .empty }
#endif
        let events = loadRecentEvents(limit: 0, directoryURL: directoryURL)
        let totalRedacted = events.reduce(0) { $0 + $1.redactedCount }
        var auditCount = 0
        let auditURL = auditFileURL(in: directoryURL)
        if let raw = try? String(contentsOf: auditURL, encoding: .utf8) {
            auditCount = raw.split(separator: "\n", omittingEmptySubsequences: true).count
        }
        return PersonalContextStats(
            eventCount: events.count,
            redactedCount: totalRedacted,
            agentReadCount: auditCount
        )
    }

    public static func clear(directoryURL: URL? = nil) {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return }
#endif
        let fm = FileManager.default
        try? fm.removeItem(at: eventsFileURL(in: directoryURL))
        try? fm.removeItem(at: auditFileURL(in: directoryURL))
    }

    // MARK: - Internal POSIX Security Helpers

    static func ensurePrivateDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
            )
            try? fm.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o700))],
                ofItemAtPath: dir.path
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - Private Redaction & POSIX O_APPEND

    private static func redactScene(_ scene: PersonalContextScene) -> (PersonalContextScene, Int) {
        let name = SecretTextRedactor.redactText(scene.appName)
        var total = name.count
        var safeTitle: String? = nil
        if let rawTitle = scene.windowTitle {
            let trimmed = String(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
            if !trimmed.isEmpty {
                let redacted = SecretTextRedactor.redactText(trimmed)
                total += redacted.count
                if !redacted.redacted.isEmpty {
                    safeTitle = redacted.redacted
                }
            }
        }
        return (PersonalContextScene(appID: scene.appID, appName: name.redacted, windowTitle: safeTitle), total)
    }

    private static func redactFocus(_ focus: DeicticFocusResult) -> (DeicticFocusResult, Int) {
        var total = 0
        let emphasized = focus.emphasizedText.map { item -> String in
            let r = SecretTextRedactor.redactText(item)
            total += r.count
            return r.redacted
        }
        let notes = focus.typedNotes.map { item -> String in
            let r = SecretTextRedactor.redactText(item)
            total += r.count
            return r.redacted
        }
        let callouts = focus.callouts.map { item -> DeicticCalloutFocus in
            let r = SecretTextRedactor.redactText(item.targetText)
            total += r.count
            return DeicticCalloutFocus(step: item.step, targetText: r.redacted)
        }
        let surrounding = SecretTextRedactor.redactText(focus.surroundingText)
        total += surrounding.count
        return (
            DeicticFocusResult(
                emphasizedText: emphasized,
                typedNotes: notes,
                callouts: callouts,
                gestureKinds: focus.gestureKinds,
                surroundingText: surrounding.redacted
            ),
            total
        )
    }

    private static func encodeBoundedLine(_ event: inout PersonalContextEvent) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        func encodeWithNewline(_ value: PersonalContextEvent) -> Data? {
            guard var d = try? encoder.encode(value) else { return nil }
            d.append(0x0A)
            return d
        }

        if let data = encodeWithNewline(event), data.count <= maxLineBytes {
            return data
        }
        event.focus.surroundingText = String(event.focus.surroundingText.prefix(120))
        if let data = encodeWithNewline(event), data.count <= maxLineBytes {
            return data
        }
        event.focus.surroundingText = ""
        if let title = event.scene.windowTitle, title.count > 60 {
            event.scene.windowTitle = String(title.prefix(60))
        }
        event.focus.emphasizedText = Array(event.focus.emphasizedText.prefix(8).map { String($0.prefix(120)) })
        event.focus.typedNotes = Array(event.focus.typedNotes.prefix(4).map { String($0.prefix(120)) })
        guard let finalData = encodeWithNewline(event), finalData.count <= maxLineBytes else {
            return nil
        }
        return finalData
    }

    private static func appendAtomicPOSIX(_ lineData: Data, to fileURL: URL, in dir: URL) -> Bool {
        guard ensurePrivateDirectory(dir) else { return false }

        let fd = fileURL.path.withCString { cPath in
            Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        _ = Darwin.fchmod(fd, mode_t(0o600))

        return lineData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            let written = Darwin.write(fd, base, lineData.count)
            return written == lineData.count
        }
    }
}
