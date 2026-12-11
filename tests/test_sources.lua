local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local MBTiles = require("offlinemap/formats/mbtiles")
local Renderer = require("offlinemap/render/renderer")

test("MBTiles uses a read-only connection and copies binary tile data", function()
    local map = MBTiles.open(dir .. "/sparse.mbtiles")
    local tile = map:getTile(2, 1, 1)
    eq(tile, "\0\1\255\0")
    assert(not pcall(map.db.exec, map.db, "DELETE FROM tiles"))
    eq(tonumber(map.db:rowexec("SELECT count(*) FROM tiles")), 2)
    map:close(); map:close()
    eq(tile, "\0\1\255\0") -- survives statement reset and connection close
    assert(not pcall(MBTiles.open, dir .. "/does_not_exist.mbtiles"))
    assert(not io.open(dir .. "/does_not_exist.mbtiles", "rb"))
end)
test("TMS, XYZ, PNG, JPEG and normalized tiles views", function()
    for _, name in ipairs({"tms", "xyz", "normalized"}) do
        local map = MBTiles.open(dir .. "/" .. name .. ".mbtiles")
        local bytes = map:getTile(2, 1, 0)
        local row = name == "xyz" and 0 or 3
        local hex = bytes:gsub(".", function(c) return string.format("%02X", c:byte()) end)
        eq(hex, map.db:rowexec("SELECT hex(tile_data) FROM tiles WHERE zoom_level=2 AND tile_column=1 AND tile_row=" .. row))
        eq(map:getTile(2, -3, 0), bytes)
        eq(map:getTile(2, 1, -1), nil)
        eq(map:getTile(3, 0, 0), nil)
        eq(map.start.z, 2); near(map.start.x, 2); near(map.start.y, 2)
        eq(map.format, name == "xyz" and "jpeg" or "png")
        map:close()
    end
end)
test("vector format recognition and invalid databases", function()
    local map = MBTiles.open(dir .. "/search-tms.mbtiles")
    eq(map.kind, "vector"); assert(Renderer.supports(map:info())); map:close()
    for _, name in ipairs({"empty", "broken", "invalid"}) do
        assert(not pcall(MBTiles.open, dir .. "/" .. name .. ".mbtiles"))
    end
end)
test("PMTiles directories, gzip, Hilbert coordinates, runs and malformed archives", function()
    local Source = require("offlinemap/map_source")
    local supported, err = pcall(Source.open, dir .. "/book.epub")
    assert(not supported); eq(err, "Unsupported map file format: epub.")
    -- User demos share the drawn grid but exercise both container writers.
    local mb = Source.open(dir .. "/tms.mbtiles")
    for _, extension in ipairs({"pmtiles", "gemf", "gpkg"}) do
        local map = Source.open(dir .. "/demo." .. extension)
        eq(map:info().name, mb:info().name); assert(Renderer.supports(map:info()))
        eq(Source.contains(map,0,0),true)
        for z = 0, 3 do
            for x = 0, 2^z - 1 do
                for y = 0, 2^z - 1 do eq(map:getTile(z,x,y), mb:getTile(z,x,y)) end
            end
        end
        if map.eachTile then
            local count, previous = 0, math.huge
            map:eachTile(function(z) assert(z <= previous); previous=z; count=count+1 end)
            eq(count, 84)
            count=0; map:eachTile(function() count=count+1; return false end); eq(count, 1)
        end
        map:close(); map:close()
    end
    mb:close()
    for _, name in ipairs({"raster", "leaf"}) do
        local map = Source.open(dir .. "/" .. name .. ".pmtiles")
        eq(map:info().name, "Test map"); eq(map:info().attribution, "Test source")
        eq(map.kind, "raster"); eq(table.concat(map.zooms, ","), "0,1,2")
        local png = map:getTile(0, 0, 0)
        eq(Renderer.dimensions(png), 256)
        eq(map:getTile(1, 0, 0), nil) -- ID 1 is absent
        eq(map:getTile(1, 1, 1), png); eq(map:getTile(1, -1, 0), png)
        eq(map:getTile(2, 0, 0), png); eq(map:getTile(2, 1, 0), png) -- run crosses zooms
        eq(map:getTile(2, 3, 0), png); eq(map:getTile(2, 0, -1), nil)
        local count, previous = 0, math.huge
        map:eachTile(function(z, x, y, data)
            assert(z <= previous); previous=z; count=count+1
            eq(data, png); eq(map:getTile(z, x, y), data)
        end)
        eq(count, 6)
        count=0; map:eachTile(function() count=count+1; return false end); eq(count, 1)
        map:close(); map:close()
    end
    local map = Source.open(dir .. "/hilbert.pmtiles")
    local positions = {{0,0}, {1,0}, {1,1}, {0,1}, {0,2}, {0,3}, {1,3}, {1,2},
        {2,2}, {2,3}, {3,3}, {3,2}, {3,1}, {2,1}, {2,0}, {3,0}}
    for i, p in ipairs(positions) do eq(map:getTile(2, p[1], p[2]), tostring(i + 4)) end
    map:eachTile(function(z, x, y, data) eq(map:getTile(z,x,y), data) end)
    map:close()
    map = Source.open(dir .. "/large-id.pmtiles")
    eq(table.concat(map.zooms, ","), "22"); assert(map:getTile(22, 2^22-1, 0))
    map:eachTile(function(z,x,y) eq(z,22); eq(x,2^22-1); eq(y,0) end)
    map:close()
    for _, name in ipairs({"version", "compression", "offset", "bad-directory", "truncated", "cycle", "bad-gzip"}) do
        assert(not pcall(Source.open, dir .. "/" .. name .. ".pmtiles"))
    end
end)

test("GEMF range ordering, source selection and split volume boundaries", function()
    local Source = require("offlinemap/map_source")
    local path = dir .. "/split.gemf"
    eq(#Source.list(path), 2)
    local map = Source.open(path, 7)
    eq(map:getTile(2,1,0), "A"); eq(map:getTile(2,1,1), "B")
    eq(map:getTile(2,2,0), "C"); eq(map:getTile(2,-2,1), "D")
    eq(map:getTile(2,0,0), nil)
    eq(Source.contains(map,-45,60),true); eq(Source.contains(map,170,-60),false)
    map:close()
    map = Source.open(path, 9); eq(map:getTile(2,1,0), "E"); map:close()
    assert(not pcall(Source.open, path, 10))
    assert(not pcall(Source.open, dir .. "/bad.gemf"))
    map = Source.open(dir .. "/missing.gemf")
    local ok, err = pcall(map.getTile, map, 2,2,0)
    assert(not ok); eq(err, "Missing or unreadable GEMF volume."); map:close()
end)
test("GeoPackage local grids map source levels to XYZ and reject unsupported projections", function()
    local Source = require("offlinemap/map_source")
    local path = dir .. "/region.gpkg"
    eq(#Source.list(path), 2)
    local map = Source.open(path, 'region"map')
    eq(table.concat(map.zooms, ","), "2,3")
    eq(map.start.z, 2); near(map.start.x, 1.5); near(map.start.y, 1.5)
    local data = map:getTile(2,1,1)
    assert(data); eq(map:getTile(3,2,2), data); eq(map:getTile(2,0,0), nil)
    assert(not pcall(map.db.exec, map.db, 'DELETE FROM "region""map"'))
    map:close()
    map = Source.open(path, "second"); eq(map:getTile(2,1,1),data); map:close()
    assert(not pcall(Source.open, dir .. "/projection.gpkg"))
    map = Source.open(dir .. "/unaligned.gpkg")
    assert(map:getTile(2,1,1).raster_grid); map:close()
    for _, name in ipairs({"geographic", "utm"}) do
        map = Source.open(dir .. "/" .. name .. ".gpkg")
        local start = map.start
        eq(Source.contains(map,require("offlinemap/geo").unproject(start.x,start.y,start.z)),true)
        eq(Source.contains(map,170,-70),name=="geographic") -- This fixture covers the whole world.
        local request = map:getTile(start.z,math.floor(start.x),math.floor(start.y))
        assert(request.raster_grid); eq(request.level.level,7)
        local mapper = map.grid:mapper(request,256)
        local x,y = mapper(math.floor(start.x%1*256),math.floor(start.y%1*256))
        eq(x,0); eq(y,0)
        assert(map:readTile(request.level,x,y))
        map:close()
    end
end)
