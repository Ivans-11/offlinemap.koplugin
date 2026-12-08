local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local SQ3 = require("lua-ljsqlite3/init")
local ffi = require("ffi")
local MBTiles = {}
MBTiles.__index = MBTiles

-- Provider contract: info(), getTile(z,x,y), close(). getTile uses XYZ,
-- and returns encoded bytes; renderers decide how to interpret those bytes.
function MBTiles.open(path)
    local self = setmetatable({ path = path }, MBTiles)
    local ok, err = pcall(function()
        self.db = SQ3.open(path, "ro")
        self.db:exec("PRAGMA cache_size=-1024; PRAGMA busy_timeout=100;")
        self.metadata = {}
        local metadata = self.db:prepare("SELECT name, value FROM metadata LIMIT 256")
        for row in metadata:rows() do
            self.metadata[row[1]] = row[2]
        end
        metadata:close()
        -- Works with both a tiles table and a normalized tiles view.
        -- Probe each zoom via the tile index, avoiding a full-database GROUP BY.
        self.zooms = {}
        local probe = self.db:prepare("SELECT 1 FROM tiles WHERE zoom_level=? LIMIT 1")
        for z = 0, 22 do
            if probe:reset():bind(z):step() then self.zooms[#self.zooms + 1] = z end
        end
        probe:close()
        assert(#self.zooms > 0, _("No tiles found at supported zoom levels (0–22)."))
        self.scheme = (self.metadata.scheme or "tms"):lower()
        assert(self.scheme == "tms" or self.scheme == "xyz", _.format("Unsupported tile scheme: %s", self.scheme))
        self.format = (self.metadata.format or ""):lower()
        if self.format == "jpg" then self.format = "jpeg" end
        if self.format == "" then
            local sample = self.db:rowexec("SELECT hex(substr(tile_data,1,12)) FROM tiles LIMIT 1") or ""
            if sample:sub(1, 16) == "89504E470D0A1A0A" then self.format = "png"
            elseif sample:sub(1, 4) == "FFD8" then self.format = "jpeg"
            elseif sample:sub(1, 8) == "52494646" and sample:sub(17, 24) == "57454250" then self.format = "webp"
            else self.format = "unknown" end
        end
        self.kind = (self.format == "pbf" or self.format == "mvt") and "vector" or "raster"
        self.start = self:initialView()
        -- Copy at most 4 MiB + 1: the renderer reports oversized tiles without
        -- loading an arbitrarily large BLOB into Lua memory.
        self.tile_stmt = self.db:prepare([[SELECT substr(tile_data,1,4194305) FROM tiles
            WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1]])
    end)
    if not ok then self:close(); error(err, 0) end
    return self
end

function MBTiles:info()
    local name = self.metadata.name
    if not name or not name:find("%S") then name = "MBTiles Map" end
    return { name = name,
        format = self.format, kind = self.kind, zooms = self.zooms,
        attribution = self.metadata.attribution, bounds = self.metadata.bounds }
end

function MBTiles:initialView()
    local center = Geo.numbers(self.metadata.center, 3)
    local bounds = Geo.numbers(self.metadata.bounds, 4)
    local z = self.zooms[1]
    if center and center[1] >= -180 and center[1] <= 180 and math.abs(center[2]) <= Geo.max_lat then
        local distance = math.huge
        for _, level in ipairs(self.zooms) do
            if math.abs(level - center[3]) < distance then z, distance = level, math.abs(level - center[3]) end
        end
        local x, y = Geo.project(center[1], center[2], z)
        return { z = z, x = x, y = y }
    end
    if bounds and bounds[1] >= -180 and bounds[3] <= 180 and bounds[1] < bounds[3]
        and bounds[2] >= -90 and bounds[4] <= 90 and bounds[2] < bounds[4] then
        local x, y = Geo.project((bounds[1] + bounds[3]) / 2, (bounds[2] + bounds[4]) / 2, z)
        return { z = z, x = x, y = y }
    end
    -- Missing/bad metadata: start at an actual tile rather than (0,0).
    local column, row = self.db:rowexec("SELECT tile_column, tile_row FROM tiles WHERE zoom_level=" .. z .. " LIMIT 1")
    local x, y = tonumber(column), tonumber(row)
    assert(x and y and x >= 0 and y >= 0 and x < 2 ^ z and y < 2 ^ z, _("Invalid tile coordinates."))
    if self.scheme == "tms" then y = Geo.tmsRow(y, z) end
    return { z = z, x = x + 0.5, y = y + 0.5 }
end

function MBTiles:getTile(z, x, y)
    if y < 0 or y >= 2 ^ z then return nil end
    x = x % 2 ^ z
    if self.scheme == "tms" then y = Geo.tmsRow(y, z) end
    local row = self.tile_stmt:reset():bind(z, x, y):step()
    local blob = row and row[1]
    -- LJSQLite3 BLOBs are borrowed pointers, valid only until step/reset.
    local data = blob and ffi.string(blob[1], blob[2])
    self.tile_stmt:reset()
    return data
end

-- Visit detailed tiles first; returning false stops the scan. BLOBs are copied
-- before invoking the callback, just like getTile().
function MBTiles:eachTile(visit)
    local stmt = self.db:prepare([[SELECT tile_column, tile_row, substr(tile_data,1,4194305)
        FROM tiles WHERE zoom_level=?]])
    local ok, err = pcall(function()
        for i = #self.zooms, 1, -1 do
            local z = self.zooms[i]
            stmt:reset():bind(z)
            for row in stmt:rows() do
                local x, y, blob = tonumber(row[1]), tonumber(row[2]), row[3]
                assert(x and y and x >= 0 and y >= 0 and x < 2 ^ z and y < 2 ^ z, _("Invalid tile coordinates."))
                if self.scheme == "tms" then y = Geo.tmsRow(y, z) end
                if visit(z, x, y, blob and ffi.string(blob[1], blob[2]) or "") == false then return end
            end
        end
    end)
    stmt:close()
    if not ok then error(err, 0) end
end

function MBTiles:close()
    if self.db then self.db:close(); self.db = nil end
end
return MBTiles
