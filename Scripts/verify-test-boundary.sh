#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

if [[ ! -d Tests ]]; then
    print "error: Tests directory not found" >&2
    exit 2
fi

FORBIDDEN_PATTERNS=(
    'NSPasteboard\.general'
    'CGEvent\.tapCreate'
    'CGEventCreateKeyboardEvent'
    'NSEvent\.addGlobalMonitorForEvents'
    'SCStream\b'
    'SCShareableContent\b'
    'SCScreenshotManager\b'
    'AVCaptureDevice\b'
    'AVAudioEngine\b'
    'AVAudioRecorder\b'
    '\bProcess\s*\('
    '\bNSTask\b'
    '/usr/bin/'
    'osascript\b'
    'pbcopy\b'
    'pbpaste\b'
    'screencapture\b'
    'tccutil\b'
    'SMAppService\b'
    'IOHID'
)

if command -v rg >/dev/null 2>&1; then
    for pattern in "${FORBIDDEN_PATTERNS[@]}"; do
        rg_status=0
        rg -n --pcre2 "$pattern" Tests || rg_status=$?
        if [[ "$rg_status" -eq 0 ]]; then
            print "error: automated tests must use simulation/test doubles, but matched forbidden real-platform API pattern: $pattern" >&2
            exit 2
        elif [[ "$rg_status" -ne 1 ]]; then
            print "error: ripgrep failed while scanning Tests for pattern '$pattern' (exit $rg_status)" >&2
            exit 2
        fi
    done
else
    python3 - "${FORBIDDEN_PATTERNS[@]}" <<'PY'
import pathlib
import re
import sys

patterns = [(raw, re.compile(raw)) for raw in sys.argv[1:]]
files = sorted(p for p in pathlib.Path("Tests").rglob("*") if p.is_file())
for raw, regex in patterns:
    matched = False
    for path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), start=1):
            if regex.search(line):
                print(f"{path}:{lineno}:{line}")
                matched = True
    if matched:
        print(
            f"error: automated tests must use simulation/test doubles, but matched forbidden real-platform API pattern: {raw}",
            file=sys.stderr,
        )
        sys.exit(2)
PY
fi

print "PASS: automated tests stay inside the simulation boundary"
