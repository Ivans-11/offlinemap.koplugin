local Geo = require("offlinemap/geo")
local Query = {}

function Query.find(path, query, language, lowercase, center, map_id, options)
    query = lowercase(query):match("^%s*(.-)%s*$")
    if query == "" then return { items = {}, skipped = 0, limited = false } end
    options = options or {}
    local result = { items = {}, skipped = 0, limited = false }
    if options.search_map ~= false then
        local index = require("offlinemap/search/index").open(path, lowercase, map_id)
        local ok
        ok, result = pcall(index.find, index, query, language, center.lon, center.lat)
        index:close()
        if not ok then error(result, 0) end
    end
    -- Read the current favorites, never the persistent map-name index.
    local favorites = {}
    local rad = math.pi / 180
    for i, favorite in ipairs(options.favorites or {}) do
        local name = lowercase(favorite.name):match("^%s*(.-)%s*$")
        local start = name:find(query, 1, true)
        if start then
            local lon, lat = Geo.unproject(favorite.x, favorite.y, favorite.z)
            favorites[#favorites + 1] = {
                text = favorite.name, lon = lon, lat = lat, z = favorite.z,
                x = favorite.x, y = favorite.y, favorite = true, order = i,
                score = name == query and 0 or (start == 1 and 1 or 2),
                proximity = math.sin(lat*rad)*math.sin(center.lat*rad)
                    + math.cos(lat*rad)*math.cos(center.lat*rad)*math.cos((lon-center.lon)*rad),
            }
        end
    end
    table.sort(favorites, function(a, b)
        if a.score ~= b.score then return a.score < b.score end
        if a.proximity ~= b.proximity then return a.proximity > b.proximity end
        return a.order < b.order
    end)
    -- Favorites lead; keep the map index's alias-aware ranking intact.
    for _, place in ipairs(result.items) do favorites[#favorites + 1] = place end
    result.limited = result.limited or #favorites > 50
    for i = #favorites, 51, -1 do favorites[i] = nil end
    result.items = favorites
    return result
end

return Query
