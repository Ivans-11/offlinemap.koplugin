-- All renderer/provider boundaries use XYZ coordinates, never TMS rows.
local Geo = { max_lat = 85.0511287798 }
function Geo.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
function Geo.finite(v)
    return type(v) == "number" and v == v and math.abs(v) < math.huge
end
function Geo.project(lon, lat, z)
    local n = 2 ^ z
    lat = Geo.clamp(lat, -Geo.max_lat, Geo.max_lat) * math.pi / 180
    return (lon + 180) / 360 * n,
        (1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * n
end
function Geo.unproject(x, y, z)
    local a = math.pi * (1 - 2 * y / 2 ^ z)
    return x / 2 ^ z * 360 - 180, math.atan((math.exp(a) - math.exp(-a)) / 2) * 180 / math.pi
end
function Geo.tmsRow(y, z) return 2 ^ z - 1 - y end
-- Great-circle distance in meters; haversine stays accurate for nearby places.
function Geo.distance(lon1, lat1, lon2, lat2)
    local rad = math.pi / 180
    local a = math.sin((lat2-lat1)*rad/2)^2
        + math.cos(lat1*rad)*math.cos(lat2*rad)*math.sin((lon2-lon1)*rad/2)^2
    return 2 * 6371008.8 * math.asin(math.sqrt(Geo.clamp(a,0,1)))
end
-- Local ground scale of the common Web Mercator view, regardless of source CRS.
function Geo.scaleBar(lat, z, tile_size, max_width)
    local meters_per_pixel = 2 * math.pi * 6378137
        * math.cos(Geo.clamp(lat, -Geo.max_lat, Geo.max_lat) * math.pi / 180) / (tile_size * 2 ^ z)
    local maximum = meters_per_pixel * max_width
    local unit = 10 ^ math.floor(math.log(maximum) / math.log(10))
    local fraction = maximum / unit
    local distance = (fraction >= 5 and 5 or fraction >= 2 and 2 or 1) * unit
    return distance, math.max(1, math.floor(distance / meters_per_pixel + 0.5))
end
function Geo.normalize(x, y, z)
    local n = 2 ^ z
    return x % n, Geo.clamp(y, 0, n - 1e-9)
end
function Geo.numbers(value, count)
    if type(value) ~= "string" then return nil end
    local result = {}
    for part in (value .. ","):gmatch("(.-),") do
        local num = tonumber(part)
        if not Geo.finite(num) then return nil end
        result[#result + 1] = num
    end
    if #result ~= count then return nil end
    return result
end
-- Optional geographic bounds: west, south, east, north. Nil means unknown.
function Geo.inBounds(bounds, lon, lat)
    if type(bounds) == "string" then bounds = Geo.numbers(bounds,4) end
    if type(bounds) ~= "table" then return end
    for i=1,4 do if not Geo.finite(bounds[i]) then return end end
    local west,south,east,north = unpack(bounds)
    if math.abs(west)>180 or math.abs(east)>180 or south < -90 or north > 90
        or south >= north or west == east then return end
    local function longitudeInside(value)
        if west > east then return value >= west or value <= east end
        return value >= west and value <= east
    end
    return lat >= south and lat <= north and (longitudeInside(lon)
        or math.abs(lon)==180 and longitudeInside(-lon))
end
return Geo
