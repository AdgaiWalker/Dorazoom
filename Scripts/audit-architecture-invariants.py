#!/usr/bin/env python3
"""Mechanical enforcement of architectural, concurrency, coordinate, UX, privacy, and MAS invariants.

Replaces unstructured prose rules formerly scattered across ARCHITECTURE.md, PRD.md,
GOAL.md, VALIDATION.md, ACCEPTANCE.md, REFACTOR_TECHNICAL_DESIGN.md, LOW_FRICTION_PLAN.md,
and UX guard docs with 21 deterministic CI checks (including failure modes L16-L17
distilled from the 3x3 blinded ablation transcripts, L18-L20 modal/export/security guards,
and L21 silent test presentation gateway).
"""

from __future__ import annotations

import argparse
import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources" / "ZoomItMacCore"
PACKAGE_SWIFT = ROOT / "Package.swift"

BANNED_PROSE_PATHS = [
    "VALIDATION.md",
    "GOAL.md",
    "ACCEPTANCE.md",
    "ARCHITECTURE.md",
    "PRD.md",
    "INTERACTION_LEDGER.md",
    ".workbuddy",
    "docs/DOMAIN_JUDGMENTS.md",
    "docs/REFACTOR_TECHNICAL_DESIGN.md",
    "docs/REFACTOR_ACCEPTANCE_REPORT.md",
    "docs/localization/IMPLEMENTATION.md",
    "docs/localization/MARKET_PRIORITIES.md",
    "docs/operations/LOW_FRICTION_PLAN.md",
    "docs/operations/MAC_APPSTORE_GOAL.md",
    "docs/operations/APP_REVIEW_2_1_DELIVERY_TODO.md",
    "docs/operations/RELEASE_TODO.md",
    "docs/operations/README.md",
    "docs/operations/design-qa.md",
    "docs/operations/plan.md",
    "docs/app-store/README.md",
    "docs/app-store/screenshots/README.md",
    "promo/DESIGN_SPEC.md",
    "website/README.md",
    "website/design-qa.md",
    "website/audit",
]


def strip_comments(text: str) -> str:
    out = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//"):
            out.append("")
        elif "//" in line:
            idx = line.find("//")
            if idx > 0 and line[idx - 1] == ":":
                out.append(line)
            else:
                out.append(line[:idx])
        else:
            out.append(line)
    return "\n".join(out)


def check_plists(errors: list[str]) -> None:
    expected_locales = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es-ES", "es-419", "pt-BR"]
    for rel_plist in ("ZoomItInfo.plist", "AppStore/Info.plist"):
        plist_path = ROOT / rel_plist
        if not plist_path.exists():
            errors.append(f"L15 {rel_plist}: missing Info.plist")
            continue
        data = plistlib.loads(plist_path.read_bytes())
        if rel_plist == "AppStore/Info.plist" and data.get("LSUIElement") is not True:
            errors.append(f"L15 {rel_plist}: LSUIElement must be true (menu-bar accessory mode)")
        if str(data.get("LSMinimumSystemVersion", "")) != "14.0":
            errors.append(f"L15 {rel_plist}: LSMinimumSystemVersion must be '14.0'")
        if data.get("CFBundleLocalizations") != expected_locales:
            errors.append(f"L15 {rel_plist}: CFBundleLocalizations must match the 10 shipping locales")
        bundle_id = str(data.get("CFBundleIdentifier", ""))
        if not bundle_id.startswith("com.duola.dorazoom") or "microsoft" in bundle_id.lower():
            errors.append(f"L15 {rel_plist}: CFBundleIdentifier must use com.duola.dorazoom* identity")
    build_script = (ROOT / "Scripts" / "build-app.sh").read_text(encoding="utf-8")
    if "LSUIElement" not in build_script:
        errors.append("L15 Scripts/build-app.sh: must stamp LSUIElement menu-bar accessory mode")


def check_explicit_colorspace_on_create_cgimage(rel: str, code: str, errors: list[str]) -> None:
    """L16: Every CIContext.createCGImage(...) call must pass explicit colorSpace: to preserve Display P3."""
    for match in re.finditer(r"\.createCGImage\s*\(", code):
        pos = match.end()
        depth = 1
        end = pos
        while end < len(code) and depth > 0:
            ch = code[end]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            end += 1
        call_args = code[pos : max(pos, end - 1)]
        if "colorSpace:" not in call_args:
            line_no = code[: match.start()].count("\n") + 1
            errors.append(
                f"L16 {rel}:{line_no}: .createCGImage(...) must pass explicit colorSpace: (prevents silent Display P3 demotion)"
            )


def check_atomic_file_writes(rel: str, code: str, errors: list[str]) -> None:
    """L19: Capture exporters must not call raw .write(to:) without atomic options."""
    for match in re.finditer(r"\.write\s*\(\s*to\s*:", code):
        pos = match.end()
        depth = 1
        end = pos
        while end < len(code) and depth > 0:
            ch = code[end]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            end += 1
        call_args = code[pos : max(pos, end - 1)]
        if not ("options:" in call_args and ".atomic" in call_args):
            line_no = code[: match.start()].count("\n") + 1
            errors.append(
                f"L19 {rel}:{line_no}: .write(to:) in Capture exporters must pass options: .atomic (or use SafeFileExport)"
            )


def check_security_policy(errors: list[str]) -> None:
    """L20: Root SECURITY.md must not contain stale Microsoft security boilerplate."""
    sec_path = ROOT / "SECURITY.md"
    if not sec_path.exists():
        errors.append("L20 SECURITY.md: missing root SECURITY.md")
        return
    sec_text = sec_path.read_text(encoding="utf-8")
    if "aka.ms/SECURITY.md" in sec_text or "Microsoft takes the security" in sec_text:
        errors.append("L20 SECURITY.md: must not contain stale Microsoft security boilerplate")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--skip-prose-ban",
        action="store_true",
        help="Skip L11 dead-prose file existence checks.",
    )
    args = parser.parse_args()

    errors: list[str] = []
    swift_files = sorted(SOURCES.rglob("*.swift"))
    if not swift_files:
        print(f"error: no Swift files found under {SOURCES}", file=sys.stderr)
        return 2

    # L10: Zero external SwiftPM dependencies.
    pkg_code = strip_comments(PACKAGE_SWIFT.read_text(encoding="utf-8"))
    if ".package(" in pkg_code:
        errors.append("L10 Package.swift must declare zero external .package(...) dependencies")

    # L11: No resurrected dead agent prose logs.
    if not args.skip_prose_ban:
        for rel in BANNED_PROSE_PATHS:
            if (ROOT / rel).exists():
                errors.append(f"L11 Dead agent prose path must not exist (enforce via tests/lints instead): {rel}")

    # L15: Bundle & menu-bar accessory Info.plist invariants.
    check_plists(errors)

    # L20: Root SECURITY.md must not contain stale Microsoft security boilerplate.
    check_security_policy(errors)

    capture_exporter_files = {
        "Capture/SafeFileExport.swift",
        "Capture/ImageExporter.swift",
        "Capture/RecordingController.swift",
    }

    overlay_window_tokens = (
        "OverlayWindow(",
        "LauncherWindow(",
        "TransientFeedbackPanel(",
        "PanoramaProgressWindow(",
        "BreakTimerWindow(",
        "NSPanel(contentRect:",
    )

    for path in swift_files:
        rel = path.relative_to(SOURCES).as_posix()
        raw = path.read_text(encoding="utf-8")
        code = strip_comments(raw)
        lines = code.splitlines()

        # L1: Single GPU/CoreImage CIContext owner.
        if "CIContext(" in code and rel != "Core/SharedGPUContext.swift":
            errors.append(f"L1 {rel}: CIContext(...) must only be created in Core/SharedGPUContext.swift")

        # L2: Single SCShareableContent enumeration entry point.
        if "SCShareableContent." in code and rel != "Capture/DisplayCaptureEngine.swift":
            errors.append(f"L2 {rel}: SCShareableContent.* must only be called in Capture/DisplayCaptureEngine.swift")

        # L3: Single VirtualKeyCode table owner.
        if '18: "1"' in code and rel != "Core/VirtualKeyCode.swift":
            errors.append(f"L3 {rel}: virtual keycode tables must only live in Core/VirtualKeyCode.swift")

        # L4: Zero deprecated synchronous AVAsset.tracks(withMediaType:).
        if "tracks(withMediaType:" in code:
            errors.append(f"L4 {rel}: synchronous tracks(withMediaType:) is deprecated; use loadTracks(withMediaType:)")

        # L5: Flipped NSView sublayer double-flip guard.
        if re.search(r"var\s+isFlipped\s*:\s*Bool\s*\{\s*true\s*\}", code) and ".isGeometryFlipped = true" in code:
            errors.append(f"L5 {rel}: flipped NSView must never set sublayer.isGeometryFlipped = true (causes double-flip)")

        # L6: kVK_ANSI_A == 0 sentinel guard.
        for idx, line in enumerate(lines, start=1):
            if re.search(r"(\.code|[Kk]eyCode|otherCode)\s*[!=]=\s*0\b", line):
                if not any(tok in line for tok in ("modifiers", "Modifiers", "mods", "raw", "isShortcutBound")):
                    errors.append(
                        f"L6 {rel}:{idx}: bare keyCode == 0 check breaks kVK_ANSI_A (0); check (code == 0 && modifiers == 0) via HotkeyService.isShortcutBound"
                    )

        # L7: Single System Settings privacy URL constructor.
        if "x-apple.systempreferences:" in code and rel != "Permissions/PermissionService.swift":
            errors.append(f"L7 {rel}: x-apple.systempreferences URLs must only be constructed in Permissions/PermissionService.swift")

        # L8: Mac App Store compile-time isolation for input taps & DemoType.
        if rel == "App/DemoTypeController.swift" and "#if !DORAZOOM_APP_STORE" not in raw:
            errors.append(f"L8 {rel}: DemoTypeController must be compiled out under DORAZOOM_APP_STORE")
        if ("CGRequestPostEventAccess(" in code or "CGRequestListenEventAccess(" in code) and "DORAZOOM_APP_STORE" not in raw:
            errors.append(f"L8 {rel}: CGRequestPost/ListenEventAccess must be guarded by DORAZOOM_APP_STORE")

        # L9: Ephemeral / overlay windows must explicitly configure sharingType.
        if any(tok in code for tok in overlay_window_tokens) and "sharingType" not in code:
            errors.append(f"L9 {rel}: overlay/panel controller must explicitly configure window.sharingType")

        # L12: Single process-wide NSCursor.hide/unhide owner (CursorVisibilityGuard).
        if ("NSCursor.hide(" in code or "NSCursor.unhide(" in code) and rel != "Core/SharedGPUContext.swift":
            errors.append(f"L12 {rel}: NSCursor.hide/unhide must only be managed by CursorVisibilityGuard in Core/SharedGPUContext.swift")

        # L13: Non-modal Permission Center (no recursive NSAlert loops).
        if rel.startswith("Permissions/PermissionCenter") and "NSAlert(" in code:
            errors.append(f"L13 {rel}: PermissionCenter must remain non-modal and never instantiate NSAlert")

        # L14: SettingsWindowController uses normal window level (never floating/statusBar).
        if rel == "Settings/SettingsWindowController.swift" and (".floating" in code or ".statusBar" in code):
            errors.append(f"L14 {rel}: SettingsWindowController must use normal window level, never .floating or .statusBar")

        # L16: Explicit colorSpace: on every CIContext.createCGImage(...) call.
        check_explicit_colorspace_on_create_cgimage(rel, code, errors)

        # L17: Stateless PrivacyAnnotationCompositor (no global mutable static var flags/latches).
        if rel == "Annotations/PrivacyAnnotationCompositor.swift" and re.search(r"\bstatic\s+var\b", code):
            errors.append(
                f"L17 {rel}: PrivacyAnnotationCompositor must remain stateless (pass renderer/strategy via parameters, never static var)"
            )

        # L18: Forbid modal alerts/sheets in Overlay/ and Annotations/.
        if rel.startswith(("Overlay/", "Annotations/")):
            for modal_tok in ("NSAlert(", ".runModal(", ".beginSheetModal("):
                if modal_tok in code:
                    errors.append(
                        f"L18 {rel}: Overlay/ and Annotations/ must never call {modal_tok} (prefer non-blocking UI & single-step Undo)"
                    )

        # L19: Enforce atomic file writes in Capture exporters.
        if rel in capture_exporter_files:
            check_atomic_file_writes(rel, code, errors)

        # L21: Route all app activation, window front-ordering, font panel, and beeps through AppPresentation.
        if rel != "Core/AppPresentation.swift":
            for pres_tok in (
                "NSApp.activate(",
                "NSSound.beep(",
                ".makeKeyAndOrderFront(",
                ".orderFrontRegardless(",
            ):
                if pres_tok in code:
                    errors.append(
                        f"L21 {rel}: direct {pres_tok} call bypasses Core/AppPresentation.swift (breaks silent non-intrusive tests)"
                    )
            if re.search(r"(?<!AppPresentation)\.orderFrontFontPanel\(", code):
                errors.append(
                    f"L21 {rel}: direct .orderFrontFontPanel( call bypasses Core/AppPresentation.swift (breaks silent non-intrusive tests)"
                )

    snip_code = strip_comments((SOURCES / "Capture" / "SnipController.swift").read_text(encoding="utf-8"))
    if "self.sharingType = .none" not in snip_code:
        errors.append("L9 Capture/SnipController.swift: SnipWindow.init must enforce self.sharingType = .none")

    if errors:
        for err in errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    rule_count = 20 if args.skip_prose_ban else 21
    print(f"Architecture invariant audit: {rule_count} rules verified across {len(swift_files)} Swift files (0 violations)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
