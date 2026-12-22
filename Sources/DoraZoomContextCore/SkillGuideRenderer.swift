import Foundation

public enum SkillGuideTopic: String, CaseIterable, Sendable {
    case core
    case protocolSpec = "protocol"
    case mcp
    case doctor
}

/// Progressive-disclosure live guide renderer for `dorazoom skill [topic]`.
/// Strictly emits only metadata counts — never private event or screenshot contents.
public enum SkillGuideRenderer {
    public static let sentinelLine = "[dorazoom:skill] end of guide"
    public static let maxCoreChars = 4800

    public static func render(
        topic: SkillGuideTopic = .core,
        cliPath: String = "/Applications/DoraZoom.app/Contents/Helpers/dorazoom",
        version: String = DoraZoomContextInfo.version,
        handoffDir: URL? = nil,
        contextDir: URL? = nil
    ) -> String {
        let latest = MCPHandoffStore.latest(directoryURL: handoffDir)
        let stats = PersonalContextStore.stats(directoryURL: contextDir)
        let handoffStatus = latest.map { "present (id=\($0.metadata.id), at=\($0.metadata.createdAt))" } ?? "empty"

        let statusBlock = [
            "## Live Status",
            "- Version: `\(version)`",
            "- CLI: `\(cliPath)`",
            "- Latest handoff: \(handoffStatus)",
            "- Timeline store: \(stats.eventCount) events, \(stats.redactedCount) redacted, \(stats.agentReadCount) reads"
        ].joined(separator: "\n")

        let body: String
        switch topic {
        case .core:
            body = [
                "# DoraZoom Agent Guide",
                "",
                statusBlock,
                "",
                "## Commands",
                "- `dorazoom latest [--json]` — Latest annotated capture metadata, absolute PNG path, and redacted focus.",
                "- `dorazoom timeline [--minutes 60] [--limit 20] [--app <bundle_id>] [--modality all|visual_focus|speech] [--raw-events] [--json]` — Episode-clustered timeline with cross-modal alignment.",
                "- `dorazoom captures list [--limit 20] [--json]` — Recent handoff index.",
                "- `dorazoom captures get <id> [--json]` — Specific capture metadata and PNG path.",
                "- `dorazoom captures clear [--yes]` — Clear local handoff spool.",
                "- `dorazoom doctor [--json]` — Verify permissions, symlink, and AI skill registration.",
                "- Topics: `dorazoom skill protocol` · `dorazoom skill mcp` · `dorazoom skill doctor`",
                "",
                "## Reading Annotated Images",
                "Run `dorazoom latest --json`, then open the returned `image_path` with your file/image reading tool to inspect circles, arrows, callouts, and blur/redaction masks visually.",
                "",
                "## Privacy Boundaries",
                "- Blur/redaction masks are physically burned into PNGs and secret tokens are redacted (`[REDACTED:*]`) before storage.",
                "- Never attempt to infer, reconstruct, or guess redacted values or read password-manager data.",
                "- Every read of `latest`, `timeline`, or `captures get/clear` is logged to `audit.jsonl` (`0600`)."
            ].joined(separator: "\n")

        case .protocolSpec:
            body = [
                "# DoraZoom Protocol Specification (`personal-context/v1`)",
                "",
                statusBlock,
                "",
                "## Files & Permissions",
                "- `~/.personal-context/` (`0700`): `events.jsonl` (`0600`), `audit.jsonl` (`0600`).",
                "- `~/.dorazoom/handoff/` (`0700`): PNG + JSON pairs + `latest.json` (`0600`), rolling cap 20.",
                "",
                "## Event Schema (`personal-context/v1`)",
                "Fields: `schema`, `id`, `t_start`, `t_end`, `modality`, `producer`, `scene { app_id, app_name, window_title }`, `intent`, `focus { emphasized_text, typed_notes, callouts, gesture_kinds, surrounding_text }`, `habit`, `redacted_count`, `artifact_ref`.",
                "",
                "## Concurrency & Loopback Ingest",
                "- Writers append one UTF-8 JSON line `<= 3800` bytes (`< PIPE_BUF`) via single POSIX `O_APPEND` write.",
                "- Local HTTP ingest (when running MCP): `http://127.0.0.1:47831` (`GET /health`, `POST /handoff`, `POST /context/events`).",
                "- Strict Origin allowlist: empty Origin, `chrome-extension://`, `moz-extension://`, `safari-web-extension://`."
            ].joined(separator: "\n")

        case .mcp:
            body = [
                "# DoraZoom MCP Integration",
                "",
                statusBlock,
                "",
                "## Setup (Zero Node.js)",
                "Run `dorazoom mcp --print-config` to print Cursor, Claude Code, Codex, and Antigravity snippets.",
                "",
                "## Tools",
                "- `dorazoom_get_latest_capture` — Latest PNG image block + Markdown summary.",
                "- `dorazoom_list_captures` — List up to 20 recent captures.",
                "- `dorazoom_get_capture` — Retrieve capture by `id`.",
                "- `dorazoom_clear_captures` — Clear local handoff spool.",
                "- `dorazoom_get_timeline` — Read redacted timeline with episode clustering and cross-modal alignment."
            ].joined(separator: "\n")

        case .doctor:
            body = [
                "# DoraZoom Troubleshooting",
                "",
                statusBlock,
                "",
                "## Quick Diagnostics",
                "Run `dorazoom doctor --json` to inspect:",
                "- CLI helper path & version",
                "- `~/.dorazoom/handoff` (`0700`) and `~/.personal-context` (`0700` / `0600`) modes",
                "- `~/.local/bin/dorazoom` symlink target and conflict status",
                "- Registered `skills/dorazoom/SKILL.md` hosts",
                "",
                "## Common Fixes",
                "- Empty timeline/handoff: capture or circle something in DoraZoom first.",
                "- Missing skills: run `dorazoom skills sync` or enable auto-registration in Settings → Advanced.",
                "- Symlink conflict: inspect `~/.local/bin/dorazoom` before replacing manually."
            ].joined(separator: "\n")
        }

        return body + "\n\n" + sentinelLine + "\n"
    }
}
