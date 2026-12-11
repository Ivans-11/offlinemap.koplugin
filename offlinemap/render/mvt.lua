-- Bounded MVT decoder and a basic grayscale style. KOReader renders the SVG.
-- No external styles, fonts or native map engine are required.
local _ = require("offlinemap/i18n")
local Settings = require("offlinemap/settings")
local Style = require("offlinemap/render/style")
local Vector = {}
local MAX_BYTES = 4 * 1024 * 1024

local function check(condition, message, ...)
    if not condition then error(_.format(message, ...), 0) end
end


local function reader(data)
    return { data = data, pos = 1 }
end
local function varint(r)
    local value, factor = 0, 1
    for i = 1, 10 do
        local b = r.data:byte(r.pos)
        check(b and (i < 10 or b <= 1), "Invalid or incomplete PBF integer.")
        r.pos = r.pos + 1
        value = value + (b % 128) * factor
        if b < 128 then return value end
        factor = factor * 128
    end
    error(_("Invalid or incomplete PBF integer."), 0)
end
local function field(r)
    local tag = varint(r)
    local number, wire = math.floor(tag / 8), tag % 8
    check(number > 0 and number < 2 ^ 29, "Invalid PBF field number.")
    if wire == 0 then return number, wire, varint(r) end
    local length
    if wire == 2 then length = varint(r)
    elseif wire == 1 then length = 8
    elseif wire == 5 then length = 4
    else error(_("Unsupported PBF wire type."), 0) end
    check(length <= #r.data - r.pos + 1, "Incomplete PBF field data.")
    local value = r.data:sub(r.pos, r.pos + length - 1)
    r.pos = r.pos + length
    return number, wire, value
end
local function delta(r)
    local value = varint(r)
    check(value <= 4294967295, "Invalid geometry coordinate encoding.")
    if value % 2 == 0 then return value / 2 end
    return -(value + 1) / 2
end

local function geometry(data, kind, extent, size, budget, emit_path, want_anchor)
    local r, parts = reader(data), {}
    local x, y, vertices, open, start = 0, 0, 0, false, 1
    local anchor, previous_x, previous_y
    local scale = size / extent
    local function finish()
        check(not open or (kind == 2 and vertices >= 2), "Incomplete line or polygon geometry.")
    end
    while r.pos <= #data do
        local command = varint(r)
        local op, count = command % 8, math.floor(command / 8)
        check(count > 0 or op == 7, "Invalid geometry command count.")
        check(count <= budget.max_points, "Tile exceeds the vertex limit (%d).", budget.max_points)
        if op == 7 then
            check(kind == 3, "Polygon closing command used on non-polygon geometry.")
            -- Legacy MVT producers repeat ClosePath or give it a zero count.
            -- Degenerate rings can arise after quantization; drop only that ring.
            if open then
                if vertices >= 3 then
                    if emit_path then parts[#parts + 1] = "Z" end
                else for i = #parts, start, -1 do parts[i] = nil end end
            end
            open = false
        else
            check(op == 1 or op == 2, "Unknown geometry command.")
            if op == 1 then
                finish()
                check(kind == 1 or count == 1, "Invalid geometry start command.")
                vertices, open = 0, kind ~= 1
                previous_x, previous_y = nil, nil
                start = #parts + 1
            else
                check(kind ~= 1 and open, "Line command without a valid starting point.")
            end
            budget.points = budget.points + count
            check(budget.points <= budget.max_points, "Tile exceeds the vertex limit (%d).", budget.max_points)
            for i = 1, count do
                x, y = x + delta(r), y + delta(r)
                check(math.abs(x) <= extent * 16 and math.abs(y) <= extent * 16, "Geometry coordinates exceed the supported tile buffer.")
                vertices = vertices + 1
                local px, py = x * scale, y * scale
                if kind == 1 then
                    if want_anchor and not anchor and px >= 0 and px < size and py >= 0 and py < size then
                        anchor = { x = px, y = py }
                    end
                    if emit_path then
                        parts[#parts + 1] = string.format("M%.2f %.2fa2 2 0 1 0 4 0a2 2 0 1 0-4 0Z", px - 2, py)
                    end
                else
                    if want_anchor and kind == 2 and previous_x then
                        anchor = Style.lineAnchor(anchor, previous_x, previous_y, px, py, size)
                    end
                    previous_x, previous_y = px, py
                    if emit_path then
                        parts[#parts + 1] = string.format("%s%.2f %.2f", op == 1 and "M" or "L", px, py)
                    end
                end
            end
        end
    end
    finish()
    return table.concat(parts, " "), anchor
end

local function propertyValue(data)
    local r = reader(data)
    while r.pos <= #data do
        local n, w, v = field(r)
        if n == 1 and w == 2 and #v <= 256 then
            return v:gsub("%c", " "):match("^%s*(.-)%s*$")
        elseif (n == 4 or n == 5) and w == 0 then return v
        elseif n == 6 and w == 0 then return v % 2 == 0 and v / 2 or -(v + 1) / 2 end
    end
    return false
end

local function featureProperties(tags, keys, values, language)
    local r, props = reader(tags), {}
    while r.pos <= #tags do
        local key, index = keys[varint(r) + 1], varint(r) + 1
        check(key and values[index] ~= nil, "Invalid feature attribute reference.")
        if key == "name" or key == "name:en" or key == "name:" .. language or key == "rank" or key == "class" or key == "subclass" or key == "highway" then
            props[key] = values[index]
        end
    end
    local function name(key)
        local v = props[key]
        return type(v) == "string" and v ~= "" and v or nil
    end
    return name("name:" .. language) or name("name") or name("name:en"),
        type(props.rank) == "number" and props.rank or 100,
        name("highway") or name("class") or name("subclass")
end

local function eachFeature(data, max_features, visit, names_only)
    data = require("offlinemap/compression").unpack(data)
    local tile = reader(data)
    local budget = { features = 0, properties = 0 }
    local layers = 0
    while tile.pos <= #data do
        local number, wire, value = field(tile)
        if number == 3 then
            check(wire == 2, "Invalid MVT layer encoding.")
            layers = layers + 1
            check(layers <= 64, "Tile exceeds the 64 layer limit.")
            local layer, features, keys, values = reader(value), {}, {}, {}
            local name, extent, version = "", 4096, 1
            while layer.pos <= #layer.data do
                local n, w, v = field(layer)
                if n == 3 or n == 4 then
                    budget.properties = budget.properties + 1
                    check(budget.properties <= 65536, "Tile exceeds the 65,536 attribute entry limit.")
                end
                if n == 1 then check(w == 2, "Invalid layer name encoding."); name = v:lower()
                elseif n == 2 then
                    check(w == 2, "Invalid feature encoding.")
                    budget.features = budget.features + 1
                    check(budget.features <= max_features, "Tile exceeds the feature limit (%d).", max_features)
                    features[#features + 1] = v
                elseif n == 3 then check(w == 2, "Invalid attribute key encoding."); keys[#keys + 1] = v
                elseif n == 4 then check(w == 2, "Invalid attribute value encoding."); values[#values + 1] = propertyValue(v)
                elseif n == 5 then check(w == 0, "Invalid layer extent encoding."); extent = v
                elseif n == 15 then check(w == 0, "Invalid layer version encoding."); version = v end
            end
            check(extent >= 1 and extent <= 65536, "Layer coordinate extent is outside the supported range (1–65,536).")
            check(version == 1 or version == 2, "Unsupported MVT layer version (only 1 and 2 are supported).")
            if names_only then
                local has_names = false
                for _, key in ipairs(keys) do
                    if key == "name" or key:sub(1, 5) == "name:" then has_names = true; break end
                end
                -- Buildings and roads without name fields dominate many tiles.
                if not has_names then features = {} end
            end
            for _, feature in ipairs(features) do
                local r, kind, commands, tags = reader(feature), 0, {}, {}
                while r.pos <= #feature do
                    local n, w, v = field(r)
                    if n == 2 then check(w == 2, "Invalid feature attribute encoding."); tags[#tags + 1] = v
                    elseif n == 3 then check(w == 0, "Invalid geometry type encoding."); kind = v
                    elseif n == 4 then check(w == 2, "Invalid geometry data encoding."); commands[#commands + 1] = v end
                end
                check(kind >= 0 and kind <= 3, "Unsupported geometry type.")
                visit(name, extent, kind, table.concat(commands), table.concat(tags), keys, values)
            end
        end
    end
    check(#data == 0 or layers > 0, "Data contains no MVT layers.")
end

function Vector.toSVG(data, size, language, zoom)
    language = language or "en"
    local groups, labels = { {}, {}, {} }, {}
    local budget = { points = 0, max_points = Settings.get("vertices") }
    eachFeature(data, Settings.get("features"), function(name, extent, kind, commands, tags, keys, values)
        if kind == 0 then return end
        local text, rank, class = featureProperties(tags, keys, values, language)
        local style = Style.path(name, kind, class, zoom)
        local priority, font_delta = Style.label(name, kind, class, zoom)
        local want_anchor = text and priority and (style or kind == 1)
        -- Still validate hidden geometry and count its vertices, but do not format SVG.
        local path, anchor = geometry(commands, kind, extent, size, budget, style ~= nil, want_anchor)
        if path ~= "" and style then
            local group = groups[4 - kind] -- areas, then lines, then points
            group[#group + 1] = '<path ' .. style .. ' d="' .. path .. '"/>'
        end
        if anchor and text and priority and (style or kind == 1) then
            anchor.text, anchor.rank = text, rank
            anchor.place = Style.category(name, class) == "place"
            anchor.priority, anchor.font_delta = priority, font_delta
            anchor.centered = kind == 2
            labels[#labels + 1] = anchor
        end
    end)
    local svg = string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">', size, size, size, size)
        .. '<rect width="100%" height="100%" fill="white"/><g fill-rule="evenodd" stroke-linejoin="round" stroke-linecap="round">'
        .. table.concat(groups[1]) .. table.concat(groups[2]) .. table.concat(groups[3]) .. '</g></svg>'
    check(#svg <= MAX_BYTES, "Rendered tile exceeds the 4 MiB SVG limit.")
    Style.sortLabels(labels)
    -- Bound text shaping work even for very dense point layers.
    for i = #labels, 65, -1 do labels[i] = nil end
    return svg, labels
end
-- Extract point names once for the search index, without rendering geometry.
function Vector.places(data)
    -- Search has its own fixed budget so rendering settings do not invalidate the index.
    local places, budget = {}, { points = 0, max_points = 40000 }
    eachFeature(data, 65536, function(layer, extent, kind, commands, tags, keys, values)
        if kind ~= 1 then return end
        local r, names, first = reader(tags), {}, nil
        while r.pos <= #tags do
            local key, index = keys[varint(r) + 1], varint(r) + 1
            check(key and values[index] ~= nil, "Invalid feature attribute reference.")
            local value = values[index]
            if (key == "name" or key:sub(1, 5) == "name:") and type(value) == "string" and value ~= "" then
                names[key == "name" and "" or key:sub(6)] = value
                first = first or value
            end
        end
        if not first then return end
        local _, anchor = geometry(commands, kind, extent, 1, budget, false, true)
        if anchor then
            anchor.text, anchor.names = names[""] or names.en or first, names
            anchor.precision = 1 / extent
            places[#places + 1] = anchor
        end
    end, true)
    return places
end
return Vector
