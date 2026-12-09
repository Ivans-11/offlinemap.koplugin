-- Shared entry point; providers expose path, format, kind, zooms, start,
-- info(), getTile(z,x,y), eachTile(visit) (highest zoom first), and close().
-- Coordinates are XYZ and tiles are encoded image/MVT bytes.
-- Missing tiles return nil; returning false from visit stops iteration.
local _ = require("offlinemap/i18n")
local Source = { formats = {
    {extension="mbtiles", mimetype="application/x-mbtiles"},
    {extension="pmtiles", mimetype="application/vnd.pmtiles"},
} }
function Source.open(path)
    local extension = path:lower():match("%.([^./]+)$") or ""
    for _, format in ipairs(Source.formats) do
        if extension == format.extension then
            return require("offlinemap/" .. extension).open(path)
        end
    end
    error(_.format("Unsupported map file format: %s.", extension), 0)
end
return Source
