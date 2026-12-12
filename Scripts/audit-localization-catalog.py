#!/usr/bin/env python3
"""Self-contained localization catalog, runtime key-reference, and metadata auditor."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path


EXPECTED_LOCALES = [
    "en",
    "zh-Hans",
    "zh-Hant",
    "ja",
    "ko",
    "de",
    "fr",
    "es-ES",
    "es-419",
    "pt-BR",
]

SWIFT_KEY_CALL = re.compile(
    r'(?:AppLocalization\.(?:string|format)|(?<!\w)localized|(?<!\w)text|(?<!\w)actionBtn)'
    r'\s*\(\s*"([a-z][a-z0-9_]*(?:\.[a-z0-9_]+)+)"'
)

CODE_BLOCK_RE = re.compile(r"###\s+2\.(\d)\s+[^\n]+\n+```text\n(.*?)\n```", re.DOTALL)
FIELD_LIMITS = {
    "1": ("App Name", 30),
    "2": ("Subtitle", 30),
    "3": ("Promotional Text", 170),
    "4": ("Description", 4000),
    "5": ("Keywords", 100),
    "6": ("What's New", 4000),
}


def audit_catalog(catalog_path: Path, locales: list[str]) -> set[str]:
    data = json.loads(catalog_path.read_text(encoding="utf-8"))
    if data.get("sourceLanguage") != "en":
        raise ValueError(f"{catalog_path}: sourceLanguage must be 'en'")
    strings = data.get("strings")
    if not isinstance(strings, dict) or not strings:
        raise ValueError(f"{catalog_path}: missing strings map")

    expected = set(locales)
    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        present = set(locs.keys())
        if present != expected:
            raise ValueError(f"{catalog_path}: key {key!r} locales {sorted(present)} != {sorted(expected)}")
        for locale in locales:
            unit = locs[locale].get("stringUnit", {})
            if unit.get("state") != "translated" or not unit.get("value", "").strip():
                raise ValueError(f"{catalog_path}: key {key!r} / {locale} is not translated or empty")
    print(f"Catalog audit: {len(strings)} keys verified across {len(locales)} locales")
    return set(strings.keys())


def audit_runtime_keys(source_dir: Path, catalog_keys: set[str]) -> None:
    missing: list[str] = []
    scanned = 0
    for path in sorted(source_dir.rglob("*.swift")):
        scanned += 1
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
            for match in SWIFT_KEY_CALL.finditer(line):
                key = match.group(1)
                if key not in catalog_keys:
                    missing.append(f"{path}:{lineno}: missing catalog key {key!r}")
    if missing:
        raise ValueError("Runtime localization key audit failed:\n" + "\n".join(missing))
    print(f"Runtime key audit: {scanned} Swift files, 0 missing catalog keys")


def audit_metadata(metadata_dir: Path) -> None:
    files = sorted(metadata_dir.glob("*-app-store-metadata.md"))
    if len(files) != 10:
        raise ValueError(f"Expected 10 App Store metadata files in {metadata_dir}, found {len(files)}")

    for path in files:
        text = path.read_text(encoding="utf-8")
        blocks = {m.group(1): m.group(2) for m in CODE_BLOCK_RE.finditer(text)}
        if set(blocks.keys()) != set(FIELD_LIMITS.keys()):
            raise ValueError(f"{path}: expected 6 metadata blocks (2.1..2.6), found {sorted(blocks.keys())}")

        if "TBD" in blocks["4"]:
            raise ValueError(f"{path}: Description still contains placeholder 'TBD'")
        if "DemoType" in blocks["4"] or "DemoType" in blocks["6"]:
            raise ValueError(f"{path}: App Store metadata must not advertise excluded DemoType feature")

        # Extract recorded character counts in Section 4 table rows
        sec4_idx = text.find("## 4.")
        sec5_idx = text.find("## 5.")
        sec4_text = text[sec4_idx:sec5_idx] if sec4_idx != -1 and sec5_idx != -1 else ""
        recorded_counts = [
            int(raw.replace(",", "").replace(".", "").replace("\u00a0", "").replace(" ", ""))
            for raw in re.findall(r"^\|[^|]+\|\s*([0-9][0-9.,\u00a0 ]*)\s*\|", sec4_text, flags=re.MULTILINE)
        ]
        if recorded_counts and len(recorded_counts) != 6:
            raise ValueError(f"{path}: expected 6 character-count rows in §4, found {len(recorded_counts)}")

        for idx, key in enumerate(["1", "2", "3", "4", "5", "6"]):
            label, limit = FIELD_LIMITS[key]
            actual = len(blocks[key])
            if actual == 0 or actual > limit:
                raise ValueError(f"{path}: {label} length {actual} exceeds limit {limit}")
            if recorded_counts and recorded_counts[idx] != actual:
                raise ValueError(
                    f"{path}: §4 {label} recorded count {recorded_counts[idx]} != actual {actual}"
                )
    print(f"Metadata audit: {len(files)} App Store metadata files verified (limits + exact §4 counts)")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--catalog",
        type=Path,
        default=Path("Sources/ZoomItMacCore/Resources/Localizable.xcstrings"),
    )
    parser.add_argument("--source-dir", type=Path, default=Path("Sources/ZoomItMacCore"))
    parser.add_argument("--metadata-dir", type=Path, default=Path("docs/app-store/metadata"))
    args = parser.parse_args()

    try:
        keys = audit_catalog(args.catalog, EXPECTED_LOCALES)
        audit_runtime_keys(args.source_dir, keys)
        audit_metadata(args.metadata_dir)
    except ValueError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
