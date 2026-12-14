#!/usr/bin/env python3
"""Audit App Store Connect metadata files for locale coverage, char limits, and AI-claim boundaries."""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
METADATA_DIR = ROOT / "docs" / "app-store" / "metadata"

EXPECTED_LOCALES = [
    "en-US",
    "zh-Hans",
    "zh-Hant",
    "ja",
    "ko",
    "de-DE",
    "fr-FR",
    "es-ES",
    "es-MX",
    "pt-BR",
]

FIELD_SPECS = [
    (
        "app_name",
        "App Name",
        30,
        r"(?:2\.1\b|App\s*Name|App\s*名称|App\s*名稱)",
    ),
    (
        "subtitle",
        "Subtitle",
        30,
        r"(?:2\.2\b|Subtitle|副标题|副標題)",
    ),
    (
        "promotional_text",
        "Promotional Text",
        170,
        r"(?:2\.3\b|Promotional\s*Text|推广文本|推廣文字)",
    ),
    (
        "description",
        "Description",
        4000,
        r"(?:2\.4\b|Description|描述)",
    ),
    (
        "keywords",
        "Keywords",
        100,
        r"(?:2\.5\b|Keywords|关键词|關鍵字)",
    ),
    (
        "whats_new",
        "What's New",
        4000,
        r"(?:2\.6\b|What's\s*New|此版本的新增内容|此版本的新功能)",
    ),
]

NEGATION_RE = re.compile(
    r"(?:"
    r"does\s+not\s+(?:claim|include|have|contain|provide|use)"
    r"|no\s+built-?in\s+ai"
    r"|not\s+(?:claim|include)\s+built-?in\s+ai"
    r"|不宣称|不宣稱|不包含|没有内置|沒有內建"
    r"|うたう製品ではありません|内蔵していません"
    r"|없습니다"
    r"|keine\s+integrierte\s+ki"
    r"|n[’']intègre\s+ni\s+ia"
    r"|no\s+incluye\s+ia\s+integrada"
    r"|não\s+inclui\s+ia\s+integrada"
    r")",
    re.IGNORECASE,
)

FALSE_AI_CLAIM_PATTERNS = [
    re.compile(r"\bbuilt-?in\s+ai\b", re.IGNORECASE),
    re.compile(r"\bai-?powered\b", re.IGNORECASE),
    re.compile(r"\bpowered\s+by\s+ai\b", re.IGNORECASE),
    re.compile(r"\bai\s+(?:assistant|engine|model|copilot)\b", re.IGNORECASE),
    re.compile(r"\b(?:cloud|on-?device|native)\s+ai\b", re.IGNORECASE),
    re.compile(r"(?:内置|內建)\s*(?:AI|人工智能|人工智慧)", re.IGNORECASE),
    re.compile(r"AI\s*(?:驱动|驅動|助手|引擎|模型)", re.IGNORECASE),
    re.compile(r"AI\s*(?:内蔵|搭載|アシスタント)", re.IGNORECASE),
    re.compile(r"(?:내장\s*AI|AI\s*(?:기반|탑재|어시스턴트))", re.IGNORECASE),
    re.compile(r"(?:integrierte\s+KI|KI-gestützt|KI-Assistent)", re.IGNORECASE),
    re.compile(r"(?:IA\s+intégrée|propulsé\s+par\s+l[’']IA|assistant\s+IA)", re.IGNORECASE),
    re.compile(r"(?:IA\s+integrada|impulsado\s+por\s+IA|asistente\s+de\s+IA|assistente\s+de\s+IA)", re.IGNORECASE),
]

AUDIT_PROSE_HEADER_RE = re.compile(r"^##\s+[01]\.", re.MULTILINE)


def extract_field(text: str, heading_pattern: str) -> str | None:
    pattern = re.compile(
        rf"^###\s+[^\n]*{heading_pattern}[^\n]*\n+```(?:text)?\n(.*?)\n```",
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(text)
    if not match:
        return None
    return match.group(1)


def check_false_ai_claims(rel: str, field_label: str, value: str, errors: list[str]) -> None:
    for line in value.splitlines():
        if NEGATION_RE.search(line):
            continue
        for pat in FALSE_AI_CLAIM_PATTERNS:
            if pat.search(line):
                errors.append(
                    f"{rel} [{field_label}]: forbidden built-in AI claim matched /{pat.pattern}/ in: {line.strip()}"
                )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--forbid-audit-prose",
        action="store_true",
        help="Fail if ## 0. or ## 1. agent-audit/checklist headers remain in metadata files.",
    )
    args = parser.parse_args()

    errors: list[str] = []
    if not METADATA_DIR.is_dir():
        print(f"FAIL: metadata directory not found: {METADATA_DIR}", file=sys.stderr)
        return 1

    checked_files = 0
    for locale in EXPECTED_LOCALES:
        path = METADATA_DIR / f"{locale}-app-store-metadata.md"
        rel = path.relative_to(ROOT).as_posix()
        if not path.is_file():
            errors.append(f"{rel}: missing shipping locale metadata file")
            continue

        checked_files += 1
        text = path.read_text(encoding="utf-8")

        if args.forbid_audit_prose:
            for m in AUDIT_PROSE_HEADER_RE.finditer(text):
                line_no = text[: m.start()].count("\n") + 1
                errors.append(f"{rel}:{line_no}: audit/checklist header '{m.group(0)}' is forbidden under --forbid-audit-prose")

        for _, label, limit, heading_pattern in FIELD_SPECS:
            value = extract_field(text, heading_pattern)
            if value is None:
                errors.append(f"{rel}: missing fenced block for {label}")
                continue
            char_count = len(value)
            if char_count == 0:
                errors.append(f"{rel}: {label} must not be empty")
            elif char_count > limit:
                errors.append(f"{rel}: {label} exceeds App Store Connect limit ({char_count} > {limit})")
            check_false_ai_claims(rel, label, value, errors)

    if errors:
        for err in errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    mode = " (audit-prose forbidden)" if args.forbid_audit_prose else ""
    print(f"App Store metadata audit: {checked_files}/10 locales verified (0 violations){mode}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
