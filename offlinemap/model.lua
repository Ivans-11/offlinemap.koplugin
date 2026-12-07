local Geo = require("offlinemap/geo")
local LRU = require("ffi/lru")
local Model = {}
Model.__index = Model
local function freeTile(item)
    if item.image then item.image:free() end
end
function Model.new(provider, renderer, saved)
    local self = setmetatable({ provider = provider, renderer = renderer,
        cache = LRU.new(48, 2 * 1024 * 1024, true), tile_size = 256 }, Model)
    self:reset()
    if type(saved) == "table" and Geo.finite(saved.z) and Geo.finite(saved.x) and Geo.finite(saved.y) then
        for _, z in ipairs(provider.zooms) do
            if z == saved.z and saved.y >= 0 and saved.y < 2 ^ z then
                self.z, self.x, self.y = z, Geo.normalize(saved.x, saved.y, z)
                break
            end
        end
    end
    return self
end
function Model:reset()
    local start = self.provider.start
    self.z, self.x, self.y = start.z, Geo.normalize(start.x, start.y, start.z)
end
function Model:pan(dx, dy)
    self.x, self.y = Geo.normalize(self.x + dx / self.tile_size, self.y + dy / self.tile_size, self.z)
end
function Model:zoom(delta)
    for index, z in ipairs(self.provider.zooms) do
        if z == self.z then
            local target = self.provider.zooms[index + delta]
            if not target then return false end
            local factor = 2 ^ (target - z)
            self.z, self.x, self.y = target, Geo.normalize(self.x * factor, self.y * factor, target)
            return true
        end
    end
    return false
end
function Model:state() return { z = self.z, x = self.x, y = self.y } end
function Model:tile(z, x, y)
    if y < 0 or y >= 2 ^ z then return nil end
    x = x % 2 ^ z
    local key = string.format("%d/%d/%d", z, x, y)
    local cached = self.cache:get(key)
    if cached then return cached.image end
    local ok, data = pcall(self.provider.getTile, self.provider, z, x, y)
    local tile, err, bytes
    if not ok then err = tostring(data)
    elseif data then
        local rendered
        rendered, tile, err, bytes = pcall(self.renderer.render, self.renderer, data, self.tile_size)
        if not rendered then err, tile = tostring(tile), nil end
    end
    if err then self.last_error = err end
    self.cache:set(key, { image = tile, onFree = freeTile }, tile and bytes or 0)
    return tile
end
function Model:close()
    self.cache:clear()
    self.provider:close()
end
return Model
