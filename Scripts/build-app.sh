#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
CONFIGURATION="${1:-debug}"
ICON_SOURCE="$ROOT_DIR/Sources/ZoomItMacCore/Resources/DoraZoomColorIcon.png"
ENTITLEMENTS="${ZOOMIT_ENTITLEMENTS:-$ROOT_DIR/Scripts/ZoomIt.entitlements}"

# Local builds default to 1.0.0 when ZOOMIT_VERSION is absent. An explicitly
# empty value still fails, which prevents a queued official build from silently
# using the development default. Restrict the value to dotted numeric
# components so it is valid for both macOS bundle version keys and cannot
# inject content into the generated plist.
VERSION="${ZOOMIT_VERSION-1.0.0}"
VERSION_PATTERN='^[0-9]+\.[0-9]+(\.[0-9]+)?$'
if [[ ! "$VERSION" =~ $VERSION_PATTERN ]]; then
    echo "error: ZOOMIT_VERSION must be a dotted numeric version such as 1.0 or 1.0.0 (got '$VERSION')." >&2
    exit 2
fi
case "${ZOOMIT_REQUIRE_RELEASE_VERSION:-false}" in
    true|True|TRUE|1)
        if [[ "$VERSION" == "0.0.0" ]]; then
            echo "error: replace the 0.0.0 PR placeholder with the intended release version." >&2
            exit 2
        fi
        ;;
esac

# Encode dotted version MAJOR.MINOR[.PATCH] into a strictly monotonic integer
# build number (e.g., 1.1.3 -> 10103) so CFBundleVersion is always higher than
# historical App Store build numbers (4.0.1 / 5) and LaunchServices always
# resolves to the newest build.
IFS='.' read -r _ver_major _ver_minor _ver_patch <<< "$VERSION"
DEFAULT_BUILD_NUMBER="$(( 10#${_ver_major:-0} * 10000 + 10#${_ver_minor:-0} * 100 + 10#${_ver_patch:-0} ))"
BUILD_NUMBER="${ZOOMIT_BUILD_NUMBER:-$DEFAULT_BUILD_NUMBER}"
BUILD_NUMBER_PATTERN='^[0-9]+(\.[0-9]+){0,2}$'
if [[ ! "$BUILD_NUMBER" =~ $BUILD_NUMBER_PATTERN ]]; then
    echo "error: ZOOMIT_BUILD_NUMBER must be a numeric build such as 4 or 1.0.1 (got '$BUILD_NUMBER')." >&2
    exit 2
fi

# Signing identity controls which "flavor" of the app is produced.
#   - Ad-hoc (the default, "-"): a development build that uses DoraZoom's .dev
#     bundle id so its Screen Recording (and other TCC) grant is separate from
#     the daily-use app.
#   - A real identity (e.g. "Developer ID Application: Your Name (TEAMID)"): the
#     daily-use build, which keeps DoraZoom's canonical bundle id so its TCC
#     grant is stable across updates.
# Override any of these via the environment:
#   ZOOMIT_SIGN_IDENTITY, ZOOMIT_BUNDLE_ID, ZOOMIT_DISPLAY_NAME
SIGN_IDENTITY="${ZOOMIT_SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    BUNDLE_ID="${ZOOMIT_BUNDLE_ID:-com.duola.dorazoom.dev}"
    DISPLAY_NAME="${ZOOMIT_DISPLAY_NAME:-DoraZoom (Dev)}"
    SIGN_DESC="ad-hoc"
else
    BUNDLE_ID="${ZOOMIT_BUNDLE_ID:-com.duola.dorazoom}"
    DISPLAY_NAME="${ZOOMIT_DISPLAY_NAME:-DoraZoom}"
    SIGN_DESC="$SIGN_IDENTITY"
fi

# Optional compile-time flavor flags. The Mac App Store build uses
# DORAZOOM_APP_STORE to compile out event taps and synthetic keyboard events;
# the default standalone build remains unchanged.
swift_define_flags=()
if [[ -n "${ZOOMIT_SWIFT_DEFINES:-}" ]]; then
    for define in ${=ZOOMIT_SWIFT_DEFINES}; do
        swift_define_flags+=(-Xswiftc "-D$define")
    done
fi
BUNDLE_ID_PATTERN='^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$'
if [[ ! "$BUNDLE_ID" =~ $BUNDLE_ID_PATTERN ]]; then
    echo "error: ZOOMIT_BUNDLE_ID must be a reverse-DNS bundle identifier such as com.duola.dorazoom (got '$BUNDLE_ID')." >&2
    exit 2
fi
if [[ "$DISPLAY_NAME" == *"<"* || "$DISPLAY_NAME" == *">"* || "$DISPLAY_NAME" == *"&"* ]]; then
    echo "error: ZOOMIT_DISPLAY_NAME must not contain XML control characters '<', '>' or '&'." >&2
    exit 2
fi

# Keep the .app bundle file name stable and plain for local acceptance while
# the display name remains free to include UI punctuation such as "(Dev)".
# Two identically named bundles get conflated by LaunchServices and appear as a
# single row in System Settings > Screen Recording, making it impossible to
# grant the dev build its own permission.
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    DEFAULT_APP_NAME="DoraZoom Dev.app"
else
    DEFAULT_APP_NAME="DoraZoom.app"
fi
APP_NAME="${ZOOMIT_APP_NAME:-$DEFAULT_APP_NAME}"
if [[ "$APP_NAME" != *.app || "$APP_NAME" == */* || "$APP_NAME" == *":"* ]]; then
    echo "error: ZOOMIT_APP_NAME must be a plain app bundle filename ending in .app, such as DoraZoom.app (got '$APP_NAME')." >&2
    exit 2
fi
APP_PATH="$ROOT_DIR/.build/$APP_NAME"
APP_EXECUTABLE_NAME="DoraZoom"
APP_ICON_FILE_NAME="DoraZoom"

cd "$ROOT_DIR"

# Architectures. DoraZoom's personal daily build defaults to arm64 to keep the
# app small on the target Apple Silicon Mac. Debug builds stay native for speed.
# Override with ZOOMIT_ARCHS (space-separated, e.g. "arm64 x86_64") only when a
# second architecture is explicitly required; set it to empty to use the
# toolchain default.
if [[ -n "${ZOOMIT_ARCHS+set}" ]]; then
    archs=(${=ZOOMIT_ARCHS})
elif [[ "$CONFIGURATION" == "release" ]]; then
    archs=(arm64)
else
    archs=()
fi
arch_flags=()
for a in $archs; do arch_flags+=(--arch $a); done

# SwiftPM's multi-arch (Universal) build routes through Xcode's xcbuild, which is
# only present with a full Xcode install — not the standalone Command Line Tools.
# CI agents have full Xcode; a contributor on CLT-only would otherwise hard-fail,
# so fall back to a native build with a warning.
if (( ${#arch_flags} > 0 )) && ! xcodebuild -version >/dev/null 2>&1; then
    echo "warning: Universal build needs full Xcode (xcodebuild); building native only." >&2
    archs=()
    arch_flags=()
fi

swift build -c "$CONFIGURATION" $arch_flags $swift_define_flags
BIN_DIR="$(swift build -c "$CONFIGURATION" $arch_flags $swift_define_flags --show-bin-path)"

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Helpers" "$APP_PATH/Contents/Resources"

cp "$BIN_DIR/ZoomIt" "$APP_PATH/Contents/MacOS/$APP_EXECUTABLE_NAME"
cp "$BIN_DIR/dorazoom" "$APP_PATH/Contents/Helpers/dorazoom"
chmod 0755 "$APP_PATH/Contents/Helpers/dorazoom"
# Copy the SwiftPM-generated resources directly into Contents/Resources.
# A code-signed .app may only contain Contents/ at its root, so the nested
# ZoomItMac_ZoomItMacCore.bundle cannot live at the app root (codesign fails
# with "unsealed contents present in the bundle root"). Flattening the bundle's
# resources into Contents/Resources lets the app resolve them via Bundle.main
# (see AppIcon.loadImage) while keeping the bundle codesign-valid.
#
# The bundle's internal layout differs by build system: a native `swift build`
# (llbuild) emits a FLAT bundle with resources at its root, while a Universal
# `--arch` build (xcbuild) emits a STRUCTURED bundle with resources under
# Contents/Resources. Copy from whichever layout is present so the icons land
# flat in the app's Contents/Resources in both cases (otherwise Bundle.main
# can't find them, the code falls through to Bundle.module, and it fatal-errors
# on launch).
RESOURCE_BUNDLE="$BIN_DIR/ZoomItMac_ZoomItMacCore.bundle"
if [[ -d "$RESOURCE_BUNDLE/Contents/Resources" ]]; then
    cp -R "$RESOURCE_BUNDLE/Contents/Resources/." "$APP_PATH/Contents/Resources/"
else
    cp -R "$RESOURCE_BUNDLE/." "$APP_PATH/Contents/Resources/"
fi

# SwiftPM's command-line resource copier lowercases the region/script portion
# of some `.lproj` directory names. Restore canonical BCP-47 casing in the
# assembled app so Bundle and App Store localization discovery agree on every
# filesystem, including case-sensitive APFS volumes.
for localized_dir in "$APP_PATH/Contents/Resources"/*.lproj(N); do
    localized_name="${localized_dir:t}"
    canonical_name=""
    case "$localized_name" in
        zh-hans.lproj) canonical_name="zh-Hans.lproj" ;;
        zh-hant.lproj) canonical_name="zh-Hant.lproj" ;;
        es-es.lproj) canonical_name="es-ES.lproj" ;;
        pt-br.lproj) canonical_name="pt-BR.lproj" ;;
    esac
    if [[ -n "$canonical_name" ]]; then
        temporary_name="$APP_PATH/Contents/Resources/.canonical-$canonical_name"
        mv "$localized_dir" "$temporary_name"
        mv "$temporary_name" "$APP_PATH/Contents/Resources/$canonical_name"
    fi
done
rm -f "$APP_PATH/Contents/Resources/ZoomItIcon.png" "$APP_PATH/Contents/Resources/ZoomItColorIcon.png"

if [[ -f "$ICON_SOURCE" ]] && command -v sips >/dev/null && command -v iconutil >/dev/null; then
    ICONSET="$(mktemp -d)/DoraZoom.iconset"
    mkdir -p "$ICONSET"
    sips -z 16 16 "$ICON_SOURCE" --out "$ICONSET/icon_16x16.png" >/dev/null
    sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
    sips -z 32 32 "$ICON_SOURCE" --out "$ICONSET/icon_32x32.png" >/dev/null
    sips -z 64 64 "$ICON_SOURCE" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
    sips -z 128 128 "$ICON_SOURCE" --out "$ICONSET/icon_128x128.png" >/dev/null
    sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
    sips -z 256 256 "$ICON_SOURCE" --out "$ICONSET/icon_256x256.png" >/dev/null
    sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
    sips -z 512 512 "$ICON_SOURCE" --out "$ICONSET/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$ICON_SOURCE" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET" -o "$APP_PATH/Contents/Resources/$APP_ICON_FILE_NAME.icns"
fi

cat > "$APP_PATH/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
        <string>ja</string>
        <string>ko</string>
        <string>de</string>
        <string>fr</string>
        <string>es-ES</string>
        <string>es-419</string>
        <string>pt-BR</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_EXECUTABLE_NAME</string>
    <key>CFBundleIconFile</key>
    <string>$APP_ICON_FILE_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 未然界域科技工作室</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>DoraZoom records your camera as a picture-in-picture overlay only when you enable it for a screen recording.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>DoraZoom records your microphone only when you enable microphone audio for a screen recording.</string>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    # Inside-out least-privilege ad-hoc signing:
    # 1. Sign Contents/Helpers/dorazoom FIRST with zero sensitive entitlements
    #    (no camera/microphone) and its own designated requirement.
    codesign --force --sign - \
        --identifier "$BUNDLE_ID.cli" \
        --requirements "=designated => identifier \"$BUNDLE_ID.cli\"" \
        "$APP_PATH/Contents/Helpers/dorazoom" >/dev/null
    # 2. Sign the outer .app WITHOUT --deep so the helper's zero-entitlement
    #    signature is preserved.
    codesign --force --sign - \
        --entitlements "$ENTITLEMENTS" \
        --requirements "=designated => identifier \"$BUNDLE_ID\"" \
        "$APP_PATH" >/dev/null
else
    # Official build inside-out least-privilege signing:
    # 1. Sign Contents/Helpers/dorazoom FIRST with Hardened Runtime and NO
    #    camera/microphone entitlements.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
        --identifier "$BUNDLE_ID.cli" \
        "$APP_PATH/Contents/Helpers/dorazoom" >/dev/null
    # 2. Sign the outer .app with Developer ID identity, Hardened Runtime, and
    #    app entitlements (never --deep, keeping notarization compliant).
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
        --entitlements "$ENTITLEMENTS" \
        "$APP_PATH" >/dev/null
fi

echo "$APP_PATH"
echo "  bundle id:    $BUNDLE_ID" >&2
echo "  display name: $DISPLAY_NAME" >&2
echo "  version:      $VERSION" >&2
echo "  signed with:  $SIGN_DESC" >&2
echo "  architectures: $(lipo -archs "$APP_PATH/Contents/MacOS/$APP_EXECUTABLE_NAME" 2>/dev/null || echo unknown)" >&2
