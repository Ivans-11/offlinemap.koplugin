-- GeoPackage image pyramids aligned to the Web Mercator XYZ tile grid.
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local SQ3 = require("lua-ljsqlite3/init")
local ffi = require("ffi")
local GPKG = {}
GPKG.__index = GPKG
local WORLD = 2 * math.pi * 6378137
local function check(value, message)
    if not value then error(_(message or "Invalid GeoPackage tile matrix."), 0) end
    return value
end
local function quote(name) return '"' .. name:gsub('"', '""') .. '"' end
local function integer(value)
    value = tonumber(value)
    return Geo.finite(value) and value >= 0 and value == math.floor(value) and value
end
local function aligned(value)
    local rounded = math.floor(value + 0.5)
    check(math.abs(value - rounded) < 1e-6, "GeoPackage tile grid is not aligned to XYZ.")
    return rounded
end
local function maps(db)
    local result = {}
    local stmt = db:prepare([[SELECT c.table_name, c.identifier FROM gpkg_contents c
        JOIN gpkg_tile_matrix_set t ON t.table_name=c.table_name AND t.srs_id=c.srs_id
        JOIN gpkg_spatial_ref_sys s ON s.srs_id=t.srs_id
        WHERE c.data_type='tiles' AND upper(s.organization)='EPSG' AND s.organization_coordsys_id=3857
        ORDER BY c.table_name LIMIT 257]])
    for row in stmt:rows() do
        local name = type(row[2]) == "string" and row[2]:find("%S") and row[2] or row[1]
        result[#result+1] = {id=row[1], name=name}
    end
    stmt:close()
    check(#result > 0, "GeoPackage has no EPSG:3857 image tile tables.")
    check(#result <= 256, "GeoPackage has too many tile tables.")
    return result
end
function GPKG.list(path)
    local db = SQ3.open(path, "ro")
    local ok, result = pcall(maps, db)
    db:close()
    if not ok then error(result, 0) end
    return result
end
function GPKG.open(path, layer)
    local self = setmetatable({path=path, format="image", kind="raster", levels={}, zooms={}}, GPKG)
    local ok, err = pcall(function()
        self.db = SQ3.open(path, "ro")
        self.db:exec("PRAGMA cache_size=-1024; PRAGMA busy_timeout=100;")
        self.maps = maps(self.db)
        if layer == nil then layer = self.maps[1].id end
        for _, entry in ipairs(self.maps) do if entry.id == layer then self.selected = entry end end
        check(self.selected, "Map source is unavailable.")
        local table_name = quote(layer)
        local bounds = self.db:prepare("SELECT min_x,min_y,max_x,max_y FROM gpkg_tile_matrix_set WHERE table_name=?")
        local row = bounds:bind(layer):step()
        local minx, miny, maxx, maxy = tonumber(row[1]), tonumber(row[2]), tonumber(row[3]), tonumber(row[4])
        bounds:close()
        check(Geo.finite(minx) and Geo.finite(miny) and Geo.finite(maxx) and Geo.finite(maxy)
            and minx < maxx and miny < maxy)
        local matrices = self.db:prepare([[SELECT zoom_level,matrix_width,matrix_height,
            tile_width,tile_height,pixel_x_size,pixel_y_size FROM gpkg_tile_matrix WHERE table_name=? LIMIT 257]])
        matrices:bind(layer)
        local probe = self.db:prepare("SELECT tile_column,tile_row FROM " .. table_name .. " WHERE zoom_level=? LIMIT 1")
        local count = 0
        for m in matrices:rows() do
            count = count + 1; check(count <= 256)
            local level, width, height = integer(m[1]), integer(m[2]), integer(m[3])
            local tw, th, px, py = integer(m[4]), integer(m[5]), tonumber(m[6]), tonumber(m[7])
            check(level and width and height and width > 0 and height > 0 and tw and th and tw > 0 and th > 0
                and Geo.finite(px) and Geo.finite(py) and px > 0 and py > 0)
            check(tw <= 1024 and th <= 1024, "Invalid image tile, or dimensions exceed 1024 pixels.")
            local span = tw * px
            check(Geo.finite(span) and span > 0)
            local z = math.floor(math.log(WORLD / span) / math.log(2) + 0.5)
            check(z >= 0 and z <= 22, "GeoPackage tile resolution is outside supported zoom levels (0–22).")
            local expected = WORLD / 2^z
            check(math.abs(span / expected - 1) < 1e-8 and math.abs(th*py / expected - 1) < 1e-8,
                "GeoPackage tile grid is not aligned to XYZ.")
            local x0, y0 = aligned((minx + WORLD/2) / expected), aligned((WORLD/2 - maxy) / expected)
            check(x0 >= 0 and y0 >= 0 and x0 + width <= 2^z and y0 + height <= 2^z)
            check(math.abs((maxx-minx) / expected - width) < 1e-6
                and math.abs((maxy-miny) / expected - height) < 1e-6)
            check(not self.levels[z])
            self.levels[z] = {level=level, x=x0, y=y0, width=width, height=height}
            local tile = probe:reset():bind(level):step()
            if tile then
                local x, y = integer(tile[1]), integer(tile[2])
                check(x and y and x < width and y < height, "Invalid tile coordinates.")
                self.zooms[#self.zooms+1] = z
                if not self.start or z < self.start.z then self.start = {z=z, x=x0+x+0.5, y=y0+y+0.5} end
            end
        end
        matrices:close(); probe:close()
        check(#self.zooms > 0, "No tiles found at supported zoom levels (0–22).")
        table.sort(self.zooms)
        self.table_name = table_name
        self.tile_stmt = self.db:prepare("SELECT substr(tile_data,1,4194305) FROM " .. table_name
            .. " WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1")
    end)
    if not ok then self:close(); error(err, 0) end
    return self
end
function GPKG:getTile(z, x, y)
    local level = self.levels[z]
    if not level then return nil end
    x, y = x % 2^z - level.x, y - level.y
    if x < 0 or y < 0 or x >= level.width or y >= level.height then return nil end
    local row = self.tile_stmt:reset():bind(level.level, x, y):step()
    local blob = row and row[1]
    local data = blob and ffi.string(blob[1], blob[2])
    self.tile_stmt:reset()
    return data
end
function GPKG:eachTile(visit)
    local stmt = self.db:prepare("SELECT tile_column,tile_row,substr(tile_data,1,4194305) FROM "
        .. self.table_name .. " WHERE zoom_level=?")
    local ok, err = pcall(function()
        for i = #self.zooms, 1, -1 do
            local z = self.zooms[i]
            local level = self.levels[z]
            stmt:reset():bind(level.level)
            for row in stmt:rows() do
                local x, y, blob = integer(row[1]), integer(row[2]), row[3]
                check(x and y and x < level.width and y < level.height, "Invalid tile coordinates.")
                if visit(z, x+level.x, y+level.y, blob and ffi.string(blob[1],blob[2]) or "") == false then return end
            end
        end
    end)
    stmt:close()
    if not ok then error(err, 0) end
end
function GPKG:info()
    return {name=self.selected.name, format=self.format, kind=self.kind, zooms=self.zooms}
end
function GPKG:close()
    if self.db then self.db:close(); self.db = nil end
end
return GPKG
