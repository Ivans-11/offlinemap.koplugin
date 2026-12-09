local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Search = {}

function Search.find(path, query, language, lowercase, center, map_id)
    query = lowercase(query):match("^%s*(.-)%s*$")
    if query == "" then return { items = {}, skipped = 0, limited = false } end
    local index = require("offlinemap/searchindex").open(path, lowercase, map_id)
    local ok, result = pcall(index.find, index, query, language, center.lon, center.lat)
    index:close()
    if not ok then error(result, 0) end
    return result
end

function Search.show(viewer)
    local UIManager = require("ui/uimanager")
    local InputDialog = require("ui/widget/inputdialog")
    local InfoMessage = require("ui/widget/infomessage")
    local Menu = require("ui/widget/menu")
    local Trapper = require("ui/trapper")
    local dialog
    dialog = InputDialog:new{
        modal = true, -- Stay above the modal map, like the keyboard itself.
        title = _("Search places"), input = viewer.search_query or "",
        input_hint = _("Place name"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local query = dialog:getInputText():match("^%s*(.-)%s*$")
                if query == "" then return end
                viewer.search_query = query
                UIManager:close(dialog)
                local path, map_id = viewer.model.provider.path, viewer.model.provider.search_id
                local language = _.locale():match("^[^_]+")
                local lon, lat = Geo.unproject(viewer.model.x, viewer.model.y, viewer.model.z)
                local center = { lon = lon, lat = lat }
                Trapper:wrap(function()
                    local completed, ok, result = Trapper:dismissableRunInSubprocess(function()
                        -- Open a separate read-only connection in the child process.
                        return pcall(Search.find, path, query, language, require("util").stringLower, center, map_id)
                    end, _("Searching… The first search may take longer.\nTap or press Back to cancel."))
                    if not completed or viewer.closed then return end
                    if not ok then
                        require("logger").warn("OfflineMap search:", result)
                        UIManager:show(InfoMessage:new{ text = _("Map search failed.") })
                        return
                    end
                    local note = result.skipped > 0 and _("Some map data could not be searched.") or ""
                    if #result.items == 0 then
                        UIManager:show(InfoMessage:new{ text = _("No matching places found.") .. "\n" .. note })
                        return
                    end
                    local menu
                    local items = {}
                    for _, place in ipairs(result.items) do
                        items[#items + 1] = {
                            text = place.text,
                            mandatory = string.format("%.4f, %.4f", place.lat, place.lon),
                            callback = function()
                                if viewer.closed then return end
                                local model = viewer.model
                                model:setView(place.z, Geo.project(place.lon, place.lat, place.z))
                                viewer.pan = nil
                                viewer:refresh(true)
                            end,
                        }
                    end
                    if result.limited then note = _("Showing the 50 best matches. Refine your search for more.") .. "\n" .. note end
                    menu = Menu:new{
                        modal = true,
                        title = _.format("Search: %s", query), item_table = items,
                        subtitle = note ~= "" and note or nil,
                        width = require("device").screen:getWidth(),
                        close_callback = function() UIManager:close(menu) end,
                    }
                    UIManager:show(menu)
                end)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return Search
