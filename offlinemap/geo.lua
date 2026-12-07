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
return Geo
