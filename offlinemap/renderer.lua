local _ = require("offlinemap/i18n")
-- Render tiles with KOReader, returning an owned grayscale BlitBuffer.
local Renderer = {}
Renderer.__index = Renderer
local function uint(data, pos, size)
    if pos + size - 1 > #data then return nil end
    local n = 0
    for i = pos, pos + size - 1 do n = n * 256 + data:byte(i) end
    return n
end
local function little(data, pos, size)
    if pos + size - 1 > #data then return nil end
    return uint(data:sub(pos, pos + size - 1):reverse(), 1, size)
end
function Renderer.dimensions(data)
    if data:sub(1, 8) == "\137PNG\r\n\26\n" and data:sub(13, 16) == "IHDR" then
        return uint(data, 17, 4), uint(data, 21, 4)
    end
    if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then
        local length = little(data, 5, 4)
        if not length or length + 8 ~= #data then return nil end
        local kind, chunk = data:sub(13, 16), little(data, 17, 4)
        if not chunk or chunk + 20 > #data then return nil end
        if kind == "VP8X" and chunk == 10 then
            return little(data, 25, 3) + 1, little(data, 28, 3) + 1
        elseif kind == "VP8 " and chunk >= 10 and data:sub(24, 26) == "\157\1\42" then
            return little(data, 27, 2) % 16384, little(data, 29, 2) % 16384
        elseif kind == "VP8L" and chunk >= 5 and data:byte(21) == 47 then
            local bits = little(data, 22, 4)
            return bits % 16384 + 1, math.floor(bits / 16384) % 16384 + 1
        end
        return nil
    end
    if data:sub(1, 2) ~= "\255\216" then return nil end
    local pos = 3
    while pos + 3 <= #data do
        if data:byte(pos) ~= 255 then return nil end
        while data:byte(pos) == 255 do pos = pos + 1 end
        local marker = data:byte(pos)
        pos = pos + 1
        if not marker or marker == 217 or marker == 218 then return nil end
        if marker ~= 1 and not (marker >= 208 and marker <= 215) then
            local len = uint(data, pos, 2)
            if not len or len < 2 or pos + len - 1 > #data then return nil end
            if marker >= 192 and marker <= 207 and marker ~= 196 and marker ~= 200 and marker ~= 204 then
                if len < 8 then return nil end
                return uint(data, pos + 5, 2), uint(data, pos + 3, 2)
            end
            pos = pos + len
        end
    end
end
function Renderer.supports(info)
    return info.format == "osm.pbf" or info.format == "osm" or info.format == "image" or info.format == "png" or info.format == "jpeg" or info.format == "webp"
        or info.format == "pbf" or info.format == "mvt"
end
function Renderer.new(info)
    return setmetatable({ vector = info and info.kind == "vector",
        RenderImage = require("ui/renderimage"), BB = require("ffi/blitbuffer") }, Renderer)
end
local function paintLabels(bb, labels, size)
    if #labels == 0 then return end
    local TextWidget = require("ui/widget/textwidget")
    local Font = require("ui/font")
    local BB = require("ffi/blitbuffer")
    local occupied, seen = {}, {}
    for _, label in ipairs(labels) do
        if #occupied >= 16 then break end
        if not seen[label.text] then
            local widget = TextWidget:new{
                text = label.text, face = Font:getFace("cfont", label.place and 14 or 12),
                padding = 0, max_width = size - 12, auto_para_direction = true,
            }
            local ok, err = pcall(function()
                local dimen = widget:getSize()
                local x = math.floor(label.x - dimen.w / 2)
                local y = math.floor(label.y + 5)
                local box = { x = x - 2, y = y - 1, w = dimen.w + 4, h = dimen.h + 2 }
                -- Keep labels inside their tile so adjacent tiles cannot clip or overlap them.
                if box.x < 2 or box.y < 2 or box.x + box.w > size - 2 or box.y + box.h > size - 2 then return end
                for _, other in ipairs(occupied) do
                    if box.x < other.x + other.w + 3 and box.x + box.w + 3 > other.x
                        and box.y < other.y + other.h + 3 and box.y + box.h + 3 > other.y then return end
                end
                bb:paintRect(box.x, box.y, box.w, box.h, BB.COLOR_WHITE)
                widget:paintTo(bb, x, y)
                occupied[#occupied + 1], seen[label.text] = box, true
            end)
            widget:free()
            if not ok then error(err, 0) end
        end
    end
end

function Renderer:render(data, size, zoom, height)
    if type(data) == "table" and data.raster_grid then
        return require("offlinemap/rasterwarp").render(self,data,size)
    end
    height = height or size
    if type(data) == "string" and #data > 4 * 1024 * 1024 then return nil, _("Tile exceeds the 4 MiB limit.") end
    local webp = type(data) == "string" and data:sub(1, 4) == "RIFF"
    local labels
    if type(data) == "table" and data.vector_source then
        local converted,svg,names = pcall(data.vector_source.toSVG,data.vector_source,data,size,_.locale():match("^[^_]+"))
        if not converted then return nil, _.format("Vector tile decoding failed: %s",tostring(svg)) end
        if not svg then return nil end
        data,labels = svg,names
    elseif self.vector then
        local converted, svg, names = pcall(require("offlinemap/vector").toSVG, data, size,
            _.locale():match("^[^_]+"), zoom)
        if not converted then return nil, _.format("Vector tile decoding failed: %s", tostring(svg)) end
        data, labels = svg, names
    else
        local w, h = Renderer.dimensions(data)
        if not w or not h or w < 1 or h < 1 or w > 1024 or h > 1024 then
            return nil, _("Invalid image tile, or dimensions exceed 1024 pixels.")
        end
    end
    local ok, image = pcall(self.RenderImage.renderImageData, self.RenderImage, data, #data, false, size, height)
    if not ok or not image then return nil, _("Image decoding failed.") end
    -- Flatten alpha onto white and retain only one byte per pixel on KT2.
    local gray
    local converted, err = pcall(function()
        -- Retain ownership until scaling succeeds, including a nil result.
        local scaled = self.RenderImage:scaleBlitBuffer(image, size, height, false)
        assert(scaled, _("Image decoding failed."))
        if scaled ~= image then image:free(); image = scaled end
        gray = self.BB.new(size, height, self.BB.TYPE_BB8)
        gray:fill(self.BB.COLOR_WHITE)
        local kind = image:getType()
        if kind == self.BB.TYPE_BB8A or kind == self.BB.TYPE_BBRGB32 then
            if webp then
                -- KOReader's libwebp decoder returns straight RGBA.
                gray:alphablitFrom(image, 0, 0, 0, 0, size, height)
            else
                gray:pmulalphablitFrom(image, 0, 0, 0, 0, size, height)
            end
        else
            gray:blitFrom(image, 0, 0, 0, 0, size, height)
        end
        if labels then paintLabels(gray, labels, size) end
    end)
    image:free()
    if not converted then
        if gray then gray:free() end
        return nil, tostring(err)
    end
    return gray, nil, size * height
end
return Renderer
