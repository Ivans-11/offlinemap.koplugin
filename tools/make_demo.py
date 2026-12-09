#!/usr/bin/env python3
"""Generate synthetic MBTiles or PMTiles demo grids; requires Pillow."""
import argparse
import io
import gzip
import json
import sqlite3
import struct
from pathlib import Path
from PIL import Image, ImageDraw


def varint(value):
    result = bytearray()
    while value > 127:
        result.append((value & 127) | 128)
        value >>= 7
    return bytes(result) + bytes([value])


def write_mbtiles(path, metadata, tiles, *, scheme="tms"):
    with path.open("xb"):
        pass
    with sqlite3.connect(path) as db:
        db.execute("CREATE TABLE metadata (name TEXT PRIMARY KEY, value TEXT)")
        db.executemany("INSERT INTO metadata VALUES (?, ?)", metadata)
        db.execute("CREATE TABLE tiles (zoom_level, tile_column, tile_row, tile_data, "
                   "PRIMARY KEY(zoom_level,tile_column,tile_row))")
        for z, x, y, data in tiles:
            row = 2**z - 1 - y if scheme == "tms" else y
            db.execute("INSERT INTO tiles VALUES (?, ?, ?, ?)", (z, x, row, data))


def tile_id(z, x, y):
    """XYZ coordinate to PMTiles' zoom-prefixed Hilbert ID."""
    result = (4**z - 1) // 3
    scale = 2**z // 2
    while scale:
        rx, ry = bool(x & scale), bool(y & scale)
        result += scale * scale * ((3 * rx) ^ ry)
        if not ry:
            if rx:
                x, y = scale - 1 - x, scale - 1 - y
            x, y = y, x
        scale //= 2
    return result


def pmtiles_directory(entries):
    # PMTiles v3 directory columns, using explicit Hilbert IDs in the fixtures.
    result = varint(len(entries))
    previous = 0
    for entry in entries:
        result += varint(entry[0] - previous)
        previous = entry[0]
    for column in (1, 3):
        for entry in entries:
            result += varint(entry[column])
    for i, (_, _, offset, length) in enumerate(entries):
        contiguous = i > 0 and offset == entries[i - 1][2] + entries[i - 1][3]
        result += varint(0 if contiguous else offset + 1)
    return bytes(result)


def write_pmtiles(path, tiles, *, leaf=False, compressed=False, tile_type=2, minzoom=0, maxzoom=2,
                  metadata=None, center_zoom=None):
    encode = gzip.compress if compressed else bytes
    payload, entries = bytearray(), []
    for tile_id, run, data in tiles:
        data = encode(data)
        entries.append((tile_id, run, len(payload), len(data)))
        payload.extend(data)
    leaves = b""
    if leaf:
        leaves = encode(pmtiles_directory(entries))
        root = encode(pmtiles_directory([(tiles[0][0], 0, 0, len(leaves))]))
    else:
        root = encode(pmtiles_directory(entries))
    metadata = encode(json.dumps(metadata or {}, ensure_ascii=False, separators=(",", ":")).encode())
    header = bytearray(127)
    header[:8] = b"PMTiles\3"
    metadata_offset = 127 + len(root)
    leaf_offset = metadata_offset + len(metadata)
    tile_offset = leaf_offset + len(leaves)
    struct.pack_into('<11Q', header, 8, 127, len(root), metadata_offset, len(metadata),
                     leaf_offset, len(leaves), tile_offset, len(payload),
                     sum(run for _, run, _ in tiles), len(tiles), len(tiles))
    header[96:102] = bytes([1, 2 if compressed else 1, 2 if compressed else 1,
                            tile_type, minzoom, maxzoom])
    struct.pack_into('<4i', header, 102, -1800000000, -850000000, 1800000000, 850000000)
    header[118] = maxzoom if center_zoom is None else center_zoom
    struct.pack_into('<2i', header, 119, 0, 0)
    with path.open("xb") as archive:
        archive.write(header + root + metadata + leaves + payload)


NAME = "OfflineMap synthetic test grid"
ATTRIBUTION = "Synthetic test grid; no geographic map data."


def tiles(image_format):
    for z in range(4):
        for x in range(2**z):
            for y in range(2**z):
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
                yield z, x, y, buffer.getvalue()


def create(path, *, image_format="PNG"):
    image_type = "png" if image_format == "PNG" else "jpg"
    if path.suffix.lower() == ".mbtiles":
        metadata = [("name", NAME), ("format", image_type), ("scheme", "tms"),
                    ("center", "0,0,2"), ("bounds", "-180,-85,180,85"),
                    ("attribution", ATTRIBUTION)]
        write_mbtiles(path, metadata, tiles(image_format))
    elif path.suffix.lower() == ".pmtiles":
        entries = sorted((tile_id(z, x, y), 1, data) for z, x, y, data in tiles(image_format))
        write_pmtiles(path, entries, tile_type=2 if image_format == "PNG" else 3,
                      minzoom=0, maxzoom=3, center_zoom=2,
                      metadata={"name": NAME, "attribution": ATTRIBUTION})
    else:
        raise ValueError("Output must end in .mbtiles or .pmtiles")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--format", choices=["PNG", "JPEG"], default="PNG")
    args = parser.parse_args()
    create(args.output, image_format=args.format)
    print(args.output)
