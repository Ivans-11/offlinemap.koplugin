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
local OverlapGroup = require("ui/widget/overlapgroup")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local Geo = require("offlinemap/geo")
local logger = require("logger")
local location_icon = debug.getinfo(1, "S").source:sub(2):match("^(.*)/") .. "/../icons/location.svg"

local Canvas = Widget:extend{}
function Canvas:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local model = self.model
    local width, height = self.dimen.w, self.dimen.h
    local missing = select(2, model:paintTo(bb, x, y, width, height))
    local lon, lat = Geo.unproject(model.x, model.y, model.z)
    local status = string.format("Z%d   %.4f, %.4f", model.z, lat, lon)
    if model.last_error then status = status .. "   " .. _("Tile error (see Info)")
    elseif missing > 0 then status = status .. "   " .. _("Gray: no tile") end
    local label = TextWidget:new{ text = status, face = Font:getFace("cfont", 14), max_width = width - 12 }
    local label_height = label:getSize().h
    bb:paintRect(x, y + height - label_height - 6, width, label_height + 6, BB.COLOR_WHITE)
    label:paintTo(bb, x + 6, y + height - label_height - 3)
    label:free()

    local margin = Device.screen:scaleBySize(10)
    local distance, bar_width = Geo.scaleBar(lat, model.z, model.tile_size,
        math.min(Device.screen:scaleBySize(100), width / 3))
    local text = distance >= 1000 and string.format("%g km", distance / 1000)
        or string.format("%g m", distance)
    local scale = TextWidget:new{ text = text, face = Font:getFace("cfont", 12), padding = 0 }
    local dimen = scale:getSize()
    local stroke = Device.screen:scaleBySize(2)
    local tick = Device.screen:scaleBySize(6)
    local bottom = y + height - label_height - 6 - margin
    local left = x + margin
    bb:paintRect(left - stroke, bottom - tick - dimen.h - stroke,
        math.max(bar_width + stroke, dimen.w) + 2 * stroke, tick + dimen.h + 2 * stroke, BB.COLOR_WHITE)
    scale:paintTo(bb, left, bottom - tick - dimen.h)
    scale:free()
    bb:paintRect(left, bottom - stroke, bar_width + stroke, stroke, BB.COLOR_BLACK)
    bb:paintRect(left, bottom - tick, stroke, tick, BB.COLOR_BLACK)
    bb:paintRect(left + bar_width, bottom - tick, stroke, tick, BB.COLOR_BLACK)
    self.viewer:paintHighlight(bb, x + width / 2, y + height / 2)
end

local Viewer = InputContainer:extend{
    covers_fullscreen = true, modal = true,
    stop_events_propagation = true, disable_double_tap = false,
}
function Viewer:init()
    self.pending_zoom = nil
    local width, height = Device.screen:getWidth(), Device.screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = width, h = height }
    self.refresh_count = 0
    local button_height = Device.screen:scaleBySize(32)
    self.buttons = ButtonTable:new{
        width = width, show_parent = self, key_events_enabled = false,
        buttons = { {
            { icon = "chevron.left", height = button_height, enabled_func = function() return #self.model.history > 0 end,
                callback = function() self:onHistoryBack() end },
            { icon = "chevron.right", height = button_height, enabled_func = function() return #self.model.future > 0 end,
                callback = function() self:onHistoryForward() end },
            { icon = "appbar.search", height = button_height,
                callback = function() require("offlinemap/ui/search").showMenu(self) end },
            { icon = "star.empty", height = button_height,
                callback = function() require("offlinemap/ui/favorites").show(self) end },
            { icon = "info", height = button_height, callback = function() self:showInfo() end },
            { icon = "close", height = button_height, callback = function() self:onClose() end },
        } },
    }
    -- Direction keys initially move the map; Press enables native toolbar navigation.
    self.buttons:handleEvent(Event:new("Unfocus"))
    self.canvas = Canvas:new{
        model = self.model, viewer = self,
        dimen = Geom:new{ x = 0, y = 0, w = width, h = height - self.buttons:getSize().h },
    }
    local zoom_buttons = ButtonTable:new{
        width = Device.screen:scaleBySize(48), show_parent = self, key_events_enabled = false,
        buttons = {
            { { text = "+", height = button_height, callback = function() self:onZoom(1) end } },
            { { text = "−", height = button_height, callback = function() self:onZoom(-1) end } },
        },
    }
    zoom_buttons:handleEvent(Event:new("Unfocus"))
    self.zoom_controls = FrameContainer:new{
        padding = 0, margin = 0, bordersize = Device.screen:scaleBySize(1),
        background = BB.COLOR_WHITE, zoom_buttons,
    }
    local zoom_size = self.zoom_controls:getSize()
    local margin = Device.screen:scaleBySize(10)
    self.zoom_controls.overlap_offset = {
        width - zoom_size.w - margin,
        self.canvas.dimen.h - zoom_size.h - Device.screen:scaleBySize(38),
    }
    self.zoom_region = Geom:new{
        x = self.zoom_controls.overlap_offset[1], y = self.zoom_controls.overlap_offset[2],
        w = zoom_size.w, h = zoom_size.h,
    }
    self[1] = VerticalGroup:new{ align = "left",
        OverlapGroup:new{ allow_mirroring = false, dimen = self.canvas.dimen,
            self.canvas, self.zoom_controls }, self.buttons }
    local range = self.canvas.dimen
    self.ges_events = {
        MapSwipe = { GestureRange:new{ ges = "swipe", range = range } },
        MapPan = { GestureRange:new{ ges = "pan", range = range } },
        MapPanRelease = { GestureRange:new{ ges = "pan_release", range = self.dimen } },
        MapDoubleTap = { GestureRange:new{ ges = "double_tap", range = range }, event = "MapZoom", args = 1 },
        MapSpread = { GestureRange:new{ ges = "spread", range = range }, event = "MapZoom", args = 1 },
        MapPinch = { GestureRange:new{ ges = "pinch", range = range }, event = "MapZoom", args = -1 },
        MapMultiPan = {
            GestureRange:new{ ges = "inward_pan", range = self.dimen },
            GestureRange:new{ ges = "outward_pan", range = self.dimen },
            GestureRange:new{ ges = "two_finger_pan", range = self.dimen },
        },
        MapMultiPanRelease = { GestureRange:new{ ges = "two_finger_pan_release", range = self.dimen } },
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
    self:clearHighlight()
    self.refresh_count = self.refresh_count + 1
    UIManager:setDirty(self, (full or self.refresh_count % 6 == 0) and "full" or "partial")
end
function Viewer:highlightResult()
    self:refresh(true)
    self.highlight = true
end
function Viewer:clearHighlight()
    if self.highlight_timeout then UIManager:unschedule(self.highlight_timeout) end
    self.highlight, self.highlight_timeout = nil, nil
end
function Viewer:paintHighlight(bb, x, y)
    if not self.highlight then return end
    local width, height = Device.screen:scaleBySize(32), Device.screen:scaleBySize(40)
    local icon = require("ui/widget/iconwidget"):new{
        file = location_icon, width = width, height = height, alpha = true,
    }
    -- Anchor the tip, rather than the icon's center, to the destination.
    icon:paintTo(bb, math.floor(x - width / 2), math.floor(y - height * 102 / 110))
    icon:free()
    if not self.highlight_timeout then
        -- Start after map rendering so slow tiles do not consume the visible time.
        self.highlight_timeout = function()
            self:clearHighlight()
            UIManager:setDirty(self, "partial", self.canvas.dimen)
        end
        UIManager:scheduleIn(3, self.highlight_timeout)
    end
end
function Viewer:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, BB.COLOR_WHITE)
    InputContainer.paintTo(self, bb, x, y)
end
function Viewer:onShow() self:refresh(true); return true end
function Viewer:onHistoryBack()
    self.pan = nil
    if self.model:back() then self:refresh() end
    return true
end
function Viewer:onHistoryForward()
    self.pan = nil
    if self.model:forward() then self:refresh() end
    return true
end
function Viewer:onZoom(delta)
    if self.model:zoom(delta) then self:refresh() end
    return true
end
function Viewer:onMapZoom(delta, ges)
    self.pan, self.pending_zoom = nil, nil
    if self:isZoomGesture(ges) then return true end
    local dimen = self.canvas.dimen
    local pos = ges.start_pos or ges.pos -- Initial midpoint for both pinch and spread.
    if pos.x < dimen.x or pos.x >= dimen.x + dimen.w
        or pos.y < dimen.y or pos.y >= dimen.y + dimen.h then return true end
    if self.model:zoom(delta, pos.x - dimen.x - dimen.w / 2,
            pos.y - dimen.y - dimen.h / 2) then
        self:refresh()
    end
    return true
end
function Viewer:onMapMultiPan(_, ges)
    self.pan = nil
    -- Slow gestures finish with two_finger_pan_release, not pinch/spread.
    self.pending_zoom = ges.ges ~= "two_finger_pan" and ges or nil
    return true
end
function Viewer:onMapMultiPanRelease()
    local ges = self.pending_zoom
    self.pan, self.pending_zoom = nil, nil
    if ges then self:onMapZoom(ges.ges == "outward_pan" and 1 or -1, ges) end
    return true
end
function Viewer:isZoomGesture(ges)
    local pos = ges.start_pos or ges.pos
    local r = self.zoom_region
    return pos and pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h
end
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
    if self:isZoomGesture(ges) then self.pan = nil; return true end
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
    if self:isZoomGesture(ges) then return true end
    local directions = { east = { -1, 0 }, west = { 1, 0 }, north = { 0, 1 }, south = { 0, -1 },
        northeast = { -1, 1 }, northwest = { 1, 1 }, southeast = { -1, -1 }, southwest = { 1, -1 } }
    local d = directions[ges.direction]
    if d then self:onMapMove(d) end
    return true
end
function Viewer:showInfo()
    local info = self.model.provider:info()
    local text = tostring(info.name) .. "\n" .. _.format("Format: %s", info.format)
        .. "\n" .. _.format("Zoom levels: %s", table.concat(info.zooms, ", "))
    if info.attribution then
        local attribution = require("util").htmlToPlainText(info.attribution:sub(1, 1500))
        if attribution:find("%S") then text = text .. "\n\n" .. _.format("Attribution: %s", attribution) end
    end
    if info.skipped and info.skipped>0 then
        text=text.."\n\n".._.format("Skipped incomplete or unsupported objects: %d",info.skipped)
    end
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
    if not self.favorites_dirty and previous and state.z == previous.z and state.x == previous.x and state.y == previous.y then return true end
    local ok, result = pcall(self.on_save, state, self.favorites_dirty and self.favorites or nil)
    if ok and result ~= false then
        self.saved_state = state
        self.favorites_dirty = false
        return true
    else
        logger.warn("OfflineMap: cannot save position", result)
        UIManager:show(InfoMessage:new{ text = _("Cannot save map settings. Check that the metadata location is writable.") })
        return false
    end
end
function Viewer:onCloseWidget()
    if self.closed then return end
    self.closed = true
    self:clearHighlight()
    if self.search_cancel then self.search_cancel() end
    -- UIManager emits FlushSettings before CloseWidget, and on suspend/exit.
    self.model:close()
    self:free()
    UIManager:setDirty(nil, "full")
end
return Viewer
