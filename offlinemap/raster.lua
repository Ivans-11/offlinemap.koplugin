local _ = require("offlinemap/i18n")
-- Decode image tiles with KOReader, returning an owned grayscale BlitBuffer.
local Raster = {}
Raster.__index = Raster
local function uint(data, pos, size)
    if pos + size - 1 > #data then return nil end
    local n = 0
    for i = pos, pos + size - 1 do n = n * 256 + data:byte(i) end
    return n
end
function Raster.dimensions(data)
    if data:sub(1, 8) == "\137PNG\r\n\26\n" and data:sub(13, 16) == "IHDR" then
        return uint(data, 17, 4), uint(data, 21, 4)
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
function Raster.supports(info) return info.format == "png" or info.format == "jpeg" end
function Raster.new()
    return setmetatable({ RenderImage = require("ui/renderimage"), BB = require("ffi/blitbuffer") }, Raster)
end
function Raster:render(data, size)
    if #data > 4 * 1024 * 1024 then return nil, _("Tile exceeds the 4 MiB limit.") end
    local w, h = Raster.dimensions(data)
    if not w or not h or w < 1 or h < 1 or w > 1024 or h > 1024 then
        return nil, _("Invalid PNG/JPEG tile, or dimensions exceed 1024 pixels.")
    end
    local ok, image = pcall(self.RenderImage.renderImageData, self.RenderImage, data, #data, false, size, size)
    if not ok or not image then return nil, _("Image decoding failed.") end
    -- Flatten alpha onto white and retain only one byte per pixel on KT2.
    local gray
    local converted, err = pcall(function()
        -- Retain ownership until scaling succeeds, including a nil result.
        local scaled = self.RenderImage:scaleBlitBuffer(image, size, size, false)
        assert(scaled, _("Image decoding failed."))
        if scaled ~= image then image:free(); image = scaled end
        gray = self.BB.new(size, size, self.BB.TYPE_BB8)
        gray:fill(self.BB.COLOR_WHITE)
        local kind = image:getType()
        if kind == self.BB.TYPE_BB8A or kind == self.BB.TYPE_BBRGB32 then
            -- PNG goes through MuPDF, which returns premultiplied alpha.
            gray:pmulalphablitFrom(image, 0, 0, 0, 0, size, size)
        else
            gray:blitFrom(image, 0, 0, 0, 0, size, size)
        end
    end)
    image:free()
    if not converted then
        if gray then gray:free() end
        return nil, tostring(err)
    end
    return gray, nil, size * size
end
return Raster
