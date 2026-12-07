#!/usr/bin/env python3
"""Generate synthetic MBTiles (not a geographic basemap); requires Pillow."""
import argparse
import io
import sqlite3
from pathlib import Path
from PIL import Image, ImageDraw


def create(path, *, image_format="PNG", scheme="tms", normalized=False):
    # Refuse to overwrite user map files.
    with path.open("xb"):
        pass
    with sqlite3.connect(path) as db:
        db.execute("CREATE TABLE metadata (name TEXT PRIMARY KEY, value TEXT)")
        db.executemany("INSERT INTO metadata VALUES (?, ?)", [
            ("name", "OfflineMap synthetic test grid"),
            ("format", "png" if image_format == "PNG" else "jpg"),
            ("scheme", scheme), ("center", "0,0,2"),
            ("bounds", "-180,-85,180,85"),
            ("attribution", "Synthetic test grid; no geographic map data."),
        ])
        if normalized:
            db.executescript("""
                CREATE TABLE map (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_id TEXT,
                    PRIMARY KEY (zoom_level, tile_column, tile_row));
                CREATE TABLE images (tile_id TEXT PRIMARY KEY, tile_data BLOB);
                CREATE VIEW tiles AS SELECT zoom_level, tile_column, tile_row, tile_data
                    FROM map JOIN images USING (tile_id);
            """)
        else:
            db.execute("""CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER,
                tile_row INTEGER, tile_data BLOB, PRIMARY KEY (zoom_level,tile_column,tile_row))""")
        for z in range(4):
            for x in range(2 ** z):
                for y in range(2 ** z):
                    # Leave one hole to exercise missing tiles at the edge.
                    if z == 3 and x == 0 and y == 0:
                        continue
                    im = Image.new("RGB", (256, 256), (220 - y * 12, 240 - x * 12, 220))
                    draw = ImageDraw.Draw(im)
                    draw.rectangle((0, 0, 255, 255), outline="black", width=2)
                    for p in (64, 128, 192):
                        draw.line((p, 0, p, 255), fill="gray")
                        draw.line((0, p, 255, p), fill="gray")
                    draw.text((12, 12), f"XYZ z={z} x={x} y={y}", fill="black")
                    draw.text((12, 34), "NORTH / UP", fill="black")
                    draw.line((128, 110, 128, 60), fill="black", width=4)
                    draw.polygon(((128, 52), (120, 68), (136, 68)), fill="black")
                    buffer = io.BytesIO()
                    im.save(buffer, format=image_format)
                    row = 2 ** z - 1 - y if scheme == "tms" else y
                    if normalized:
                        key = f"{z}/{x}/{y}"
                        db.execute("INSERT INTO map VALUES (?, ?, ?, ?)", (z, x, row, key))
                        db.execute("INSERT INTO images VALUES (?, ?)", (key, buffer.getvalue()))
                    else:
                        db.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)", (z, x, row, buffer.getvalue()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--format", choices=["PNG", "JPEG"], default="PNG")
    parser.add_argument("--scheme", choices=["tms", "xyz"], default="tms")
    parser.add_argument("--normalized", action="store_true")
    args = parser.parse_args()
    create(args.output, image_format=args.format, scheme=args.scheme, normalized=args.normalized)
    print(args.output)
