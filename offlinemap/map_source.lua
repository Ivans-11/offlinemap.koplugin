-- Shared entry point; providers expose path, format, kind, zooms, start,
-- info(), getTile(z,x,y), and close(). Searchable tile sources also provide
-- eachTile(visit) (highest zoom first).
-- View coordinates are XYZ; tiles are encoded image/MVT bytes or on-demand raster/vector requests.
-- Missing tiles return nil; returning false from visit stops iteration.
-- Optional eachPlace(visit) supplies {text, names, lon, lat, z, tolerance} and
-- returns a skipped-data count; search_id identifies the selected map for caching.
-- Optional ready(path)/prepare(path) build a persistent cache before interactive opening.
-- Multi-map containers additionally expose list(path): { {id, name}, ... }.
-- open(path, id) selects a map; omitting id selects the first one for covers.
-- Coverage is advisory: contains(lon,lat) or info().bounds (W,S,E,N); nil means unknown.
local _ = require("offlinemap/i18n")
local Source = { formats = {
    {extension="pbf", provider="osm", mimetype="application/vnd.openstreetmap.data+pbf"},
    {extension="osm", mimetype="application/vnd.openstreetmap.data+xml"},
    {extension="mbtiles", mimetype="application/x-mbtiles"},
    {extension="pmtiles", mimetype="application/vnd.pmtiles"},
    {extension="gemf", mimetype="application/x-gemf"},
    {extension="gpkg", mimetype="application/geopackage+sqlite3"},
} }
local function provider(path)
    local extension = path:lower():match("%.([^./]+)$") or ""
    for _, format in ipairs(Source.formats) do
        if extension == format.extension then
            return require("offlinemap/formats/" .. (format.provider or extension))
        end
    end
    error(_.format("Unsupported map file format: %s.", extension), 0)
end
function Source.ready(path)
    local module = provider(path)
    return not module.ready or module.ready(path)
end
function Source.prepare(path) return provider(path).prepare(path) end
function Source.open(path, id) return provider(path).open(path, id) end
function Source.list(path)
    local module = provider(path)
    if module.list then return module.list(path) end
end
function Source.contains(map, lon, lat)
    if map.contains then return map:contains(lon,lat) end
    return require("offlinemap/geo").inBounds(map:info().bounds,lon,lat)
end
-- Normalize searchable content before it reaches the format-independent index.
function Source.searchable(map) return map.kind == "vector" or map.searchable == true end
function Source.eachPlace(map, visit)
    if map.eachPlace then return map:eachPlace(visit) end
    assert(map.kind == "vector", _("This map has no searchable place names."))
    local Vector, Geo = require("offlinemap/render/mvt"), require("offlinemap/geo")
    local skipped = 0
    map:eachTile(function(z,x,y,data)
        local ok,points = pcall(Vector.places,data)
        if not ok then skipped=skipped+1; return end
        for _, point in ipairs(points) do
            point.lon,point.lat = Geo.unproject(x+point.x,y+point.y,z)
            point.z,point.tolerance = z,math.max(0.001,360*point.precision/2^z)
            visit(point)
        end
    end)
    return skipped
end
return Source
