-- GEMF v4: big-endian headers, XYZ ranges and concatenated data volumes.
local _ = require("offlinemap/i18n")
local GEMF = {}
GEMF.__index = GEMF
local function check(value, message)
    if not value then error(_(message or "Invalid or incomplete GEMF archive."), 0) end
    return value
end
local function uint(data, pos, count)
    local value = 0
    for i = pos, pos + count - 1 do value = value * 256 + data:byte(i) end
    return check(value <= 9007199254740991) and value
end
local function read(file, offset, length)
    check(file:seek("set", offset))
    local data = check(file:read(length))
    check(#data == length)
    return data
end
function GEMF.open(path, source)
    local self = setmetatable({path=path, format="image", kind="raster", maps={}, ranges={}, zooms={}}, GEMF)
    local ok, err = pcall(function()
        self.file = check(io.open(path, "rb"))
        self.size = check(self.file:seek("end"))
        local header = read(self.file, 0, 12)
        check(uint(header, 1, 4) == 4, "Unsupported GEMF version (only 4 is supported).")
        check(uint(header, 5, 4) == 256, "Unsupported GEMF tile size (only 256 is supported).")
        local count, pos, sources = uint(header, 9, 4), 12, {}
        check(count > 0 and count <= 256)
        for i = 1, count do
            local entry = read(self.file, pos, 8)
            local id, length = uint(entry, 1, 4), uint(entry, 5, 4)
            check(length > 0 and length <= 4096 and not sources[id])
            local name = read(self.file, pos + 8, length)
            sources[id] = {id=id, name=name:find("%S") and name or "GEMF Map"}
            self.maps[#self.maps + 1] = sources[id]
            pos = pos + 8 + length
        end
        count = uint(read(self.file, pos, 4), 1, 4)
        pos = pos + 4
        check(count > 0 and count <= 65536 and count * 32 <= self.size - pos)
        local header_end = pos + count * 32
        for i = 1, count do
            local data = read(self.file, pos, 32)
            local r = {z=uint(data,1,4), x0=uint(data,5,4), x1=uint(data,9,4),
                y0=uint(data,13,4), y1=uint(data,17,4), source=uint(data,21,4), offset=uint(data,25,8)}
            check(r.z <= 30 and r.x0 <= r.x1 and r.y0 <= r.y1 and r.x1 < 2^r.z and r.y1 < 2^r.z)
            check(sources[r.source])
            local entries = (r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1)
            check(r.offset >= header_end and r.offset <= self.size and entries <= (self.size - r.offset) / 12)
            if r.z <= 22 then
                self.ranges[#self.ranges + 1] = r
                sources[r.source].available = true
            end
            pos = pos + 32
        end
        for i = #self.maps, 1, -1 do
            if not self.maps[i].available then table.remove(self.maps, i) end
        end
        check(#self.maps > 0, "No tiles found at supported zoom levels (0–22).")
        self.selected = source == nil and self.maps[1] or sources[source]
        check(self.selected and self.selected.available, "Map source is unavailable.")
        local levels, selected = {}, {}
        self.ranges_by_zoom = {}
        for _, r in ipairs(self.ranges) do
            if r.source == self.selected.id then
                selected[#selected + 1] = r
                levels[r.z] = true
                local ranges = self.ranges_by_zoom[r.z] or {}
                ranges[#ranges + 1] = r
                self.ranges_by_zoom[r.z] = ranges
            end
        end
        self.ranges = selected
        for z = 0, 22 do if levels[z] then self.zooms[#self.zooms + 1] = z end end
        for _, r in ipairs(self.ranges) do
            if r.z == self.zooms[1] then
                self.start = {z=r.z, x=(r.x0+r.x1+1)/2, y=(r.y0+r.y1+1)/2}
                break
            end
        end
        self.volume_sizes = {self.size}
    end)
    if not ok then self:close(); error(err, 0) end
    return self
end
function GEMF:tileData(r, x, y)
    local index = (x - r.x0) * (r.y1 - r.y0 + 1) + y - r.y0
    local entry = read(self.file, r.offset + index * 12, 12)
    local offset, length = uint(entry, 1, 8), uint(entry, 9, 4)
    if length == 0 then return nil end
    check(length <= 4194304, "Tile exceeds the 4 MiB limit.")
    local volume = 1
    while offset >= self.volume_sizes[volume] do
        offset = offset - self.volume_sizes[volume]
        volume = volume + 1
        check(volume <= 256, "GEMF archive has too many volumes.")
        if not self.volume_sizes[volume] then
            local file = check(io.open(self.path .. "-" .. (volume-1), "rb"), "Missing or unreadable GEMF volume.")
            local size = file:seek("end")
            file:close()
            self.volume_sizes[volume] = check(size)
        end
    end
    check(length <= self.volume_sizes[volume] - offset)
    local file = self.file
    if volume > 1 then
        if self.volume ~= volume then
            if self.data_file then self.data_file:close(); self.data_file = nil end
            self.data_file = check(io.open(self.path .. "-" .. (volume-1), "rb"), "Missing or unreadable GEMF volume.")
            self.volume = volume
        end
        file = self.data_file
    end
    return read(file, offset, length)
end
function GEMF:getTile(z, x, y)
    if y < 0 or y >= 2^z then return nil end
    x = x % 2^z
    for _, r in ipairs(self.ranges_by_zoom[z] or {}) do
        if x >= r.x0 and x <= r.x1 and y >= r.y0 and y <= r.y1 then
            return self:tileData(r, x, y)
        end
    end
end
function GEMF:eachTile(visit)
    for i = #self.zooms, 1, -1 do
        for _, r in ipairs(self.ranges_by_zoom[self.zooms[i]]) do
            for x = r.x0, r.x1 do
                for y = r.y0, r.y1 do
                    local data = self:tileData(r, x, y)
                    if data and visit(r.z, x, y, data) == false then return end
                end
            end
        end
    end
end
function GEMF:info()
    return {name=self.selected.name, format=self.format, kind=self.kind, zooms=self.zooms}
end
function GEMF:contains(lon,lat)
    local Geo = require("offlinemap/geo")
    for _, r in ipairs(self.ranges) do
        local x,y = Geo.project(lon,lat,r.z)
        if (x >= r.x0 and x <= r.x1+1 or math.abs(lon)==180 and
            (r.x0==0 or r.x1+1==2^r.z)) and y >= r.y0 and y <= r.y1+1 then return true end
    end
    return false
end
function GEMF.list(path)
    local map = GEMF.open(path)
    local maps = map.maps
    map:close()
    return maps
end
function GEMF:close()
    if self.file then self.file:close(); self.file = nil end
    if self.data_file then self.data_file:close(); self.data_file = nil end
end
return GEMF
