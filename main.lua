local _ = require("offlinemap/i18n")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local DocumentRegistry = require("document/documentregistry")
local DocSettings = require("docsettings")
local Source = require("offlinemap/map_source")
local logger = require("logger")

local OfflineMap = WidgetContainer:extend{ name = "offlinemap", is_doc_only = false }
function OfflineMap:init()
    self.ui.menu:registerToMainMenu(self)
    if DocumentRegistry.known_providers[self.name] then return end
    local provider = {
        provider = self.name,
        provider_name = _("Offline maps"),
        -- The extension registration makes files visible and supplies the
        -- default handler. 'order' routes opening to the plugin's openFile(),
        -- rather than constructing a ReaderUI document (KOReader v2026.07.1).
        order = 20,
        -- Already listed by extension in Open with; do not list it a second
        -- time among the generic auxiliary handlers, or for unrelated files.
        enabled_func = function() return false end,
        -- CoverBrowser and Book information use the Document interface,
        -- while interactive opening still goes through this plugin.
        new = function(_, config) return require("offlinemap/document"):new(config) end,
    }
    for _, format in ipairs(Source.formats) do
        DocumentRegistry:addProvider(format.extension, format.mimetype, provider)
    end
end
function OfflineMap:addToMainMenu(menu_items)
    menu_items.offlinemap = require("offlinemap/settings").menu()
end
function OfflineMap:openFile(file, map_id)
    if not file then return end
    local provider, model, viewer
    local ok, err = pcall(function()
        if not Source.ready(file) then
            local Trapper = require("ui/trapper")
            Trapper:wrap(function()
                local completed, prepared, reason = Trapper:dismissableRunInSubprocess(function()
                    return pcall(Source.prepare, file)
                end, _("Preparing map… This is only needed when the file changes.\nTap or press Back to cancel."))
                if not completed then return end
                if prepared then
                    -- Preparation can make a previously unavailable cover readable.
                    -- Use the same notifications as KOReader's book information UI.
                    local Event = require("ui/event")
                    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
                    UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
                    self:openFile(file, map_id)
                else UIManager:show(InfoMessage:new{ text = _.format("Cannot open map:\n%s", tostring(reason)) }) end
            end)
            return
        end
        if map_id == nil then
            local maps = Source.list(file)
            if maps and #maps > 1 then
                local items, menu = {}
                for _, entry in ipairs(maps) do
                    local id = entry.id
                    items[#items+1] = {text=entry.name, callback=function()
                        UIManager:close(menu)
                        self:openFile(file, id)
                    end}
                end
                menu = require("ui/widget/menu"):new{
                    title=_("Choose map"), item_table=items,
                    close_callback=function() UIManager:close(menu) end,
                }
                viewer = menu
                return
            end
            if maps then map_id = maps[1].id end
        end
        provider = Source.open(file, map_id)
        local Renderer = require("offlinemap/render/renderer")
        if not Renderer.supports(provider:info()) then
            error(_.format("Unsupported tile format: %s.", provider.format), 0)
        end
        local doc_settings = DocSettings:open(file)
        local map_settings = map_id ~= nil and (doc_settings:readSetting("offlinemap_maps") or {})
        local saved_map = map_settings and (map_settings[tostring(map_id)] or {})
        local saved, favorites
        if saved_map then saved, favorites = saved_map.view, saved_map.favorites
        else saved, favorites = doc_settings:readSetting("offlinemap_view"), doc_settings:readSetting("offlinemap_favorites") end
        model = require("offlinemap/model").new(provider, Renderer.new(provider:info()), saved)
        viewer = require("offlinemap/ui/viewer"):new{
            model = model,
            favorites = require("offlinemap/ui/favorites").restore(favorites, provider.zooms),
            on_save = function(state, favorites)
                if saved_map then
                    saved_map.view = state
                    if favorites then saved_map.favorites = favorites end
                    map_settings[tostring(map_id)] = saved_map
                    doc_settings:saveSetting("offlinemap_maps", map_settings)
                else
                    doc_settings:saveSetting("offlinemap_view", state)
                    if favorites then doc_settings:saveSetting("offlinemap_favorites", favorites) end
                end
                return doc_settings:flush() ~= nil
            end,
        }
    end)
    if not ok then
        if model then model:close() elseif provider then provider:close() end
        logger.warn("OfflineMap:", err)
        UIManager:show(InfoMessage:new{ text = _.format("Cannot open map:\n%s", tostring(err)) })
        return
    end
    if viewer then UIManager:show(viewer) end
end
return OfflineMap
