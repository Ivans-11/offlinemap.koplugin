local _ = require("offlinemap/i18n")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local DocumentRegistry = require("document/documentregistry")
local DocSettings = require("docsettings")
local Source = require("offlinemap/mapsource")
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
function OfflineMap:openFile(file)
    if not file then return end
    local provider, model, viewer
    local ok, err = pcall(function()
        provider = Source.open(file)
        local Renderer = require("offlinemap/renderer")
        if not Renderer.supports(provider:info()) then
            error(_.format("Unsupported tile format: %s.", provider.format), 0)
        end
        local doc_settings = DocSettings:open(file)
        local saved = doc_settings:readSetting("offlinemap_view")
        model = require("offlinemap/model").new(provider, Renderer.new(provider:info()), saved)
        viewer = require("offlinemap/viewer"):new{
            model = model,
            favorites = require("offlinemap/favorites").restore(doc_settings:readSetting("offlinemap_favorites"), provider.zooms),
            on_save = function(state, favorites)
                doc_settings:saveSetting("offlinemap_view", state)
                if favorites then doc_settings:saveSetting("offlinemap_favorites", favorites) end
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
    UIManager:show(viewer)
end
return OfflineMap
