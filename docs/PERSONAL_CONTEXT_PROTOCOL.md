# Personal Context Protocol (`personal-context/v1`)

Local-first, zero-daemon, lock-free interaction timeline shared across independent macOS tools (such as DoraZoom for visual context and future standalone voice/workflow tools) with zero code, socket, or UI coupling.

## 1. Storage & Permissions

- **Directory**: `~/.personal-context/` (override with `PERSONAL_CONTEXT_DIR`), POSIX mode `0700`.
- **Event log**: `events.jsonl`, POSIX mode `0600`, strictly **append-only** (never rewritten via `rename()` so concurrent `O_APPEND` producers never lose records).
- **Read audit**: `audit.jsonl`, POSIX mode `0600`; every `dorazoom latest` or `dorazoom timeline` read appends an audit record (`ts`, `reader`, `client`, `tool`, `returned_count`).

## 2. Lock-Free Atomicity (POSIX `O_APPEND`)

Every producer writes **one compact UTF-8 JSON line terminated by `\n`**, strictly **`<= 3800` bytes** (`< PIPE_BUF` 4096 B), in a single `write(2)` syscall on a descriptor opened with `O_WRONLY | O_CREAT | O_APPEND` and mode `0600`. No daemon, HTTP port, MCP server, or SQLite lock is required.

## 3. Event Schema (`personal-context/v1`)

```json
{
  "schema": "personal-context/v1",
  "id": "evt_0195c4e2a1b2",
  "t_start": "2026-12-22T10:15:00.000Z",
  "t_end": "2026-12-22T10:15:04.200Z",
  "modality": "visual_focus",
  "producer": "dorazoom.macos",
  "scene": { "app_id": "com.todesktop.cursor", "app_name": "Cursor", "window_title": "App.swift" },
  "intent": "annotate.copy_to_ai",
  "focus": {
    "emphasized_text": ["AuthService.refresh()"],
    "typed_notes": ["Fix retry loop"],
    "callouts": [{ "step": 1, "target_text": "token expiry" }],
    "gesture_kinds": ["ellipse"],
    "surrounding_text": "Redacted nearby OCR lines..."
  },
  "redacted_count": 1,
  "artifact_ref": "20261222-101504-a1b2c3.png"
}
```

- **Cross-modal alignment**: Any independent producer (for example `modality: "speech"`, `producer: "voice.local"`) appending with ISO-8601 UTC `[t_start, t_end]` automatically aligns within `±15s` and clusters into 5-minute workflow episodes in `dorazoom timeline`.
- **Optional fields**: External writers may omit `id`, `habit`, `callouts`, `artifact_ref`, or `redacted_count`; readers parse sparse lines flexibly.
- **`artifact_ref`**: Optional PNG filename inside `~/.dorazoom/handoff/` (20-capture ring buffer). Readers resolve existing files to absolute paths and mark evicted files `(expired ...)`; paths escaping the handoff directory are ignored.

## 4. Minimal External Producer (Python, Zero Dependencies)

```python
import json, os, pathlib

def append_event(event: dict) -> None:
    root = pathlib.Path(os.environ.get("PERSONAL_CONTEXT_DIR", pathlib.Path.home() / ".personal-context"))
    os.makedirs(root, mode=0o700, exist_ok=True)
    os.chmod(root, 0o700)
    line = (json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    assert len(line) <= 3800, f"event exceeds 3800B atomic limit ({len(line)}B)"
    fd = os.open(root / "events.jsonl", os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, line)
    finally:
        os.close(fd)
```

## 5. Fail-Closed Privacy Contract

- Producers **must** drop events from password managers (`com.agilebits.onepassword*`, `com.apple.keychainaccess`, `com.apple.Passwords`, `com.bitwarden.desktop`, `com.lastpass.lastpass`, `com.dashlane.*`, `com.keepassxc.*`, `org.keepassx.*`) and redact secrets (`[REDACTED:*]`) before write.
- Readers defensively re-redact every line **before** `--query` filtering (Zero-Oracle) and before Markdown or `--json` output, and fail closed if image redaction cannot complete.
