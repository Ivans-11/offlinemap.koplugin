local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local Geo = require("offlinemap/geo")
local MBTiles = require("offlinemap/mbtiles")

test("search index reuse, invalidation, translations and ranking before limiting", function()
    local revision = 1
    local restore = T.stubModules{
        util = {makePath=function() end},
        datastorage = {getDataDir=function() return dir end},
        ["libs/libkoreader-lfs"] = {attributes=function()
            return {size=1, modification=revision, change=revision}
        end},
    }
    local center = {lon=0, lat=0}
    local Index = require("offlinemap/searchindex")
    local Search = require("offlinemap/search")
    for _, scheme in ipairs({"tms", "xyz"}) do
        local path = dir .. "/search-" .. scheme .. ".mbtiles"
        local found = Search.find(path, "TOWN &", "zh", string.lower, center)
        eq(#found.items, 1); eq(found.items[1].text, "湖边镇"); eq(found.items[1].z, 3)
        eq(found.skipped, 1); assert(not found.limited)
        local lon, lat = Geo.unproject(2.5, 2.5, 3)
        near(found.items[1].lon, lon); near(found.items[1].lat, lat)
    end
    local pm = Search.find(dir .. "/search.pmtiles", "湖边", "zh", string.lower, center)
    eq(#pm.items, 2); eq(pm.skipped, 0)
    local path = dir .. "/search-tms.mbtiles"
    eq(#Search.find(path, "湖边", "en", string.lower, center).items, 1)
    eq(#Search.find(path, ".*", "en", string.lower, center).items, 0) -- literal, not a pattern
    eq(#Search.find(path, " ", "en", string.lower, center).items, 0)
    assert(not pcall(Search.find, dir .. "/tms.mbtiles", "town", "en", string.lower, center))
    path = dir .. "/ranked.mbtiles"
    local found = Search.find(path, "park", "en", string.lower, center)
    eq(#found.items, 50); assert(found.limited)
    eq(found.items[1].text, "Park"); eq(found.items[2].text, "Park")
    assert(math.abs(found.items[1].lon) < math.abs(found.items[2].lon))
    assert(found.items[3].text:find("^Parkside"))
    -- Index hits do not read or decompress source tiles, even after language changes.
    local eachTile = MBTiles.eachTile
    MBTiles.eachTile = function() error("unexpected map scan") end
    local cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    eq(#Search.find(path, "公园", "en", string.lower, center).items, 50)
    eq(Search.find(path, "quoted", "en", string.lower, center).items[1].text, 'A "quoted" place')
    eq(#Search.find(path, '"', "en", string.lower, center).items, 1)
    eq(#Search.find(path, "zz", "en", string.lower, center).items, 0)
    -- A failed replacement must not turn into a reusable partial index.
    revision = 2
    assert(not pcall(Index.open, path, string.lower))
    revision = 1
    cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    revision = 2
    MBTiles.eachTile = eachTile
    cached = Index.open(path, string.lower); assert(not cached.reused); cached:close()
    cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    restore()
end)
