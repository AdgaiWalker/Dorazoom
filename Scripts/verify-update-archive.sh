#!/bin/bash
# Check the packaged app with the updater's real verifier, without installing it.
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { echo "Usage: $0 /path/to/DoraZoom.zip" >&2; exit 2; }
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/dorazoom-update.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
/usr/bin/ditto -xk "$1" "$tmp"
app="$tmp/DoraZoom.app"
[[ -d "$app" && ! -L "$app" ]] || { echo "Missing DoraZoom.app" >&2; exit 1; }
cd "$root"
swift build --product ZoomItMacSelfTest
check="$(swift build --show-bin-path)/ZoomItMacSelfTest"
"$check" --verify-update-app "$app"
# Alter only the disposable copy. A process crash is not a successful rejection.
[[ ! -L "$app/Contents" && -f "$app/Contents/Info.plist" && ! -L "$app/Contents/Info.plist" ]] || exit 1
printf '\n' >> "$app/Contents/Info.plist"
rc=0
"$check" --verify-update-app "$app" || rc=$?
[[ "$rc" == 1 ]] || { echo "Expected rejection of modified app, got $rc" >&2; exit 1; }
echo "Update archive: verified original and rejected modified copy"
