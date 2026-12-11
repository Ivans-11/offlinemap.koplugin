local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local Geo = require("offlinemap/geo")
local MBTiles = require("offlinemap/formats/mbtiles")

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
    local Index = require("offlinemap/search/index")
    local Search = require("offlinemap/search/query")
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
    -- Favorites reuse the same search entry point, but need no map-name index.
    local favorites = {
        {name="Old Park .*",z=2,x=2,y=2}, {name="Parkside",z=2,x=2,y=2},
        {name="Park",z=2,x=3,y=2}, {name="PARK",z=3,x=4,y=4},
    }
    local options = {search_map=false,favorites=favorites}
    local function find_favorites(query)
        return Search.find(dir .. "/tms.mbtiles",query,"en",string.lower,center,nil,options)
    end
    local favorite_matches = find_favorites(" park ")
    eq(#favorite_matches.items,4)
    for i, name in ipairs({"PARK","Park","Parkside","Old Park .*"}) do
        eq(favorite_matches.items[i].text,name); assert(favorite_matches.items[i].favorite)
    end
    eq(favorite_matches.items[1].z,3); eq(favorite_matches.items[1].x,4); eq(favorite_matches.items[1].y,4)
    eq(#find_favorites(".*").items,1) -- literal matching also applies to favorites
    favorites[1].name = "自强路"; eq(#find_favorites("自强").items,1)
    table.remove(favorites,1); eq(#find_favorites("自强").items,0)
    options.search_map = true
    local combined = Search.find(path,"park","en",string.lower,center,nil,options)
    eq(#combined.items,50); assert(combined.limited)
    eq(combined.items[1].text,"PARK")
    for i=1,47 do -- preserve map result order
        eq(combined.items[i+3].text,found.items[i].text)
        eq(combined.items[i+3].lon,found.items[i].lon)
    end
    options.favorites, options.search_map = nil, false
    eq(#find_favorites("park").items,0)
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

test("GeoPackage point names, coordinate transforms and per-map index reuse", function()
    local restore = T.stubModules{
        util={makePath=function() end}, datastorage={getDataDir=function() return dir end},
        ["libs/libkoreader-lfs"]={attributes=function() return {size=1,modification=1,change=1} end},
    }
    local Source = require("offlinemap/map_source")
    local Search = require("offlinemap/search/query")
    local path, center = dir .. "/places.gpkg", {lon=2.2945,lat=48.8584}
    local map = Source.open(path,'region"map')
    assert(Source.searchable(map)); map:close()
    map = Source.open(dir .. "/region.gpkg")
    assert(not Source.searchable(map)); map:close()
    assert(not require("offlinemap/search/index").ready(path,'region"map'))
    local found = Search.find(path,"tower","zh",string.lower,center,'region"map')
    assert(require("offlinemap/search/index").ready(path,'region"map'))
    eq(#found.items,3); eq(found.items[1].text,"铁塔"); eq(found.items[2].text,"花园")
    near(found.items[1].lon,center.lon); near(found.items[1].lat,center.lat)
    eq(found.items[1].z,3); eq(found.skipped,3)
    near(found.items[3].lon,center.lon); near(found.items[3].lat,center.lat)
    local chinese = Search.find(path,"花园","en",string.lower,center,'region"map')
    eq(#chinese.items,1); eq(chinese.items[1].text,"Tower Garden")
    near(chinese.items[1].lon,2.5); near(chinese.items[1].lat,48.8)
    local other = Search.find(path,"铁塔","zh",string.lower,center,"second")
    eq(#other.items,1); eq(other.items[1].z,2)
    local Places = require("offlinemap/formats/gpkg_places")
    local each = Places.each
    Places.each = function() error("unexpected feature scan") end
    eq(#Search.find(path,"铁塔","zh",string.lower,center,'region"map').items,1)
    Places.each = each
    restore()
end)
