import Foundation

/// Single-screen live guide renderer for `dorazoom skill`.
/// Strictly emits only metadata counts — never private event or screenshot contents.
public enum SkillGuideRenderer {
    public static let sentinelLine = "[dorazoom:skill] end of guide"
    public static let maxGuideChars = 4000

    public static func render(
        cliPath: String = "/Applications/DoraZoom.app/Contents/Helpers/dorazoom",
        version: String = DoraZoomContextInfo.version,
        handoffDir: URL? = nil,
        contextDir: URL? = nil
    ) -> String {
        let latest = MCPHandoffStore.latest(directoryURL: handoffDir)
        let stats = PersonalContextStore.stats(directoryURL: contextDir)
        let handoffStatus = latest.map {
            "`\($0.imageURL.path)` (id=\($0.metadata.id), at=\($0.metadata.createdAt), \($0.metadata.width)x\($0.metadata.height))"
        } ?? "empty"

        let body = [
            "# DoraZoom Agent Guide",
            "",
            "## Live Status",
            "- Version: `\(version)`",
            "- CLI: `\(cliPath)`",
            "- Latest handoff: \(handoffStatus)",
            "- Timeline store: \(stats.eventCount) events, \(stats.redactedCount) redacted, \(stats.agentReadCount) reads",
            "",
            "## Commands",
            "- `dorazoom latest [--json]` — Latest auto-redacted capture (from `⌃2` annotations or `⌃6` region snips) with absolute PNG `image_path` and deictic focus.",
            "- `dorazoom timeline [--minutes 60] [--limit 20] [--app <bundle_id>] [--modality all|visual_focus|speech] [--query <text>] [--raw-events] [--json]` — Episode-clustered timeline with resolved PNG paths (or `(expired ...)` if evicted from the 20-capture ring buffer).",
            "- `dorazoom doctor [--json]` — Verify local permissions (`0700`/`0600`), `~/.local/bin/dorazoom` symlink, and AI harness skill registration.",
            "- `dorazoom skills sync|status|uninstall [--json]` — Manage thin-shell `SKILL.md` registration across detected AI harnesses.",
            "",
            "## Reading Images",
            "- If the user asks about their latest screenshot and `Latest handoff` above shows a PNG path, open that path directly with your image/file reading tool (skipping an extra `dorazoom latest` call).",
            "- Run `dorazoom latest --json` when you also need deictic OCR focus/metadata, or `dorazoom timeline` to trace multiple captures across apps.",
            "- When an older timeline entry marks its artifact `(expired ...)`, rely on its `Emphasized Focus`, `Typed Notes`, `Callout Steps`, and `Context` text instead of reading a missing PNG.",
            "",
            "## Privacy Boundaries",
            "- Blur/redaction masks and auto-detected secret pixels are burned into PNGs (Fail-Closed Display P3) and secret text is replaced with `[REDACTED:*]` before storage.",
            "- Password managers are blocked at capture and read time; `--query` runs strictly on redacted text (Zero-Oracle).",
            "- Never attempt to infer, reconstruct, or guess redacted values. Every `latest` or `timeline` read appends an audit entry to `~/.personal-context/audit.jsonl` (`0600`)."
        ].joined(separator: "\n")

        return body + "\n\n" + sentinelLine + "\n"
    }
}
