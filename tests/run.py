#!/usr/bin/env python3
"""Run focused plugin tests using temporary MBTiles fixtures."""
import argparse
import gzip
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from PIL import Image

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
    for name, mode, lossless in [("lossy", "RGB", False), ("lossless", "RGB", True), ("alpha", "RGBA", False)]:
        Image.new(mode, (256, 256), (64, 128, 192, 128) if mode == "RGBA" else (64, 128, 192)).save(
            out / f"{name}.webp", lossless=lossless)
    # MVT: water polygon with a hole, a buffered road, and two point features.
    vector = bytes.fromhex(
        "1a2f78020a05776174657212211803221d0928281ab0030000b003af03000f0978b7021a00c001c0010000bf010f288002"
        "1a2378020a0e7472616e73706f72746174696f6e120c18022208092780020ad00400288002"
        "1a1878020a03706f69120c1801220809505009e002e002288002")
    (out / "tile.pbf").write_bytes(vector)
    (out / "tile.gz").write_bytes(gzip.compress(vector))
    (out / "oversized.gz").write_bytes(gzip.compress(b"x" * (4 * 1024 * 1024 + 1)))
    def varint(value):
        result = bytearray()
        while value > 127:
            result.append((value & 127) | 128)
            value >>= 7
        return bytes(result) + bytes([value])

    def field(number, value):
        if isinstance(value, int):
            return varint(number * 8) + varint(value)
        return varint(number * 8 + 2) + varint(len(value)) + value

    def named_layer(name, points, bad_index=False, names=("Town & Lake", "湖边镇")):
        layer = field(1, name.encode()) + field(5, 256) + field(15, 2)
        for x, y in points:
            tags = bytes([0, 9 if bad_index else 1, 1, 2])
            geometry = varint(9) + varint(x * 2) + varint(y * 2)
            layer += field(2, field(2, tags) + field(3, 1) + field(4, geometry))
        layer += field(3, b"name") + field(3, b"name:zh")
        # A numeric value before the strings must not shift the tag indices.
        layer += field(4, field(5, 7)) + field(4, field(1, names[0].encode()))
        layer += field(4, field(1, names[1].encode()))
        return field(3, layer)

    (out / "feature-limit.pbf").write_bytes(field(3, field(2, b"") * 8001))
    for count in (40000, 40001):
        geometry = varint(count * 8 + 1) + b"\0\0" * count
        (out / f"vertices-{count}.pbf").write_bytes(
            field(3, field(2, field(3, 1) + field(4, geometry))))

    (out / "labels.pbf").write_bytes(named_layer("poi", [(128, 128), (1, 1)])
                                    + named_layer("place", [(128, 128), (128, 200)]))
    (out / "bad-labels.pbf").write_bytes(named_layer("place", [(128, 128)], bad_index=True))
    for scheme in ("tms", "xyz"):
        with sqlite3.connect(out / f"search-{scheme}.mbtiles") as db:
            db.execute("CREATE TABLE metadata (name, value)")
            db.executemany("INSERT INTO metadata VALUES (?, ?)", [("format", "pbf"), ("scheme", scheme)])
            db.execute("CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data)")
            for z, x, y, data in [(3, 2, 2, named_layer("poi", [(128, 128)])),
                                  (2, 1, 1, named_layer("place", [(64, 64)])),
                                  (1, 0, 0, named_layer("place", [(161, 160)])), (3, 3, 2, b"broken")]:
                db.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)",
                           (z, x, 2**z-1-y if scheme == "tms" else y, data))
    (out / "cache" / "offlinemap").mkdir(parents=True)
    with sqlite3.connect(out / "ranked.mbtiles") as db:
        db.execute("CREATE TABLE metadata (name, value)")
        db.executemany("INSERT INTO metadata VALUES (?, ?)", [("format", "pbf"), ("scheme", "xyz")])
        db.execute("CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data)")
        points = [(f"Parkside {i}", i, 128) for i in range(60)]
        # Exact matches arrive after 60 prefix matches; distance breaks ties.
        points += [("Park", 230, 128), ("Park", 129, 128), ("South Park", 128, 128),
                   ('A "quoted" place', 128, 129)]
        for name, x, y in points:
            db.execute("INSERT INTO tiles VALUES (8, ?, ?, ?)",
                       (x, y, named_layer("poi", [(128, 128)], names=(name, "公园"))))
    for name in ["sparse", "empty", "broken"]:
        with sqlite3.connect(out / f"{name}.mbtiles") as db:
            db.execute("CREATE TABLE metadata (name TEXT, value TEXT)")
            db.execute("CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data, PRIMARY KEY(zoom_level,tile_column,tile_row))")
            if name == "broken":
                db.execute("DROP TABLE tiles")
                continue
            db.execute("INSERT INTO metadata VALUES ('format', 'png')")
            if name == "sparse":
                db.executemany("INSERT INTO metadata VALUES (?, ?)", [("center", "NaN,0,2"), ("bounds", "broken")])
                for z in (2, 4):
                    db.execute("INSERT INTO tiles VALUES (?,1,2,?)", (z, b"\x00\x01\xff\x00"))
    (out / "invalid.mbtiles").write_bytes(b"not a sqlite database")
    sources = [root / "main.lua", root / "_meta.lua", *sorted((root / "offlinemap").rglob("*.lua"))]
    subprocess.run([args.luajit, "tests/test_core.lua", str(out),
                    str(args.koreader_base.resolve()), *map(str, sources)], cwd=root, check=True)
