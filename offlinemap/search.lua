local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Settings = require("offlinemap/settings")
local Search = {}

function Search.available(viewer)
    return require("offlinemap/mapsource").searchable(viewer.model.provider)
        or (Settings.get("search_favorites") and #(viewer.favorites or {}) > 0)
end

function Search.find(path, query, language, lowercase, center, map_id, options)
    query = lowercase(query):match("^%s*(.-)%s*$")
    if query == "" then return { items = {}, skipped = 0, limited = false } end
    options = options or {}
    local result = { items = {}, skipped = 0, limited = false }
    if options.search_map ~= false then
        local index = require("offlinemap/searchindex").open(path, lowercase, map_id)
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

local function run(viewer, query)
    local UIManager = require("ui/uimanager")
    local Menu = require("ui/widget/menu")
    local InfoMessage = require("ui/widget/infomessage")
    local Trapper = require("ui/trapper")
    local provider = viewer.model.provider
    local path, map_id = provider.path, provider.search_id
    local language = _.locale():match("^[^_]+")
    local lowercase = require("util").stringLower
    local lon, lat = Geo.unproject(viewer.model.x, viewer.model.y, viewer.model.z)
    local center = {lon=lon,lat=lat}
    local show_distance = Settings.get("search_result_info") == "distance"
    local result = Search.find(path,query,language,lowercase,center,map_id,{
        search_map=false, favorites=Settings.get("search_favorites") and viewer.favorites or nil,
    })
    local menu, trap, closed, pending
    -- Trapper accepts an existing owner; no modal overlay blocks the favorites menu.
    local owner = {}
    local function cancel()
        local dismiss = owner.dismiss_callback
        owner.dismiss_callback = nil
        if dismiss then dismiss() end
    end
    local function close()
        if closed then return end
        closed = true
        cancel()
    end
    local function items()
        local list = {}
        for i=1,#result.items do
            local place = result.items[i]
            local detail
            if show_distance then
                local meters = math.floor(Geo.distance(lon,lat,place.lon,place.lat)+0.5)
                detail = meters < 1000 and string.format("%d m",meters) or string.format("%.1f km",meters/1000)
            else
                detail = string.format("%.4f, %.4f",place.lat,place.lon)
            end
            list[#list+1] = {
                text=place.favorite and _.format("Favorite: %s",place.text) or place.text,
                mandatory=detail, place=place,
                callback=function()
                    if viewer.closed or closed then return end
                    close()
                    UIManager:close(menu)
                    if place.favorite then viewer.model:setView(place.z,place.x,place.y)
                    else viewer.model:setView(place.z,Geo.project(place.lon,place.lat,place.z)) end
                    viewer.pan=nil
                    viewer:highlightResult()
                end,
            }
        end
        if pending then list[#list+1]={text=_("Cancel map search"),callback=cancel} end
        return list
    end
    local function display(note)
        if closed or viewer.closed then return end
        if show_distance and #result.items > 0 then
            note = _("Distances from map center.") .. (note ~= "" and "\n" .. note or "")
        end
        if #result.items == 0 then
            UIManager:show(InfoMessage:new{text=note ~= "" and note or _("No matching places found.")})
        elseif menu then
            local selected = menu.selected and {x=menu.selected.x,y=menu.selected.y}
            local page = menu.page
            menu.item_table = items()
            menu.title_bar:setSubTitle(note,true)
            menu:updateItems()
            if selected and page == menu.page then menu:moveFocusTo(selected.x,selected.y) end
        else
            menu = Menu:new{
                modal=true, title=_.format("Search: %s",query), subtitle=note,
                item_table=items(), width=require("device").screen:getWidth(),
                onMenuHold=function(self, item)
                    local place = item.place
                    if viewer.closed or closed or not place or place.favorite then return true end
                    UIManager:show(require("ui/widget/confirmbox"):new{
                        text=_.format("Save “%s” to favorites?",place.text),
                        ok_text=_("Add to favorites"),
                        ok_callback=function()
                            if viewer.closed or closed or place.favorite then return end
                            local x,y = Geo.project(place.lon,place.lat,place.z)
                            x,y = Geo.normalize(x,y,place.z)
                            require("offlinemap/favorites").save(viewer,{
                                name=place.text, z=place.z, x=x, y=y,
                            })
                            place.favorite,place.x,place.y = true,x,y
                            menu.item_table=items()
                            menu:updateItems()
                        end,
                    })
                    return true
                end,
                onCloseWidget=function(self) close(); Menu.onCloseWidget(self) end,
            }
            UIManager:show(menu)
        end
    end
    local function notes()
        local note = result.skipped > 0 and _("Some map data could not be searched.") or ""
        if result.limited then note=_("Showing the 50 best matches. Refine your search for more.") .. " " .. note end
        return note
    end
    if not require("offlinemap/mapsource").searchable(provider) then display(notes()); return end
    local building = not require("offlinemap/searchindex").ready(path,map_id)
    local status = building and _("Building the place index… Future searches will be faster.")
        or _("Searching map places…")
    pending = true
    if #result.items > 0 then display(status) end
    local function show_wait()
        if not pending or closed or viewer.closed or menu then return end
        trap = require("ui/widget/trapwidget"):new{
            text=status .. "\n" .. _("Tap or press Back to cancel.")
                .. (building and "\n" .. _("Cancelled indexing will restart on the next search.") or ""),
            dismiss_callback=cancel,
        }
        UIManager:show(trap)
    end
    viewer.search_cancel = close
    UIManager:scheduleIn(0.35,show_wait)
    Trapper:wrap(function()
        local completed, ok, found = Trapper:dismissableRunInSubprocess(function()
            return pcall(Search.find,path,query,language,lowercase,center,map_id)
        end,owner)
        pending = false
        owner.dismiss_callback = nil
        UIManager:unschedule(show_wait)
        if trap then UIManager:close(trap) end
        if viewer.search_cancel == close then viewer.search_cancel=nil end
        if closed or viewer.closed then return end
        if not completed then
            if menu then
                display(building and _("Indexing cancelled. It will restart on the next search.") or _("Map search cancelled."))
            elseif building then
                display(_("Indexing cancelled. It will restart on the next search."))
            end
            return
        end
        if not ok then
            require("logger").warn("OfflineMap search:",found)
            display(_("Map search failed.")) -- Matching favorites stay available.
            return
        end
        for i=1,#found.items do result.items[#result.items+1]=found.items[i] end
        result.skipped = found.skipped
        result.limited = result.limited or found.limited or #result.items>50
        for i=#result.items,51,-1 do result.items[i]=nil end
        local note = notes()
        if #result.items == 0 then note=_("No matching places found.") .. (note ~= "" and "\n" .. note or "") end
        display(note)
    end)
end

function Search.showMenu(viewer)
    local UIManager = require("ui/uimanager")
    local menu
    menu = require("ui/widget/buttondialog"):new{
        modal=true, title=_("Search"),
        buttons={
            {{text=_("Search places"), enabled=Search.available(viewer), callback=function()
                UIManager:close(menu)
                Search.show(viewer)
            end}},
            {{text=_("Go to coordinates"), callback=function()
                UIManager:close(menu)
                require("offlinemap/coordinates").show(viewer)
            end}},
        },
    }
    UIManager:show(menu)
end

function Search.show(viewer)
    local UIManager = require("ui/uimanager")
    local dialog
    dialog = require("ui/widget/inputdialog"):new{
        modal=true, title=_("Search places"), input=viewer.search_query or "", input_hint=_("Place name"),
        buttons={{
            {text=_("Cancel"),id="close",callback=function() UIManager:close(dialog) end},
            {text=_("Search"),is_enter_default=true,callback=function()
                local query=dialog:getInputText():match("^%s*(.-)%s*$")
                if query=="" then return end
                if viewer.search_cancel then viewer.search_cancel() end
                viewer.search_query=query
                UIManager:close(dialog)
                run(viewer,query)
            end},
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return Search
