#!/usr/bin/env python3
"""Run focused plugin tests using temporary MBTiles fixtures."""
import argparse
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
from make_demo import create

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--luajit", default=os.environ.get("LUAJIT", "luajit"))
parser.add_argument("--koreader-base", type=Path, default=os.environ.get("KOREADER_BASE"))
args = parser.parse_args()
if not args.koreader_base:
    parser.error("pass --koreader-base or set KOREADER_BASE to the KOReader base source directory")

with tempfile.TemporaryDirectory(prefix="offlinemap-tests-") as temp:
    out = Path(temp)
    create(out / "tms.mbtiles")
    create(out / "xyz.mbtiles", scheme="xyz", image_format="JPEG")
    create(out / "normalized.mbtiles", normalized=True)
    for name in ["sparse", "vector", "empty", "broken"]:
        with sqlite3.connect(out / f"{name}.mbtiles") as db:
            db.execute("CREATE TABLE metadata (name TEXT, value TEXT)")
            db.execute("CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data, PRIMARY KEY(zoom_level,tile_column,tile_row))")
            if name == "broken":
                db.execute("DROP TABLE tiles")
                continue
            fmt = "pbf" if name == "vector" else "png"
            db.execute("INSERT INTO metadata VALUES ('format', ?)", (fmt,))
            if name == "sparse":
                db.executemany("INSERT INTO metadata VALUES (?, ?)", [("center", "NaN,0,2"), ("bounds", "broken")])
            if name != "empty":
                levels = (2, 4) if name == "sparse" else (2,)
                for z in levels:
                    db.execute("INSERT INTO tiles VALUES (?,1,2,?)", (z, b"\x00\x01\xff\x00"))
    (out / "invalid.mbtiles").write_bytes(b"not a sqlite database")
    sources = [root / "main.lua", root / "_meta.lua", *sorted((root / "offlinemap").rglob("*.lua"))]
    subprocess.run([args.luajit, "tests/test_core.lua", str(out),
                    str(args.koreader_base.resolve()), *map(str, sources)], cwd=root, check=True)
