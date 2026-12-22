import DoraZoomContextCore
import Foundation

private func writeStderr(_ message: String) {
    let line = message.hasSuffix("\n") ? message : "\(message)\n"
    if let data = line.data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

private func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value),
          let text = String(data: data, encoding: .utf8) else {
        writeStderr("error: failed to encode JSON output")
        exit(1)
    }
    print(text)
}

private func isoNow() -> String {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fmt.string(from: Date())
}

private func resolvedSelfCLIPath() -> String {
    let path = DoraZoomContextInfo.currentExecutablePath()
    return path.isEmpty ? "/Applications/DoraZoom.app/Contents/Helpers/dorazoom" : path
}

private func printHelp() {
    let help = """
    DoraZoom CLI \(DoraZoomContextInfo.version)

    Usage:
      dorazoom skill [core|protocol|mcp|doctor]
      dorazoom latest [--json]
      dorazoom timeline [--minutes N] [--limit N] [--app <bundle_id>] [--modality all|visual_focus|speech] [--raw-events] [--json]
      dorazoom captures list [--limit N] [--json]
      dorazoom captures get <id> [--json]
      dorazoom captures clear [--yes] [--json]
      dorazoom skills sync|status|uninstall [--json]
      dorazoom doctor [--json]
      dorazoom mcp [--print-config] [--stats] [--no-http] [--port N]
      dorazoom --version
      dorazoom --help
    """
    print(help)
}

private func parseFlagValue(_ args: [String], flag: String) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

private struct LatestOutput: Codable {
    let found: Bool
    let id: String?
    let createdAt: String?
    let source: String?
    let width: Int?
    let height: Int?
    let calloutCount: Int?
    let privacyCount: Int?
    let imagePath: String?
    let metadataPath: String?
    let focus: DeicticFocusResult?

    enum CodingKeys: String, CodingKey {
        case found, id, source, width, height, focus
        case createdAt = "created_at"
        case calloutCount = "callout_count"
        case privacyCount = "privacy_count"
        case imagePath = "image_path"
        case metadataPath = "metadata_path"
    }
}

private struct CaptureItemOutput: Codable {
    let id: String
    let createdAt: String
    let source: String
    let width: Int
    let height: Int
    let calloutCount: Int
    let privacyCount: Int
    let imagePath: String
    let metadataPath: String

    enum CodingKeys: String, CodingKey {
        case id, source, width, height
        case createdAt = "created_at"
        case calloutCount = "callout_count"
        case privacyCount = "privacy_count"
        case imagePath = "image_path"
        case metadataPath = "metadata_path"
    }

    init(_ rec: MCPHandoffCaptureRecord) {
        self.id = rec.metadata.id
        self.createdAt = rec.metadata.createdAt
        self.source = rec.metadata.source
        self.width = rec.metadata.width
        self.height = rec.metadata.height
        self.calloutCount = rec.metadata.calloutCount
        self.privacyCount = rec.metadata.privacyCount
        self.imagePath = rec.imageURL.path
        self.metadataPath = rec.metadataURL.path
    }
}

private struct ClearOutput: Codable {
    let ok: Bool
    let removedCount: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case removedCount = "removed_count"
    }
}

private struct DoctorOutput: Codable {
    let version: String
    let cliPath: String
    let handoffDir: String
    let handoffDirMode: String
    let handoffCount: Int
    let contextDir: String
    let contextDirMode: String
    let eventsMode: String
    let auditMode: String
    let eventCount: Int
    let redactedCount: Int
    let agentReadCount: Int
    let symlinkPath: String
    let symlinkState: String
    let cliSymlinkConflict: Bool
    let skills: [SkillTargetResult]
}

private func octalMode(_ url: URL) -> String {
    guard let perms = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber else {
        return "missing"
    }
    return String(perms.intValue & 0o777, radix: 8)
}

private func handleSkill(_ rest: [String]) {
    let topicStr = rest.first ?? "core"
    guard let topic = SkillGuideTopic(rawValue: topicStr) else {
        writeStderr("error: unknown skill topic '\(topicStr)' (expected: core, protocol, mcp, doctor)")
        exit(2)
    }
    let output = SkillGuideRenderer.render(
        topic: topic,
        cliPath: resolvedSelfCLIPath(),
        version: DoraZoomContextInfo.version
    )
    print(output, terminator: "")
    exit(0)
}

private func handleLatest(_ rest: [String]) {
    let asJSON = rest.contains("--json")
    let latest = MCPHandoffStore.latest()
    let recentVisual = TimelineAnalyzer.readFilteredEvents(
        options: TimelineQueryOptions(sinceHours: 24, modality: "visual_focus", limit: 1)
    ).last
    let matchedFocus: DeicticFocusResult?
    if let latest, let evt = recentVisual, evt.artifactRef == latest.metadata.imageFile || evt.artifactRef == latest.metadata.id || evt.focus.emphasizedText.isEmpty == false {
        matchedFocus = evt.focus
    } else {
        matchedFocus = nil
    }

    PersonalContextStore.appendAudit(PersonalContextAuditEntry(
        ts: isoNow(),
        reader: "cli.latest",
        tool: "cli.latest",
        returnedCount: latest == nil ? 0 : 1
    ))

    if asJSON {
        if let latest {
            printJSON(LatestOutput(
                found: true,
                id: latest.metadata.id,
                createdAt: latest.metadata.createdAt,
                source: latest.metadata.source,
                width: latest.metadata.width,
                height: latest.metadata.height,
                calloutCount: latest.metadata.calloutCount,
                privacyCount: latest.metadata.privacyCount,
                imagePath: latest.imageURL.path,
                metadataPath: latest.metadataURL.path,
                focus: matchedFocus
            ))
        } else {
            printJSON(LatestOutput(
                found: false, id: nil, createdAt: nil, source: nil,
                width: nil, height: nil, calloutCount: nil, privacyCount: nil,
                imagePath: nil, metadataPath: nil, focus: nil
            ))
        }
        exit(0)
    }

    guard let latest else {
        print("No DoraZoom captures found in \(MCPHandoffStore.defaultDirectoryURL.path).")
        exit(0)
    }

    var lines = [
        "# Latest DoraZoom Capture (\(latest.metadata.id))",
        "- **Created**: \(latest.metadata.createdAt)",
        "- **Source**: \(latest.metadata.source)",
        "- **Dimensions**: \(latest.metadata.width)x\(latest.metadata.height)",
        "- **Callouts**: \(latest.metadata.calloutCount) · **Privacy Masks**: \(latest.metadata.privacyCount)",
        "- **Image**: `\(latest.imageURL.path)`",
        "- **Metadata**: `\(latest.metadataURL.path)`"
    ]
    if let focus = matchedFocus, !focus.emphasizedText.isEmpty {
        lines.append("- **Emphasized Focus**: \(focus.emphasizedText.map(TimelineAnalyzer.redactSafe).joined(separator: " | "))")
    }
    print(lines.joined(separator: "\n"))
    exit(0)
}

private func handleTimeline(_ rest: [String]) {
    let asJSON = rest.contains("--json")
    let rawEvents = rest.contains("--raw-events")
    let minutes = parseFlagValue(rest, flag: "--minutes").flatMap(Double.init)
    let limit = parseFlagValue(rest, flag: "--limit").flatMap(Int.init) ?? 20
    let appID = parseFlagValue(rest, flag: "--app")
    let modality = parseFlagValue(rest, flag: "--modality")

    let options = TimelineQueryOptions(
        sinceMinutes: minutes,
        sinceHours: minutes == nil ? 24 : nil,
        appID: appID,
        modality: modality,
        limit: limit,
        groupEpisodes: !rawEvents,
        episodeGapMinutes: 5,
        alignWindowSeconds: 15,
        rawEvents: rawEvents
    )
    let contextDir = PersonalContextStore.defaultDirectoryURL
    let events = TimelineAnalyzer.readFilteredEvents(directoryURL: contextDir, options: options)

    PersonalContextStore.appendAudit(PersonalContextAuditEntry(
        ts: isoNow(),
        reader: "cli.timeline",
        tool: "cli.timeline",
        appID: appID,
        modality: modality,
        returnedCount: events.count
    ), directoryURL: contextDir)

    if asJSON {
        let analysis = TimelineAnalyzer.analyze(
            events: events,
            episodeGapMinutes: options.episodeGapMinutes,
            alignWindowSeconds: options.alignWindowSeconds
        )
        printJSON(analysis)
        exit(0)
    }
    print(TimelineAnalyzer.formatMarkdown(events: events, contextDir: contextDir, options: options), terminator: "")
    exit(0)
}

private func handleCaptures(_ rest: [String]) {
    let asJSON = rest.contains("--json")
    let sub = rest.first ?? "list"
    switch sub {
    case "list":
        let limit = parseFlagValue(rest, flag: "--limit").flatMap(Int.init) ?? MCPHandoffStore.maxEntries
        let records = MCPHandoffStore.list(limit: limit)
        if asJSON {
            printJSON(records.map(CaptureItemOutput.init))
            exit(0)
        }
        if records.isEmpty {
            print("No DoraZoom captures found.")
            exit(0)
        }
        for rec in records {
            print("\(rec.metadata.id)\t\(rec.metadata.createdAt)\t\(rec.metadata.width)x\(rec.metadata.height)\t\(rec.metadata.source)\t\(rec.imageURL.path)")
        }
        exit(0)

    case "get":
        guard rest.count >= 2, !rest[1].hasPrefix("-") else {
            writeStderr("error: usage: dorazoom captures get <id> [--json]")
            exit(2)
        }
        let targetID = rest[1]
        let rec = MCPHandoffStore.get(id: targetID)
        PersonalContextStore.appendAudit(PersonalContextAuditEntry(
            ts: isoNow(),
            reader: "cli.get_capture",
            tool: "cli.get_capture",
            returnedCount: rec == nil ? 0 : 1
        ))
        guard let rec else {
            writeStderr("error: capture '\(targetID)' not found")
            exit(1)
        }
        if asJSON {
            printJSON(CaptureItemOutput(rec))
            exit(0)
        }
        print("# DoraZoom Capture (\(rec.metadata.id))")
        print("- **Created**: \(rec.metadata.createdAt)")
        print("- **Dimensions**: \(rec.metadata.width)x\(rec.metadata.height)")
        print("- **Image**: `\(rec.imageURL.path)`")
        exit(0)

    case "clear":
        guard rest.contains("--yes") else {
            writeStderr("error: pass --yes to clear local handoff captures")
            exit(2)
        }
        let removed = MCPHandoffStore.clear()
        PersonalContextStore.appendAudit(PersonalContextAuditEntry(
            ts: isoNow(),
            reader: "cli.clear",
            tool: "cli.clear",
            returnedCount: removed
        ))
        if asJSON {
            printJSON(ClearOutput(ok: true, removedCount: removed))
        } else {
            print("Cleared \(removed) handoff file(s).")
        }
        exit(0)

    default:
        writeStderr("error: unknown captures subcommand '\(sub)' (expected: list, get, clear)")
        exit(2)
    }
}

private func handleSkills(_ rest: [String]) {
    let asJSON = rest.contains("--json")
    let sub = rest.first ?? "status"
    let cliPath = resolvedSelfCLIPath()
    let report: SkillSyncReport
    switch sub {
    case "sync":
        report = SkillSelfRegistrar.sync(cliPath: cliPath, version: DoraZoomContextInfo.version)
    case "status":
        report = SkillSelfRegistrar.status(expectedCLIPath: cliPath, version: DoraZoomContextInfo.version)
    case "uninstall":
        report = SkillSelfRegistrar.uninstall()
    default:
        writeStderr("error: unknown skills subcommand '\(sub)' (expected: sync, status, uninstall)")
        exit(2)
    }
    if asJSON {
        printJSON(report)
        exit(0)
    }
    print("Skills \(sub): \(report.syncedCount) managed · symlink=\(report.symlinkState.rawValue)\(report.cliSymlinkConflict ? " (CONFLICT)" : "")")
    for t in report.targets {
        print("  - \(t.displayName): \(t.action.rawValue) (\(t.skillFilePath))")
    }
    exit(0)
}

private func handleDoctor(_ rest: [String]) {
    let asJSON = rest.contains("--json")
    let cliPath = resolvedSelfCLIPath()
    let handoffDir = MCPHandoffStore.defaultDirectoryURL
    let contextDir = PersonalContextStore.defaultDirectoryURL
    let eventsURL = PersonalContextStore.eventsFileURL(in: contextDir)
    let auditURL = PersonalContextStore.auditFileURL(in: contextDir)
    let stats = PersonalContextStore.stats(directoryURL: contextDir)
    let captures = MCPHandoffStore.list(limit: MCPHandoffStore.maxEntries, directoryURL: handoffDir)
    let skillReport = SkillSelfRegistrar.status(expectedCLIPath: cliPath, version: DoraZoomContextInfo.version)

    let out = DoctorOutput(
        version: DoraZoomContextInfo.version,
        cliPath: cliPath,
        handoffDir: handoffDir.path,
        handoffDirMode: octalMode(handoffDir),
        handoffCount: captures.count,
        contextDir: contextDir.path,
        contextDirMode: octalMode(contextDir),
        eventsMode: octalMode(eventsURL),
        auditMode: octalMode(auditURL),
        eventCount: stats.eventCount,
        redactedCount: stats.redactedCount,
        agentReadCount: stats.agentReadCount,
        symlinkPath: skillReport.symlinkPath,
        symlinkState: skillReport.symlinkState.rawValue,
        cliSymlinkConflict: skillReport.cliSymlinkConflict,
        skills: skillReport.targets
    )

    if asJSON {
        printJSON(out)
        exit(0)
    }
    print("DoraZoom Doctor \(out.version)")
    print("  CLI       : \(out.cliPath)")
    print("  Handoff   : \(out.handoffDir) (mode=\(out.handoffDirMode), captures=\(out.handoffCount))")
    print("  Context   : \(out.contextDir) (mode=\(out.contextDirMode), events=\(out.eventsMode), audit=\(out.auditMode))")
    print("  Stats     : \(out.eventCount) events, \(out.redactedCount) redacted, \(out.agentReadCount) reads")
    print("  Symlink   : \(out.symlinkPath) (\(out.symlinkState))")
    for t in out.skills {
        print("  Skill     : \(t.displayName) = \(t.action.rawValue) (\(t.skillFilePath))")
    }
    exit(0)
}

private func handleMCP(_ rest: [String]) {
    if rest.contains("--help") || rest.contains("-h") {
        print(NativeMCPServer.renderHelp(), terminator: "")
        exit(0)
    }
    if rest.contains("--stats") {
        print(TimelineAnalyzer.formatStats(), terminator: "")
        exit(0)
    }
    if rest.contains("--print-config") {
        print(NativeMCPServer.renderPrintConfig(cliPath: resolvedSelfCLIPath()), terminator: "")
        exit(0)
    }
    NativeMCPServer.runStdio(args: rest)
}

let args = Array(CommandLine.arguments.dropFirst())

if args.isEmpty || args == ["--help"] || args == ["-h"] || args == ["help"] {
    printHelp()
    exit(0)
}

if args == ["--version"] || args == ["-v"] || args == ["version"] {
    print(DoraZoomContextInfo.version)
    exit(0)
}

let subcommand = args[0]
let rest = Array(args.dropFirst())

switch subcommand {
case "skill":
    handleSkill(rest)
case "latest":
    handleLatest(rest)
case "timeline":
    handleTimeline(rest)
case "captures":
    handleCaptures(rest)
case "skills":
    handleSkills(rest)
case "doctor":
    handleDoctor(rest)
case "mcp":
    handleMCP(rest)
default:
    writeStderr("error: unknown command '\(args.joined(separator: " "))'")
    writeStderr("Run 'dorazoom --help' for usage.")
    exit(2)
}
