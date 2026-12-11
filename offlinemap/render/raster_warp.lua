-- Resample a native raster grid into one owned grayscale display tile.
-- Group pixels by source tile: decode each once, retaining only one source image.
local _ = require("offlinemap/i18n")
local ffi = require("ffi")
local Warp = {}
function Warp.render(renderer, request, size)
    local grid, level = request.raster_grid, request.level
    local mapper, groups, count = grid:mapper(request,size), {}, 0
    local next_pixel = ffi.new("int32_t[?]",size*size)
    local source_x, source_y = ffi.new("uint16_t[?]",size*size), ffi.new("uint16_t[?]",size*size)
    for y=0,size-1 do
        for x=0,size-1 do
            local col,row,sx,sy = mapper(x,y)
            if col then
                local column = groups[col]
                if not column then column = {}; groups[col] = column end
                local group = column[row]
                if not group then
                    count = count+1
                    if count > 256 then return nil, _("Reprojection needs too many source tiles. Zoom in.") end
                    group = {col=col,row=row,head=-1}; column[row] = group
                end
                local index = y*size+x
                next_pixel[index], source_x[index], source_y[index] = group.head,sx,sy
                group.head = index
            end
        end
    end
    if count == 0 then return nil end
    local BB, output, source = renderer.BB
    local drawn, last_error = false, nil
    local ok, err = pcall(function()
        output = BB.new(size,size,BB.TYPE_BB8)
        output:fill(BB.COLOR_LIGHT_GRAY)
        for _, column in pairs(groups) do
            for _, group in pairs(column) do
                local read_ok, data = pcall(grid.read,level,group.col,group.row)
                if not read_ok then last_error = tostring(data)
                elseif data then
                    local w,h = renderer.dimensions(data)
                    if w ~= level.tw or h ~= level.th then
                        last_error = _("Image tile dimensions do not match its tile matrix.")
                    else
                        local decode_error
                        source,decode_error = renderer:render(data,level.tw,nil,level.th)
                        if source then
                            local index = group.head
                            while index >= 0 do
                                local x,y = index % size,math.floor(index/size)
                                output:setPixel(x,y,source:getPixel(source_x[index],source_y[index]))
                                index = next_pixel[index]
                            end
                            source:free(); source = nil
                            drawn = true
                        else last_error = decode_error end
                    end
                end
            end
        end
    end)
    if source then source:free() end
    if not ok or not drawn then
        if output then output:free() end
        return nil, not ok and tostring(err) or last_error
    end
    return output,last_error,size*size
end
return Warp
