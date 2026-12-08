package.path = "./?.lua;" .. package.path
local dir = assert(arg[1], "Pass the fixture directory")
local base = assert(arg[2], "Pass the KOReader base source directory")
for i = 3, #arg do assert(loadfile(arg[i])) end -- parse every shipped Lua file
package.path = base .. "/?.lua;" .. base .. "/thirdparty/?.lua;" .. package.path
-- The device supplies ffi.loadlib; host tests use the system SQLite library.
require("ffi").loadlib = function(name)
    return require("ffi").load(assert(({sqlite3="libsqlite3.so.0", z="libz.so.1"})[name]))
end
local total = 0
local function test(name, fn)
    fn()
    total = total + 1
    print("ok " .. total .. " - " .. name)
end
local function eq(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
local function near(a, b) assert(math.abs(a - b) < 1e-6) end
local Geo = require("offlinemap/geo")
local MBTiles = require("offlinemap/mbtiles")
local Model = require("offlinemap/model")
local Renderer = require("offlinemap/renderer")
local I18n = require("offlinemap/i18n")
local function readFixture(name)
    local f = assert(io.open(dir .. "/" .. name, "rb"))
    local data = f:read("*a"); f:close(); return data
end
local function tileData(name)
    local map = MBTiles.open(dir .. "/" .. name .. ".mbtiles")
    local data = map:getTile(2, 1, 0)
    map:close()
    return data
end
test("Mercator round trips, poles and TMS conversion", function()
    for _, z in ipairs({0, 8, 22}) do
        for _, point in ipairs({ {0, 0}, {116.4, 39.9}, {-179.9, -80}, {179.9, 80} }) do
            local x, y = Geo.project(point[1], point[2], z)
            local lon, lat = Geo.unproject(x, y, z)
            near(lon, point[1]); near(lat, point[2])
        end
    end
    eq(Geo.tmsRow(0, 3), 7); eq(Geo.tmsRow(7, 3), 0)
    local x, y = Geo.normalize(-1, 100, 2)
    eq(x, 3); assert(y < 4)
    assert(not Geo.numbers("1,NaN,3", 3))
    assert(not Geo.numbers("1,,3", 3))
end)
test("MBTiles uses a read-only connection and copies binary tile data", function()
    local map = MBTiles.open(dir .. "/sparse.mbtiles")
    local tile = map:getTile(2, 1, 1)
    eq(tile, "\0\1\255\0")
    assert(not pcall(map.db.exec, map.db, "DELETE FROM tiles"))
    eq(tonumber(map.db:rowexec("SELECT count(*) FROM tiles")), 2)
    map:close(); map:close()
    eq(tile, "\0\1\255\0") -- survives statement reset and connection close
    assert(not pcall(MBTiles.open, dir .. "/does_not_exist.mbtiles"))
    assert(not io.open(dir .. "/does_not_exist.mbtiles", "rb"))
end)
test("TMS, XYZ, PNG, JPEG and normalized tiles views", function()
    for _, name in ipairs({"tms", "xyz", "normalized"}) do
        local map = MBTiles.open(dir .. "/" .. name .. ".mbtiles")
        local bytes = map:getTile(2, 1, 0)
        local row = name == "xyz" and 0 or 3
        local hex = bytes:gsub(".", function(c) return string.format("%02X", c:byte()) end)
        eq(hex, map.db:rowexec("SELECT hex(tile_data) FROM tiles WHERE zoom_level=2 AND tile_column=1 AND tile_row=" .. row))
        eq(map:getTile(2, -3, 0), bytes)
        eq(map:getTile(2, 1, -1), nil)
        eq(map:getTile(3, 0, 0), nil)
        eq(map.start.z, 2); near(map.start.x, 2); near(map.start.y, 2)
        eq(map.format, name == "xyz" and "jpeg" or "png")
        map:close()
    end
end)
test("vector format recognition and invalid databases", function()
    local map = MBTiles.open(dir .. "/search-tms.mbtiles")
    eq(map.kind, "vector"); assert(Renderer.supports(map:info())); map:close()
    for _, name in ipairs({"empty", "broken", "invalid"}) do
        assert(not pcall(MBTiles.open, dir .. "/" .. name .. ".mbtiles"))
    end
end)
test("invalid saved position falls back; zoom preserves location across sparse levels", function()
    local map = MBTiles.open(dir .. "/sparse.mbtiles")
    local model = Model.new(map, {}, {z=3, x=0, y=0})
    eq(model.z, 2); eq(model.x, 1.5); eq(model.y, 1.5)
    assert(model:zoom(1)); eq(model.z, 4); eq(model.x, 6); eq(model.y, 6)
    assert(not model:zoom(1)); assert(model:zoom(-1)); eq(model.x, 1.5)
    assert(model:zoom(1, 128, -64)); eq(model.x, 8); eq(model.y, 5)
    assert(not model:zoom(1, 128, -64)); eq(model.x, 8); eq(model.y, 5)
    model:reset()
    model:pan(-512, -10000); eq(model.x, 3.5); eq(model.y, 0)
    model:close()
end)
test("view history restores movements, zooms and jumps without recording no-ops", function()
    local model = Model.new(MBTiles.open(dir .. "/sparse.mbtiles"), {}, {z=4,x=6,y=5})
    assert(not model:back()); model:pan(0, 0); assert(not model:zoom(1)); eq(#model.history, 0)
    local states = {model:state()}
    model:pan(128, 64); states[2] = model:state()
    model:zoom(-1); states[3] = model:state()
    model:setView(4, 9, 7)
    local last = model:state()
    for i = #states, 1, -1 do
        assert(model:back())
        eq(model.z, states[i].z); eq(model.x, states[i].x); eq(model.y, states[i].y)
    end
    assert(not model:back())
    model:pan(0, 0); assert(not model:zoom(1)) -- no-ops preserve forward history
    for _, state in ipairs({states[2], states[3], last}) do
        assert(model:forward())
        eq(model.z, state.z); eq(model.x, state.x); eq(model.y, state.y)
    end
    assert(not model:forward())
    for i = 1, 3 do assert(model:back()) end
    model:pan(1, 0); assert(not model:forward()) -- a new view discards the old branch
    assert(model:back())
    for i = 1, 60 do model:pan(1, 0) end
    eq(#model.history, 50)
    for i = 1, 50 do assert(model:back()) end
    near(model.x, 6 + 10/256); assert(not model:back())
    for i = 1, 50 do assert(model:forward()) end
    near(model.x, 6 + 60/256); assert(not model:forward()); eq(#model.history, 50)
    assert(model:back()); model:reset(); assert(not model:back()); assert(not model:forward())
    model:close()
end)
test("tile cache avoids repeated reads and frees images on eviction and close", function()
    local freed, reads = 0, 0
    local model = Model.new({ start={z=6,x=0,y=0}, zooms={6}, close=function() end,
        getTile=function(_, z, x)
            reads = reads + 1
            if x ~= 63 then return x end -- missing tile
        end },
        { render=function(_, x)
            if x == 62 then return nil, "decode error" end
            return {free=function() freed=freed+1 end}, nil, 65536
        end })
    for x=0,32 do assert(model:tile(6,x,0)) end
    eq(freed, 1) -- the 33rd tile exceeds the 2 MiB budget
    for _, x in ipairs({62, 63}) do
        local before = reads
        eq(model:tile(6,x,0), nil); eq(model:tile(6,x,0), nil)
        eq(reads, before + 1)
    end
    eq(model.last_error, "decode error")
    model.last_error = nil
    model:tile(6, 62, 0); eq(model.last_error, "decode error") -- cached failures retain their reason
    model:close(); model:close(); eq(freed, 33)
end)
test("raster dimensions are validated and conversion failures release images", function()
    for _, name in ipairs({"lossy", "lossless", "alpha"}) do
        local data = readFixture(name .. ".webp")
        local w, h = Renderer.dimensions(data)
        eq(w, 256); eq(h, 256)
        assert(not Renderer.dimensions(data:sub(1, 25)))
    end
    for _, name in ipairs({"tms", "xyz"}) do
        local data = tileData(name)
        local w, h = Renderer.dimensions(data)
        eq(w, 256); eq(h, 256)
        assert(not Renderer.dimensions(data:sub(1,12)))
    end
    assert(not Renderer.dimensions("not an image"))
    local old_render, old_bb = package.loaded["ui/renderimage"], package.loaded["ffi/blitbuffer"]
    local freed_original, freed_scaled = 0, 0
    local original = {free=function() freed_original=freed_original+1 end}
    local scaled = {free=function() freed_scaled=freed_scaled+1 end}
    local result
    package.loaded["ui/renderimage"] = {
        renderImageData=function() return original end,
        scaleBlitBuffer=function() return result end,
    }
    package.loaded["ffi/blitbuffer"] = {new=function() error("allocation failed") end}
    local renderer = Renderer.new()
    local png = tileData("tms")
    local image, err = renderer:render(png,256)
    eq(image, nil); assert(err); eq(freed_original, 1)
    result = scaled
    image, err = renderer:render(png,256)
    eq(image, nil); assert(err); eq(freed_original, 2); eq(freed_scaled, 1)
    package.loaded["ui/renderimage"], package.loaded["ffi/blitbuffer"] = old_render, old_bb
end)
test("MVT raw/gzip geometry and bounded decoding", function()
    local Vector = require("offlinemap/vector")
    local data = readFixture("tile.pbf")
    local svg = Vector.toSVG(data, 256)
    eq(Vector.toSVG(readFixture("tile.gz"), 256), svg)
    assert(svg:find('fill-rule="evenodd"', 1, true))
    assert(svg:find("M80.00 80.00 L80.00 176.00", 1, true)) -- polygon hole
    assert(svg:find("M-20.00 128.00 L276.00 128.00", 1, true)) -- tile buffer is clipped by SVG viewport
    assert(svg:find("a2 2", 1, true)) -- points
    assert(Vector.toSVG("", 256):find("<svg", 1, true)) -- valid empty tile
    for _, broken in ipairs({data:sub(1, -2), readFixture("tile.gz"):sub(1, -2),
        readFixture("tile.gz"):sub(1, -5) .. "\0\0\0\0"}) do
        assert(not pcall(Vector.toSVG, broken, 256))
    end
    local labeled = readFixture("labels.pbf")
    local _, labels = Vector.toSVG(labeled, 256, "zh", 14)
    eq(#labels, 4); eq(labels[1].text, "湖边镇"); assert(labels[1].place)
    eq(labels[1].x, 128); eq(labels[1].y, 128)
    _, labels = Vector.toSVG(labeled, 256, "de", 10)
    eq(#labels, 2); eq(labels[1].text, "Town & Lake") -- local name fallback; POIs wait until z14
    assert(not pcall(Vector.toSVG, readFixture("bad-labels.pbf"), 256, "en", 14))
    -- Exercise actual decoder failures through the renderer, including localization.
    local renderer = setmetatable({vector=true}, Renderer)
    assert(Vector.toSVG("\26\128\125" .. string.rep("\18\0", 8000), 256))
    assert(Vector.toSVG(readFixture("vertices-40000.pbf"), 256))
    local too_many_features = readFixture("feature-limit.pbf")
    for _, case in ipairs({
        {"\26\255", "Invalid or incomplete PBF integer."},
        {"\26\2\120\3", "Unsupported MVT layer version (only 1 and 2 are supported)."},
        {readFixture("oversized.gz"), "Decompressed tile exceeds the 4 MiB limit."},
        {too_many_features, "Tile exceeds the feature limit (8000)."},
        {readFixture("vertices-40001.pbf"), "Tile exceeds the vertex limit (40000)."},
    }) do
        local image, err = renderer:render(case[1], 256)
        eq(image, nil); eq(err, "Vector tile decoding failed: " .. case[2])
    end
    local settings = G_reader_settings
    G_reader_settings = {readSetting=function() return "zh_CN" end}
    local _, err = renderer:render(too_many_features, 256)
    eq(err, "矢量瓦片解码失败：瓦片地图要素超过 8000 个限制。")
    local values = {offlinemap_features=9000, offlinemap_vertices=50000}
    G_reader_settings = {readSetting=function(_, key) return values[key] end}
    assert(Vector.toSVG(too_many_features, 256))
    assert(Vector.toSVG(readFixture("vertices-40001.pbf"), 256))
    values.offlinemap_features, values.offlinemap_vertices = "9000", math.huge
    assert(not pcall(Vector.toSVG, too_many_features, 256))
    assert(not pcall(Vector.toSVG, readFixture("vertices-40001.pbf"), 256))
    G_reader_settings = settings
end)
test("search index reuse, invalidation, translations and ranking before limiting", function()
    local original_util, original_storage, original_lfs = package.loaded.util, package.loaded.datastorage,
        package.loaded["libs/libkoreader-lfs"]
    local revision = 1
    package.loaded.util = {makePath=function() end}
    package.loaded.datastorage = {getDataDir=function() return dir end}
    package.loaded["libs/libkoreader-lfs"] = {attributes=function()
        return {size=1, modification=revision, change=revision}
    end}
    local center = {lon=0, lat=0}
    local Index = require("offlinemap/searchindex")
    local Search = require("offlinemap/search")
    for _, scheme in ipairs({"tms", "xyz"}) do
        local path = dir .. "/search-" .. scheme .. ".mbtiles"
        local found = Search.find(path, "TOWN &", "zh", string.lower, center)
        eq(#found.items, 1); eq(found.items[1].text, "湖边镇"); eq(found.items[1].z, 3)
        eq(found.skipped, 1); assert(not found.limited)
        local lon, lat = Geo.unproject(2.5, 2.5, 3)
        near(found.items[1].lon, lon); near(found.items[1].lat, lat)
    end
    local path = dir .. "/search-tms.mbtiles"
    eq(#Search.find(path, "湖边", "en", string.lower, center).items, 1)
    eq(#Search.find(path, ".*", "en", string.lower, center).items, 0) -- literal, not a pattern
    eq(#Search.find(path, " ", "en", string.lower, center).items, 0)
    assert(not pcall(Search.find, dir .. "/tms.mbtiles", "town", "en", string.lower, center))
    path = dir .. "/ranked.mbtiles"
    local found = Search.find(path, "park", "en", string.lower, center)
    eq(#found.items, 50); assert(found.limited)
    eq(found.items[1].text, "Park"); eq(found.items[2].text, "Park")
    assert(math.abs(found.items[1].lon) < math.abs(found.items[2].lon))
    assert(found.items[3].text:find("^Parkside"))
    -- Index hits do not read or decompress source tiles, even after language changes.
    local eachTile = MBTiles.eachTile
    MBTiles.eachTile = function() error("unexpected map scan") end
    local cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    eq(#Search.find(path, "公园", "en", string.lower, center).items, 50)
    eq(Search.find(path, "quoted", "en", string.lower, center).items[1].text, 'A "quoted" place')
    eq(#Search.find(path, '"', "en", string.lower, center).items, 1)
    eq(#Search.find(path, "zz", "en", string.lower, center).items, 0)
    -- A failed replacement must not turn into a reusable partial index.
    revision = 2
    assert(not pcall(Index.open, path, string.lower))
    revision = 1
    cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    revision = 2
    MBTiles.eachTile = eachTile
    cached = Index.open(path, string.lower); assert(not cached.reused); cached:close()
    cached = Index.open(path, string.lower); assert(cached.reused); cached:close()
    package.loaded.util, package.loaded.datastorage, package.loaded["libs/libkoreader-lfs"] =
        original_util, original_storage, original_lfs
end)
test("locale catalogs support extension and fall back to English", function()
    local locale
    G_reader_settings = {readSetting=function() return locale end}
    for _, lang in ipairs({"zh_CN", "zh_TW", "zh-Hant-TW", "zh_TW.UTF-8"}) do
        locale = lang; eq(I18n("Close"), "退出")
    end
    for _, lang in ipairs({"en_US", "ja", ""}) do
        locale = lang; eq(I18n("Close"), "Close")
    end
    locale = "zh_TW"; eq(I18n.format("Format: %s", "png"), "格式：png")
    locale = "de"; eq(I18n.format("Format: %s", "png"), "Format: png")
    -- Simulate adding a future catalog, without shipping another language.
    package.preload["offlinemap/locales/es"] = function() return {Close="Cerrar"} end
    package.preload["offlinemap/locales/es_MX"] = function() return {Info="Información"} end
    locale = "es-MX"
    eq(I18n("Info"), "Información")
    eq(I18n("Close"), "Cerrar")
    eq(I18n("Back"), "Back")
    locale = "zh_TW"; eq(I18n("Close"), "退出")
    package.preload["offlinemap/locales/es"], package.preload["offlinemap/locales/es_MX"] = nil, nil
    G_reader_settings = nil
end)
test("settings menu registration and independent per-map metadata", function()
    local registry = { known_providers = {} }
    local registrations, viewer, records = 0, nil, {}
    function registry:addProvider(extension, mimetype, provider)
        eq(extension, "mbtiles"); eq(mimetype, "application/x-mbtiles")
        registrations = registrations + 1
        self.known_providers[provider.provider] = provider
    end
    local stubs = {
        ["document/documentregistry"] = registry,
        ["ui/widget/container/widgetcontainer"] = {extend=function(_, class) return class end},
        ["docsettings"] = {open=function(_, file)
            records[file] = records[file] or {unrelated="keep"}
            return {
                readSetting=function(_, key) return records[file][key] end,
                saveSetting=function(_, key, value) records[file][key]=value end,
                flush=function() return dir end,
            }
        end},
        ["offlinemap/renderer"] = {supports=Renderer.supports, new=function() return {} end},
        ["offlinemap/viewer"] = {new=function(_, config) return config end},
        ["ui/uimanager"] = {show=function(_, widget) viewer=widget end},
        ["ui/widget/infomessage"] = {}, ["logger"] = {},
        ["ui/widget/spinwidget"] = {new=function(_, config) return config end},
    }
    local original = {}
    for name, stub in pairs(stubs) do original[name] = package.loaded[name]; package.loaded[name] = stub end
    local plugin = dofile("main.lua")
    local menu_registrations = 0
    plugin.ui = {menu={registerToMainMenu=function() menu_registrations=menu_registrations+1 end}}
    plugin:init(); plugin:init()
    eq(registrations, 1); eq(menu_registrations, 2) -- each UI gets settings even if provider exists
    local menu_items, global_settings = {}, {}
    local previous_settings = G_reader_settings
    G_reader_settings = {
        readSetting=function(_, key) return global_settings[key] end,
        saveSetting=function(_, key, value) global_settings[key]=value end,
    }
    plugin:addToMainMenu(menu_items)
    eq(menu_items.offlinemap.sorting_hint, "setting")
    for i, key in ipairs({"features", "vertices"}) do
        local item = menu_items.offlinemap.sub_item_table[i]
        item.callback()
        local spin = viewer
        spin.value = spin.value + spin.value_step
        spin.callback(spin)
        eq(require("offlinemap/settings").get(key), spin.value)
        assert(item.text_func():find(tostring(spin.value), 1, true))
        item.callback(); eq(viewer.value, spin.value) -- reopening reads the saved value
        viewer.value = viewer.default_value; viewer.callback(viewer)
        eq(require("offlinemap/settings").get(key), spin.default_value)
    end
    G_reader_settings = previous_settings
    local provider = registry.known_providers.offlinemap
    assert(provider.order and not provider.callback) -- KOReader dispatches to plugin:openFile
    eq(provider.enabled_func("book.epub"), false) -- no generic/duplicate Open with entry
    local a, b = dir .. "/tms.mbtiles", dir .. "/xyz.mbtiles"
    plugin:openFile(a)
    viewer.model:zoom(1); viewer.model:pan(64, 32)
    local state_a = viewer.model:state()
    local favorite = {name="A", z=state_a.z, x=state_a.x, y=state_a.y}
    assert(viewer.on_save(state_a, {favorite})); viewer.model:close()
    plugin:openFile(b)
    eq(viewer.model.z, 2) -- does not inherit A's zoom or position
    eq(#viewer.favorites, 0)
    viewer.model:pan(-64, -32)
    local state_b = viewer.model:state()
    assert(viewer.on_save(state_b)); viewer.model:close()
    for file, state in pairs({[a]=state_a, [b]=state_b}) do
        plugin:openFile(file)
        eq(viewer.model.z, state.z); near(viewer.model.x, state.x); near(viewer.model.y, state.y)
        eq(records[file].unrelated, "keep")
        eq(#viewer.favorites, file == a and 1 or 0)
        if file == a then eq(viewer.favorites[1].name, "A"); near(viewer.favorites[1].x, state.x) end
        viewer.model:close()
    end
    for name in pairs(stubs) do package.loaded[name] = original[name] end
end)
test("viewer keys and rotation preserve map state and toolbar navigation", function()
    local widget = {}
    function widget:extend(config) return setmetatable(config or {}, {__index=self}) end
    function widget:new(config) return self:extend(config) end
    function widget:free() self[1].freed = true end
    local width, height, rotation, browser_layouts = 600, 800, 0, 0
    local device = {
        hasKeys=function() return true end,
        screen={getWidth=function() return width end, getHeight=function() return height end,
            scaleBySize=function(_, size) return size end,
            getRotationMode=function() return rotation end,
            setRotationMode=function(_, mode) rotation=mode; width,height=height,width end},
        input={group={Back={"Back"}, PgBack={"LPgBack", "RPgBack"}, PgFwd={"LPgFwd", "RPgFwd"}}},
    }
    local closed, focused = false, false
    local buttons = widget:extend{
        layout={}, selected={x=3,y=1}, FORCED_FOCUS=4,
        getSize=function() return {h=50} end,
        handleEvent=function(_, event) if event.name == "Unfocus" then focused=false end end,
        refocusWidget=function() focused=true end,
    }
    local stubs = {
        ["device"]=device, ["ui/event"]={new=function(_, name) return {name=name} end},
        ["ui/uimanager"]={setDirty=function() end, close=function() closed=true end},
        ["ui/widget/buttontable"]=buttons, ["ffi/blitbuffer"]={}, ["ui/font"]={}, ["logger"]={},
        ["ui/widget/container/framecontainer"]=widget:extend{getSize=function() return {w=50,h=100} end},
        ["apps/filemanager/filemanager"]={instance={reinit=function() browser_layouts=browser_layouts+1 end}},
    }
    for _, name in ipairs({"ui/widget/container/inputcontainer", "ui/widget/widget", "ui/geometry",
        "ui/gesturerange", "ui/widget/textwidget", "ui/widget/verticalgroup", "ui/widget/overlapgroup", "ui/widget/infomessage"}) do
        stubs[name] = widget
    end
    local original = {}
    for name, stub in pairs(stubs) do original[name]=package.loaded[name]; package.loaded[name]=stub end
    local model = Model.new(MBTiles.open(dir .. "/tms.mbtiles"), {})
    local viewer = dofile("offlinemap/viewer.lua"):new{model=model}
    viewer:init()
    local function key(name)
        local binding = viewer.key_events[name]
        assert(viewer["on" .. (binding.event or name)](viewer, binding.args))
    end
    local start = model:state()
    local r = viewer.zoom_region
    viewer:onMapDoubleTap(nil, {pos={x=r.x+5,y=r.y+5}}); eq(model.z, start.z)
    viewer:onMapPan(nil, {start_pos={x=r.x+5,y=r.y+5},relative={x=-100,y=0}})
    viewer:onMapPanRelease(); near(model.x, start.x)
    viewer:onMapSwipe(nil, {pos={x=r.x+5,y=r.y+5},direction="west"}); near(model.x, start.x)
    local back = viewer.buttons.buttons[1][1]
    local forward = viewer.buttons.buttons[1][2]
    assert(not back.enabled_func() and not forward.enabled_func())
    viewer:onMapPan(nil, {relative={x=40,y=20}})
    viewer:onMapPanRelease(); assert(back.enabled_func())
    back.callback(); near(model.x, start.x); near(model.y, start.y)
    assert(not back.enabled_func())
    assert(forward.enabled_func()); forward.callback(); near(model.x, start.x - 40/256)
    assert(not forward.enabled_func()); back.callback()
    key("MapRight"); assert(model.x > start.x)
    key("MapLeft"); near(model.x, start.x)
    key("MapDown"); assert(model.y > start.y)
    key("MapUp"); near(model.y, start.y)
    key("ZoomIn"); eq(model.z, start.z+1)
    key("ZoomOut"); eq(model.z, start.z)
    key("MapControls"); assert(focused and viewer.buttons.key_events_enabled)
    for _, mode in ipairs({1, 0}) do
        model:pan(64, 0); model:back() -- rotation must preserve an available forward step
        local old_layout, state, history, future = viewer[1], model:state(), model.history, model.future
        viewer.pan = {x=100,y=50} -- discard a drag begun in the old orientation
        viewer:onSetRotationMode(mode)
        assert(old_layout.freed and viewer[1] ~= old_layout and not closed)
        eq(viewer.model, model); near(model.x, state.x); near(model.y, state.y); eq(model.z, state.z)
        eq(model.history, history)
        eq(model.future, future); assert(viewer.buttons.buttons[1][2].enabled_func())
        eq(viewer.dimen.w, width); eq(viewer.dimen.h, height)
        eq(viewer.buttons.width, width); eq(viewer.canvas.dimen.h, height-50)
        assert(viewer.zoom_region.x + viewer.zoom_region.w < width)
        assert(viewer.zoom_region.y + viewer.zoom_region.h < viewer.canvas.dimen.h)
        eq(viewer.ges_events.MapPan[1].range, viewer.canvas.dimen)
        eq(viewer.ges_events.MapPanRelease[1].range, viewer.dimen)
        assert(focused and viewer.buttons.key_events_enabled); eq(viewer.buttons.selected.x, 3)
        viewer:onMapPanRelease(); near(model.x, state.x); near(model.y, state.y)
        viewer:onMapDoubleTap(nil, {pos={x=width/2+64, y=(height-50)/2-32}})
        eq(model.z, state.z+1)
        near(model.x, (state.x+64/256)*2); near(model.y, (state.y-32/256)*2)
        model:reset()
    end
    eq(browser_layouts, 2)
    viewer:onSetRotationMode(0); eq(browser_layouts, 2)
    key("MapBack"); assert(not focused and not viewer.buttons.key_events_enabled and not closed)
    viewer:onSetDimensions(); assert(not focused and not viewer.buttons.key_events_enabled)
    key("MapBack"); assert(closed)
    model:close()
    for name in pairs(stubs) do package.loaded[name] = original[name] end
end)
print(string.format("Passed %d core test groups; all plugin Lua files parse", total))
