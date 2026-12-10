local _ = require("offlinemap/i18n")
local Settings = {}
local import_info = "Applies to future OSM imports only; existing caches are reused. Higher limits may increase import time and disk usage."
local limits = {
    label_size = {title="Map label font size", default=13, min=10, max=22, step=1, info="Applies to vector map labels."},
    features = {title="Features per tile", default=8000, min=1000, max=32000, step=1000},
    vertices = {title="Vertices per tile", default=40000, min=10000, max=160000, step=10000},
    osm_objects = {title="OSM objects per file", default=250000, min=50000, max=500000, step=50000, info=import_info},
    osm_refs = {title="OSM references per file", default=2000000, min=500000, max=4000000, step=500000, info=import_info},
}

function Settings.get(name)
    local spec = limits[name]
    local value = G_reader_settings and G_reader_settings:readSetting("offlinemap_" .. name)
    if name == "search_favorites" then return value ~= false end
    if name == "search_result_info" then return value == "coordinates" and value or "distance" end
    if type(value) == "number" and value >= spec.min and value <= spec.max and value == math.floor(value) then
        return value
    end
    return spec.default
end

function Settings.menu()
    local items = {}
    for i, name in ipairs({"features", "vertices", "osm_objects", "osm_refs", "label_size"}) do
        local spec = limits[name]
        items[i] = {
            text_func = function() return string.format("%s: %d", _(spec.title), Settings.get(name)) end,
            keep_menu_open = true,
            callback = function(menu)
                local SpinWidget = require("ui/widget/spinwidget")
                require("ui/uimanager"):show(SpinWidget:new{
                    title_text = _(spec.title),
                    info_text = _(spec.info or "Applies to map rendering when you next open a map. Higher limits show more detail but may use more memory and take longer to load."),
                    value = Settings.get(name), default_value = spec.default,
                    value_min = spec.min, value_max = spec.max,
                    value_step = spec.step, value_hold_step = spec.step * 4,
                    precision = "%d",
                    callback = function(spin)
                        G_reader_settings:saveSetting("offlinemap_" .. name, spin.value)
                        if menu then menu:updateItems() end
                    end,
                })
            end,
        }
    end
    items[#items + 1] = {
        text = _("Include favorites in search"),
        checked_func = function() return Settings.get("search_favorites") end,
        callback = function()
            G_reader_settings:saveSetting("offlinemap_search_favorites", not Settings.get("search_favorites"))
        end,
    }
    local result_options = {}
    for i, option in ipairs({{id="distance",title="Distance from map center"}, {id="coordinates",title="Coordinates"}}) do
        result_options[i] = {
            text=_(option.title), radio=true,
            checked_func=function() return Settings.get("search_result_info") == option.id end,
            callback=function() G_reader_settings:saveSetting("offlinemap_search_result_info",option.id) end,
        }
    end
    items[#items+1] = {text=_("Search result details"),sub_item_table=result_options}
    return {text=_("Offline maps"), sorting_hint="setting", sub_item_table=items}
end

return Settings
