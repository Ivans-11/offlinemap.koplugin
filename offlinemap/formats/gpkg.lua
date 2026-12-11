-- GeoPackage storage and metadata. RasterGrid handles native grids and projections.
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local SQ3 = require("lua-ljsqlite3/init")
local ffi = require("ffi")
local GPKG = {}
GPKG.__index = GPKG
local Projection = require("offlinemap/render/projection")
local Grid = require("offlinemap/render/raster_grid")
local function check(value, message)
    if not value then error(_(message or "Invalid GeoPackage tile matrix."), 0) end
    return value
end
local function quote(name) return '"' .. name:gsub('"', '""') .. '"' end
local function integer(value)
    value = tonumber(value)
    return Geo.finite(value) and value >= 0 and value == math.floor(value) and value
end
local function maps(db)
    local result = {}
    local stmt = db:prepare([[SELECT c.table_name, c.identifier, s.organization, s.organization_coordsys_id FROM gpkg_contents c
        JOIN gpkg_tile_matrix_set t ON t.table_name=c.table_name AND t.srs_id=c.srs_id
        JOIN gpkg_spatial_ref_sys s ON s.srs_id=t.srs_id
        WHERE c.data_type='tiles'
        ORDER BY c.table_name LIMIT 257]])
    for row in stmt:rows() do
        local name = type(row[2]) == "string" and row[2]:find("%S") and row[2] or row[1]
        result[#result+1] = {id=row[1], name=name, organization=row[3], code=tonumber(row[4])}
    end
    stmt:close()
    check(#result > 0, "GeoPackage has no image tile tables.")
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
        self.crs = Projection.get(self.selected.organization, self.selected.code)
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
            -- Edge tiles may extend past the advertised bounds (e.g. GDAL exports).
            check((maxx-minx)/(tw*px) <= width+1e-6 and (maxy-miny)/(th*py) <= height+1e-6)
            local tile = probe:reset():bind(level):step()
            if tile then
                local x, y = integer(tile[1]), integer(tile[2])
                check(x and y and x < width and y < height, "Invalid tile coordinates.")
                self.levels[#self.levels+1] = {level=level, width=width, height=height,
                    tw=tw, th=th, px=px, py=py, first_x=x, first_y=y}
            end
        end
        matrices:close(); probe:close()
        check(#self.levels > 0, "No tiles found at supported zoom levels (0–22).")
        self.table_name = table_name
        self.tile_stmt = self.db:prepare("SELECT substr(tile_data,1,4194305) FROM " .. table_name
            .. " WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1")
        self.grid = Grid.new(self.crs, {minx=minx,miny=miny,maxx=maxx,maxy=maxy}, self.levels,
            function(level,x,y) return self:readTile(level,x,y) end)
        self.start, self.zooms = self.grid.start, self.grid.zooms
        self.search_id = self.selected.id
        -- Optional feature metadata must not prevent browsing a valid raster map.
        local found,tables,skipped = pcall(require("offlinemap/formats/gpkg_places").tables,self.db)
        self.point_tables = found and tables or {}
        self.skipped_tables = found and skipped or 1
        self.searchable = #self.point_tables > 0
    end)
    if not ok then self:close(); error(err, 0) end
    return self
end
function GPKG:getTile(z,x,y) return self.grid:tile(z,x,y) end
function GPKG:contains(lon,lat)
    local x,y = self.crs.forward(lon,lat)
    if not x then return false end
    local b = self.grid.bounds
    return x >= b.minx and x <= b.maxx and y >= b.miny and y <= b.maxy
end
function GPKG:readTile(level,x,y)
    local row = self.tile_stmt:reset():bind(level.level, x, y):step()
    local blob = row and row[1]
    local data = blob and ffi.string(blob[1], blob[2])
    self.tile_stmt:reset()
    return data
end
function GPKG:eachPlace(visit)
    return self.skipped_tables + require("offlinemap/formats/gpkg_places").each(
        self.db,self.point_tables,visit,self.zooms[#self.zooms])
end
function GPKG:info()
    return {name=self.selected.name, format=self.format, kind=self.kind, zooms=self.zooms}
end
function GPKG:close()
    if self.db then self.db:close(); self.db = nil end
end
return GPKG
