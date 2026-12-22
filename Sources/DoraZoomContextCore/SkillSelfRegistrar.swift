#if !DORAZOOM_APP_STORE
import CryptoKit
import Darwin
import Foundation

public struct SkillHostDefinition: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let anchorRelativePath: String
    public let skillsRootRelativePath: String

    public init(id: String, displayName: String, anchorRelativePath: String, skillsRootRelativePath: String) {
        self.id = id
        self.displayName = displayName
        self.anchorRelativePath = anchorRelativePath
        self.skillsRootRelativePath = skillsRootRelativePath
    }
}

public enum SkillSyncAction: String, Codable, Equatable, Sendable {
    case created
    case updated
    case upToDate = "up_to_date"
    case skippedUserOwned = "skipped_user_owned"
    case removed
    case missing
    case failed
}

public struct SkillTargetResult: Codable, Equatable, Sendable {
    public let hostID: String
    public let displayName: String
    public let skillFilePath: String
    public let action: SkillSyncAction
    public let version: String?
    public let reason: String?

    public init(
        hostID: String,
        displayName: String,
        skillFilePath: String,
        action: SkillSyncAction,
        version: String? = nil,
        reason: String? = nil
    ) {
        self.hostID = hostID
        self.displayName = displayName
        self.skillFilePath = skillFilePath
        self.action = action
        self.version = version
        self.reason = reason
    }
}

public enum SkillSymlinkState: String, Codable, Equatable, Sendable {
    case linked
    case upToDate = "up_to_date"
    case removed
    case conflict
    case missing
    case skipped
    case failed
}

public struct SkillSyncReport: Codable, Equatable, Sendable {
    public let eligible: Bool
    public let skipReason: String?
    public let version: String
    public let cliPath: String
    public let targets: [SkillTargetResult]
    public let symlinkPath: String
    public let symlinkState: SkillSymlinkState
    public let cliSymlinkConflict: Bool

    public init(
        eligible: Bool,
        skipReason: String? = nil,
        version: String,
        cliPath: String,
        targets: [SkillTargetResult],
        symlinkPath: String,
        symlinkState: SkillSymlinkState,
        cliSymlinkConflict: Bool
    ) {
        self.eligible = eligible
        self.skipReason = skipReason
        self.version = version
        self.cliPath = cliPath
        self.targets = targets
        self.symlinkPath = symlinkPath
        self.symlinkState = symlinkState
        self.cliSymlinkConflict = cliSymlinkConflict
    }

    public var syncedCount: Int {
        targets.filter {
            $0.action == .created || $0.action == .updated || $0.action == .upToDate
        }.count
    }

    public var syncedDisplayNames: [String] {
        targets
            .filter { $0.action == .created || $0.action == .updated || $0.action == .upToDate }
            .map(\.displayName)
    }

    public static func skipped(reason: String, version: String, cliPath: String, symlinkPath: String) -> SkillSyncReport {
        SkillSyncReport(
            eligible: false,
            skipReason: reason,
            version: version,
            cliPath: cliPath,
            targets: [],
            symlinkPath: symlinkPath,
            symlinkState: .skipped,
            cliSymlinkConflict: false
        )
    }
}

/// Idempotent, sovereignty-preserving self-registration engine for the thin-shell
/// `skills/dorazoom/SKILL.md` and user-level `~/.local/bin/dorazoom` symlink.
public enum SkillSelfRegistrar {
    public static let managedByValue = "dorazoom"
    public static let schemaVersion = "dorazoom-skill-shell/v1"
    public static let maxShellBytes = 2048
    public static let sentinelLine = "[dorazoom:skill] end of guide"
    public static let devBundleIdentifier = "com.duola.dorazoom.dev"

    /// Serial queue coordinating async app-launch and Settings sync/uninstall calls.
    public static let syncQueue = DispatchQueue(label: "com.duola.dorazoom.skill-sync", qos: .utility)

    /// Anchor-gated host matrix: a target is written ONLY when its anchor already exists.
    public static let knownHosts: [SkillHostDefinition] = [
        SkillHostDefinition(id: "agents", displayName: "Shared Agents", anchorRelativePath: ".agents", skillsRootRelativePath: ".agents/skills"),
        SkillHostDefinition(id: "claude", displayName: "Claude Code", anchorRelativePath: ".claude", skillsRootRelativePath: ".claude/skills"),
        SkillHostDefinition(id: "codex", displayName: "Codex", anchorRelativePath: ".codex", skillsRootRelativePath: ".codex/skills"),
        SkillHostDefinition(id: "cursor", displayName: "Cursor", anchorRelativePath: ".cursor", skillsRootRelativePath: ".cursor/skills"),
        SkillHostDefinition(id: "antigravity", displayName: "Antigravity", anchorRelativePath: ".gemini/config", skillsRootRelativePath: ".gemini/config/skills"),
        // Only write ~/.gemini/skills if that exact directory already exists.
        SkillHostDefinition(id: "gemini-cli", displayName: "Gemini CLI", anchorRelativePath: ".gemini/skills", skillsRootRelativePath: ".gemini/skills"),
        SkillHostDefinition(id: "opencode", displayName: "OpenCode", anchorRelativePath: ".config/opencode", skillsRootRelativePath: ".config/opencode/skills"),
        SkillHostDefinition(id: "windsurf", displayName: "Windsurf", anchorRelativePath: ".windsurf", skillsRootRelativePath: ".windsurf/skills"),
        SkillHostDefinition(id: "deepseek-harness", displayName: "DeepSeek Harness", anchorRelativePath: ".dsh", skillsRootRelativePath: ".dsh/skills")
    ]

    public static func helperURL(forBundleURL bundleURL: URL) -> URL {
        bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("dorazoom")
    }

    public static func defaultSymlinkURL(homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL) -> URL {
        homeDirectoryURL
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("dorazoom")
    }

    /// Evaluates the 5 pre-flight eligibility guards (App Store is already excluded at compile time).
    public static func eligibilitySkipReason(
        autoRegisterEnabled: Bool,
        isSilentTestMode: Bool,
        bundleURL: URL,
        bundleIdentifier: String?,
        homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard autoRegisterEnabled else { return "disabled_by_user" }
        guard !isSilentTestMode else { return "silent_test_mode" }

        let standardizedPath = bundleURL.standardizedFileURL.path
        let homePath = homeDirectoryURL.standardizedFileURL.path
        let homePrefix = homePath.hasSuffix("/") ? homePath : homePath + "/"

        if standardizedPath.hasPrefix("/Volumes/") { return "volatile_volume" }
        if standardizedPath.contains("/AppTranslocation/") { return "app_translocation" }
        if standardizedPath.hasPrefix(homePrefix + "Downloads/") { return "downloads_folder" }
        if standardizedPath.hasPrefix(homePrefix + "Desktop/") { return "desktop_folder" }
        if standardizedPath.contains("/.build/") { return "dev_build_dir" }
        if standardizedPath.contains("/DerivedData/") { return "derived_data_dir" }

        if bundleIdentifier == devBundleIdentifier && environment["DORAZOOM_ALLOW_DEV_SKILL_SYNC"] != "1" {
            return "dev_bundle_identifier"
        }

        let helperPath = helperURL(forBundleURL: bundleURL).path
        guard FileManager.default.isExecutableFile(atPath: helperPath) else {
            return "missing_executable_helper"
        }
        return nil
    }

    /// Generates the thin-shell `SKILL.md` content and computes SHA-256 over the body.
    public static func renderShellMarkdown(version: String, cliPath: String) -> (content: String, bodySHA256: String) {
        let escapedCLI = escapeShellDoubleQuotedIfNeeded(cliPath)
        let body = [
            "# DoraZoom",
            "",
            "Before using DoraZoom context tools, run:",
            "",
            "```sh",
            "command -v dorazoom >/dev/null 2>&1 && dorazoom skill || \(escapedCLI) skill",
            "```",
            "",
            "Follow its output verbatim — it prints the live usage guide, local store health, and exact commands for the installed DoraZoom version.",
            "",
            "- Re-run this command after conversation compaction/summarization or after upgrading DoraZoom.",
            "- Verify the output ends with `\(sentinelLine)`. If that sentinel line is missing, the tool truncated stdout: redirect output to `/tmp/dorazoom-skill.txt` and read the remainder.",
            "- Never bypass DoraZoom's redaction boundaries or read raw password-manager data."
        ].joined(separator: "\n") + "\n"

        let hash = sha256Hex(of: body)
        let safeVersion = version.replacingOccurrences(of: "\"", with: "")
        let safeCLIPath = cliPath.replacingOccurrences(of: "\"", with: "")
        let frontmatter = [
            "---",
            "name: dorazoom",
            "description: \"Read the user's recent macOS DoraZoom screenshots, region snips, red circles/arrows/callouts, OCR text, and local personal-context timeline (~/.personal-context/events.jsonl). Trigger whenever the user refers to what they just snipped, circled, highlighted, or screenshotted on macOS (e.g. '看我刚才截的图', '看我圈的地方', '刚才那张截图', '还原一下我刚才截的几张图/操作顺序', 'check what I just circled/snipped', 'DoraZoom'). Do NOT trigger when asked to open a browser to screenshot a webpage, analyze arbitrary video files, or edit screenshot code.\"",
            "metadata:",
            "  managed_by: \"\(managedByValue)\"",
            "  schema: \"\(schemaVersion)\"",
            "  version: \"\(safeVersion)\"",
            "  cli_path: \"\(safeCLIPath)\"",
            "  content_sha256: \"\(hash)\"",
            "---"
        ].joined(separator: "\n")

        return (frontmatter + "\n\n" + body, hash)
    }

    public static func sha256Hex(of string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Parses frontmatter metadata + body from an existing `SKILL.md`.
    public static func parseFrontmatter(_ content: String) -> (fields: [String: String], body: String)? {
        guard content.hasPrefix("---\n") else { return nil }
        let afterOpen = content.index(content.startIndex, offsetBy: 4)
        guard let closeRange = content.range(of: "\n---", range: afterOpen..<content.endIndex) else {
            return nil
        }
        let header = String(content[afterOpen..<closeRange.lowerBound])
        var restIndex = closeRange.upperBound
        if restIndex < content.endIndex && content[restIndex] == "\n" {
            restIndex = content.index(after: restIndex)
        }
        if restIndex < content.endIndex && content[restIndex] == "\n" {
            restIndex = content.index(after: restIndex)
        }
        let body = String(content[restIndex...])
        var fields: [String: String] = [:]
        for rawLine in header.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            var value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2 && value.first == "\"" && value.last == "\"" {
                value.removeFirst()
                value.removeLast()
            }
            if !key.isEmpty && !value.isEmpty {
                fields[key] = value
            }
        }
        return (fields, body)
    }

    /// App-launch entry point applying all 5 pre-flight guards before syncing.
    @discardableResult
    public static func syncIfEligible(
        autoRegisterEnabled: Bool,
        isSilentTestMode: Bool,
        bundleURL: URL,
        bundleIdentifier: String?,
        version: String = DoraZoomContextInfo.version,
        homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SkillSyncReport {
        let cliPath = helperURL(forBundleURL: bundleURL).path
        let symlinkPath = defaultSymlinkURL(homeDirectoryURL: homeDirectoryURL).path
        if let reason = eligibilitySkipReason(
            autoRegisterEnabled: autoRegisterEnabled,
            isSilentTestMode: isSilentTestMode,
            bundleURL: bundleURL,
            bundleIdentifier: bundleIdentifier,
            homeDirectoryURL: homeDirectoryURL,
            environment: environment
        ) {
            return .skipped(reason: reason, version: version, cliPath: cliPath, symlinkPath: symlinkPath)
        }
        return sync(
            cliPath: cliPath,
            version: version,
            homeDirectoryURL: homeDirectoryURL,
            environment: environment
        )
    }

    /// Synchronizes all detected host anchors (plus `DORAZOOM_SKILL_DIRS`) and `~/.local/bin/dorazoom`.
    @discardableResult
    public static func sync(
        cliPath: String,
        version: String = DoraZoomContextInfo.version,
        homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SkillSyncReport {
        let rendered = renderShellMarkdown(version: version, cliPath: cliPath)
        let targets = resolvedTargets(homeDirectoryURL: homeDirectoryURL, environment: environment)
        var results: [SkillTargetResult] = []
        results.reserveCapacity(targets.count)

        let fm = FileManager.default
        for target in targets {
            let skillURL = target.skillFileURL
            let skillDir = skillURL.deletingLastPathComponent()

            if isSymlink(atPath: skillDir.path) || isSymlink(atPath: skillURL.path) {
                results.append(SkillTargetResult(
                    hostID: target.hostID,
                    displayName: target.displayName,
                    skillFilePath: skillURL.path,
                    action: .skippedUserOwned,
                    reason: isSymlink(atPath: skillDir.path) ? "user_dir_symlink" : "user_symlink"
                ))
                continue
            }

            if fm.fileExists(atPath: skillURL.path) {
                guard let existing = try? String(contentsOf: skillURL, encoding: .utf8),
                      let parsed = parseFrontmatter(existing),
                      parsed.fields["managed_by"] == managedByValue else {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .skippedUserOwned,
                        reason: "missing_managed_marker"
                    ))
                    continue
                }
                let actualBodyHash = sha256Hex(of: parsed.body)
                if parsed.fields["version"] == version,
                   parsed.fields["cli_path"] == cliPath,
                   parsed.fields["content_sha256"] == rendered.bodySHA256,
                   actualBodyHash == rendered.bodySHA256 {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .upToDate,
                        version: version
                    ))
                    continue
                }
                if atomicWrite(rendered.content, to: skillURL, creatingDirectory: skillDir) {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .updated,
                        version: version
                    ))
                } else {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .failed,
                        reason: "write_failed"
                    ))
                }
            } else {
                if atomicWrite(rendered.content, to: skillURL, creatingDirectory: skillDir) {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .created,
                        version: version
                    ))
                } else {
                    results.append(SkillTargetResult(
                        hostID: target.hostID,
                        displayName: target.displayName,
                        skillFilePath: skillURL.path,
                        action: .failed,
                        reason: "write_failed"
                    ))
                }
            }
        }

        let symlinkURL = defaultSymlinkURL(homeDirectoryURL: homeDirectoryURL)
        let symlinkOutcome = syncSymlink(targetCLIPath: cliPath, linkURL: symlinkURL)
        return SkillSyncReport(
            eligible: true,
            version: version,
            cliPath: cliPath,
            targets: results,
            symlinkPath: symlinkURL.path,
            symlinkState: symlinkOutcome,
            cliSymlinkConflict: symlinkOutcome == .conflict
        )
    }

    /// Read-only inspection of all detected hosts and `~/.local/bin/dorazoom`.
    public static func status(
        expectedCLIPath: String? = nil,
        version: String = DoraZoomContextInfo.version,
        homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SkillSyncReport {
        let targets = resolvedTargets(homeDirectoryURL: homeDirectoryURL, environment: environment)
        let fm = FileManager.default
        var results: [SkillTargetResult] = []
        for target in targets {
            let url = target.skillFileURL
            let skillDir = url.deletingLastPathComponent()
            if isSymlink(atPath: skillDir.path) || isSymlink(atPath: url.path) {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .skippedUserOwned, reason: isSymlink(atPath: skillDir.path) ? "user_dir_symlink" : "user_symlink"))
            } else if !fm.fileExists(atPath: url.path) {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .missing))
            } else if let existing = try? String(contentsOf: url, encoding: .utf8),
                      let parsed = parseFrontmatter(existing),
                      parsed.fields["managed_by"] == managedByValue {
                let installedVersion = parsed.fields["version"]
                let matchesExpected = (installedVersion == version) && (expectedCLIPath == nil || parsed.fields["cli_path"] == expectedCLIPath)
                results.append(SkillTargetResult(
                    hostID: target.hostID,
                    displayName: target.displayName,
                    skillFilePath: url.path,
                    action: matchesExpected ? .upToDate : .updated,
                    version: installedVersion
                ))
            } else {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .skippedUserOwned, reason: "missing_managed_marker"))
            }
        }

        let symlinkURL = defaultSymlinkURL(homeDirectoryURL: homeDirectoryURL)
        let symState = inspectSymlink(linkURL: symlinkURL, expectedTarget: expectedCLIPath)
        return SkillSyncReport(
            eligible: true,
            version: version,
            cliPath: expectedCLIPath ?? "",
            targets: results,
            symlinkPath: symlinkURL.path,
            symlinkState: symState,
            cliSymlinkConflict: symState == .conflict
        )
    }

    /// Safely removes ONLY DoraZoom-managed `SKILL.md` files, empty `dorazoom/` dirs,
    /// and DoraZoom-owned `~/.local/bin/dorazoom` symlinks.
    @discardableResult
    public static func uninstall(
        homeDirectoryURL: URL = DoraZoomContextInfo.effectiveHomeDirectoryURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SkillSyncReport {
        let targets = resolvedTargets(homeDirectoryURL: homeDirectoryURL, environment: environment)
        let fm = FileManager.default
        var results: [SkillTargetResult] = []

        for target in targets {
            let url = target.skillFileURL
            let skillDir = url.deletingLastPathComponent()

            if isSymlink(atPath: skillDir.path) || isSymlink(atPath: url.path) {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .skippedUserOwned, reason: isSymlink(atPath: skillDir.path) ? "user_dir_symlink" : "user_symlink"))
                continue
            }
            guard fm.fileExists(atPath: url.path) else {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .missing))
                continue
            }
            guard let existing = try? String(contentsOf: url, encoding: .utf8),
                  let parsed = parseFrontmatter(existing),
                  parsed.fields["managed_by"] == managedByValue else {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .skippedUserOwned, reason: "missing_managed_marker"))
                continue
            }
            do {
                try fm.removeItem(at: url)
                if let entries = try? fm.contentsOfDirectory(atPath: skillDir.path), entries.isEmpty {
                    try? fm.removeItem(at: skillDir)
                }
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .removed, version: parsed.fields["version"]))
            } catch {
                results.append(SkillTargetResult(hostID: target.hostID, displayName: target.displayName, skillFilePath: url.path, action: .failed, reason: "remove_failed"))
            }
        }

        let symlinkURL = defaultSymlinkURL(homeDirectoryURL: homeDirectoryURL)
        let symState = uninstallSymlink(linkURL: symlinkURL)
        return SkillSyncReport(
            eligible: true,
            version: DoraZoomContextInfo.version,
            cliPath: "",
            targets: results,
            symlinkPath: symlinkURL.path,
            symlinkState: symState,
            cliSymlinkConflict: symState == .conflict
        )
    }

    public static func isDoraZoomHelperTarget(_ destination: String) -> Bool {
        let normalized = destination.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count >= 4 else { return false }
        let tail = components.suffix(4)
        let appComponent = tail[tail.startIndex]
        let contentsComponent = tail[tail.index(after: tail.startIndex)]
        let helpersComponent = tail[tail.index(tail.startIndex, offsetBy: 2)]
        let binaryComponent = tail[tail.index(tail.startIndex, offsetBy: 3)]
        return appComponent.hasPrefix("DoraZoom")
            && appComponent.hasSuffix(".app")
            && contentsComponent == "Contents"
            && helpersComponent == "Helpers"
            && binaryComponent == "dorazoom"
    }

    // MARK: - Private Helpers

    private struct ResolvedTarget {
        let hostID: String
        let displayName: String
        let skillFileURL: URL
    }

    private static func resolvedTargets(
        homeDirectoryURL: URL,
        environment: [String: String]
    ) -> [ResolvedTarget] {
        let fm = FileManager.default
        var results: [ResolvedTarget] = []
        var seenPaths: Set<String> = []

        for host in knownHosts {
            let anchor = homeDirectoryURL.appendingPathComponent(host.anchorRelativePath, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: anchor.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            let fileURL = homeDirectoryURL
                .appendingPathComponent(host.skillsRootRelativePath, isDirectory: true)
                .appendingPathComponent("dorazoom", isDirectory: true)
                .appendingPathComponent("SKILL.md")
            let stdPath = fileURL.standardizedFileURL.path
            if seenPaths.insert(stdPath).inserted {
                results.append(ResolvedTarget(hostID: host.id, displayName: host.displayName, skillFileURL: fileURL))
            }
        }

        if let customRaw = environment["DORAZOOM_SKILL_DIRS"], !customRaw.isEmpty {
            for (idx, part) in customRaw.split(separator: ":").enumerated() {
                let dirPath = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !dirPath.isEmpty else { continue }
                let fileURL = URL(fileURLWithPath: dirPath, isDirectory: true)
                    .appendingPathComponent("dorazoom", isDirectory: true)
                    .appendingPathComponent("SKILL.md")
                let stdPath = fileURL.standardizedFileURL.path
                if seenPaths.insert(stdPath).inserted {
                    results.append(ResolvedTarget(
                        hostID: "custom-\(idx + 1)",
                        displayName: URL(fileURLWithPath: dirPath).lastPathComponent,
                        skillFileURL: fileURL
                    ))
                }
            }
        }

        return results
    }

    private static func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func pathExistsIgnoringBrokenSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func readSymlinkTarget(atPath path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    private static func atomicWrite(_ content: String, to destination: URL, creatingDirectory dir: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let tmpURL = dir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        let data = Data(content.utf8)
        do {
            try data.write(to: tmpURL, options: [])
            let ok = tmpURL.path.withCString { src in
                destination.path.withCString { dst in
                    Darwin.rename(src, dst) == 0
                }
            }
            if !ok {
                try? fm.removeItem(at: tmpURL)
                return false
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: destination.path)
            return true
        } catch {
            try? fm.removeItem(at: tmpURL)
            return false
        }
    }

    private static func syncSymlink(targetCLIPath: String, linkURL: URL) -> SkillSymlinkState {
        let linkPath = linkURL.path
        let binDir = linkURL.deletingLastPathComponent()

        if pathExistsIgnoringBrokenSymlink(linkPath) {
            guard isSymlink(atPath: linkPath),
                  let currentTarget = readSymlinkTarget(atPath: linkPath),
                  isDoraZoomHelperTarget(currentTarget) else {
                return .conflict
            }
            if currentTarget == targetCLIPath {
                return .upToDate
            }
        }

        do {
            try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        } catch {
            return .failed
        }

        let tmpLink = binDir.appendingPathComponent(".tmp-dorazoom-\(UUID().uuidString)")
        let linked = targetCLIPath.withCString { target in
            tmpLink.path.withCString { tmp in
                Darwin.symlink(target, tmp) == 0
            }
        }
        guard linked else { return .failed }

        let renamed = tmpLink.path.withCString { src in
            linkPath.withCString { dst in
                Darwin.rename(src, dst) == 0
            }
        }
        if !renamed {
            try? FileManager.default.removeItem(at: tmpLink)
            return .failed
        }
        return .linked
    }

    private static func inspectSymlink(linkURL: URL, expectedTarget: String?) -> SkillSymlinkState {
        let linkPath = linkURL.path
        guard pathExistsIgnoringBrokenSymlink(linkPath) else { return .missing }
        guard isSymlink(atPath: linkPath),
              let currentTarget = readSymlinkTarget(atPath: linkPath),
              isDoraZoomHelperTarget(currentTarget) else {
            return .conflict
        }
        if let expectedTarget, currentTarget != expectedTarget {
            return .linked
        }
        return .upToDate
    }

    private static func uninstallSymlink(linkURL: URL) -> SkillSymlinkState {
        let linkPath = linkURL.path
        guard pathExistsIgnoringBrokenSymlink(linkPath) else { return .missing }
        guard isSymlink(atPath: linkPath),
              let currentTarget = readSymlinkTarget(atPath: linkPath),
              isDoraZoomHelperTarget(currentTarget) else {
            return .conflict
        }
        do {
            try FileManager.default.removeItem(at: linkURL)
            return .removed
        } catch {
            return .failed
        }
    }

    private static func escapeShellDoubleQuotedIfNeeded(_ path: String) -> String {
        let needsQuote = path.contains(where: { $0.isWhitespace || "\"'$`\\(){}*?[];&|<>".contains($0) })
        guard needsQuote else { return path }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
#endif
