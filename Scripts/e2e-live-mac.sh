#!/usr/bin/env zsh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

MODE="silent"
case "${1:---silent}" in
    --silent)
        MODE="silent"
        ;;
    --live-desktop)
        MODE="live-desktop"
        ;;
    --demo)
        MODE="demo"
        ;;
    -h|--help)
        cat <<'EOF'
Usage: zsh Scripts/e2e-live-mac.sh [--silent | --demo | --live-desktop]

Modes:
  --silent        (Default) Daily non-intrusive full verification:
                  Runs silent XCTests (0 focus steal, 0 popups, 0 beeps),
                  ZoomItMacSelfTest, architecture/localization audits, and
                  headless Extension / Share Worker / MCP / Website checks.
                  Never touches your desktop, mouse, keyboard, or active apps.

  --demo          Screen-recording demo mode:
                  Gives a 3-second countdown, backs up & restores user defaults
                  and ~/.personal-context, then drives /Applications/DoraZoom.app
                  with smooth cursor glides and readable visual pauses.

  --live-desktop  Fast live real-app desktop E2E:
                  Backs up & restores user defaults and ~/.personal-context,
                  runs all 6 live macOS flows at full speed + Layer 3 checks.
EOF
        exit 0
        ;;
    *)
        echo "Unknown option: $1 (use --help for usage)" >&2
        exit 2
        ;;
esac

run_layer3_headless() {
    echo "=== [Layer 3] Running Extension / Share Worker / MCP E2E ==="
    node "$REPO_ROOT/Scripts/verify-extension.mjs"
    node "$REPO_ROOT/Scripts/verify-share-worker.mjs"
    node "$REPO_ROOT/Scripts/verify-mcp.mjs"

    echo "=== [Layer 3] Verifying Live Website & Downloads (https://dorazoom.goodloop.si/) ==="
    SITE_HTML="$(curl -fsSL https://dorazoom.goodloop.si/)"
    if ! print -r -- "$SITE_HTML" | grep -q "DoraZoom 1.4.1"; then
        echo "FAIL: https://dorazoom.goodloop.si/ missing 'DoraZoom 1.4.1'" >&2
        exit 1
    fi
    DOWNLOAD_URLS=("${(@f)$(print -r -- "$SITE_HTML" | grep -oE 'https://github\.com/AdgaiWalker/Dorazoom/releases/download/[^"]*(dmg|zip|SHA256SUMS\.txt)' | sort -u)}")
    if [[ "${#DOWNLOAD_URLS[@]}" -lt 3 ]]; then
        echo "FAIL: expected >=3 live download links on https://dorazoom.goodloop.si/, found ${#DOWNLOAD_URLS[@]}" >&2
        exit 1
    fi
    for url in "${DOWNLOAD_URLS[@]}"; do
        code="$(curl -s -o /dev/null -w '%{http_code}' -I "$url")"
        if [[ "$code" != "200" && "$code" != "302" ]]; then
            echo "FAIL: $url returned HTTP $code" >&2
            exit 1
        fi
        echo "  OK ($code): $url"
    done
}

if [[ "$MODE" == "silent" ]]; then
    echo "=== [Silent Mode] Zero-disturbance daily verification (no focus steal, no popups, no beeps) ==="
    echo "=== [Layer 1] Running Silent XCTest Suite ==="
    DORAZOOM_SILENT_TESTS=1 swift test --disable-sandbox

    echo "=== [Layer 1] Running Headless SelfTest & Static Invariants ==="
    swift run --disable-sandbox ZoomItMacSelfTest
    zsh "$REPO_ROOT/Scripts/verify-test-boundary.sh"
    python3 "$REPO_ROOT/Scripts/audit-architecture-invariants.py"
    python3 "$REPO_ROOT/Scripts/audit-localization-catalog.py"
    python3 "$REPO_ROOT/Scripts/audit-appkit-localization.py" Sources/ZoomItMacCore

    run_layer3_headless
    echo "=== ALL SILENT VERIFICATION CHECKS PASSED (0 DESKTOP DISTURBANCE) ==="
    exit 0
fi

ARTIFACTS_DIR="$REPO_ROOT/.build/e2e-artifacts"
mkdir -p "$ARTIFACTS_DIR"

echo "=== [Layer 2] Pre-flight permission check ==="
swift -e '
import ApplicationServices
import CoreGraphics
let ax = AXIsProcessTrusted()
let sc = CGPreflightScreenCaptureAccess()
print("AX_TRUSTED=\(ax) SCREEN_REC=\(sc)")
if !ax || !sc { exit(1) }
'

BACKUP_PLIST="$(mktemp /tmp/dorazoom-defaults-backup.XXXXXX.plist)"
HAS_BACKUP=0
if defaults export com.duola.dorazoom "$BACKUP_PLIST" 2>/dev/null; then
    HAS_BACKUP=1
fi
CONTEXT_DIR="${PERSONAL_CONTEXT_DIR:-$HOME/.personal-context}"
CONTEXT_BACKUP_DIR="$(mktemp -d /tmp/dorazoom-context-backup.XXXXXX)"
HAS_CONTEXT_BACKUP=0
if [[ -d "$CONTEXT_DIR" ]]; then
    cp -R "$CONTEXT_DIR/." "$CONTEXT_BACKUP_DIR/" 2>/dev/null || true
    HAS_CONTEXT_BACKUP=1
fi

restore_defaults() {
    if [[ "$HAS_BACKUP" -eq 1 && -f "$BACKUP_PLIST" ]]; then
        defaults import com.duola.dorazoom "$BACKUP_PLIST" 2>/dev/null || true
    fi
    rm -f "$BACKUP_PLIST"
    if [[ "$HAS_CONTEXT_BACKUP" -eq 1 ]]; then
        rm -rf "$CONTEXT_DIR"
        mkdir -p "$CONTEXT_DIR"
        chmod 700 "$CONTEXT_DIR"
        cp -R "$CONTEXT_BACKUP_DIR/." "$CONTEXT_DIR/" 2>/dev/null || true
    else
        rm -rf "$CONTEXT_DIR"
    fi
    rm -rf "$CONTEXT_BACKUP_DIR"
}
trap restore_defaults EXIT INT TERM

if [[ "$MODE" == "demo" ]]; then
    echo "=== [Demo Mode] Preparing clean screen-recording demo ==="
    for n in 3 2 1; do
        echo "  Starting clean demo in ${n}..."
        sleep 1
    done
    swift "$REPO_ROOT/Scripts/e2e-live-mac.swift" --demo
    echo "=== CLEAN DEMO COMPLETED ==="
    echo "Artifacts saved to: $ARTIFACTS_DIR"
    exit 0
fi

echo "=== [Layer 2] Running Live macOS Real-App E2E ==="
swift "$REPO_ROOT/Scripts/e2e-live-mac.swift"
run_layer3_headless
echo "=== ALL LAYER 2 + LAYER 3 E2E CHECKS PASSED ==="
echo "Artifacts saved to: $ARTIFACTS_DIR"
