#!/usr/bin/env python3
"""Build the plugin ZIP, demo maps, checksums and CHANGELOG release notes."""
import argparse
import hashlib
import re
from pathlib import Path
import tempfile
import zipfile
from make_demo import create


def extract_notes(changelog, version):
    matches = []
    for section in re.split(r"(?m)^##[ \t]+", changelog)[1:]:
        heading, _, body = section.partition("\n")
        heading = heading.strip()
        if heading == f"[{version}]" or heading.startswith(f"[{version}] - "):
            matches.append(body.strip())
    if len(matches) != 1 or not matches[0]:
        raise ValueError(f"CHANGELOG.md must contain exactly one non-empty ## [{version}] section")
    return matches[0]


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="Require this release tag to match VERSION")
    args = parser.parse_args()
    version = (root / "VERSION").read_text().strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        parser.error("VERSION must be a stable semantic version, e.g. 0.1.0")
    if args.tag is not None and args.tag != f"v{version}":
        parser.error(f"tag {args.tag!r} does not match VERSION (v{version})")
    try:
        notes = extract_notes((root / "CHANGELOG.md").read_text(encoding="utf-8"), version)
    except ValueError as error:
        parser.error(str(error))

    dist = root / "dist"
    dist.mkdir(exist_ok=True)
    output = dist / f"offlinemap.koplugin-v{version}.zip"
    sources = [root / "main.lua", root / "_meta.lua", *sorted((root / "offlinemap").rglob("*.lua"))]
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sources:
            entry = zipfile.ZipInfo("offlinemap.koplugin/" + path.relative_to(root).as_posix(), (2026, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, path.read_bytes())
    with tempfile.TemporaryDirectory(prefix="demo-", dir=dist) as temp:
        for name in ("demo.mbtiles", "demo.pmtiles", "demo.gemf", "demo.gpkg"):
            demo = Path(temp) / name
            create(demo)
            demo.replace(dist / name)
    (dist / "release-notes.md").write_text(notes + "\n", encoding="utf-8")
    (dist / "SHA256SUMS").write_text("".join(
        f"{hashlib.sha256(asset.read_bytes()).hexdigest()}  {asset.name}\n"
        for asset in (output, dist / "demo.mbtiles", dist / "demo.pmtiles", dist / "demo.gemf", dist / "demo.gpkg")
    ))
    print(output)
