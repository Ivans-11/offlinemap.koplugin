-- Local PMTiles v3 archives. Directories use delta-coded Hilbert tile IDs.
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local PMTiles = {}
PMTiles.__index = PMTiles
local MAX_BYTES, MAX_INTEGER = 4 * 1024 * 1024, 9007199254740991
local function check(value, message, ...)
    if not value then error(_.format(message or "Invalid PMTiles archive.", ...), 0) end
    return value
end
local function uint(data, pos, count)
    local value = 0
    for i = pos + count - 1, pos, -1 do value = value * 256 + data:byte(i) end
    check(value <= MAX_INTEGER)
    return value
end
local function coordinate(data, pos)
    local n = uint(data, pos, 4)
    return (n >= 2147483648 and n - 4294967296 or n) / 1e7
end
local function firstID(z) return (4 ^ z - 1) / 3 end
local function rotate(n, x, y, rx, ry)
    if ry == 0 then
        if rx == 1 then x, y = n - 1 - x, n - 1 - y end
        x, y = y, x
    end
    return x, y
end
local function tileID(z, x, y)
    local id, scale = firstID(z), 2 ^ (z - 1)
    while scale >= 1 do
        local rx, ry = math.floor(x / scale) % 2, math.floor(y / scale) % 2
        local quadrant = rx == 0 and ry or 3 - ry
        id = id + scale * scale * quadrant
        x, y = rotate(scale, x, y, rx, ry)
        scale = scale / 2
    end
    return id
end
local function tilePosition(id)
    local z = 0
    while id >= firstID(z + 1) do z = z + 1 end
    local value, x, y, scale = id - firstID(z), 0, 0, 1
    while scale < 2 ^ z do
        local q = value % 4
        local rx = q >= 2 and 1 or 0
        local ry = (q == 1 or q == 2) and 1 or 0
        x, y = rotate(scale, x, y, rx, ry)
        x, y = x + scale * rx, y + scale * ry
        value, scale = math.floor(value / 4), scale * 2
    end
    return z, x, y
end
local function directory(data)
    local pos = 1
    local function varint()
        local n, factor = 0, 1
        for i = 1, 8 do
            local b = data:byte(pos)
            check(b)
            pos = pos + 1
            n = n + b % 128 * factor
            check(n <= MAX_INTEGER)
            if b < 128 then return n end
            factor = factor * 128
        end
        error(_("Invalid PMTiles archive."), 0)
    end
    local count = varint()
    check(count <= 65536, "PMTiles directory exceeds the 65,536 entry limit.")
    local entries, id = {}, 0
    for i = 1, count do
        local delta = varint()
        check(i == 1 or delta > 0)
        id = id + delta
        check(id <= MAX_INTEGER)
        entries[i] = { id = id }
    end
    for _, entry in ipairs(entries) do entry.run = varint() end
    for _, entry in ipairs(entries) do entry.length = varint(); check(entry.length > 0) end
    for i, entry in ipairs(entries) do
        local offset = varint()
        check(offset > 0 or i > 1)
        entry.offset = offset > 0 and offset - 1 or entries[i - 1].offset + entries[i - 1].length
        check(entry.offset <= MAX_INTEGER)
        check(entry.run <= MAX_INTEGER - entry.id)
        if entries[i + 1] then check(entry.id + entry.run <= entries[i + 1].id) end
    end
    check(pos == #data + 1)
    return entries
end
local function predecessor(entries, id)
    local lo, hi = 1, #entries
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        if entries[mid].id <= id then lo = mid + 1 else hi = mid - 1 end
    end
    return hi
end
function PMTiles:read(offset, length, compression)
    check(offset >= 0 and length >= 0 and offset <= self.size and length <= self.size - offset)
    check(length <= MAX_BYTES, "PMTiles block exceeds the 4 MiB limit.")
    check(self.file:seek("set", offset))
    local data = check(self.file:read(length))
    check(#data == length)
    if compression == 2 then
        check(data:sub(1, 2) == "\31\139")
        data = require("offlinemap/compression").unpack(data)
    end
    return data
end
function PMTiles:leaf(entry)
    check(entry.offset <= self.leaf_length and entry.length <= self.leaf_length - entry.offset)
    if self.cached_offset ~= entry.offset or self.cached_length ~= entry.length then
        self.cached_leaf = nil -- Retain only one leaf directory, plus the root.
        self.cached_leaf = directory(self:read(self.leaf_offset + entry.offset, entry.length, self.internal_compression))
        self.cached_offset, self.cached_length = entry.offset, entry.length
    end
    return self.cached_leaf
end
-- Walk only directories intersecting [low, high). No tile data is read here.
-- Reverse order preserves the search index's highest-zoom-first contract.
function PMTiles:walk(entries, low, high, visit, reverse, depth)
    check(depth <= 4, "PMTiles directory nesting exceeds the supported limit.")
    local first, last = math.max(1, predecessor(entries, low)), predecessor(entries, high - 1)
    local start, finish, step = first, last, 1
    if reverse then start, finish, step = last, first, -1 end
    for i = start, finish, step do
        local entry = entries[i]
        local stop = entries[i + 1] and math.min(high, entries[i + 1].id) or high
        local begin = math.max(low, entry.id)
        if entry.run > 0 then stop = math.min(stop, entry.id + entry.run) end
        if begin < stop then
            if entry.run == 0 then
                if self:walk(self:leaf(entry), begin, stop, visit, reverse, depth + 1) == false then return false end
            elseif visit(entry, begin, stop) == false then return false end
        end
    end
end
function PMTiles.open(path)
    local self = setmetatable({ path = path }, PMTiles)
    local ok, err = pcall(function()
        self.file = check(io.open(path, "rb"), "Cannot read PMTiles file.")
        self.size = check(self.file:seek("end"))
        local h = self:read(0, 127)
        check(h:sub(1, 7) == "PMTiles", "Invalid PMTiles header.")
        check(h:byte(8) == 3, "Unsupported PMTiles version (only 3 is supported).")
        self.internal_compression, self.tile_compression = h:byte(98), h:byte(99)
        for _, code in ipairs({self.internal_compression, self.tile_compression}) do
            check(code == 1 or code == 2, "Unsupported PMTiles compression (%d); only uncompressed and gzip are supported.", code)
        end
        self.format = ({"pbf", "png", "jpeg", "webp"})[h:byte(100)]
        check(self.format, "Unsupported PMTiles tile type (%d).", h:byte(100))
        self.kind = self.format == "pbf" and "vector" or "raster"
        local root_offset, root_length = uint(h, 9, 8), uint(h, 17, 8)
        local meta_offset, meta_length = uint(h, 25, 8), uint(h, 33, 8)
        self.leaf_offset, self.leaf_length = uint(h, 41, 8), uint(h, 49, 8)
        self.tile_offset, self.tile_length = uint(h, 57, 8), uint(h, 65, 8)
        for _, section in ipairs({{root_offset, root_length}, {meta_offset, meta_length},
            {self.leaf_offset, self.leaf_length}, {self.tile_offset, self.tile_length}}) do
            local offset, length = section[1], section[2]
            if length > 0 then
                check(offset >= 127 and offset <= self.size and length <= self.size - offset)
            end
        end
        self.root = directory(self:read(root_offset, root_length, self.internal_compression))
        self.metadata = {}
        if meta_length > 0 then
            self.metadata = require("rapidjson").decode(self:read(meta_offset, meta_length, self.internal_compression))
            check(type(self.metadata) == "table", "Invalid PMTiles metadata.")
        end
        local minzoom, maxzoom = h:byte(101), h:byte(102)
        check(minzoom <= maxzoom and maxzoom <= 26)
        self.zooms = {}
        for z = minzoom, math.min(maxzoom, 22) do
            self:walk(self.root, firstID(z), firstID(z + 1), function()
                self.zooms[#self.zooms + 1] = z
                return false
            end, false, 1)
        end
        check(#self.zooms > 0, "No tiles found at supported zoom levels (0–22).")
        local lon, lat, wanted = coordinate(h, 120), coordinate(h, 124), h:byte(119)
        self.bounds = {coordinate(h, 103), coordinate(h, 107), coordinate(h, 111), coordinate(h, 115)}
        if lon < -180 or lon > 180 or lat < -90 or lat > 90 then
            lon = (coordinate(h, 103) + coordinate(h, 111)) / 2
            lat = (coordinate(h, 107) + coordinate(h, 115)) / 2
        end
        check(lon >= -180 and lon <= 180 and lat >= -90 and lat <= 90)
        local z, distance = self.zooms[1], math.huge
        for _, level in ipairs(self.zooms) do
            if math.abs(level - wanted) < distance then z, distance = level, math.abs(level - wanted) end
        end
        local x, y = Geo.project(lon, lat, z)
        self.start = { z = z, x = x, y = y }
    end)
    if not ok then self:close(); error(err, 0) end
    return self
end
function PMTiles:info()
    local name, attribution = self.metadata.name, self.metadata.attribution
    if type(name) ~= "string" or not name:find("%S") then name = "PMTiles Map" end
    return { name = name, format = self.format, kind = self.kind, zooms = self.zooms,
        attribution = type(attribution) == "string" and attribution or nil, bounds = self.bounds }
end
function PMTiles:tileData(entry)
    check(entry.offset <= self.tile_length and entry.length <= self.tile_length - entry.offset)
    return self:read(self.tile_offset + entry.offset, entry.length, self.tile_compression)
end
function PMTiles:getTile(z, x, y)
    if z < 0 or z > 22 or y < 0 or y >= 2 ^ z then return nil end
    local id, data = tileID(z, x % 2 ^ z, y)
    self:walk(self.root, id, id + 1, function(entry)
        data = self:tileData(entry)
        return false
    end, false, 1)
    return data
end
function PMTiles:eachTile(visit)
    for i = #self.zooms, 1, -1 do
        local z = self.zooms[i]
        if self:walk(self.root, firstID(z), firstID(z + 1), function(entry, first, stop)
            local data = self:tileData(entry)
            for id = stop - 1, first, -1 do
                local level, x, y = tilePosition(id)
                if visit(level, x, y, data) == false then return false end
            end
        end, true, 1) == false then return end
    end
end
function PMTiles:close()
    if self.file then self.file:close(); self.file = nil end
    self.root, self.cached_leaf = nil, nil
end
return PMTiles
