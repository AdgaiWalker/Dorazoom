import AppKit
import CoreGraphics
import Darwin
import Foundation

struct PersonalContextScene: Codable, Equatable, Sendable {
    var appID: String
    var appName: String
    var windowTitle: String? = nil

    enum CodingKeys: String, CodingKey {
        case appID = "app_id"
        case appName = "app_name"
        case windowTitle = "window_title"
    }
}

struct PersonalContextHabit: Codable, Equatable, Sendable {
    var tool: String
    var color: String
    var overrodePreset: Bool

    enum CodingKeys: String, CodingKey {
        case tool
        case color
        case overrodePreset = "overrode_preset"
    }
}

struct PersonalContextEvent: Codable, Equatable, Sendable {
    var schema: String
    var id: String
    var tStart: String
    var tEnd: String
    var modality: String
    var producer: String
    var scene: PersonalContextScene
    var intent: String
    var focus: DeicticFocusResult
    var habit: PersonalContextHabit?
    var redactedCount: Int
    var artifactRef: String?

    enum CodingKeys: String, CodingKey {
        case schema
        case id
        case tStart = "t_start"
        case tEnd = "t_end"
        case modality
        case producer
        case scene
        case intent
        case focus
        case habit
        case redactedCount = "redacted_count"
        case artifactRef = "artifact_ref"
    }
}

struct PersonalContextStats: Equatable, Sendable {
    var eventCount: Int
    var redactedCount: Int
    var agentReadCount: Int

    static let empty = PersonalContextStats(eventCount: 0, redactedCount: 0, agentReadCount: 0)
}

/// Lock-free POSIX `O_APPEND` local-first personal interaction timeline store.
///
/// Guarantees:
/// - Directory mode `0700`, file mode `0600` (`events.jsonl`, `audit.jsonl`).
/// - Single-line UTF-8 payload strictly `< 3800` bytes (`< PIPE_BUF` 4096B) written
///   in one `Darwin.write` syscall so concurrent writers never tear JSON lines.
/// - Fail-closed pre-write secret redaction and password-manager blacklist drop.
enum PersonalContextStore {
    static let schemaVersion = "personal-context/v1"
    static let maxLineBytes = 3800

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

    static var defaultDirectoryURL: URL {
        if let override = ProcessInfo.processInfo.environment["PERSONAL_CONTEXT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".personal-context", isDirectory: true)
    }

    static func eventsFileURL(in directoryURL: URL? = nil) -> URL {
        (directoryURL ?? defaultDirectoryURL).appendingPathComponent("events.jsonl")
    }

    static func auditFileURL(in directoryURL: URL? = nil) -> URL {
        (directoryURL ?? defaultDirectoryURL).appendingPathComponent("audit.jsonl")
    }

    static func isBlacklisted(bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return blacklistedBundlePrefixes.contains { lower == $0 || lower.hasPrefix($0) }
    }

    static func frontmostWindowTitle(forProcessID pid: pid_t) -> String? {
        guard pid > 0, !AppPresentation.isSilentTestMode else { return nil }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (info[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1.0) > 0,
                  let rawTitle = info[kCGWindowName as String] as? String else {
                continue
            }
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(140))
            }
        }
        return nil
    }

    /// Cold-start fallback when no external app activation has been observed yet:
    /// finds the frontmost visible standard window belonging to another app.
    /// Deliberately does NOT filter out blacklisted password managers so callers
    /// fail-closed instead of misattributing to a background window.
    static func frontmostExternalScene(
        excludingProcessID ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        externalScene(excludingProcessID: ownPID, containingScreenCapturePoint: nil)
    }

    /// Resolves the frontmost visible standard window directly beneath a Quartz
    /// global top-left screen point (used for region/previous-region snips so
    /// split-screen captures attribute to the actual captured app and enforce
    /// password-manager blacklisting).
    static func externalScene(
        atScreenCapturePoint point: CGPoint,
        excludingProcessID ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        externalScene(excludingProcessID: ownPID, containingScreenCapturePoint: point)
    }

    private static func externalScene(
        excludingProcessID ownPID: pid_t,
        containingScreenCapturePoint point: CGPoint?
    ) -> (pid: pid_t, scene: PersonalContextScene)? {
        guard !AppPresentation.isSilentTestMode else { return nil }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        let ownBundleID = Bundle.main.bundleIdentifier
        let systemShellIDs: Set<String> = [
            "com.apple.WindowManager",
            "com.apple.dock",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui"
        ]
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  pid > 0, pid != ownPID,
                  (info[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1.0) > 0 else {
                continue
            }
            if let point {
                guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      !frame.isEmpty, !frame.isInfinite, frame.contains(point) else {
                    continue
                }
            }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != ownBundleID,
                  bundleID != "com.duola.dorazoom",
                  !systemShellIDs.contains(bundleID) else {
                continue
            }
            let rawTitle = (info[kCGWindowName as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? String(rawTitle!.prefix(140)) : nil
            return (
                pid,
                PersonalContextScene(
                    appID: bundleID,
                    appName: app.localizedName ?? bundleID,
                    windowTitle: title
                )
            )
        }
        return nil
    }

    /// Builds a clean `DeicticFocusResult` for plain region/window/OCR snips.
    /// Keeps OCR lines solely in `surroundingText` so `emphasizedText` remains
    /// strictly reserved for explicit user deictic marks (circles/arrows/callouts).
    static func snipFocus(fromOrderedLines lines: [String], isOCR: Bool) -> DeicticFocusResult {
        DeicticFocusResult(
            emphasizedText: [],
            typedNotes: [],
            callouts: [],
            gestureKinds: [isOCR ? "snip_ocr" : "snip_region"],
            surroundingText: String(lines.joined(separator: " · ").prefix(DeicticFocusExtractor.maxSurroundingChars))
        )
    }

    /// Sanitizes and atomically appends a `personal-context/v1` event.
    /// Returns `nil` if the foreground app is blacklisted or blocked by App Store sandbox default.
    @discardableResult
    static func append(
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

    static func loadRecentEvents(limit: Int = 200, directoryURL: URL? = nil) -> [PersonalContextEvent] {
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
    /// Immune to multimodal (`speech`) or `snip` traffic flushing out per-app habits.
    static func loadRecentHabitEvents(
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

            // Split on raw 0x0A ('\n') bytes so multi-byte UTF-8 characters are never split mid-codepoint.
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
                // Reached beginning of file: everything before the first newline is a complete line.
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

    static func stats(directoryURL: URL? = nil) -> PersonalContextStats {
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

    static func clear(directoryURL: URL? = nil) {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return }
#endif
        let fm = FileManager.default
        try? fm.removeItem(at: eventsFileURL(in: directoryURL))
        try? fm.removeItem(at: auditFileURL(in: directoryURL))
    }

    // MARK: - Private Redaction & POSIX O_APPEND

    private static func redactScene(_ scene: PersonalContextScene) -> (PersonalContextScene, Int) {
        let name = SecretRedactionScanner.redactText(scene.appName)
        var total = name.count
        var safeTitle: String? = nil
        if let rawTitle = scene.windowTitle {
            let trimmed = String(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
            if !trimmed.isEmpty {
                let redacted = SecretRedactionScanner.redactText(trimmed)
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
            let r = SecretRedactionScanner.redactText(item)
            total += r.count
            return r.redacted
        }
        let notes = focus.typedNotes.map { item -> String in
            let r = SecretRedactionScanner.redactText(item)
            total += r.count
            return r.redacted
        }
        let callouts = focus.callouts.map { item -> DeicticCalloutFocus in
            let r = SecretRedactionScanner.redactText(item.targetText)
            total += r.count
            return DeicticCalloutFocus(step: item.step, targetText: r.redacted)
        }
        let surrounding = SecretRedactionScanner.redactText(focus.surroundingText)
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
            d.append(0x0A) // '\n'
            return d
        }

        if let data = encodeWithNewline(event), data.count <= maxLineBytes {
            return data
        }
        // Deterministically shrink surroundingText first, then emphasizedText, so the line stays < PIPE_BUF.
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
        } catch {
            return false
        }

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
