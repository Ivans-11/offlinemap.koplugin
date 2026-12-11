local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Coordinates = {}

function Coordinates.show(viewer)
    local UIManager = require("ui/uimanager")
    local model = viewer.model
    local lon,lat = Geo.unproject(model.x,model.y,model.z)
    local dialog
    dialog = require("ui/widget/multiinputdialog"):new{
        modal=true, title=_("Go to coordinates"),
        fields={
            {description=_("Latitude (°, north + / south −)"), text=string.format("%.10f",lat), input_type="number"},
            {description=_("Longitude (°, east + / west −)"), text=string.format("%.10f",lon), input_type="number"},
            {description=_("Z (zoom level)"), text=tostring(model.z), input_type="number"},
        },
        buttons={{
            {text=_("Cancel"),id="close",callback=function() UIManager:close(dialog) end},
            {text=_("Go to"),is_enter_default=true,callback=function()
                local fields = dialog:getFields()
                local lat,lon,z = tonumber(fields[1]),tonumber(fields[2]),tonumber(fields[3])
                local supported = false
                for _, zoom in ipairs(model.provider.zooms) do
                    if z == zoom then supported=true; break end
                end
                local message
                if not supported then
                    message=_.format("Choose a supported zoom level: %s.",table.concat(model.provider.zooms,", "))
                elseif not Geo.finite(lat) or math.abs(lat) > Geo.max_lat then
                    message=_.format("Latitude must be between −%s° and %s°.",tostring(Geo.max_lat),tostring(Geo.max_lat))
                elseif not Geo.finite(lon) or math.abs(lon) > 180 then
                    message=_("Longitude must be between −180° and 180°.")
                end
                if message then
                    UIManager:show(require("ui/widget/infomessage"):new{text=message})
                    return
                end
                local function go()
                    UIManager:close(dialog)
                    model:setView(z,Geo.project(lon,lat,z))
                    viewer.pan=nil
                    viewer:refresh(true)
                end
                if require("offlinemap/map_source").contains(model.provider,lon,lat) == false then
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text=_("The location is outside this map's known coverage. Continue anyway?"),
                        ok_text=_("Go to"), ok_callback=go,
                    })
                else
                    go()
                end
            end},
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return Coordinates
