-- Shared grayscale rules for MVT and imported OSM. Unknown classes retain a fallback.
local Style = {}
local roads = {
    motorway=4, trunk=4, primary=3, secondary=2, tertiary=2,
    residential=1, unclassified=1, minor=1, service=0,
    path=-1, footway=-1, cycleway=-1, steps=-1, pedestrian=-1, track=-1,
}
local places = {country=0, state=1, city=2, town=3, village=4, suburb=5, hamlet=6, neighbourhood=6}
local place_zooms = {0, 3, 5, 8, 11, 12, 13}

function Style.category(layer, class)
    if layer:find('water') then return 'water' end
    if layer:find('building') then return 'building' end
    if layer:find('bound') then return 'boundary' end
    if layer == 'place' or layer == 'places' then return 'place' end
    if layer:find('transport') or layer:find('road') or roads[class] then return 'road' end
    if layer:find('land') or layer:find('park') then return 'land' end
    return layer
end

function Style.path(layer, kind, class, zoom)
    local category = Style.category(layer, class)
    local z = zoom or 14
    if kind == 1 then
        if category ~= 'place' and z < 16 then return nil end
        if category == 'place' and not Style.label(layer, kind, class, z) then return nil end
        return 'fill="#555"'
    elseif kind == 3 then
        if category == 'water' then return 'fill="#bbb"' end
        if category == 'building' then
            if z < 13 then return nil end
            return z < 16 and 'fill="#ccc"' or 'fill="#ccc" stroke="#999" stroke-width="0.5"'
        end
        return 'fill="#eee"'
    end
    if category == 'water' then return 'fill="none" stroke="#999" stroke-width="1.5"' end
    if category == 'boundary' then return 'fill="none" stroke="#999" stroke-width="0.7" stroke-dasharray="4 3"' end
    if category == 'road' then
        class = (class or ''):gsub('_link$', '')
        local level = roads[class]
        if level and z < (level < 0 and 14 or level == 0 and 13 or level == 1 and 11 or 0) then return nil end
        if class == 'rail' or class == 'railway' then
            return 'fill="none" stroke="#777" stroke-width="1" stroke-dasharray="5 3"'
        end
        if level and level < 0 then
            return 'fill="none" stroke="#888" stroke-width="0.8" stroke-dasharray="2 2"'
        end
        local width = (level and (0.8 + level * 0.35) or 1.2) * (z >= 16 and 1.4 or z < 12 and 0.75 or 1)
        return string.format('fill="none" stroke="%s" stroke-width="%.2f"', level and level >= 2 and '#444' or '#888', width)
    end
    return 'fill="none" stroke="#999" stroke-width="0.8"'
end

function Style.label(layer, kind, class, zoom)
    local category = Style.category(layer, class)
    local z = zoom or 0
    if category == 'place' then
        local level = places[class] or 3
        local minzoom = place_zooms[level + 1]
        if class == nil or class == '' then minzoom = 0 end
        if z >= minzoom then return level, level <= 2 and 3 or 1 end
    elseif category == 'road' and kind == 2 then
        if z >= 13 then return 10, -1 end
    elseif z >= 14 then
        return kind == 1 and 20 or 30, -1
    end
end

-- A long segment gives road names a useful anchor without expensive text-on-path layout.
function Style.lineAnchor(anchor, x1, y1, x2, y2, size)
    local x, y = (x1+x2)/2, (y1+y2)/2
    local length = (x2-x1)^2 + (y2-y1)^2
    if x >= 0 and y >= 0 and x < size and y < size and length >= 40^2
        and (not anchor or length > anchor.length) then
        return {x=x, y=y, length=length}
    end
    return anchor
end

function Style.sortLabels(labels)
    table.sort(labels, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.text ~= b.text then return a.text < b.text end
        if a.y ~= b.y then return a.y < b.y end
        return a.x < b.x
    end)
end
return Style
