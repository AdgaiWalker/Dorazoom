#!/usr/bin/env zsh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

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

echo "=== [Layer 2] Running Live macOS Real-App E2E ==="
swift "$REPO_ROOT/Scripts/e2e-live-mac.swift"

echo "=== [Layer 3] Running Extension / Share Worker / MCP E2E ==="
node "$REPO_ROOT/Scripts/verify-extension.mjs"
node "$REPO_ROOT/Scripts/verify-share-worker.mjs"
node "$REPO_ROOT/Scripts/verify-mcp.mjs"

echo "=== [Layer 3] Verifying Live Website & Downloads (https://dorazoom.iwalk.pro/) ==="
SITE_HTML="$(curl -fsSL https://dorazoom.iwalk.pro/)"
if ! print -r -- "$SITE_HTML" | grep -q "DoraZoom 1.3.0"; then
    echo "FAIL: https://dorazoom.iwalk.pro/ missing 'DoraZoom 1.3.0'" >&2
    exit 1
fi
DOWNLOAD_URLS=("${(@f)$(print -r -- "$SITE_HTML" | grep -oE 'https://github\.com/AdgaiWalker/Dorazoom/releases/download/[^"]*(dmg|zip|SHA256SUMS\.txt)' | sort -u)}")
if [[ "${#DOWNLOAD_URLS[@]}" -lt 3 ]]; then
    echo "FAIL: expected >=3 live download links on https://dorazoom.iwalk.pro/, found ${#DOWNLOAD_URLS[@]}" >&2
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

echo "=== ALL LAYER 2 + LAYER 3 E2E CHECKS PASSED ==="
echo "Artifacts saved to: $ARTIFACTS_DIR"
