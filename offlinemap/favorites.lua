local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Favorites = {}

function Favorites.restore(saved, zooms)
    local items, supported = {}, {}
    for _, z in ipairs(zooms) do supported[z] = true end
    if type(saved) ~= "table" then return items end
    for _, item in ipairs(saved) do
        if type(item) == "table" and type(item.name) == "string" and item.name:find("%S")
            and Geo.finite(item.z) and supported[item.z] and Geo.finite(item.x) and Geo.finite(item.y)
            and item.y >= 0 and item.y < 2^item.z then
            local x, y = Geo.normalize(item.x, item.y, item.z)
            items[#items + 1] = {name=item.name, z=item.z, x=x, y=y}
        end
    end
    return items
end

function Favorites.save(viewer, item, index)
    if viewer.closed then return end
    viewer.favorites = viewer.favorites or {}
    if item then
        viewer.favorites[index or #viewer.favorites + 1] = {
            name=item.name, z=item.z, x=item.x, y=item.y,
        }
    else
        table.remove(viewer.favorites, index)
    end
    viewer.favorites_dirty = true
    return viewer:onFlushSettings()
end

function Favorites.show(viewer)
    local UIManager = require("ui/uimanager")
    local Menu = require("ui/widget/menu")
    local InputDialog = require("ui/widget/inputdialog")
    viewer.favorites = viewer.favorites or {}
    local menu
    local function edit(index)
        local item = index and viewer.favorites[index] or viewer.model:state()
        local lon, lat = Geo.unproject(item.x, item.y, item.z)
        local dialog
        local function save(name)
            if viewer.closed then return end
            UIManager:close(dialog)
            local saved = name and {name=name, z=item.z, x=item.x, y=item.y} or nil
            if Favorites.save(viewer, saved, index) then Favorites.show(viewer) end
        end
        local buttons = {
            { text = _("Cancel"), id = "close", callback = function()
                UIManager:close(dialog); Favorites.show(viewer)
            end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local name = dialog:getInputText():match("^%s*(.-)%s*$")
                if name ~= "" then save(name) end
            end },
        }
        if index then table.insert(buttons, 1, {text=_("Delete"), callback=function() save() end}) end
        dialog = InputDialog:new{
            modal = true, title = index and _("Edit favorite") or _("Save current position"),
            input = item.name or string.format("%.4f, %.4f", lat, lon), buttons = {buttons},
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end
    local items = { {text=_("Save current position"), callback=function() edit() end} }
    for i, item in ipairs(viewer.favorites) do
        local lon, lat = Geo.unproject(item.x, item.y, item.z)
        items[#items + 1] = {
            text = item.name, favorite_index = i,
            mandatory = string.format("%.4f, %.4f", lat, lon),
            callback = function()
                if viewer.closed then return end
                viewer.model:setView(item.z, item.x, item.y)
                viewer.pan = nil
                viewer:refresh(true)
            end,
        }
    end
    menu = Menu:new{
        modal = true, title = _("Favorites"), item_table = items,
        subtitle = _("Hold a favorite to rename or delete it."),
        width = require("device").screen:getWidth(),
        close_callback = function() UIManager:close(menu) end,
        onMenuHold = function(_, item)
            if item.favorite_index then UIManager:close(menu); edit(item.favorite_index) end
            return true
        end,
    }
    UIManager:show(menu)
end

return Favorites
