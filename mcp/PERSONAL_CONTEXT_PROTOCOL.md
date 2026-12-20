# Personal Context Protocol (`personal-context/v1`)

Local-first, vendor-neutral, append-only timeline shared across DoraZoom (desktop + browser extension), voice tools, and any local AI agent.

## Storage & Concurrency Contract
- **Directory**: `~/.personal-context/` (override via `PERSONAL_CONTEXT_DIR`), POSIX mode `0700`.
- **Event log**: `events.jsonl` (UTF-8 NDJSON, POSIX mode `0600`).
- **Audit log**: `audit.jsonl` (POSIX mode `0600`, records every MCP read).
- **Atomicity**: Every single JSONL line MUST be `<= 3800` UTF-8 bytes (`< PIPE_BUF` 4096B) and written in one `O_APPEND` `write()` syscall so concurrent processes never tear lines without locks.
- **Fail-Closed Privacy**: Producers MUST drop password-manager bundle IDs (`com.agilebits.onepassword*`, `com.apple.keychainaccess`, `com.apple.passwords`, `com.bitwarden.desktop`, `com.lastpass.lastpass`, `com.dashlane.*`, `com.keepassxc.*`, `org.keepassx.*`) and redact API keys, JWTs, PEM keys, credential assignments, emails, and phone numbers before writing.

## Event Schema
```json
{
  "schema": "personal-context/v1",
  "id": "evt_7bc6b3f5521f",
  "t_start": "2026-12-20T12:00:00.000Z",
  "t_end": "2026-12-20T12:00:04.200Z",
  "modality": "speech",
  "producer": "voice.local",
  "scene": {
    "app_id": "com.todesktop.cursor",
    "app_name": "Cursor",
    "window_title": "ModeCoordinator.swift — Dorazoom"
  },
  "intent": "speech.utterance",
  "focus": {
    "emphasized_text": ["Change retry limit to 3"],
    "typed_notes": [],
    "callouts": [],
    "gesture_kinds": [],
    "surrounding_text": "Discussing webhook retry policy"
  },
  "habit": null,
  "redacted_count": 0,
  "artifact_ref": null
}
```

## Path A: Direct POSIX `O_APPEND` (Zero Daemon Required)
```python
import json, os, pathlib, uuid
from datetime import datetime, timezone

def append_speech_event(text: str, app_id: str = "unknown", app_name: str = "Unknown", window_title: str = ""):
    ctx_dir = pathlib.Path(os.environ.get("PERSONAL_CONTEXT_DIR", pathlib.Path.home() / ".personal-context"))
    ctx_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    now = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    evt = {
        "schema": "personal-context/v1",
        "id": f"evt_{uuid.uuid4().hex[:12]}",
        "t_start": now, "t_end": now,
        "modality": "speech", "producer": "voice.local",
        "scene": {"app_id": app_id, "app_name": app_name, "window_title": window_title[:140]},
        "intent": "speech.utterance",
        "focus": {"emphasized_text": [text[:200]], "typed_notes": [], "callouts": [], "gesture_kinds": [], "surrounding_text": text[:360]},
        "habit": None, "redacted_count": 0, "artifact_ref": None,
    }
    raw = (json.dumps(evt, ensure_ascii=False) + "\n").encode("utf-8")
    assert len(raw) <= 3800
    fd = os.open(ctx_dir / "events.jsonl", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, raw)
    finally:
        os.close(fd)
```

## Path B: Localhost HTTP Ingest (Automatic Redaction + Blacklist)
When `dorazoom-mcp.mjs` is running (`127.0.0.1:47831`), any local app/script can POST directly:
```sh
curl -X POST http://127.0.0.1:47831/context/events \
  -H 'Content-Type: application/json' \
  -d '{
    "modality": "speech",
    "producer": "voice.local",
    "scene": { "app_id": "com.todesktop.cursor", "app_name": "Cursor", "window_title": "Dorazoom" },
    "intent": "speech.utterance",
    "focus": { "emphasized_text": ["把这里的重试次数改成 3 次"] }
  }'
```
- Rejects non-extension web `Origin` headers with `403`.
- Drops password-manager bundle IDs with `200 { "ok": true, "dropped": "blacklisted_app" }`.
- Applies 6-category secret redaction and `< 3800B` atomic `0600` append automatically.

## Reading & Cross-Modal Alignment (`dorazoom_get_timeline`)
- **Episode Clustering** (`group_episodes: true`, `episode_gap_minutes: 5`): groups contiguous bursts into numbered working episodes with `Scene Flow` transitions (e.g. `Chrome -> Cursor -> Terminal`).
- **Cross-Modal Temporal Alignment** (`align_window_seconds: 15`): automatically pairs overlapping `speech` and `visual_focus` events within `±15s` so AI agents see what you circled and what you said at the same moment.
- **Health Check**: run `node mcp/dorazoom-mcp.mjs --stats` to inspect local permissions, event/episode counts, redaction totals, and agent reads without printing private content.
