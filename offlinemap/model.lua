local Geo = require("offlinemap/geo")
local LRU = require("ffi/lru")
local Model = {}
Model.__index = Model
local function freeTile(item)
    if item.image then item.image:free() end
end
function Model.new(provider, renderer, saved)
    local self = setmetatable({ provider = provider, renderer = renderer,
        cache = LRU.new(48, 2 * 1024 * 1024, true), tile_size = 256,
        labels = require("offlinemap/render/labels").new() }, Model)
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
    self.history, self.future = {}, {}
end
function Model:setView(z, x, y)
    x, y = Geo.normalize(x, y, z)
    if z == self.z and x == self.x and y == self.y then return false end
    self.future = {}
    local history = self.history
    history[#history + 1] = self:state()
    if #history > 50 then table.remove(history, 1) end
    self.z, self.x, self.y = z, x, y
    return true
end
function Model:back()
    local previous = table.remove(self.history)
    if not previous then return false end
    self.future[#self.future + 1] = self:state()
    self.z, self.x, self.y = previous.z, previous.x, previous.y
    return true
end
function Model:forward()
    local next_view = table.remove(self.future)
    if not next_view then return false end
    self.history[#self.history + 1] = self:state()
    self.z, self.x, self.y = next_view.z, next_view.x, next_view.y
    return true
end
function Model:pan(dx, dy)
    return self:setView(self.z, self.x + dx / self.tile_size, self.y + dy / self.tile_size)
end
function Model:zoom(delta, dx, dy)
    for index, z in ipairs(self.provider.zooms) do
        if z == self.z then
            local target = self.provider.zooms[index + delta]
            if not target then return false end
            local factor = 2 ^ (target - z)
            -- Optional pixel offsets select the new center in the current view.
            local x = self.x + (dx or 0) / self.tile_size
            local y = self.y + (dy or 0) / self.tile_size
            return self:setView(target, x * factor, y * factor)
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
    if cached then
        if cached.error then self.last_error = cached.error end
        return cached.image, cached.labels
    end
    local ok, data = pcall(self.provider.getTile, self.provider, z, x, y)
    local tile, err, bytes, labels
    if not ok then err = tostring(data)
    elseif data then
        local rendered
        rendered, tile, err, bytes, labels = pcall(self.renderer.render, self.renderer, data, self.tile_size, z)
        if not rendered then err, tile = tostring(tile), nil end
    end
    if err then self.last_error = err end
    -- Include retained label metadata in the bounded tile cache budget.
    local label_bytes = 0
    for _, label in ipairs(labels or {}) do label_bytes = label_bytes + 256 + #label.text end
    self.cache:set(key, { image = tile, labels = labels, error = err, onFree = freeTile }, tile and (bytes + label_bytes) or 0)
    return tile, labels
end
function Model:paintTo(bb, x, y, width, height)
    local BB = require("ffi/blitbuffer")
    self.last_error = nil
    local size = self.tile_size
    local left = math.floor(self.x * size - width / 2)
    local top = math.floor(self.y * size - height / 2)
    bb:paintRect(x, y, width, height, BB.COLOR_WHITE)
    local drawn, missing, labels = 0, 0, {}
    for ty = math.floor(top / size), math.floor((top + height - 1) / size) do
        for tx = math.floor(left / size), math.floor((left + width - 1) / size) do
            local px, py = tx * size - left, ty * size - top
            local sx, sy = math.max(0, -px), math.max(0, -py)
            local dx, dy = math.max(0, px), math.max(0, py)
            local w, h = math.min(size - sx, width - dx), math.min(size - sy, height - dy)
            local tile, names = self:tile(self.z, tx, ty)
            if tile then
                drawn = drawn + 1
                for _, label in ipairs(names or {}) do
                    local lx, ly = px + label.x, py + label.y
                    if lx >= 0 and lx < width and ly >= 0 and ly < height then
                        labels[#labels + 1] = {x=lx,y=ly,text=label.text,priority=label.priority,
                            rank=label.rank,font_delta=label.font_delta,centered=label.centered}
                    end
                end
                bb:blitFrom(tile, x + dx, y + dy, sx, sy, w, h)
            else
                missing = missing + 1
                bb:paintRect(x + dx, y + dy, w, h, BB.COLOR_LIGHT_GRAY)
                if sx == 0 then bb:paintRect(x + dx, y + dy, 1, h, BB.COLOR_GRAY) end
                if sy == 0 then bb:paintRect(x + dx, y + dy, w, 1, BB.COLOR_GRAY) end
            end
        end
    end
    local view = table.concat({self.z,left,top},'/')
    local ok, err = pcall(self.labels.paint, self.labels, bb, labels, x, y, width, height, view)
    if not ok then self.labels:clear(); self.last_error = tostring(err) end
    return drawn, missing
end
function Model:close()
    self.labels:clear()
    self.cache:clear()
    self.provider:close()
end
return Model
