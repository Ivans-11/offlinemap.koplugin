-- Viewport-wide label placement: tile images remain reusable while text crosses seams.
local Labels = {}
function Labels.paint(bb, labels, x, y, width, height)
    if #labels == 0 then return end
    local TextWidget = require('ui/widget/textwidget')
    local Font = require('ui/font')
    local BB = require('ffi/blitbuffer')
    local size = require('offlinemap/settings').get('label_size')
    require('offlinemap/mapstyle').sortLabels(labels)
    local occupied, seen = {}, {}
    -- Bound shaping and collision work independently of the number of visible tiles.
    for i=1,math.min(#labels,256) do
        if #occupied >= 64 then break end
        local label = labels[i]
        local duplicate = false
        for _, prior in ipairs(seen[label.text] or {}) do
            if (label.x-prior.x)^2 + (label.y-prior.y)^2 < 256^2 then duplicate = true; break end
        end
        if not duplicate then
            local widget = TextWidget:new{
                text=label.text, face=Font:getFace('cfont',size + label.font_delta),
                padding=0, max_width=math.min(240,width-12), auto_para_direction=true,
            }
            local ok,err = pcall(function()
                local d = widget:getSize()
                local candidates = label.centered and {{-d.w/2,-d.h/2}} or {
                    {-d.w/2,5}, {-d.w/2,-d.h-5}, {6,-d.h/2}, {-d.w-6,-d.h/2},
                }
                for _, offset in ipairs(candidates) do
                    local px,py = math.floor(label.x+offset[1]),math.floor(label.y+offset[2])
                    local box = {x=px-2,y=py-1,w=d.w+4,h=d.h+2}
                    local fits = box.x >= 2 and box.y >= 2 and box.x+box.w <= width-2 and box.y+box.h <= height-2
                    for _, other in ipairs(occupied) do
                        if box.x < other.x+other.w+3 and box.x+box.w+3 > other.x
                            and box.y < other.y+other.h+3 and box.y+box.h+3 > other.y then fits=false; break end
                    end
                    if fits then
                        bb:paintRect(x+box.x,y+box.y,box.w,box.h,BB.COLOR_WHITE)
                        widget:paintTo(bb,x+px,y+py)
                        occupied[#occupied+1] = box
                        seen[label.text] = seen[label.text] or {}
                        table.insert(seen[label.text],label)
                        return
                    end
                end
            end)
            widget:free()
            if not ok then error(err,0) end
        end
    end
end
return Labels
