-- Bounded MVT decoder and a basic grayscale style. KOReader renders the SVG.
-- No external styles, fonts, labels or native map engine are required.
local Vector = {}
local MAX_BYTES, MAX_FEATURES, MAX_POINTS = 4 * 1024 * 1024, 4000, 30000

local function unpackTile(data)
    assert(#data <= MAX_BYTES, "tile too large")
    if data:sub(1, 2) ~= "\31\139" then return data end
    local ffi = require("ffi")
    -- KOReader's ffi/zlib wrapper only exposes zlib streams, not gzip.
    -- Use its bundled libz with a bounded output buffer for gzip input.
    if not Vector.zlib then
        ffi.cdef[[
            typedef struct {
                const unsigned char *next_in; unsigned int avail_in; unsigned long total_in;
                unsigned char *next_out; unsigned int avail_out; unsigned long total_out;
                char *msg; void *state;
                void *(*zalloc)(void *, unsigned int, unsigned int);
                void (*zfree)(void *, void *); void *opaque;
                int data_type; unsigned long adler; unsigned long reserved;
            } offlinemap_zstream;
            const char *zlibVersion(void);
            int inflateInit2_(offlinemap_zstream *, int, const char *, int);
            int inflate(offlinemap_zstream *, int);
            int inflateEnd(offlinemap_zstream *);
        ]]
        Vector.zlib = ffi.loadlib("z", 1)
    end
    local z = Vector.zlib
    local output = ffi.new("unsigned char[?]", MAX_BYTES + 1)
    local stream = ffi.new("offlinemap_zstream[1]")
    stream[0].next_in, stream[0].avail_in = ffi.cast("const unsigned char *", data), #data
    stream[0].next_out, stream[0].avail_out = output, MAX_BYTES + 1
    assert(z.inflateInit2_(stream, 31, z.zlibVersion(), ffi.sizeof(stream[0])) == 0, "gzip init failed")
    local result = z.inflate(stream, 4) -- Z_FINISH
    local length, remaining = tonumber(stream[0].total_out), stream[0].avail_in
    z.inflateEnd(stream)
    assert(result == 1 and length <= MAX_BYTES and remaining == 0, "invalid or oversized gzip tile")
    return ffi.string(output, length)
end

local function reader(data)
    return { data = data, pos = 1 }
end
local function varint(r)
    local value, factor = 0, 1
    for i = 1, 10 do
        local b = r.data:byte(r.pos)
        assert(b and (i < 10 or b <= 1), "invalid varint")
        r.pos = r.pos + 1
        value = value + (b % 128) * factor
        if b < 128 then return value end
        factor = factor * 128
    end
    error("invalid varint")
end
local function field(r)
    local tag = varint(r)
    local number, wire = math.floor(tag / 8), tag % 8
    assert(number > 0 and number < 2 ^ 29, "invalid field")
    if wire == 0 then return number, wire, varint(r) end
    local length
    if wire == 2 then length = varint(r)
    elseif wire == 1 then length = 8
    elseif wire == 5 then length = 4
    else error("unsupported wire type") end
    assert(length <= #r.data - r.pos + 1, "truncated field")
    local value = r.data:sub(r.pos, r.pos + length - 1)
    r.pos = r.pos + length
    return number, wire, value
end
local function delta(r)
    local value = varint(r)
    assert(value <= 4294967295, "invalid coordinate")
    if value % 2 == 0 then return value / 2 end
    return -(value + 1) / 2
end

local function geometry(data, kind, extent, size, budget)
    local r, parts = reader(data), {}
    local x, y, vertices, open, start = 0, 0, 0, false, 1
    local scale = size / extent
    local function finish()
        assert(not open or (kind == 2 and vertices >= 2), "unfinished geometry")
    end
    while r.pos <= #data do
        local command = varint(r)
        local op, count = command % 8, math.floor(command / 8)
        assert((count > 0 or op == 7) and count <= MAX_POINTS, "invalid command count")
        if op == 7 then
            assert(kind == 3, "invalid ring")
            -- Legacy MVT producers repeat ClosePath or give it a zero count.
            -- Degenerate rings can arise after quantization; drop only that ring.
            if open then
                if vertices >= 3 then parts[#parts + 1] = "Z"
                else for i = #parts, start, -1 do parts[i] = nil end end
            end
            open = false
        else
            assert(op == 1 or op == 2, "invalid command")
            if op == 1 then
                finish()
                assert(kind == 1 or count == 1, "invalid MoveTo")
                vertices, open = 0, kind ~= 1
                start = #parts + 1
            else
                assert(kind ~= 1 and open, "LineTo without MoveTo")
            end
            budget.points = budget.points + count
            assert(budget.points <= MAX_POINTS, "too many vertices")
            for i = 1, count do
                x, y = x + delta(r), y + delta(r)
                assert(math.abs(x) <= extent * 16 and math.abs(y) <= extent * 16, "coordinate out of range")
                vertices = vertices + 1
                local px, py = x * scale, y * scale
                if kind == 1 then
                    parts[#parts + 1] = string.format("M%.2f %.2fa2 2 0 1 0 4 0a2 2 0 1 0-4 0Z", px - 2, py)
                else
                    parts[#parts + 1] = string.format("%s%.2f %.2f", op == 1 and "M" or "L", px, py)
                end
            end
        end
    end
    finish()
    return table.concat(parts, " ")
end

local function style(name, kind)
    if kind == 1 then return 'fill="#666"' end
    if kind == 2 then
        if name:find("water") then return 'fill="none" stroke="#999" stroke-width="1.5"' end
        if name:find("bound") then return 'fill="none" stroke="#999" stroke-width="0.7" stroke-dasharray="3 2"' end
        return 'fill="none" stroke="#555" stroke-width="1.2"'
    end
    if name:find("water") then return 'fill="#bbb"' end
    if name:find("building") then return 'fill="#aaa" stroke="#888" stroke-width="0.4"' end
    return 'fill="#e5e5e5"'
end

function Vector.toSVG(data, size)
    data = unpackTile(data)
    local tile, groups = reader(data), { {}, {}, {} }
    local budget = { points = 0, features = 0 }
    local layers = 0
    while tile.pos <= #data do
        local number, wire, value = field(tile)
        if number == 3 then
            assert(wire == 2, "invalid layer")
            layers = layers + 1
            assert(layers <= 64, "too many layers")
            local layer, features = reader(value), {}
            local name, extent, version = "", 4096, 1
            while layer.pos <= #layer.data do
                local n, w, v = field(layer)
                if n == 1 then assert(w == 2, "invalid layer name"); name = v:lower()
                elseif n == 2 then
                    assert(w == 2, "invalid feature")
                    budget.features = budget.features + 1
                    assert(budget.features <= MAX_FEATURES, "too many features")
                    features[#features + 1] = v
                elseif n == 5 then assert(w == 0, "invalid extent"); extent = v
                elseif n == 15 then assert(w == 0, "invalid version"); version = v end
            end
            assert(extent >= 1 and extent <= 65536 and (version == 1 or version == 2), "unsupported layer")
            for _, feature in ipairs(features) do
                local r, kind, commands = reader(feature), 0, {}
                while r.pos <= #feature do
                    local n, w, v = field(r)
                    if n == 3 then assert(w == 0, "invalid type"); kind = v
                    elseif n == 4 then assert(w == 2, "invalid geometry"); commands[#commands + 1] = v end
                end
                assert(kind >= 0 and kind <= 3, "unsupported geometry")
                if kind > 0 then
                    local path = geometry(table.concat(commands), kind, extent, size, budget)
                    if path ~= "" then
                        local group = groups[4 - kind] -- areas, then lines, then points
                        group[#group + 1] = '<path ' .. style(name, kind) .. ' d="' .. path .. '"/>'
                    end
                end
            end
        end
    end
    -- An empty protobuf tile is valid and represents an empty map area.
    assert(#data == 0 or layers > 0, "not an MVT tile")
    local svg = string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">', size, size, size, size)
        .. '<rect width="100%" height="100%" fill="white"/><g fill-rule="evenodd" stroke-linejoin="round" stroke-linecap="round">'
        .. table.concat(groups[1]) .. table.concat(groups[2]) .. table.concat(groups[3]) .. '</g></svg>'
    assert(#svg <= MAX_BYTES, "rendering too complex")
    return svg
end
return Vector
