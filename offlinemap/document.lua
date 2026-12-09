-- Minimal document interface for KOReader's native metadata and cover cache.
-- Interactive viewing remains handled by the auxiliary provider's openFile.
local Source = require("offlinemap/mapsource")
local Model = require("offlinemap/model")
local Renderer = require("offlinemap/renderer")
local Document = {}
Document.__index = Document

function Document:new(config)
    return setmetatable({ file = config.file, map = Source.open(config.file) }, self)
end

function Document:getProps()
    return { title = self.map:info().name }
end

function Document:getPageCount()
    return nil -- A map has no pages.
end

function Document:getCoverPageImage()
    if not Renderer.supports(self.map:info()) then return nil end
    local cover
    local ok, drawn = pcall(function()
        local BB = require("ffi/blitbuffer")
        self.model = self.model or Model.new(self.map, Renderer.new(self.map:info()))
        self.model:reset() -- Always use the initial view, never saved browsing state.
        cover = BB.new(512, 512, BB.TYPE_BB8)
        return self.model:paintTo(cover, 0, 0, 512, 512)
    end)
    if ok and drawn > 0 then return cover end
    if cover then cover:free() end
    return nil -- Let KOReader display its normal placeholder.
end

function Document:close()
    if not self.map then return end
    local Registry = require("document/documentregistry")
    if Registry:closeDocument(self.file) ~= 0 then return end
    if self.model then self.model:close() else self.map:close() end
    self.model, self.map = nil, nil
end

return Document
