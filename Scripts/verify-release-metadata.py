#!/usr/bin/env python3
"""Check published download paths against the newest changelog entry and optional Git tag."""
import argparse
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--tag", help="Tag being packaged, for example v1.0.1")
parser.add_argument("--notes", type=Path, help="Write the current changelog entry for GitHub Releases")
args = parser.parse_args()

changelog = (root / "CHANGELOG.md").read_text(encoding="utf-8")
entries = re.split(r"^## v(\d+\.\d+\.\d+)\b[^\n]*\n", changelog, flags=re.M)
if len(entries) < 3 or not entries[2].strip():
    raise SystemExit("Missing current changelog entry")
version, notes = entries[1], entries[2].strip()
tag = f"v{version}"
if args.tag and args.tag != tag:
    raise SystemExit(f"Release tag {args.tag} differs from changelog {tag}")
if len(entries) > 3 and tuple(map(int, version.split("."))) <= tuple(map(int, entries[3].split("."))):
    raise SystemExit(f"{tag} must be newer than v{entries[3]}")

base = "https://github.com/AdgaiWalker/Dorazoom/releases"
assets = {f"{base}/download/{tag}/DoraZoom-{version}-macOS.{ext}" for ext in ("dmg", "zip")}
assets.add(f"{base}/download/{tag}/DoraZoom-Extension-{version}.zip")
assets.add(f"{base}/download/{tag}/SHA256SUMS.txt")
release = f"{base}/tag/{tag}"
for name in ("README.md", "website/dist/index.html", "website/dist/support/index.html"):
    text = (root / name).read_text(encoding="utf-8")
    links = set(re.findall(re.escape(base) + r'/(?:download|tag)/[^"\s)]+', text))
    required = {release, f"{base}/download/{tag}/SHA256SUMS.txt"} if "/support/" in name else assets | {release}
    if not required <= links or links - (assets | {release}):
        raise SystemExit(f"{name}: inconsistent {tag} release links: {sorted(links ^ required)}")
    versions = set(re.findall(r"DoraZoom(?: for Mac ·)? v?(\d+\.\d+\.\d+)", text, re.I))
    if versions != {version}:
        raise SystemExit(f"{name}: displayed versions {versions} differ from {version}")

cask_path = root / "Casks/dorazoom.rb"
if not cask_path.exists():
    raise SystemExit("Missing Casks/dorazoom.rb")
cask_text = cask_path.read_text(encoding="utf-8")
cask_ver_match = re.search(r'^\s*version\s+"(\d+\.\d+\.\d+)"', cask_text, flags=re.M)
if not cask_ver_match or cask_ver_match.group(1) != version:
    found = cask_ver_match.group(1) if cask_ver_match else None
    raise SystemExit(f"Casks/dorazoom.rb: version {found!r} differs from {version!r}")
expected_cask_url = f"{base}/download/v#{{version}}/DoraZoom-#{{version}}-macOS.dmg"
if f'url "{expected_cask_url}"' not in cask_text:
    raise SystemExit(f"Casks/dorazoom.rb: must reference official DMG URL {expected_cask_url}")
if not re.search(r'^\s*sha256\s+"[0-9a-f]{64}"', cask_text, flags=re.M):
    raise SystemExit("Casks/dorazoom.rb: missing valid 64-char hex sha256")

if args.notes:
    args.notes.write_text(f"## DoraZoom {version}\n\n{notes}\n\n", encoding="utf-8")
print(f"PASS: {tag} changelog, README, Cask and website downloads agree")
