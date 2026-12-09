-- Shared entry point; providers expose path, format, kind, zooms, start,
-- info(), getTile(z,x,y), and close(). Searchable tile sources also provide
-- eachTile(visit) (highest zoom first).
-- View coordinates are XYZ; tiles are encoded image/MVT bytes or RasterGrid requests.
-- Missing tiles return nil; returning false from visit stops iteration.
-- Multi-map containers additionally expose list(path): { {id, name}, ... }.
-- open(path, id) selects a map; omitting id selects the first one for covers.
local _ = require("offlinemap/i18n")
local Source = { formats = {
    {extension="mbtiles", mimetype="application/x-mbtiles"},
    {extension="pmtiles", mimetype="application/vnd.pmtiles"},
    {extension="gemf", mimetype="application/x-gemf"},
    {extension="gpkg", mimetype="application/geopackage+sqlite3"},
} }
local function provider(path)
    local extension = path:lower():match("%.([^./]+)$") or ""
    for _, format in ipairs(Source.formats) do
        if extension == format.extension then
            return require("offlinemap/" .. extension)
        end
    end
    error(_.format("Unsupported map file format: %s.", extension), 0)
end
function Source.open(path, id) return provider(path).open(path, id) end
function Source.list(path)
    local module = provider(path)
    if module.list then return module.list(path) end
end
return Source
