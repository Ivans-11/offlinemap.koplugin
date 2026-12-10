"""Synthetic tile payloads and map containers for focused regression tests."""
import gzip
import shutil
import sqlite3
import struct
from PIL import Image
from make_demo import create as create_demo, varint, write_mbtiles, write_pmtiles, pmtiles_directory, write_gpkg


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


def create_tiles(out):
    images = [("lossy", "RGB", False), ("lossless", "RGB", True), ("alpha", "RGBA", False)]
    for name, mode, lossless in images:
        Image.new(mode, (256, 256), (64, 128, 192, 128) if mode == "RGBA" else (64, 128, 192)).save(
            out / f"{name}.webp", lossless=lossless)
    # MVT: water polygon with a hole, a buffered road, and two point features.
    road = field(1, b"transportation") + field(5, 256) + field(15, 2)
    road += field(3, b"class") + field(3, b"name")
    road += field(4, field(1, b"primary")) + field(4, field(1, b"Main Road"))
    road += field(2, field(2, bytes([0, 0, 1, 1])) + field(3, 2)
                  + field(4, bytes.fromhex("092780020ad00400")))
    vector = (bytes.fromhex("1a2f78020a05776174657212211803221d0928281ab0030000b003af03000f0978b7021a00c001c0010000bf010f288002")
              + field(3, road)
              + bytes.fromhex("1a1878020a03706f69120c1801220809505009e002e002288002"))
    (out / "tile.pbf").write_bytes(vector)
    (out / "tile.gz").write_bytes(gzip.compress(vector))
    (out / "oversized.gz").write_bytes(gzip.compress(b"x" * (4 * 1024 * 1024 + 1)))
    (out / "feature-limit.pbf").write_bytes(field(3, field(2, b"") * 8001))
    for count in (40000, 40001):
        geometry = varint(count * 8 + 1) + b"\0\0" * count
        (out / f"vertices-{count}.pbf").write_bytes(
            field(3, field(2, field(3, 1) + field(4, geometry))))

    (out / "labels.pbf").write_bytes(named_layer("poi", [(128, 128), (1, 1)])
                                    + named_layer("place", [(128, 128), (128, 200)]))
    (out / "bad-labels.pbf").write_bytes(named_layer("place", [(128, 128)], bad_index=True))


def create_mbtiles(out):
    # Storage variants reuse the demo grid; only their container layout differs.
    create_demo(out / "xyz.mbtiles", image_format="JPEG")
    with sqlite3.connect(out / "xyz.mbtiles") as db:
        db.execute("UPDATE metadata SET value='xyz' WHERE name='scheme'")
        db.execute("UPDATE tiles SET tile_row=-tile_row-1")
        db.execute("UPDATE tiles SET tile_row=(1 << zoom_level)+tile_row")
    shutil.copyfile(out / "tms.mbtiles", out / "normalized.mbtiles")
    with sqlite3.connect(out / "normalized.mbtiles") as db:
        db.executescript("""
            ALTER TABLE tiles RENAME TO original;
            CREATE TABLE images AS SELECT rowid AS tile_id, tile_data FROM original;
            CREATE TABLE map AS SELECT zoom_level, tile_column, tile_row, rowid AS tile_id FROM original;
            DROP TABLE original;
            CREATE VIEW tiles AS SELECT zoom_level, tile_column, tile_row, tile_data
                FROM map JOIN images USING (tile_id);
        """)
    for scheme in ("tms", "xyz"):
        tiles = [(3, 2, 2, named_layer("poi", [(128, 128)])),
                 (2, 1, 1, named_layer("place", [(64, 64)])),
                 (1, 0, 0, named_layer("place", [(161, 160)])), (3, 3, 2, b"broken")]
        write_mbtiles(out / f"search-{scheme}.mbtiles", [("format", "pbf"), ("scheme", scheme)],
                      tiles, scheme=scheme)
    # Exact matches arrive after 60 prefix matches; distance breaks ties.
    points = [(f"Parkside {i}", i, 128) for i in range(60)]
    points += [("Park", 230, 128), ("Park", 129, 128), ("South Park", 128, 128),
               ('A "quoted" place', 128, 129)]
    write_mbtiles(out / "ranked.mbtiles", [("format", "pbf"), ("scheme", "xyz")],
                  [(8, x, y, named_layer("poi", [(128, 128)], names=(name, "公园")))
                   for name, x, y in points], scheme="xyz")
    write_mbtiles(out / "sparse.mbtiles", [("format", "png"), ("center", "NaN,0,2"), ("bounds", "broken")],
                  [(z, 1, 2**z-3, b"\x00\x01\xff\x00") for z in (2, 4)])
    write_mbtiles(out / "empty.mbtiles", [("format", "png")], [])
    write_mbtiles(out / "broken.mbtiles", [], [])
    with sqlite3.connect(out / "broken.mbtiles") as db:
        db.execute("DROP TABLE tiles")
    (out / "invalid.mbtiles").write_bytes(b"not a sqlite database")


def create_pmtiles(out):
    metadata = {"name": "Test map", "attribution": "Test source"}
    with sqlite3.connect(out / "tms.mbtiles") as db:
        png = db.execute("SELECT tile_data FROM tiles LIMIT 1").fetchone()[0]
    write_pmtiles(out / "raster.pmtiles", [(0, 1, png), (3, 4, png), (20, 1, png)], metadata=metadata)
    write_pmtiles(out / "leaf.pmtiles", [(0, 1, png), (3, 4, png), (20, 1, png)], leaf=True, compressed=True, metadata=metadata)
    write_pmtiles(out / "hilbert.pmtiles", [(i, 1, str(i).encode()) for i in range(21)], metadata=metadata)
    last_id = (4**23 - 1) // 3 - 1
    write_pmtiles(out / "large-id.pmtiles", [(last_id, 1, png)], minzoom=22, maxzoom=22, metadata=metadata)
    write_pmtiles(out / "search.pmtiles", [(0, 1, named_layer("place", [(128, 128)])),
                                          (13, 1, named_layer("poi", [(128, 128)]))],
                  compressed=True, leaf=True, tile_type=1, metadata=metadata)
    for name, offset, replacement in [("version", 7, b"\2"), ("compression", 97, b"\3"),
                                      ("offset", 8, b"\xff" * 8), ("bad-directory", 127, b"\xff" * 8)]:
        broken = bytearray((out / "raster.pmtiles").read_bytes())
        broken[offset:offset+len(replacement)] = replacement
        (out / (name + ".pmtiles")).write_bytes(broken)
    (out / "truncated.pmtiles").write_bytes((out / "raster.pmtiles").read_bytes()[:-1])
    # A root pointer cycling back to the same leaf must terminate at the depth limit.
    cycle = pmtiles_directory([(0, 0, 0, 5)])
    assert len(cycle) == 5
    broken = bytearray((out / "raster.pmtiles").read_bytes()[:127])
    struct.pack_into('<8Q', broken, 8, 127, 5, 132, 0, 132, 5, 137, 0)
    (out / "cycle.pmtiles").write_bytes(broken + cycle + cycle)
    broken = bytearray((out / "leaf.pmtiles").read_bytes())
    broken[127] = 0
    (out / "bad-gzip.pmtiles").write_bytes(broken)


def create_gemf(out):
    # Two sources; the first range is 2x2 (column-major), split mid-range.
    header = struct.pack('>3I', 4, 256, 2)
    for source, name in ((7, b'First'), (9, b'Second')):
        header += struct.pack('>2I', source, len(name)) + name
    header += struct.pack('>I', 2)
    index_offset = len(header) + 64
    header += struct.pack('>6IQ', 2, 1, 2, 0, 1, 7, index_offset)
    header += struct.pack('>6IQ', 2, 1, 1, 0, 0, 9, index_offset + 48)
    payload_offset = index_offset + 60
    index = b''.join(struct.pack('>QI', payload_offset+i, 1) for i in range(5))
    archive = header + index + b'ABCDE'
    (out / 'split.gemf').write_bytes(archive[:-3])
    (out / 'split.gemf-1').write_bytes(archive[-3:])
    (out / 'missing.gemf').write_bytes(archive[:-3])
    (out / 'bad.gemf').write_bytes(archive[:index_offset-8] + b'\xff'*8 + archive[index_offset:])


def create_gpkg(out):
    with sqlite3.connect(out / 'tms.mbtiles') as db:
        png = db.execute('SELECT tile_data FROM tiles LIMIT 1').fetchone()[0]
    write_gpkg(out / 'region.gpkg', [(2,1,1,png), (3,2,2,png)], 'Region')
    with sqlite3.connect(out / 'region.gpkg') as db:
        half = 20037508.342789244
        db.execute('UPDATE gpkg_tile_matrix_set SET min_x=?,min_y=0,max_x=0,max_y=?', (-half/2,half/2))
        db.execute('UPDATE gpkg_contents SET min_x=?,min_y=0,max_x=0,max_y=?', (-half/2,half/2))
        db.execute('UPDATE tiles SET tile_column=tile_column-(1 << (zoom_level-2)), '
                   'tile_row=tile_row-(1 << (zoom_level-2)), zoom_level=zoom_level+5')
        db.execute('UPDATE gpkg_tile_matrix SET matrix_width=(1 << (zoom_level-2)), '
                   'matrix_height=(1 << (zoom_level-2)),zoom_level=zoom_level+5')
        # A quoted SQL identifier and two independent maps in one file.
        db.execute('ALTER TABLE tiles RENAME TO "region""map"')
        for table in ('gpkg_contents', 'gpkg_tile_matrix_set', 'gpkg_tile_matrix'):
            db.execute(f'UPDATE {table} SET table_name=?', ('region"map',))
        db.execute('CREATE TABLE second AS SELECT * FROM "region""map"')
        db.execute("INSERT INTO gpkg_contents SELECT 'second',data_type,'Second',description,last_change,"
                   'min_x,min_y,max_x,max_y,srs_id FROM gpkg_contents')
        db.execute("INSERT INTO gpkg_tile_matrix_set SELECT 'second',srs_id,min_x,min_y,max_x,max_y FROM gpkg_tile_matrix_set")
        db.execute("INSERT INTO gpkg_tile_matrix SELECT 'second',zoom_level,matrix_width,matrix_height,"
                   'tile_width,tile_height,pixel_x_size,pixel_y_size FROM gpkg_tile_matrix')
    for name, sql in [('projection', 'UPDATE gpkg_spatial_ref_sys SET organization_coordsys_id=27700 WHERE srs_id=3857'),
                      ('unaligned', 'UPDATE gpkg_tile_matrix_set SET min_x=min_x+1000,max_x=max_x+1000')]:
        shutil.copyfile(out / 'region.gpkg', out / f'{name}.gpkg')
        with sqlite3.connect(out / f'{name}.gpkg') as db:
            db.execute(sql)

    # Geographic and WGS84 UTM matrices use source-specific level numbers.
    for name, code, origin, pixel, shape in [
        ("geographic", 4326, (-180, 90), 360/512, (2,1)),
        ("utm", 32631, (440000, 5420000), 10, (2,2)),
    ]:
        write_gpkg(out / f"{name}.gpkg", [(0,x,y,png) for x in range(shape[0]) for y in range(shape[1])], name)
        with sqlite3.connect(out / f"{name}.gpkg") as db:
            db.execute('UPDATE gpkg_spatial_ref_sys SET organization_coordsys_id=? WHERE srs_id=3857', (code,))
            db.execute('UPDATE gpkg_tile_matrix_set SET min_x=?,min_y=?,max_x=?,max_y=?',
                       (origin[0],origin[1]-shape[1]*256*pixel,origin[0]+shape[0]*256*pixel,origin[1]))
            db.execute('UPDATE gpkg_tile_matrix SET zoom_level=7,matrix_width=?,matrix_height=?,pixel_x_size=?,pixel_y_size=?',
                       (*shape,pixel,pixel))
            db.execute('UPDATE tiles SET zoom_level=7')


def create_gpkg_places(out):
    shutil.copyfile(out / 'region.gpkg', out / 'places.gpkg')
    def point(x,y,srs=4326,big=False,z=False,envelope=False):
        order = '>' if big else '<'
        header = b'GP\x00' + bytes([(0 if big else 1) + (2 if envelope else 0)]) + struct.pack(order+'i',srs)
        if envelope:
            header += struct.pack(order+'4d',x,x,y,y)
        return header + struct.pack(order+'BI',0 if big else 1,1001 if z else 1) + struct.pack(order+('3d' if z else '2d'),x,y,*([10] if z else []))
    with sqlite3.connect(out / 'places.gpkg') as db:
        db.execute('CREATE TABLE gpkg_geometry_columns (table_name TEXT,column_name TEXT,geometry_type_name TEXT,srs_id INTEGER,z INTEGER,m INTEGER)')
        db.execute('CREATE TABLE "poi\"\"table" (id INTEGER PRIMARY KEY, geom BLOB, name TEXT, "name:zh" TEXT)')
        db.execute('CREATE TABLE utm_places (id INTEGER PRIMARY KEY, geom BLOB, title TEXT)')
        db.execute("INSERT INTO gpkg_spatial_ref_sys VALUES ('UTM',32631,'EPSG',32631,'unused in fixture',NULL)")
        for table,srs in [('poi"table',4326),('utm_places',32631)]:
            db.execute("INSERT INTO gpkg_contents(table_name,data_type,identifier,srs_id) VALUES (?,'features',?,?)", (table,table,srs))
            db.execute("INSERT INTO gpkg_geometry_columns VALUES (?,'geom','POINT',?,2,0)",(table,srs))
        db.executemany('INSERT INTO "poi\"\"table" VALUES (?,?,?,?)', [
            (1,point(2.2945,48.8584), 'Tower', '铁塔'),
            (2,point(2.5,48.8,big=True,z=True,envelope=True), 'Tower Garden','花园'),
            (3,b'broken','Broken',None),
            (4,point(1,1,srs=3857),'Wrong SRS',None),
            (5,point(float('nan'),1),'Invalid',None),
            (6,point(1,1),None,None),
        ])
        db.execute('INSERT INTO utm_places VALUES (1,?,?)',
                   (point(448252.0013753649,5411954.909947274,32631),'UTM Tower'))
        # Distinct base-map zoom sets exercise cache isolation and result zoom choice.
        db.execute('DELETE FROM second WHERE zoom_level=8')
        db.execute("DELETE FROM gpkg_tile_matrix WHERE table_name='second' AND zoom_level=8")


def create_osmpbf(out):
    import zlib
    def zz(n):
        return n * 2 if n >= 0 else -n * 2 - 1
    def packed(n, vals):
        return field(n, b"".join(varint(v) for v in vals))
    def blob(kind, payload, compressed=False):
        content = field(2, len(payload)) + field(3, zlib.compress(payload)) if compressed else field(1, payload)
        header = field(1, kind.encode()) + field(3, len(content))
        return struct.pack('>I', len(header)) + header + content
    header = field(4, b'OsmSchema-V0.6') + field(4, b'DenseNodes')
    header += field(1, b''.join(field(n, zz(v)) for n, v in [(1,-1000000000),(2,1000000000),(3,1000000000),(4,-1000000000)]))
    strings = ['', 'name', 'name:zh', 'Lake', '测试湖泊', 'type', 'multipolygon', 'outer', 'natural', 'water', 'Tower', 'Corner']
    table = field(1, b''.join(field(1, v.encode()) for v in strings))
    # Exact IDs beyond Lua number precision; negative coordinate/ID deltas and offsets.
    ids = [2**53+1, 2**53+2, 2**53+4, 2**53+3]
    coords = [(-1000000,-1000000),(-1000000,1000000),(1000000,1000000),(1000000,-1000000)]
    def deltas(vals):
        return [zz(v-(vals[i-1] if i else 0)) for i,v in enumerate(vals)]
    dense = packed(1, deltas(ids)) + packed(8,deltas([p[0] for p in coords])) + packed(9,deltas([p[1] for p in coords]))
    tagless = dense + field(10,b'')  # legal empty keys_vals
    dense += packed(10,[1,11,0,0,0,0])
    node = field(1,zz(7)) + field(8,zz(1000)) + field(9,zz(-1000)) + field(2,1) + packed(3,[10])
    way = field(1,10) + packed(8,deltas(ids+[ids[0]]))
    relation = field(1,20) + packed(2,[1,2,5,8]) + packed(3,[3,4,6,9])
    relation += field(8,7) + packed(9,[zz(10)]) + field(10,1)
    group = field(2,dense) + field(1,node) + field(3,way) + field(4,relation)
    block = field(2,group) + table + field(17,1000) + field(19,(-2000) % 2**64) + field(20,3000)
    # A separate tagless block checks the empty dense-tag array independently.
    tagless_block=table+field(2,field(2,tagless))
    (out / 'tagless.pbf').write_bytes(blob('OSMHeader',header)+blob('OSMData',tagless_block))
    for compressed in [False,True]:
        (out / ('compressed.osm.pbf' if compressed else 'raw.pbf')).write_bytes(blob('OSMHeader',header,compressed)+blob('OSMData',block,compressed))
    # Small malformed archives exercise error paths without oversized allocations.
    cases = {
        'feature': blob('OSMHeader',field(4,b'HistoricalInformation')),
        'truncated': blob('OSMHeader',header)+blob('OSMData',block)[:-1],
        'no-header': blob('OSMData',block),
        'strings': blob('OSMHeader',header)+blob('OSMData',field(1,field(1,b'wrong'))),
        'array': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(2,packed(1,[2])+packed(8,[0])))),
        'varint': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(1,bytes([8])+bytes([255])*10))),
        'header-size': struct.pack('>I',65536),
        'dense-tags': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(2,tagless+packed(10,[1,10])))),
        'string-id': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(1,node+packed(2,[999])+packed(3,[1])))),
        'deleted': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(1,node+field(4,field(6,0))))),
        'delta-overflow': blob('OSMHeader',header)+blob('OSMData',table+field(2,field(2,packed(1,[zz(2**63-1),2])+packed(8,[0,0])+packed(9,[0,0])))),
    }
    for name,content in [('compression',field(4,b'x')),('inflate-size',field(2,16*1024*1024+1)+field(3,b'x')),
                         ('zlib',field(2,10)+field(3,b'bad'))]:
        h=field(1,b'OSMHeader')+field(3,len(content))
        cases[name]=struct.pack('>I',len(h))+h+content
    for name,data in cases.items():
        (out / ('bad-'+name+'.pbf')).write_bytes(data)


def create(out):
    create_demo(out / "tms.mbtiles")
    for extension in ("pmtiles", "gemf", "gpkg"):
        create_demo(out / f"demo.{extension}")
    create_tiles(out)
    create_mbtiles(out)
    create_pmtiles(out)
    create_gemf(out)
    create_gpkg(out)
    create_gpkg_places(out)
    create_osmpbf(out)
    (out / "cache" / "offlinemap").mkdir(parents=True)
