-- Plugin-local translations, following KOReader's language setting.
local catalogs = {}
local I18n = {}
function I18n.locale()
    local setting = G_reader_settings and G_reader_settings:readSetting("language")
    if not setting then
        local ok, gettext = pcall(require, "gettext")
        setting = ok and gettext.current_lang or "en"
    end
    local locale = tostring(setting):gsub("[%.@:].*$", ""):gsub("-", "_")
    locale = locale:gsub("^%a+", string.lower):gsub("_(%a%a)$", function(region) return "_" .. region:upper() end)
    if locale == "zh" or locale:match("^zh_") then return "zh_CN" end
    if locale == "" or locale == "c" or locale == "posix" then return "en" end
    return locale
end
local function catalog(locale)
    if catalogs[locale] == nil then
        local ok, entries = pcall(require, "offlinemap/locales/" .. locale)
        catalogs[locale] = ok and entries or {}
    end
    return catalogs[locale]
end
function I18n.translate(message)
    local locale = I18n.locale()
    local language = locale:match("^[^_]+")
    return catalog(locale)[message] or catalog(language)[message] or message
end
function I18n.format(message, ...) return string.format(I18n.translate(message), ...) end
return setmetatable(I18n, { __call = function(_, message) return I18n.translate(message) end })
