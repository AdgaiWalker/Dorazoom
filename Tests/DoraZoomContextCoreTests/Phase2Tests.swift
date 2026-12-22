import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import DoraZoomContextCore

final class Phase2Tests: XCTestCase {
    private func makeTempDir(prefix: String = "dz-p2") -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeExecutableHelper(in bundleURL: URL) throws -> URL {
        let helper = SkillSelfRegistrar.helperURL(forBundleURL: bundleURL)
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho 1.5.0\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: helper.path)
        return helper
    }

    // MARK: - AC-08 / AC-09 / AC-10 / AC-11 / AC-12 / AC-13 / AC-15 / AC-16

    func testHostProbingGeminiDedupIdempotencyUpgradeAndUninstall() throws {
        let home = makeTempDir(prefix: "dz-home")
        let fm = FileManager.default
        // Pre-create ONLY .claude, .codex, .agents, .gemini/config, .dsh (NO .gemini/skills, .cursor, .windsurf, .config/opencode)
        for rel in [".claude", ".codex", ".agents", ".gemini/config", ".dsh"] {
            try fm.createDirectory(at: home.appendingPathComponent(rel), withIntermediateDirectories: true)
        }
        let cliPath = "/Applications/DoraZoom.app/Contents/Helpers/dorazoom"

        // AC-08 & AC-09: First sync (including DeepSeek Harness ~/.dsh/skills)
        let r1 = SkillSelfRegistrar.sync(cliPath: cliPath, version: "1.4.1", homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(r1.syncedCount, 5)
        for rel in [
            ".claude/skills/dorazoom/SKILL.md",
            ".codex/skills/dorazoom/SKILL.md",
            ".agents/skills/dorazoom/SKILL.md",
            ".gemini/config/skills/dorazoom/SKILL.md",
            ".dsh/skills/dorazoom/SKILL.md"
        ] {
            XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent(rel).path), "Missing \(rel)")
        }
        for absent in [".gemini/skills", ".cursor", ".windsurf", ".config/opencode"] {
            XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(absent).path), "Must not create \(absent)")
        }

        // AC-10: Idempotent zero-write (same inode & mtime)
        let target = home.appendingPathComponent(".claude/skills/dorazoom/SKILL.md")
        var st1 = stat()
        XCTAssertEqual(stat(target.path, &st1), 0)
        Thread.sleep(forTimeInterval: 1.05)
        let r2 = SkillSelfRegistrar.sync(cliPath: cliPath, version: "1.4.1", homeDirectoryURL: home, environment: [:])
        XCTAssertTrue(r2.targets.allSatisfy { $0.action == .upToDate })
        var st2 = stat()
        XCTAssertEqual(stat(target.path, &st2), 0)
        XCTAssertEqual(st1.st_ino, st2.st_ino)
        XCTAssertEqual(st1.st_mtimespec.tv_sec, st2.st_mtimespec.tv_sec)

        // AC-11: Version upgrade atomic overwrite with zero .tmp-* leftovers
        let old = SkillSelfRegistrar.renderShellMarkdown(version: "1.4.0", cliPath: cliPath).content
        try old.write(to: target, atomically: true, encoding: .utf8)
        let r3 = SkillSelfRegistrar.sync(cliPath: cliPath, version: "1.5.0", homeDirectoryURL: home, environment: [:])
        let claudeRes = try XCTUnwrap(r3.targets.first { $0.hostID == "claude" })
        XCTAssertEqual(claudeRes.action, .updated)
        let dirContents = try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        XCTAssertFalse(dirContents.contains { $0.hasPrefix(".tmp-") })

        // AC-15: Uninstall removes managed files & empty dorazoom/ dirs, leaves unrelated files intact
        let unrelated = home.appendingPathComponent(".claude/skills/other-skill/SKILL.md")
        try fm.createDirectory(at: unrelated.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "keep me".write(to: unrelated, atomically: true, encoding: .utf8)

        let un = SkillSelfRegistrar.uninstall(homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(un.targets.filter { $0.action == .removed }.count, 5)
        XCTAssertFalse(fm.fileExists(atPath: target.deletingLastPathComponent().path))
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(".dsh/skills/dorazoom").path))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
        XCTAssertEqual(un.symlinkState, .removed)
    }

    func testUserOwnedFilesAndSymlinksNeverOverwrittenOrDeleted() throws {
        let home = makeTempDir(prefix: "dz-red")
        let fm = FileManager.default
        let claudeSkill = home.appendingPathComponent(".claude/skills/dorazoom/SKILL.md")
        let codexSkill = home.appendingPathComponent(".codex/skills/dorazoom/SKILL.md")
        let customTarget = home.appendingPathComponent("my-custom-skill.md")
        try fm.createDirectory(at: claudeSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: codexSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# User Custom\nDo not touch.\n".write(to: claudeSkill, atomically: true, encoding: .utf8)
        try "# Linked Custom\n".write(to: customTarget, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: codexSkill, withDestinationURL: customTarget)

        let r = SkillSelfRegistrar.sync(cliPath: "/Applications/DoraZoom.app/Contents/Helpers/dorazoom", homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(r.targets.first { $0.hostID == "claude" }?.action, .skippedUserOwned)
        XCTAssertEqual(r.targets.first { $0.hostID == "codex" }?.action, .skippedUserOwned)

        _ = SkillSelfRegistrar.uninstall(homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(try String(contentsOf: claudeSkill, encoding: .utf8), "# User Custom\nDo not touch.\n")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: codexSkill.path), customTarget.path)

        // Parent skills/dorazoom directory symlink must also be skipped across sync/status/uninstall
        let cursorDir = home.appendingPathComponent(".cursor/skills/dorazoom", isDirectory: true)
        let userSkillFolder = home.appendingPathComponent("my-dorazoom-folder", isDirectory: true)
        try fm.createDirectory(at: cursorDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: userSkillFolder, withIntermediateDirectories: true)
        try "keep dir".write(to: userSkillFolder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: cursorDir, withDestinationURL: userSkillFolder)

        let rSync = SkillSelfRegistrar.sync(cliPath: "/Applications/DoraZoom.app/Contents/Helpers/dorazoom", homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(rSync.targets.first { $0.hostID == "cursor" }?.action, .skippedUserOwned)
        let rStatus = SkillSelfRegistrar.status(homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(rStatus.targets.first { $0.hostID == "cursor" }?.action, .skippedUserOwned)
        let rUninstall = SkillSelfRegistrar.uninstall(homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(rUninstall.targets.first { $0.hostID == "cursor" }?.action, .skippedUserOwned)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: cursorDir.path), userSkillFolder.path)
    }

    func testHelperTargetOwnershipAndBundleVersionResolution() throws {
        XCTAssertTrue(SkillSelfRegistrar.isDoraZoomHelperTarget("/Applications/DoraZoom.app/Contents/Helpers/dorazoom"))
        XCTAssertTrue(SkillSelfRegistrar.isDoraZoomHelperTarget("/Users/u/Applications/DoraZoom Dev.app/Contents/Helpers/dorazoom"))
        XCTAssertFalse(SkillSelfRegistrar.isDoraZoomHelperTarget("/Applications/OtherApp.app/Contents/Helpers/dorazoom"))
        XCTAssertFalse(SkillSelfRegistrar.isDoraZoomHelperTarget("/Applications/FakeDoraZoom.app/Contents/Helpers/dorazoom"))
        XCTAssertFalse(SkillSelfRegistrar.isDoraZoomHelperTarget("/Users/u/DoraZoom/OtherApp.app/Contents/Helpers/dorazoom"))
        XCTAssertFalse(SkillSelfRegistrar.isDoraZoomHelperTarget("/usr/local/bin/dorazoom"))

        let tmp = makeTempDir(prefix: "dz-ver")
        let fakeApp = tmp.appendingPathComponent("DoraZoom.app/Contents", isDirectory: true)
        let helper = fakeApp.appendingPathComponent("Helpers/dorazoom")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>9.8.7</string></dict></plist>
        """
        try plist.write(to: fakeApp.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        let symDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        let sym = symDir.appendingPathComponent("dorazoom")
        try FileManager.default.createSymbolicLink(at: sym, withDestinationURL: helper)
        XCTAssertEqual(DoraZoomContextInfo.resolveVersion(executablePath: sym.path), "9.8.7")
    }

    func testCLISymlinkUpdateAndConflictProtection() throws {
        let home = makeTempDir(prefix: "dz-sym")
        let fm = FileManager.default
        let linkURL = SkillSelfRegistrar.defaultSymlinkURL(homeDirectoryURL: home)
        let cli1 = "/Applications/DoraZoom.app/Contents/Helpers/dorazoom"
        let cli2 = "\(home.path)/Applications/DoraZoom.app/Contents/Helpers/dorazoom"

        // 1. Missing -> linked
        let r1 = SkillSelfRegistrar.sync(cliPath: cli1, homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(r1.symlinkState, .linked)
        XCTAssertFalse(r1.cliSymlinkConflict)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: linkURL.path), cli1)

        // 2. Old DoraZoom symlink -> atomically updated
        let r2 = SkillSelfRegistrar.sync(cliPath: cli2, homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(r2.symlinkState, .linked)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: linkURL.path), cli2)

        // 3. Regular user script -> conflict, never overwritten
        try fm.removeItem(at: linkURL)
        try "#!/bin/sh\necho user-script\n".write(to: linkURL, atomically: true, encoding: .utf8)
        let r3 = SkillSelfRegistrar.sync(cliPath: cli1, homeDirectoryURL: home, environment: [:])
        XCTAssertEqual(r3.symlinkState, .conflict)
        XCTAssertTrue(r3.cliSymlinkConflict)
        XCTAssertTrue(try String(contentsOf: linkURL, encoding: .utf8).contains("user-script"))
    }

    func testAllEligibilityGuardsAndCustomSkillDirs() throws {
        let home = makeTempDir(prefix: "dz-guards")
        let fm = FileManager.default
        let stableApp = home.appendingPathComponent("Applications/DoraZoom.app")
        _ = try makeExecutableHelper(in: stableApp)

        let blockedPaths = [
            "/Volumes/DoraZoom/DoraZoom.app",
            "/private/var/folders/xx/AppTranslocation/abc/DoraZoom.app",
            home.appendingPathComponent("Downloads/DoraZoom.app").path,
            home.appendingPathComponent("Desktop/DoraZoom.app").path,
            "/tmp/repo/.build/DoraZoom Dev.app",
            "/tmp/DerivedData/DoraZoom.app"
        ]
        for p in blockedPaths {
            let reason = SkillSelfRegistrar.eligibilitySkipReason(
                autoRegisterEnabled: true,
                isSilentTestMode: false,
                bundleURL: URL(fileURLWithPath: p),
                bundleIdentifier: "com.duola.dorazoom",
                homeDirectoryURL: home,
                environment: [:]
            )
            XCTAssertNotNil(reason, "Path must be blocked: \(p)")
        }

        // Dev bundle ID blocked unless overridden
        XCTAssertEqual(
            SkillSelfRegistrar.eligibilitySkipReason(
                autoRegisterEnabled: true,
                isSilentTestMode: false,
                bundleURL: stableApp,
                bundleIdentifier: SkillSelfRegistrar.devBundleIdentifier,
                homeDirectoryURL: home,
                environment: [:]
            ),
            "dev_bundle_identifier"
        )
        XCTAssertNil(
            SkillSelfRegistrar.eligibilitySkipReason(
                autoRegisterEnabled: true,
                isSilentTestMode: false,
                bundleURL: stableApp,
                bundleIdentifier: SkillSelfRegistrar.devBundleIdentifier,
                homeDirectoryURL: home,
                environment: ["DORAZOOM_ALLOW_DEV_SKILL_SYNC": "1"]
            )
        )

        // AC-16: DORAZOOM_SKILL_DIRS
        let a = home.appendingPathComponent("customA")
        let b = home.appendingPathComponent("customB")
        let env = ["DORAZOOM_SKILL_DIRS": "\(a.path):\(b.path)"]
        let synced = SkillSelfRegistrar.sync(cliPath: "/Applications/DoraZoom.app/Contents/Helpers/dorazoom", homeDirectoryURL: home, environment: env)
        XCTAssertEqual(synced.syncedCount, 2)
        XCTAssertTrue(fm.fileExists(atPath: a.appendingPathComponent("dorazoom/SKILL.md").path))
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("dorazoom/SKILL.md").path))
        _ = SkillSelfRegistrar.uninstall(homeDirectoryURL: home, environment: env)
        XCTAssertFalse(fm.fileExists(atPath: a.appendingPathComponent("dorazoom/SKILL.md").path))
        XCTAssertFalse(fm.fileExists(atPath: b.appendingPathComponent("dorazoom/SKILL.md").path))
    }

    // MARK: - AC-17 / AC-19 / AC-20

    func testThinShellFrontmatterHashAndGuideBudgets() throws {
        let rendered = SkillSelfRegistrar.renderShellMarkdown(
            version: "1.4.1",
            cliPath: "/Applications/DoraZoom.app/Contents/Helpers/dorazoom"
        )
        XCTAssertLessThanOrEqual(Data(rendered.content.utf8).count, SkillSelfRegistrar.maxShellBytes)
        let parsed = try XCTUnwrap(SkillSelfRegistrar.parseFrontmatter(rendered.content))
        XCTAssertEqual(parsed.fields["name"], "dorazoom")
        XCTAssertEqual(parsed.fields["managed_by"], "dorazoom")
        XCTAssertEqual(parsed.fields["schema"], "dorazoom-skill-shell/v1")
        XCTAssertEqual(parsed.fields["version"], "1.4.1")
        XCTAssertEqual(parsed.fields["content_sha256"], rendered.bodySHA256)
        XCTAssertEqual(SkillSelfRegistrar.sha256Hex(of: parsed.body), rendered.bodySHA256)
        XCTAssertTrue(rendered.content.contains("看我刚才截的图"))
        XCTAssertTrue(rendered.content.contains("Do NOT trigger"))
        XCTAssertFalse(rendered.content.localizedCaseInsensitiveContains("mcp"))

        // AC-20: Live status never leaks raw text; single-screen guide stays <= maxGuideChars and omits MCP/captures
        let ctxDir = makeTempDir(prefix: "dz-ctx")
        let handoffDir = makeTempDir(prefix: "dz-ho")
        let canary = "UNIQUE_PRIVATE_CANARY_TOKEN_987654"
        PersonalContextStore.append(
            tStart: Date(),
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal", windowTitle: canary),
            intent: "circle_highlight",
            focus: DeicticFocusResult(emphasizedText: [canary], typedNotes: [], callouts: [], gestureKinds: ["ellipse"], surroundingText: canary),
            directoryURL: ctxDir
        )

        let emptyGuide = SkillGuideRenderer.render(handoffDir: handoffDir, contextDir: ctxDir)
        XCTAssertTrue(emptyGuide.contains("Latest handoff: empty"))
        XCTAssertTrue(emptyGuide.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(SkillGuideRenderer.sentinelLine))
        XCTAssertFalse(emptyGuide.contains(canary), "Guide must never leak private text")
        XCTAssertLessThanOrEqual(emptyGuide.count, SkillGuideRenderer.maxGuideChars)
        XCTAssertTrue(emptyGuide.contains("1 events"))
        XCTAssertFalse(emptyGuide.contains("dorazoom mcp"))
        XCTAssertFalse(emptyGuide.contains("47831"))
        XCTAssertFalse(emptyGuide.contains("dorazoom captures"))

        // When a handoff PNG exists, guide inlines its absolute path while still never leaking private text
        let pngHeader = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x03, 0x22, 0x00, 0x00, 0x02, 0x1E
        ])
        let written = try XCTUnwrap(MCPHandoffStore.write(
            pngData: pngHeader,
            width: 802,
            height: 542,
            source: "macos",
            directoryURL: handoffDir,
            id: "guidecap01"
        ))
        let guide = SkillGuideRenderer.render(handoffDir: handoffDir, contextDir: ctxDir)
        XCTAssertTrue(guide.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(SkillGuideRenderer.sentinelLine))
        XCTAssertTrue(guide.contains("`\(written.imageURL.path)`"))
        XCTAssertTrue(guide.contains("802x542"))
        XCTAssertFalse(guide.contains(canary), "Guide must never leak private text")
        XCTAssertLessThanOrEqual(guide.count, SkillGuideRenderer.maxGuideChars)
        XCTAssertFalse(guide.contains("dorazoom mcp"))
        XCTAssertFalse(guide.contains("47831"))
        XCTAssertFalse(guide.contains("dorazoom captures"))
    }

    func testTimelineArtifactLiveAbsolutePathExpiredDegradationAndTraversalBlock() throws {
        let handoffDir = makeTempDir(prefix: "dz-ho-art")
        let ctxDir = makeTempDir(prefix: "dz-ctx-art")
        try FileManager.default.createDirectory(at: handoffDir, withIntermediateDirectories: true)
        let liveFile = handoffDir.appendingPathComponent("20261222-live.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: liveFile)

        let eLive = PersonalContextEvent(
            schema: "personal-context/v1", id: "e_live",
            tStart: "2026-12-22T10:00:00.000Z", tEnd: "2026-12-22T10:00:01.000Z",
            modality: "visual_focus", producer: "dorazoom.macos",
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal"),
            intent: "snip.copy",
            focus: DeicticFocusResult(emphasizedText: [], typedNotes: [], callouts: [], gestureKinds: ["snip_region"], surroundingText: "live snip"),
            artifactRef: "20261222-live.png"
        )
        let eExpired = PersonalContextEvent(
            schema: "personal-context/v1", id: "e_exp",
            tStart: "2026-12-22T10:01:00.000Z", tEnd: "2026-12-22T10:01:01.000Z",
            modality: "visual_focus", producer: "dorazoom.macos",
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal"),
            intent: "snip.copy",
            focus: DeicticFocusResult(emphasizedText: [], typedNotes: [], callouts: [], gestureKinds: ["snip_region"], surroundingText: "older snip"),
            artifactRef: "20261210-evicted.png"
        )
        let eTraversal = PersonalContextEvent(
            schema: "personal-context/v1", id: "e_trav",
            tStart: "2026-12-22T10:02:00.000Z", tEnd: "2026-12-22T10:02:01.000Z",
            modality: "visual_focus", producer: "ext.py",
            scene: PersonalContextScene(appID: "com.apple.Terminal", appName: "Terminal"),
            intent: "snip.copy",
            focus: .empty,
            artifactRef: "/etc/hosts"
        )

        let analysis = TimelineAnalyzer.analyze(events: [eLive, eExpired, eTraversal], handoffDir: handoffDir)
        XCTAssertEqual(analysis.artifactStatesByEventID["e_live"]?.exists, true)
        XCTAssertEqual(analysis.artifactStatesByEventID["e_live"]?.path, liveFile.standardizedFileURL.path)
        XCTAssertEqual(analysis.artifactStatesByEventID["e_exp"]?.exists, false)
        XCTAssertNil(analysis.artifactStatesByEventID["e_exp"]?.path)
        XCTAssertEqual(analysis.artifactStatesByEventID["e_trav"]?.exists, false)
        XCTAssertNil(analysis.artifactStatesByEventID["e_trav"]?.path)

        let md = TimelineAnalyzer.formatMarkdown(events: [eLive, eExpired, eTraversal], contextDir: ctxDir, handoffDir: handoffDir)
        XCTAssertTrue(md.contains("- **Artifact**: `\(liveFile.standardizedFileURL.path)`"))
        XCTAssertTrue(md.contains("- **Artifact**: `20261210-evicted.png` (expired — pruned from 20-capture ring buffer; rely on text focus above)"))
        XCTAssertTrue(md.contains("- **Artifact**: `/etc/hosts` (expired"))
    }

    // MARK: - AC-23 Timeline Clustering, Cross-Modal Alignment & Dedup

    func testTimelineAnalyzerClustersEpisodesAlignsSpeechAndDedupsSnip() {
        let base = Date(timeIntervalSince1970: 1_765_724_000)
        func iso(_ offsetSec: TimeInterval) -> String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: base.addingTimeInterval(offsetSec))
        }

        let e1 = PersonalContextEvent(
            schema: "personal-context/v1", id: "e1", tStart: iso(0), tEnd: iso(1),
            modality: "visual_focus", producer: "dorazoom.macos",
            scene: PersonalContextScene(appID: "com.todesktop.cursor", appName: "Cursor"),
            intent: "circle_highlight",
            focus: DeicticFocusResult(emphasizedText: ["AuthService"], typedNotes: [], callouts: [], gestureKinds: ["ellipse"], surroundingText: "line")
        )
        let e2 = PersonalContextEvent(
            schema: "personal-context/v1", id: "e2", tStart: iso(8), tEnd: iso(9),
            modality: "speech", producer: "voice.local",
            scene: PersonalContextScene(appID: "com.todesktop.cursor", appName: "Cursor"),
            intent: "voice.note",
            focus: DeicticFocusResult(emphasizedText: [], typedNotes: ["check token refresh"], callouts: [], gestureKinds: [], surroundingText: "")
        )
        // Episode 2 (>5 min later), legacy plain snip with redundant emphasized_text
        let e3 = PersonalContextEvent(
            schema: "personal-context/v1", id: "e3", tStart: iso(600), tEnd: iso(601),
            modality: "visual_focus", producer: "dorazoom.macos",
            scene: PersonalContextScene(appID: "com.apple.Safari", appName: "Safari"),
            intent: "snip.copy",
            focus: DeicticFocusResult(emphasizedText: ["DUP_EMPH"], typedNotes: [], callouts: [], gestureKinds: ["snip_region"], surroundingText: "docs page")
        )

        let analysis = TimelineAnalyzer.analyze(events: [e1, e2, e3], episodeGapMinutes: 5, alignWindowSeconds: 15)
        XCTAssertEqual(analysis.episodes.count, 2)
        XCTAssertEqual(analysis.alignmentsByEventID["e1"]?.first?.eventID, "e2")
        XCTAssertEqual(analysis.alignmentsByEventID["e2"]?.first?.eventID, "e1")

        let md = TimelineAnalyzer.formatMarkdown(events: [e1, e2, e3], contextDir: URL(fileURLWithPath: "/tmp/ctx"))
        XCTAssertTrue(md.contains("### Episode 1"))
        XCTAssertTrue(md.contains("### Episode 2"))
        XCTAssertTrue(md.contains("Aligned speech"))
        XCTAssertFalse(md.contains("DUP_EMPH"))

        let stats = TimelineAnalyzer.formatStats(directoryURL: makeTempDir(prefix: "dz-empty"))
        XCTAssertTrue(stats.contains("Personal Context Kernel Stats"))
        XCTAssertTrue(stats.contains("Episodes (5m)"))
    }

    // MARK: - AC-25: 50 Red-Team Secrets Covering All 13 Pattern Rules (6 Categories) + Read-Time Zero-Oracle

    func testRedTeam50SecretsZeroLeakage() throws {
        var secrets: [String] = []
        // 1. PEM private keys (4)
        secrets.append("-----BEGIN PRIVATE KEY-----")
        secrets.append("-----BEGIN RSA PRIVATE KEY-----")
        secrets.append("-----BEGIN OPENSSH PRIVATE KEY-----")
        secrets.append("-----BEGIN EC PRIVATE KEY-----")
        // 2. JWT tokens (4)
        for i in 0..<4 { secrets.append("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2Vy\(i)MDAwIn0.signature\(i)ABCDEFGHIJ") }
        // 3. Anthropic API keys (4)
        for i in 0..<4 { secrets.append("sk-ant-api03-RedTeam\(i)AbCdEfGhIjKlMnOp") }
        // 4. OpenAI / Stripe keys (4)
        for i in 0..<4 { secrets.append("sk-proj-RedTeamKey\(i)AbCdEfGhIjKlMnOpQrSt") }
        // 5. GitHub PATs (4)
        for i in 0..<4 { secrets.append("ghp_RedTeamGitHubToken\(i)1234567890abcd") }
        // 6. AWS Access Key IDs (4)
        for i in 0..<4 { secrets.append("AKIAIOSFODNN7REDTM0\(i)") }
        // 7. Google API keys (4)
        for i in 0..<4 { secrets.append("AIzaSyARedTeamGoogleKey1234567890abcd0\(i)") }
        // 8. Slack tokens (4)
        for i in 0..<4 { secrets.append("xoxb-123456789\(i)-9876543210-redteamABC") }
        // 9. Bearer tokens (4)
        for i in 0..<4 { secrets.append("Bearer tok_redteam_bearer_\(i)987654321") }
        // 10. Credential assignments (4)
        secrets.append("password=SuperSecretPass01")
        secrets.append("api_key=my_custom_key_02")
        secrets.append("client_secret: \"my_client_sec_03\"")
        secrets.append("access_token=tok_assign_04")
        // 11. Emails (4)
        for i in 0..<4 { secrets.append("redteam.user\(i)@example.org") }
        // 12. International / North American phones (3)
        secrets.append("+1 (415) 555-0191")
        secrets.append("415-555-0192")
        secrets.append("+44 207-555-0193")
        // 13. Mainland CN mobile phones (3)
        for i in 0..<3 { secrets.append("+86 1380013800\(i)") }
        XCTAssertEqual(secrets.count, 50)

        var leaked = 0
        for secret in secrets {
            let res = SecretTextRedactor.redactText("prefix \(secret) suffix")
            if res.redacted.contains(secret) || res.count == 0 {
                leaked += 1
            }
        }
        XCTAssertEqual(leaked, 0, "Red-team secret leakage must be 0/50")

        // Verify read-time defensive redaction + Zero-Oracle guard on raw Path A unredacted JSONL
        let ctxDir = makeTempDir(prefix: "dz-oracle")
        try FileManager.default.createDirectory(at: ctxDir, withIntermediateDirectories: true)
        let eventsURL = PersonalContextStore.eventsFileURL(in: ctxDir)
        let rawSecret = "sk-proj-RawExternalPathASecret9988776655"
        let sparsePathALine = """
        {"t_start":"2026-12-22T10:00:00.000Z","modality":"speech","producer":"ext.py","scene":{"app_id":"com.apple.Terminal","app_name":"Terminal"},"focus":{"emphasized_text":["key \(rawSecret)"],"surrounding_text":"password=ExternalRawPass99"}}
        """ + "\n"
        try sparsePathALine.write(to: eventsURL, atomically: true, encoding: .utf8)

        // Zero-Oracle: probing the secret MUST yield 0 events
        let oracleHits = TimelineAnalyzer.readFilteredEvents(
            directoryURL: ctxDir,
            options: TimelineQueryOptions(sinceHours: nil, query: rawSecret)
        )
        XCTAssertTrue(oracleHits.isEmpty, "Zero-oracle guard failed in TimelineAnalyzer")

        // Sparse Path A line MUST parse AND be defensively redacted on read (including for --json!)
        let loaded = TimelineAnalyzer.readFilteredEvents(
            directoryURL: ctxDir,
            options: TimelineQueryOptions(sinceHours: nil, appID: "terminal")
        )
        XCTAssertEqual(loaded.count, 1)
        let encodedJSON = String(data: try JSONEncoder().encode(loaded), encoding: .utf8) ?? ""
        XCTAssertFalse(encodedJSON.contains(rawSecret))
        XCTAssertFalse(encodedJSON.contains("ExternalRawPass99"))
        XCTAssertTrue(encodedJSON.contains("[REDACTED:apiKey]"))
        XCTAssertTrue(encodedJSON.contains("[REDACTED:credentialAssignment]"))

        // Empty markdown MUST end with trailing newline and preserve MCP message phrasing
        let emptyMD = TimelineAnalyzer.formatMarkdown(events: [], contextDir: ctxDir)
        XCTAssertTrue(emptyMD.hasSuffix("\n"))
        XCTAssertTrue(emptyMD.contains("No personal context timeline events"))
    }
}
