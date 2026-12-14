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
    'AXIsProcessTrusted'
    'CGPreflightScreenCaptureAccess'
    'CGRequestScreenCaptureAccess'
    'CGPreflightPostEventAccess'
    'CGRequestPostEventAccess'
    'CGPreflightListenEventAccess'
    'CGRequestListenEventAccess'
    'CGWindowListCopyWindowInfo'
    'CGDisplayCreateImage'
    'NSWorkspace\.shared\.open\s*\('
)

python3 - "${FORBIDDEN_PATTERNS[@]}" <<'PY'
import pathlib
import re
import sys


def strip_swift_line_comment(line: str) -> str:
    stripped = line.lstrip()
    if stripped.startswith("//"):
        return ""
    pos = 0
    while True:
        idx = line.find("//", pos)
        if idx == -1:
            return line
        if idx > 0 and line[idx - 1] == ":":
            pos = idx + 2
            continue
        return line[:idx]


patterns = [(raw, re.compile(raw)) for raw in sys.argv[1:]]
files = sorted(p for p in pathlib.Path("Tests").rglob("*") if p.is_file())
for raw, regex in patterns:
    matched = False
    for path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        is_swift = path.suffix == ".swift"
        for lineno, line in enumerate(text.splitlines(), start=1):
            candidate = strip_swift_line_comment(line) if is_swift else line
            if regex.search(candidate):
                print(f"{path}:{lineno}:{line}")
                matched = True
    if matched:
        print(
            f"error: automated tests must use simulation/test doubles, but matched forbidden real-platform API pattern: {raw}",
            file=sys.stderr,
        )
        sys.exit(2)
PY

print "PASS: automated tests stay inside the simulation boundary"
