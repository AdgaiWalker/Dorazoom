import Foundation

public struct TimelineQueryOptions: Equatable, Sendable {
    public var sinceMinutes: Double?
    public var sinceHours: Double?
    public var query: String?
    public var appID: String?
    public var modality: String?
    public var limit: Int
    public var groupEpisodes: Bool
    public var episodeGapMinutes: Double
    public var alignWindowSeconds: Double
    public var rawEvents: Bool

    public init(
        sinceMinutes: Double? = nil,
        sinceHours: Double? = 24,
        query: String? = nil,
        appID: String? = nil,
        modality: String? = nil,
        limit: Int = 20,
        groupEpisodes: Bool = true,
        episodeGapMinutes: Double = 5,
        alignWindowSeconds: Double = 15,
        rawEvents: Bool = false
    ) {
        self.sinceMinutes = sinceMinutes
        self.sinceHours = sinceHours
        self.query = query
        self.appID = appID
        self.modality = modality
        self.limit = limit
        self.groupEpisodes = groupEpisodes
        self.episodeGapMinutes = episodeGapMinutes
        self.alignWindowSeconds = alignWindowSeconds
        self.rawEvents = rawEvents
    }
}

public struct TimelineAlignmentMatch: Codable, Equatable, Sendable {
    public var eventID: String
    public var modality: String
    public var snippet: String

    public init(eventID: String, modality: String, snippet: String) {
        self.eventID = eventID
        self.modality = modality
        self.snippet = snippet
    }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case modality
        case snippet
    }
}

public struct TimelineEpisode: Codable, Equatable, Sendable {
    public var index: Int
    public var startISO: String
    public var endISO: String
    public var appFlow: [String]
    public var events: [PersonalContextEvent]

    public init(index: Int, startISO: String, endISO: String, appFlow: [String], events: [PersonalContextEvent]) {
        self.index = index
        self.startISO = startISO
        self.endISO = endISO
        self.appFlow = appFlow
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case index
        case startISO = "start_iso"
        case endISO = "end_iso"
        case appFlow = "app_flow"
        case events
    }
}

public struct TimelineArtifactState: Codable, Equatable, Sendable {
    public var ref: String
    public var exists: Bool
    public var path: String?

    public init(ref: String, exists: Bool, path: String?) {
        self.ref = ref
        self.exists = exists
        self.path = path
    }
}

public struct TimelineAnalysisResult: Codable, Equatable, Sendable {
    public var events: [PersonalContextEvent]
    public var episodes: [TimelineEpisode]
    public var alignmentsByEventID: [String: [TimelineAlignmentMatch]]
    public var artifactStatesByEventID: [String: TimelineArtifactState]
    public var episodeGapMinutes: Double
    public var alignWindowSeconds: Double

    public init(
        events: [PersonalContextEvent],
        episodes: [TimelineEpisode],
        alignmentsByEventID: [String: [TimelineAlignmentMatch]],
        artifactStatesByEventID: [String: TimelineArtifactState] = [:],
        episodeGapMinutes: Double,
        alignWindowSeconds: Double
    ) {
        self.events = events
        self.episodes = episodes
        self.alignmentsByEventID = alignmentsByEventID
        self.artifactStatesByEventID = artifactStatesByEventID
        self.episodeGapMinutes = episodeGapMinutes
        self.alignWindowSeconds = alignWindowSeconds
    }

    enum CodingKeys: String, CodingKey {
        case events
        case episodes
        case alignmentsByEventID = "alignments_by_event_id"
        case artifactStatesByEventID = "artifact_states_by_event_id"
        case episodeGapMinutes = "episode_gap_minutes"
        case alignWindowSeconds = "align_window_seconds"
    }
}

/// Pure Foundation timeline reader, episode clusterer, cross-modal aligner,
/// artifact resolver, and Markdown/JSON renderer.
public enum TimelineAnalyzer {
    public static func readFilteredEvents(
        directoryURL: URL? = nil,
        options: TimelineQueryOptions = TimelineQueryOptions(),
        now: Date = Date()
    ) -> [PersonalContextEvent] {
#if DORAZOOM_APP_STORE
        if directoryURL == nil { return [] }
#endif
        let fileURL = PersonalContextStore.eventsFileURL(in: directoryURL)
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8), !raw.isEmpty else {
            return []
        }

        let cutoffMs: Double?
        if let mins = options.sinceMinutes, mins.isFinite, mins > 0 {
            cutoffMs = now.timeIntervalSince1970 * 1000.0 - mins * 60_000.0
        } else if let hours = options.sinceHours, hours.isFinite, hours > 0 {
            cutoffMs = now.timeIntervalSince1970 * 1000.0 - hours * 3_600_000.0
        } else {
            cutoffMs = nil
        }

        let needle = options.query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let appFilter = options.appID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let modFilterRaw = options.modality?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let modFilter = (modFilterRaw == "all" || modFilterRaw?.isEmpty == true) ? nil : modFilterRaw
        var matched: [PersonalContextEvent] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let rawEvt = PersonalContextStore.parseFlexibleEvent(from: data) else {
                continue
            }
            if PersonalContextStore.isBlacklisted(bundleID: rawEvt.scene.appID) {
                continue
            }
            if let cutoffMs {
                let iv = eventIntervalMs(rawEvt)
                if iv.endMs < cutoffMs { continue }
            }
            if let appFilter, !appFilter.isEmpty {
                let idLower = rawEvt.scene.appID.lowercased()
                let nameLower = rawEvt.scene.appName.lowercased()
                if !idLower.contains(appFilter) && !nameLower.contains(appFilter) {
                    continue
                }
            }
            if let modFilter, rawEvt.modality.lowercased() != modFilter {
                continue
            }
            // Defensive read-time fail-closed redaction + Zero-Oracle query guard:
            // redact BEFORE matching query so probing secrets yields 0 hits and `--json`
            // consumers never receive unredacted external Path A writes.
            let evt = PersonalContextStore.redactedCopy(of: rawEvt)
            if let needle, !needle.isEmpty {
                let haystack = [
                    evt.scene.appID,
                    evt.scene.appName,
                    evt.scene.windowTitle ?? "",
                    evt.intent,
                    evt.modality,
                    evt.focus.emphasizedText.joined(separator: " "),
                    evt.focus.typedNotes.joined(separator: " "),
                    evt.focus.callouts.map(\.targetText).joined(separator: " "),
                    evt.focus.surroundingText
                ].joined(separator: "\n").lowercased()
                if !haystack.contains(needle) { continue }
            }
            matched.append(evt)
        }

        matched.sort { eventIntervalMs($0).startMs < eventIntervalMs($1).startMs }
        let limit = max(1, options.limit)
        if matched.count > limit {
            matched = Array(matched.suffix(limit))
        }
        return matched
    }

    public static func resolveArtifactState(
        ref: String,
        handoffDir: URL = MCPHandoffStore.defaultDirectoryURL
    ) -> TimelineArtifactState {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TimelineArtifactState(ref: ref, exists: false, path: nil)
        }
        let baseDir = handoffDir.standardizedFileURL
        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : baseDir.path + "/"
        let fm = FileManager.default

        if trimmed.contains("/") {
            let candidate = URL(fileURLWithPath: trimmed).standardizedFileURL
            var isDir: ObjCBool = false
            if candidate.path.hasPrefix(basePrefix),
               candidate.path.lowercased().hasSuffix(".png"),
               fm.fileExists(atPath: candidate.path, isDirectory: &isDir),
               !isDir.boolValue {
                return TimelineArtifactState(ref: trimmed, exists: true, path: candidate.path)
            }
            return TimelineArtifactState(ref: trimmed, exists: false, path: nil)
        }

        guard trimmed != ".", trimmed != "..", !trimmed.hasPrefix(".") else {
            return TimelineArtifactState(ref: trimmed, exists: false, path: nil)
        }
        let direct = baseDir.appendingPathComponent(trimmed).standardizedFileURL
        var isDir: ObjCBool = false
        if direct.path.hasPrefix(basePrefix),
           fm.fileExists(atPath: direct.path, isDirectory: &isDir),
           !isDir.boolValue {
            return TimelineArtifactState(ref: trimmed, exists: true, path: direct.path)
        }
        if let rec = MCPHandoffStore.get(id: trimmed, directoryURL: baseDir),
           fm.fileExists(atPath: rec.imageURL.path, isDirectory: &isDir),
           !isDir.boolValue {
            return TimelineArtifactState(ref: trimmed, exists: true, path: rec.imageURL.standardizedFileURL.path)
        }
        return TimelineArtifactState(ref: trimmed, exists: false, path: nil)
    }

    public static func analyze(
        events: [PersonalContextEvent],
        episodeGapMinutes: Double = 5,
        alignWindowSeconds: Double = 15,
        handoffDir: URL = MCPHandoffStore.defaultDirectoryURL
    ) -> TimelineAnalysisResult {
        let sorted = events.sorted { eventIntervalMs($0).startMs < eventIntervalMs($1).startMs }
        let episodes = clusterEpisodes(events: sorted, gapMinutes: episodeGapMinutes)
        let alignments = computeCrossModalAlignments(events: sorted, windowSeconds: alignWindowSeconds)
        var artifactStates: [String: TimelineArtifactState] = [:]
        for evt in sorted {
            if let ref = evt.artifactRef, !ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                artifactStates[evt.id] = resolveArtifactState(ref: ref, handoffDir: handoffDir)
            }
        }
        return TimelineAnalysisResult(
            events: sorted,
            episodes: episodes,
            alignmentsByEventID: alignments,
            artifactStatesByEventID: artifactStates,
            episodeGapMinutes: max(1, episodeGapMinutes),
            alignWindowSeconds: max(0, min(120, alignWindowSeconds))
        )
    }

    public static func clusterEpisodes(
        events: [PersonalContextEvent],
        gapMinutes: Double = 5
    ) -> [TimelineEpisode] {
        guard !events.isEmpty else { return [] }
        let sorted = events.sorted { eventIntervalMs($0).startMs < eventIntervalMs($1).startMs }
        let gapMs = max(1, gapMinutes) * 60_000.0

        var episodes: [TimelineEpisode] = []
        var currentStartMs: Double = 0
        var currentEndMs: Double = 0
        var currentStartISO = ""
        var currentEndISO = ""
        var currentFlow: [String] = []
        var currentEvents: [PersonalContextEvent] = []

        for evt in sorted {
            let iv = eventIntervalMs(evt)
            let label = appLabel(for: evt)
            if currentEvents.isEmpty || (iv.startMs - currentEndMs) > gapMs {
                if !currentEvents.isEmpty {
                    episodes.append(TimelineEpisode(
                        index: episodes.count + 1,
                        startISO: currentStartISO,
                        endISO: currentEndISO,
                        appFlow: currentFlow,
                        events: currentEvents
                    ))
                }
                currentStartMs = iv.startMs
                currentEndMs = iv.endMs
                currentStartISO = evt.tStart
                currentEndISO = evt.tEnd
                currentFlow = [label]
                currentEvents = [evt]
            } else {
                if iv.endMs >= currentEndMs {
                    currentEndMs = iv.endMs
                    currentEndISO = evt.tEnd
                }
                if currentFlow.last != label {
                    currentFlow.append(label)
                }
                currentEvents.append(evt)
            }
            _ = currentStartMs
        }

        if !currentEvents.isEmpty {
            episodes.append(TimelineEpisode(
                index: episodes.count + 1,
                startISO: currentStartISO,
                endISO: currentEndISO,
                appFlow: currentFlow,
                events: currentEvents
            ))
        }
        return episodes
    }

    public static func computeCrossModalAlignments(
        events: [PersonalContextEvent],
        windowSeconds: Double = 15
    ) -> [String: [TimelineAlignmentMatch]] {
        let clampedSeconds = max(0, min(120, windowSeconds))
        guard events.count >= 2, clampedSeconds > 0 else { return [:] }
        let winMs = clampedSeconds * 1000.0
        let intervals = events.map(eventIntervalMs)

        var map: [String: [TimelineAlignmentMatch]] = [:]
        for i in 0..<events.count {
            let a = events[i]
            let ivA = intervals[i]
            for j in (i + 1)..<events.count {
                let b = events[j]
                if a.modality == b.modality { continue }
                let ivB = intervals[j]
                if (ivA.startMs - winMs) <= ivB.endMs && (ivB.startMs - winMs) <= ivA.endMs {
                    map[a.id, default: []].append(TimelineAlignmentMatch(
                        eventID: b.id,
                        modality: b.modality,
                        snippet: alignmentSnippet(for: b)
                    ))
                    map[b.id, default: []].append(TimelineAlignmentMatch(
                        eventID: a.id,
                        modality: a.modality,
                        snippet: alignmentSnippet(for: a)
                    ))
                }
            }
        }
        return map
    }

    public static func formatMarkdown(
        events: [PersonalContextEvent],
        contextDir: URL,
        handoffDir: URL = MCPHandoffStore.defaultDirectoryURL,
        options: TimelineQueryOptions = TimelineQueryOptions()
    ) -> String {
        let filterDesc = buildFilterDescription(options)
        let plural = events.count == 1 ? "" : "s"
        guard !events.isEmpty else {
            return "No personal context timeline events found in \(contextDir.path) (window: \(filterDesc)).\n"
        }

        let analysis = analyze(
            events: events,
            episodeGapMinutes: options.episodeGapMinutes,
            alignWindowSeconds: options.alignWindowSeconds,
            handoffDir: handoffDir
        )
        let alignLabel = formatNumber(analysis.alignWindowSeconds)
        var lines: [String] = []
        lines.append("# Personal Interaction Timeline (\(analysis.events.count) event\(plural), \(filterDesc))")

        if options.groupEpisodes && !options.rawEvents {
            let sceneFlow = analysis.episodes
                .map { $0.appFlow.joined(separator: " -> ") }
                .joined(separator: " | ")
            lines.append("- **Episodes**: \(analysis.episodes.count) (gap ≤ \(formatNumber(analysis.episodeGapMinutes))m) · **Scene Flow**: \(sceneFlow)")
            lines.append("")
            for ep in analysis.episodes {
                let epPlural = ep.events.count == 1 ? "" : "s"
                lines.append("### Episode \(ep.index) (\(ep.startISO) -> \(ep.endISO) · \(ep.events.count) event\(epPlural) · \(ep.appFlow.joined(separator: " -> ")))")
                lines.append("")
                for evt in ep.events {
                    appendEventMarkdown(
                        evt,
                        artifactState: analysis.artifactStatesByEventID[evt.id],
                        alignments: analysis.alignmentsByEventID[evt.id] ?? [],
                        alignLabel: alignLabel,
                        into: &lines
                    )
                }
            }
        } else {
            lines.append("")
            for evt in analysis.events {
                appendEventMarkdown(
                    evt,
                    artifactState: analysis.artifactStatesByEventID[evt.id],
                    alignments: analysis.alignmentsByEventID[evt.id] ?? [],
                    alignLabel: alignLabel,
                    into: &lines
                )
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// Formats local personal-context store statistics (zero raw text).
    public static func formatStats(directoryURL: URL? = nil) -> String {
        let dir = directoryURL ?? PersonalContextStore.defaultDirectoryURL
        let eventsURL = PersonalContextStore.eventsFileURL(in: dir)
        let auditURL = PersonalContextStore.auditFileURL(in: dir)
        let fm = FileManager.default

        let dirMode = octalModeString(of: dir)
        let eventsMode = octalModeString(of: eventsURL)
        let eventsBytes = (try? fm.attributesOfItem(atPath: eventsURL.path)[.size] as? NSNumber)?.intValue ?? 0
        let auditMode = octalModeString(of: auditURL)

        var parsed: [PersonalContextEvent] = []
        var badLines = 0
        if let raw = try? String(contentsOf: eventsURL, encoding: .utf8), !raw.isEmpty {
            for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      let data = trimmed.data(using: .utf8),
                      let evt = PersonalContextStore.parseFlexibleEvent(from: data) else {
                    badLines += 1
                    continue
                }
                parsed.append(evt)
            }
        }

        var auditReads = 0
        if let auditRaw = try? String(contentsOf: auditURL, encoding: .utf8), !auditRaw.isEmpty {
            auditReads = auditRaw.split(separator: "\n", omittingEmptySubsequences: true).count
        }

        let episodes = clusterEpisodes(events: parsed, gapMinutes: 5)
        let redactedTotal = parsed.reduce(0) { $0 + $1.redactedCount }

        var modalities: [String: Int] = [:]
        var producers: [String: Int] = [:]
        var intents: [String: Int] = [:]
        var apps: [String: Int] = [:]
        for evt in parsed {
            modalities[evt.modality, default: 0] += 1
            producers[evt.producer, default: 0] += 1
            intents[evt.intent, default: 0] += 1
            let appKey = evt.scene.appID.isEmpty ? "unknown" : evt.scene.appID
            apps[appKey, default: 0] += 1
        }

        let topApps = apps
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(6)
            .map { "\($0.key) (\($0.value))" }
            .joined(separator: ", ")

        return [
            "Personal Context Kernel Stats (\(dir.path))",
            "  Directory mode : \(dirMode) (expected 700)",
            "  events.jsonl   : \(parsed.count) events, \(eventsBytes) bytes, mode=\(eventsMode), bad_lines=\(badLines)",
            "  audit.jsonl    : \(auditReads) agent reads, mode=\(auditMode)",
            "  Episodes (5m)  : \(episodes.count)",
            "  Redacted total : \(redactedTotal)",
            "  Modalities     : \(encodeSortedDictJSON(modalities))",
            "  Producers      : \(encodeSortedDictJSON(producers))",
            "  Intents        : \(encodeSortedDictJSON(intents))",
            "  Top Apps       : \(topApps.isEmpty ? "(none)" : topApps)"
        ].joined(separator: "\n") + "\n"
    }

    public static func isPlainSnip(_ event: PersonalContextEvent) -> Bool {
        if event.intent.hasPrefix("snip.") { return true }
        let gestures = event.focus.gestureKinds
        return !gestures.isEmpty && gestures.allSatisfy { $0 == "snip_region" || $0 == "snip_ocr" }
    }

    public static func redactSafe(_ text: String) -> String {
        SecretTextRedactor.redactText(text).redacted
    }

    // MARK: - Private Helpers

    private static func appendEventMarkdown(
        _ evt: PersonalContextEvent,
        artifactState: TimelineArtifactState?,
        alignments: [TimelineAlignmentMatch],
        alignLabel: String,
        into lines: inout [String]
    ) {
        let app = redactSafe(appLabel(for: evt))
        let titlePart = evt.scene.windowTitle.flatMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : " — \(redactSafe(t))"
        } ?? ""
        let idPart = evt.scene.appID.isEmpty ? "" : " (\(evt.scene.appID))"
        lines.append("## [\(evt.tStart) -> \(evt.tEnd)] \(app)\(titlePart)\(idPart) · \(evt.modality) · \(evt.intent)")

        let surrounding = redactSafe(evt.focus.surroundingText).trimmingCharacters(in: .whitespacesAndNewlines)
        let omitEmphasized = isPlainSnip(evt) && !surrounding.isEmpty
        if !omitEmphasized && !evt.focus.emphasizedText.isEmpty {
            let items = evt.focus.emphasizedText.map { redactSafe($0) }.joined(separator: " | ")
            lines.append("- **Emphasized Focus**: \(items)")
        }
        if !evt.focus.typedNotes.isEmpty {
            let notes = evt.focus.typedNotes.map { redactSafe($0) }.joined(separator: " | ")
            lines.append("- **Typed Notes**: \(notes)")
        }
        if !evt.focus.callouts.isEmpty {
            let steps = evt.focus.callouts.map { "#\($0.step) \(redactSafe($0.targetText))" }.joined(separator: " -> ")
            lines.append("- **Callout Steps**: \(steps)")
        }
        if !surrounding.isEmpty {
            lines.append("- **Context**: \(surrounding)")
        }
        if let state = artifactState {
            if state.exists, let absPath = state.path {
                lines.append("- **Artifact**: `\(absPath)`")
            } else {
                lines.append("- **Artifact**: `\(redactSafe(state.ref))` (expired — pruned from 20-capture ring buffer; rely on text focus above)")
            }
        }
        for match in alignments.prefix(3) {
            lines.append("- **Aligned \(match.modality) (±\(alignLabel)s)**: \(match.snippet)")
        }
        lines.append("")
    }

    private static func alignmentSnippet(for evt: PersonalContextEvent) -> String {
        if !evt.focus.emphasizedText.isEmpty {
            let joined = evt.focus.emphasizedText.prefix(2).map { redactSafe($0) }.joined(separator: " | ")
            return String(joined.prefix(120))
        }
        if let note = evt.focus.typedNotes.first, !note.isEmpty {
            return String(redactSafe(note).prefix(120))
        }
        return String(redactSafe(evt.focus.surroundingText).prefix(100))
    }

    private static func appLabel(for evt: PersonalContextEvent) -> String {
        if !evt.scene.appName.isEmpty { return evt.scene.appName }
        if !evt.scene.appID.isEmpty { return evt.scene.appID }
        return "Unknown"
    }

    private static func buildFilterDescription(_ options: TimelineQueryOptions) -> String {
        var parts: [String] = []
        if let mins = options.sinceMinutes, mins > 0 {
            parts.append("last \(formatNumber(mins))m")
        } else if let hours = options.sinceHours, hours > 0 {
            parts.append("last \(formatNumber(hours))h")
        }
        if let app = options.appID, !app.isEmpty { parts.append("app=\(app)") }
        if let mod = options.modality, !mod.isEmpty, mod.lowercased() != "all" { parts.append("modality=\(mod)") }
        if let q = options.query, !q.isEmpty { parts.append("query=\"\(q)\"") }
        return parts.isEmpty ? "all recent" : parts.joined(separator: ", ")
    }

    private static func formatNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    private static func eventIntervalMs(_ evt: PersonalContextEvent) -> (startMs: Double, endMs: Double) {
        let start = parseISO8601Ms(evt.tStart) ?? 0
        let end = max(start, parseISO8601Ms(evt.tEnd) ?? start)
        return (start, end)
    }

    private static func parseISO8601Ms(_ iso: String) -> Double? {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: iso) { return d.timeIntervalSince1970 * 1000.0 }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: iso) { return d.timeIntervalSince1970 * 1000.0 }
        return nil
    }

    private static func octalModeString(of url: URL) -> String {
        guard let perms = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber else {
            return "missing"
        }
        return String(perms.intValue & 0o777, radix: 8)
    }

    private static func encodeSortedDictJSON(_ dict: [String: Int]) -> String {
        guard !dict.isEmpty else { return "{}" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
