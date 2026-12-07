local _ = require("offlinemap/i18n")
local InputContainer = require("ui/widget/container/inputcontainer")
local Widget = require("ui/widget/widget")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local Device = require("device")
local Event = require("ui/event")
local BB = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local TextWidget = require("ui/widget/textwidget")
local Font = require("ui/font")
local ButtonTable = require("ui/widget/buttontable")
local VerticalGroup = require("ui/widget/verticalgroup")
local InfoMessage = require("ui/widget/infomessage")
local Geo = require("offlinemap/geo")
local logger = require("logger")

local Canvas = Widget:extend{}
function Canvas:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local model = self.model
    local size, width, height = model.tile_size, self.dimen.w, self.dimen.h
    local left = math.floor(model.x * size - width / 2)
    local top = math.floor(model.y * size - height / 2)
    bb:paintRect(x, y, width, height, BB.COLOR_WHITE)
    local missing = 0
    for ty = math.floor(top / size), math.floor((top + height - 1) / size) do
        for tx = math.floor(left / size), math.floor((left + width - 1) / size) do
            local px, py = tx * size - left, ty * size - top
            local sx, sy = math.max(0, -px), math.max(0, -py)
            local dx, dy = math.max(0, px), math.max(0, py)
            local w, h = math.min(size - sx, width - dx), math.min(size - sy, height - dy)
            local tile = model:tile(model.z, tx, ty)
            if tile then
                bb:blitFrom(tile, x + dx, y + dy, sx, sy, w, h)
            else
                missing = missing + 1
                bb:paintRect(x + dx, y + dy, w, h, BB.COLOR_LIGHT_GRAY)
                if sx == 0 then bb:paintRect(x + dx, y + dy, 1, h, BB.COLOR_GRAY) end
                if sy == 0 then bb:paintRect(x + dx, y + dy, w, 1, BB.COLOR_GRAY) end
            end
        end
    end
    local lon, lat = Geo.unproject(model.x, model.y, model.z)
    local status = string.format("Z%d   %.4f, %.4f", model.z, lat, lon)
    if model.last_error then status = status .. "   " .. _("Tile error (see Info)")
    elseif missing > 0 then status = status .. "   " .. _("Gray: no tile") end
    local label = TextWidget:new{ text = status, face = Font:getFace("cfont", 14), max_width = width - 12 }
    local label_height = label:getSize().h
    bb:paintRect(x, y + height - label_height - 6, width, label_height + 6, BB.COLOR_WHITE)
    label:paintTo(bb, x + 6, y + height - label_height - 3)
    label:free()
end

local Viewer = InputContainer:extend{
    covers_fullscreen = true, modal = true,
    stop_events_propagation = true, disable_double_tap = false,
}
function Viewer:init()
    local width, height = Device.screen:getWidth(), Device.screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    self.refresh_count = 0
    self.buttons = ButtonTable:new{
        width = width, show_parent = self, key_events_enabled = false,
        buttons = { {
            { text = _("Close"), callback = function() self:onClose() end },
            { text = "−", callback = function() self:onZoom(-1) end },
            { text = "+", callback = function() self:onZoom(1) end },
            { text = _("Start"), callback = function() self.model:reset(); self:refresh() end },
            { text = _("Refresh"), callback = function() self:refresh(true) end },
            { text = _("Info"), callback = function() self:showInfo() end },
        } },
    }
    -- Direction keys initially move the map; Press enables native toolbar navigation.
    self.buttons:handleEvent(Event:new("Unfocus"))
    self.canvas = Canvas:new{
        model = self.model,
        dimen = Geom:new{ x = 0, y = self.buttons:getSize().h, w = width, h = height - self.buttons:getSize().h },
    }
    self[1] = VerticalGroup:new{ align = "left", self.buttons, self.canvas }
    local range = self.canvas.dimen
    self.ges_events = {
        MapSwipe = { GestureRange:new{ ges = "swipe", range = range } },
        MapPan = { GestureRange:new{ ges = "pan", range = range } },
        MapPanRelease = { GestureRange:new{ ges = "pan_release", range = self.dimen } },
        MapDoubleTap = { GestureRange:new{ ges = "double_tap", range = range } },
    }
    if Device:hasKeys() then
        self.key_events = {
            MapBack = { { Device.input.group.Back } },
            ZoomIn = { { Device.input.group.PgBack }, event = "Zoom", args = 1 },
            ZoomOut = { { Device.input.group.PgFwd }, event = "Zoom", args = -1 },
            MapUp = { { "Up" }, event = "MapMove", args = { 0, -1 } },
            MapDown = { { "Down" }, event = "MapMove", args = { 0, 1 } },
            MapLeft = { { "Left" }, event = "MapMove", args = { -1, 0 } },
            MapRight = { { "Right" }, event = "MapMove", args = { 1, 0 } },
            MapControls = { { "Press" } },
        }
    end
end
function Viewer:refresh(full)
    self.refresh_count = self.refresh_count + 1
    UIManager:setDirty(self, (full or self.refresh_count % 6 == 0) and "full" or "partial")
end
function Viewer:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, BB.COLOR_WHITE)
    InputContainer.paintTo(self, bb, x, y)
end
function Viewer:onShow() self:refresh(true); return true end
function Viewer:onZoom(delta)
    if self.model:zoom(delta) then self:refresh() end
    return true
end
function Viewer:onMapDoubleTap() return self:onZoom(1) end
function Viewer:onMapMove(direction)
    self.model:pan(direction[1] * self.canvas.dimen.w * 0.65, direction[2] * self.canvas.dimen.h * 0.65)
    self:refresh()
    return true
end
function Viewer:onMapControls()
    if self.buttons.layout then
        self.buttons.key_events_enabled = true
        self.buttons:refocusWidget(false, self.buttons.FORCED_FOCUS)
    end
    return true
end
function Viewer:onMapBack()
    if self.buttons.key_events_enabled then
        self.buttons.key_events_enabled = false
        self.buttons:handleEvent(Event:new("Unfocus"))
        UIManager:setDirty(self, "fast")
        return true
    end
    return self:onClose()
end
function Viewer:onMapPan(_, ges)
    self.pan = { x = ges.relative.x, y = ges.relative.y }
    return true
end
function Viewer:onMapPanRelease()
    if self.pan then
        self.model:pan(-self.pan.x, -self.pan.y)
        self.pan = nil
        self:refresh()
    end
    return true
end
function Viewer:onMapSwipe(_, ges)
    self.pan = nil
    local directions = { east = { -1, 0 }, west = { 1, 0 }, north = { 0, 1 }, south = { 0, -1 },
        northeast = { -1, 1 }, northwest = { 1, 1 }, southeast = { -1, -1 }, southwest = { 1, -1 } }
    local d = directions[ges.direction]
    if d then self:onMapMove(d) end
    return true
end
function Viewer:showInfo()
    local info = self.model.provider:info()
    local text = tostring(info.name) .. "\n" .. self.model.provider.path .. "\n" .. _.format("Format: %s", info.format)
        .. "\n" .. _.format("Zoom levels: %s", table.concat(info.zooms, ", "))
        .. "\n\n" .. _("Swipe, or drag and release, to pan; double-tap to zoom in.\nStart returns to the file's initial position.\nGray squares indicate missing or unreadable tiles.")
    if Device:hasKeys() then
        text = text .. "\n\n" .. _("Direction keys pan; previous/next page zoom in/out.\nPress selects the toolbar; Back returns to the map or closes it.")
    end
    if info.attribution then text = text .. "\n\n" .. _.format("Attribution: %s", info.attribution:sub(1, 1500)) end
    if self.model.last_error then text = text .. "\n\n" .. _.format("Last error: %s", self.model.last_error:sub(1, 500)) end
    UIManager:show(InfoMessage:new{ text = text })
end
function Viewer:onSetDimensions()
    local selected = self.buttons.key_events_enabled and self.buttons.selected
    -- Rebuild only widgets and gesture ranges; keep the model, tiles and saved state.
    self:free()
    self.pan = nil
    self:init()
    if selected then
        self.buttons.selected = selected
        self:onMapControls()
    end
    self:refresh(true)
    return true
end
function Viewer:onSetRotationMode(mode)
    if mode ~= nil and mode ~= Device.screen:getRotationMode() then
        Device.screen:setRotationMode(mode)
        -- Keep the underlying file browser laid out correctly for when the map closes.
        local FileManager = require("apps/filemanager/filemanager")
        if FileManager.instance then FileManager.instance:reinit() end
        self:onSetDimensions()
    end
    return true
end
function Viewer:onClose() UIManager:close(self); return true end
function Viewer:onFlushSettings()
    if self.closed or not self.on_save then return end
    local state = self.model:state()
    local previous = self.saved_state
    if previous and state.z == previous.z and state.x == previous.x and state.y == previous.y then return end
    local ok, result = pcall(self.on_save, state)
    if ok and result ~= false then
        self.saved_state = state
    else
        logger.warn("OfflineMap: cannot save position", result)
        UIManager:show(InfoMessage:new{ text = _("Cannot save map position. Check that the metadata location is writable.") })
    end
end
function Viewer:onCloseWidget()
    if self.closed then return end
    self.closed = true
    -- UIManager emits FlushSettings before CloseWidget, and on suspend/exit.
    self.model:close()
    self:free()
    UIManager:setDirty(nil, "full")
end
return Viewer
