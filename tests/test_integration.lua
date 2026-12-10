local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local I18n = require("offlinemap/i18n")
local MBTiles = require("offlinemap/mbtiles")
local Model = require("offlinemap/model")
local Renderer = require("offlinemap/renderer")

test("locale catalogs support extension and fall back to English", function()
    local locale, previous_settings = nil, G_reader_settings
    G_reader_settings = {readSetting=function() return locale end}
    for _, lang in ipairs({"zh_CN", "zh-Hant-TW"}) do
        locale = lang; eq(I18n("Close"), "退出")
    end
    -- Simulate adding a future catalog, without shipping another language.
    package.preload["offlinemap/locales/es"] = function() return {Close="Cerrar"} end
    package.preload["offlinemap/locales/es_MX"] = function() return {Info="Información"} end
    locale = "es-MX"
    eq(I18n("Info"), "Información")
    eq(I18n("Close"), "Cerrar")
    eq(I18n("Back"), "Back")
    package.preload["offlinemap/locales/es"], package.preload["offlinemap/locales/es_MX"] = nil, nil
    G_reader_settings = previous_settings
end)
test("search dialog displays favorites and restores their saved view", function()
    local shown, enabled, details, previous_settings = nil, true, nil, G_reader_settings
    G_reader_settings = {readSetting=function(_, key)
        if key == "language" then return "zh_CN" end
        if key == "offlinemap_search_favorites" then return enabled end
        if key == "offlinemap_search_result_info" then return details end
    end}
    local widget = {new=function(_, config) return config end}
    local restore = T.stubModules{
        ["ui/uimanager"]={show=function(_, item) shown=item end, close=function() end},
        ["ui/widget/inputdialog"]={new=function(_, config)
            config.getInputText=function() return "自强" end
            config.onShowKeyboard=function() end
            return config
        end},
        ["ui/widget/menu"]=widget, ["ui/widget/infomessage"]=widget,
        ["ui/trapper"]={wrap=function(_, fn) fn() end,
            dismissableRunInSubprocess=function(_, fn) return true, fn() end},
        util={stringLower=string.lower}, device={screen={getWidth=function() return 600 end}},
    }
    local model = Model.new(MBTiles.open(dir .. "/tms.mbtiles"), {})
    local highlighted = false
    local viewer = {model=model, favorites={{name="自强收藏",z=3,x=2.125,y=2.5}},
        highlightResult=function() highlighted=true end}
    local function submit()
        require("offlinemap/search").show(viewer)
        shown.buttons[1][2].callback()
    end
    submit()
    eq(#shown.item_table,1); eq(shown.item_table[1].text,"收藏：自强收藏")
    assert(shown.item_table[1].mandatory:match(" km$"))
    shown.item_table[1].callback()
    assert(highlighted)
    eq(model.z,3); eq(model.x,2.125); eq(model.y,2.5)
    submit(); eq(shown.item_table[1].mandatory,"0 m")
    details="coordinates"; submit()
    local lon,lat=require("offlinemap/geo").unproject(2.125,2.5,3)
    eq(shown.item_table[1].mandatory,string.format("%.4f, %.4f",lat,lon))
    enabled=false; submit(); eq(shown.text,"未找到匹配的地点。")
    model:close(); restore(); G_reader_settings=previous_settings
end)
test("coordinate entry works on raster maps and validates before adding history", function()
    local shown, closed, fields, refreshed
    local widget={new=function(_, config) return config end}
    local restore=T.stubModules{
        ["ui/uimanager"]={show=function(_, item) shown=item end, close=function(_, item) closed=item end},
        ["ui/widget/buttondialog"]=widget, ["ui/widget/infomessage"]=widget,
        ["ui/widget/confirmbox"]=widget,
        ["ui/widget/multiinputdialog"]={new=function(_, config)
            config.getFields=function() return fields end
            config.onShowKeyboard=function() end
            return config
        end},
    }
    local model=Model.new(MBTiles.open(dir.."/tms.mbtiles"),{})
    model.provider.zooms={1,3} -- a gap must not be accepted as a supported zoom
    local start=model:state()
    local viewer={model=model,refresh=function() refreshed=true end}
    require("offlinemap/search").showMenu(viewer)
    local menu=shown
    assert(menu.modal) -- Must appear above the modal map viewer.
    eq(menu.buttons[1][1].enabled,false)
    menu.buttons[2][1].callback(); eq(closed,menu)
    local dialog=shown
    assert(dialog.modal)
    local Geo=require("offlinemap/geo")
    local start_lon,start_lat=Geo.unproject(start.x,start.y,start.z)
    near(tonumber(dialog.fields[1].text),start_lat)
    near(tonumber(dialog.fields[2].text),start_lon); eq(tonumber(dialog.fields[3].text),start.z)
    local submit=dialog.buttons[1][2].callback
    for _, invalid in ipairs({{"1","1","2"},{"1","1","1.5"},{"1","1",""},
        {"nan","1","3"},{"1","inf","3"},{"-86","0","3"},{"86","0","3"},
        {"0","181","3"},{"0","-181","3"},{"","1","3"}}) do
        fields=invalid; submit()
        assert(shown.text); eq(#model.history,0); eq(refreshed,nil); eq(closed,menu)
    end
    model.provider.metadata.bounds="8,47,9,48"
    fields={"-33.8688","151.2093","3"}; submit()
    assert(shown.ok_callback); eq(#model.history,0); eq(closed,menu)
    -- Dismissing the warning leaves the form and view unchanged; confirmation jumps.
    submit(); shown.ok_callback()
    eq(closed,dialog); assert(refreshed)
    local lon,lat=Geo.unproject(model.x,model.y,model.z)
    eq(model.z,3); near(lon,151.2093); near(lat,-33.8688); eq(#model.history,1)
    model:back(); eq(model.z,start.z); eq(model.x,start.x); eq(model.y,start.y)
    fields={"47","8","3"}; submit(); eq(#model.history,1); model:back()
    model.provider.metadata.bounds=nil
    fields={"0","0","3"}; submit(); eq(#model.history,1)
    model:close(); restore()
end)
test("background search preserves favorites on failure and cancels on selection or close", function()
    local shown, delayed, worker, task, owner
    local UI = {
        show=function(_, item) shown=item end,
        close=function(_, item) if item.onCloseWidget then item:onCloseWidget() end end,
        scheduleIn=function(_, _, fn) delayed=fn end,
        unschedule=function(_, fn) if delayed==fn then delayed=nil end end,
    }
    local function resume(...)
        local ok, err = coroutine.resume(worker,...); assert(ok,err)
    end
    local widget={new=function(_, config) return config end}
    local menu={onCloseWidget=function() end,new=function(_, config)
        config.title_bar={setSubTitle=function(_, text) config.subtitle=text end}
        config.selected={x=1,y=2}; config.page=1
        config.updateItems=function() config.selected={x=1,y=1} end
        config.moveFocusTo=function(_, x,y) config.selected={x=x,y=y} end
        return config
    end}
    local restore=T.stubModules{
        ["ui/uimanager"]=UI, ["ui/widget/menu"]=menu,
        ["ui/widget/infomessage"]=widget,["ui/widget/trapwidget"]=widget,
        ["ui/widget/confirmbox"]=widget,
        ["ui/widget/inputdialog"]={new=function(_, config)
            config.getInputText=function() return "Home" end
            config.onShowKeyboard=function() end; return config
        end},
        ["ui/trapper"]={wrap=function(_, fn) worker=coroutine.create(fn); resume() end,
            dismissableRunInSubprocess=function(_, fn, o)
                task,owner=fn,o; o.dismiss_callback=function() resume(false) end
                return coroutine.yield()
            end},
        ["offlinemap/searchindex"]={ready=function() return false end, open=function()
            return {find=function() return {items={{text="Home park",z=3,lon=0,lat=0}},skipped=0,limited=false} end,
                close=function() end}
        end},
        util={stringLower=string.lower},device={screen={getWidth=function() return 600 end}},logger={warn=function() end},
    }
    local previous=G_reader_settings
    G_reader_settings={readSetting=function(_, key) if key=="language" then return "en" end end}
    local model=Model.new(MBTiles.open(dir.."/tms.mbtiles"),{})
    model.provider.kind="vector"
    local highlights, saves=0,0
    local viewer={model=model,favorites={{name="Home",z=3,x=2,y=2}},
        highlightResult=function() highlights=highlights+1 end,
        onFlushSettings=function(self) assert(self.favorites_dirty); saves=saves+1; return true end}
    local function submit()
        require("offlinemap/search").show(viewer); shown.buttons[1][2].callback(); return shown
    end
    local result=submit()
    eq(result.item_table[1].text,"Favorite: Home"); eq(coroutine.status(worker),"suspended")
    resume(true,task())
    eq(result.item_table[2].text,"Home park"); eq(result.selected.y,2); eq(delayed,nil)
    result=submit(); resume(true,false,"index failed")
    eq(#result.item_table,1); assert(result.subtitle:find("Map search failed.",1,true))
    result=submit(); result.item_table[2].callback()
    eq(#result.item_table,1); assert(result.subtitle:find("cancelled")); eq(coroutine.status(worker),"dead")
    result=submit(); result.item_table[1].callback()
    eq(model.z,3); eq(model.x,2); eq(viewer.search_cancel,nil); eq(delayed,nil)
    result=submit(); UI:close(result)
    eq(coroutine.status(worker),"dead"); eq(viewer.search_cancel,nil)
    viewer.favorites={}; submit(); resume(true,task())
    eq(shown.item_table[1].text,"Home park"); eq(delayed,nil) -- fast search never shows a trap
    local results=shown
    local state, history=model:state(),#model.history
    results:onMenuHold(results.item_table[1])
    eq(shown.ok_text,"Add to favorites"); eq(#viewer.favorites,0)
    UI:close(shown); eq(#viewer.favorites,0) -- dismissing never saves
    results:onMenuHold(results.item_table[1]); shown.ok_callback()
    eq(saves,1); eq(#viewer.favorites,1)
    local saved=viewer.favorites[1]
    eq(saved.name,"Home park"); eq(saved.z,3); eq(saved.x,4); eq(saved.y,4)
    eq(model.x,state.x); eq(model.y,state.y); eq(model.z,state.z); eq(#model.history,history)
    eq(results.item_table[1].text,"Favorite: Home park")
    results:onMenuHold(results.item_table[1]); eq(saves,1)
    results.item_table[1].callback(); eq(highlights,2)
    viewer.favorites={}
    submit(); viewer.closed=true; viewer.search_cancel()
    eq(coroutine.status(worker),"dead"); eq(delayed,nil); viewer.closed=nil
    submit(); delayed()
    assert(shown.text:find("Building the place index")); shown.dismiss_callback()
    assert(shown.text:find("Indexing cancelled")); eq(delayed,nil)
    model:close(); restore(); G_reader_settings=previous
end)
test("settings menu registration and independent per-map metadata", function()
    local registry = { known_providers = {} }
    local registrations, viewer, records = 0, nil, {}
    function registry:addProvider(extension, mimetype, provider)
        eq(mimetype, ({pbf="application/vnd.openstreetmap.data+pbf", osm="application/vnd.openstreetmap.data+xml", mbtiles="application/x-mbtiles", pmtiles="application/vnd.pmtiles",
            gemf="application/x-gemf", gpkg="application/geopackage+sqlite3"})[extension])
        registrations = registrations + 1
        self.known_providers[provider.provider] = provider
    end
    local pending,cancel,fail=false,false,false
    local refresh_events = {}
    local source=require("offlinemap/mapsource")
    local stubs = {
        ["offlinemap/mapsource"] = setmetatable({
            ready=function(file) return not pending and source.ready(file) end,
            prepare=function() if fail then error("import failed") end; pending=false end,
        },{__index=source}),
        ["ui/trapper"] = {
            wrap=function(_,fn) fn() end,
            dismissableRunInSubprocess=function(_,fn) if cancel then return false end; return true,fn() end,
        },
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
        ["ui/uimanager"] = {
            show=function(_, widget) viewer=widget end, close=function() end,
            broadcastEvent=function(_, event) refresh_events[#refresh_events+1]=event end,
        },
        ["ui/event"] = {new=function(_, name, file) return {name=name, file=file} end},
        ["ui/widget/menu"] = {new=function(_, config) return config end},
        ["ui/widget/infomessage"] = {new=function(_,config) return config end}, ["logger"] = {warn=function() end},
        ["ui/widget/spinwidget"] = {new=function(_, config) return config end},
    }
    local restore = T.stubModules(stubs)
    local plugin = dofile("main.lua")
    local menu_registrations = 0
    plugin.ui = {menu={registerToMainMenu=function() menu_registrations=menu_registrations+1 end}}
    plugin:init(); plugin:init()
    eq(registrations, 6); eq(menu_registrations, 2) -- each UI gets settings even if provider exists
    local menu_items, global_settings = {}, {}
    local previous_settings = G_reader_settings
    G_reader_settings = {
        readSetting=function(_, key) return global_settings[key] end,
        saveSetting=function(_, key, value) global_settings[key]=value end,
    }
    plugin:addToMainMenu(menu_items)
    for i, key in ipairs({"features", "vertices", "osm_objects", "osm_refs", "label_size"}) do
        local item = menu_items.offlinemap.sub_item_table[i]
        item.callback()
        local spin = viewer
        spin.value = spin.value + spin.value_step
        spin.callback(spin)
        local Settings = require("offlinemap/settings")
        eq(Settings.get(key), spin.value)
        global_settings["offlinemap_" .. key] = spin.value_max
        eq(Settings.get(key), spin.value_max)
        for _, invalid in ipairs({spin.value_max+1, spin.value_min-1, spin.value+0.5, "invalid"}) do
            global_settings["offlinemap_" .. key] = invalid
            eq(Settings.get(key), spin.default_value)
        end
    end
    local toggle = menu_items.offlinemap.sub_item_table[6]
    assert(toggle.checked_func())
    toggle.callback(); assert(not toggle.checked_func())
    toggle.callback(); assert(toggle.checked_func())
    local details=menu_items.offlinemap.sub_item_table[7].sub_item_table
    assert(details[1].checked_func()); assert(not details[2].checked_func())
    details[2].callback(); assert(details[2].checked_func()); assert(not details[1].checked_func())
    details[1].callback(); assert(details[1].checked_func())
    G_reader_settings = previous_settings
    -- Cancelling preparation opens no viewer; errors are reported; success resumes opening.
    local before=viewer
    pending,cancel=true,true
    plugin:openFile(dir .. "/raster.pmtiles");eq(viewer,before)
    cancel,fail=false,true
    plugin:openFile(dir .. "/raster.pmtiles");assert(viewer.text:find("import failed",1,true))
    eq(#refresh_events, 0) -- cancelled/failed imports must preserve cached book information
    fail=false
    plugin:openFile(dir .. "/raster.pmtiles")
    eq(viewer.model.provider.kind, "raster"); viewer.model:close()
    eq(#refresh_events, 2)
    eq(refresh_events[1].name, "InvalidateMetadataCache")
    eq(refresh_events[1].file, dir .. "/raster.pmtiles")
    eq(refresh_events[2].name, "BookMetadataChanged")
    local document = registry.known_providers.offlinemap:new{file=dir .. "/raster.pmtiles"}
    eq(document:getProps().title, "Test map"); document.map:close()
    -- Multiple maps use the native chooser and keep their saved views separate.
    local multi = dir .. "/region.gpkg"
    plugin:openFile(multi); eq(#viewer.item_table, 2)
    viewer.item_table[1].callback()
    viewer.model:zoom(1)
    assert(viewer.on_save(viewer.model:state(), {{name="Here", z=3,x=3,y=3}})); viewer.model:close()
    plugin:openFile(multi); viewer.item_table[2].callback()
    eq(viewer.model.z, 2); eq(#viewer.favorites, 0); viewer.model:close()
    plugin:openFile(multi); viewer.item_table[1].callback()
    eq(viewer.model.z, 3); eq(#viewer.favorites, 1); viewer.model:close()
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
    eq(#refresh_events, 2) -- ordinary opens and navigation do not invalidate covers
    restore()
end)
test("viewer keys and rotation preserve map state and toolbar navigation", function()
    local widget = {}
    function widget:extend(config) return setmetatable(config or {}, {__index=self}) end
    function widget:new(config) return self:extend(config) end
    function widget:free() end
    local width, height, rotation, browser_layouts = 600, 800, 0, 0
    local device = {
        hasKeys=function() return true end,
        screen={getWidth=function() return width end, getHeight=function() return height end,
            scaleBySize=function(_, size) return size end,
            getRotationMode=function() return rotation end,
            setRotationMode=function(_, mode) rotation=mode; width,height=height,width end},
        input={group={Back={"Back"}, PgBack={"LPgBack", "RPgBack"}, PgFwd={"LPgFwd", "RPgFwd"}}},
    }
    local closed, focused, shown = false, false, nil
    local highlight_timer, schedules, dirty, pins = nil, 0, 0, 0
    local buttons = widget:extend{
        layout={}, selected={x=3,y=1}, FORCED_FOCUS=4,
        getSize=function() return {h=50} end,
        handleEvent=function(_, event) if event.name == "Unfocus" then focused=false end end,
        refocusWidget=function() focused=true end,
    }
    local stubs = {
        ["device"]=device, ["ui/event"]={new=function(_, name) return {name=name} end},
        ["ui/uimanager"]={setDirty=function() dirty=dirty+1 end,
            close=function() closed=true end, show=function(_, item) shown=item end,
            scheduleIn=function(_, seconds, fn) eq(seconds,3); highlight_timer=fn; schedules=schedules+1 end,
            unschedule=function(_, fn) if highlight_timer==fn then highlight_timer=nil end end},
        ["ui/widget/buttondialog"]=widget,
        ["ui/widget/iconwidget"]=widget:extend{paintTo=function(self, _, x,y)
            assert(self.file:match("/icons/location.svg$")); assert(self.alpha)
            eq(x,284); eq(y,337); pins=pins+1
        end},
        ["ui/widget/buttontable"]=buttons, ["ffi/blitbuffer"]={}, ["ui/font"]={}, ["logger"]={},
        ["ui/widget/container/framecontainer"]=widget:extend{getSize=function() return {w=50,h=100} end},
        ["apps/filemanager/filemanager"]={instance={reinit=function() browser_layouts=browser_layouts+1 end}},
    }
    for _, name in ipairs({"ui/widget/container/inputcontainer", "ui/widget/widget", "ui/geometry",
        "ui/gesturerange", "ui/widget/textwidget", "ui/widget/verticalgroup", "ui/widget/overlapgroup", "ui/widget/infomessage"}) do
        stubs[name] = widget
    end
    local restore = T.stubModules(stubs)
    local model = Model.new(MBTiles.open(dir .. "/tms.mbtiles"), {})
    local viewer = dofile("offlinemap/viewer.lua"):new{model=model}
    viewer:init()
    local bb={}
    viewer:highlightResult(); eq(highlight_timer,nil)
    viewer:paintHighlight(bb,300,375); eq(pins,1); eq(schedules,1)
    viewer:paintHighlight(bb,300,375); eq(schedules,1)
    local before=dirty
    highlight_timer(); eq(viewer.highlight,nil); eq(highlight_timer,nil); eq(dirty,before+1)
    viewer:highlightResult(); viewer:paintHighlight(bb,300,375)
    viewer:highlightResult(); eq(highlight_timer,nil) -- a new result replaces the old timeout
    viewer:paintHighlight(bb,300,375)
    viewer:onMapMove({1,0}); eq(viewer.highlight,nil); eq(highlight_timer,nil)
    model:reset()
    local function search_enabled(v)
        (v or viewer).buttons.buttons[1][3].callback()
        return shown.buttons[1][1].enabled
    end
    assert(not search_enabled())
    viewer.favorites = {{name="Home", z=2, x=2, y=2}}
    assert(search_enabled())
    local previous_settings = G_reader_settings
    G_reader_settings = {readSetting=function(_, key) if key == "offlinemap_search_favorites" then return false end end}
    assert(not search_enabled())
    local points = Model.new(require("offlinemap/mapsource").open(dir .. "/places.gpkg"), {})
    local point_viewer = dofile("offlinemap/viewer.lua"):new{model=points}
    point_viewer:init(); assert(search_enabled(point_viewer)); points:close()
    G_reader_settings = previous_settings
    viewer.favorites = {}; assert(not search_enabled())
    local function key(name)
        local binding = viewer.key_events[name]
        assert(viewer["on" .. (binding.event or name)](viewer, binding.args))
    end
    local start = model:state()
    local r = viewer.zoom_region
    viewer:onMapZoom(1, {pos={x=r.x+5,y=r.y+5}}); eq(model.z, start.z)
    viewer:onMapPan(nil, {start_pos={x=r.x+5,y=r.y+5},relative={x=-100,y=0}})
    viewer:onMapPanRelease(); near(model.x, start.x)
    viewer:onMapSwipe(nil, {pos={x=r.x+5,y=r.y+5},direction="west"}); near(model.x, start.x)
    -- Model tests cover navigation history; here check the controls reach it.
    key("MapRight"); assert(model.x > start.x)
    viewer.buttons.buttons[1][1].callback(); near(model.x, start.x)
    viewer.buttons.buttons[1][2].callback(); assert(model.x > start.x)
    key("ZoomIn"); eq(model.z, start.z+1)
    key("ZoomOut"); eq(model.z, start.z)
    key("MapControls"); assert(focused and viewer.buttons.key_events_enabled)
    model:reset()
    local state = model:state()
    model:pan(64, 0); model:back() -- leave a forward step for rotation
    viewer.pan = {x=100,y=50} -- discard a drag begun in the old orientation
    viewer:onSetRotationMode(1)
    eq(viewer.dimen.w, width); eq(viewer.dimen.h, height)
    near(model.x, state.x); near(model.y, state.y); eq(model.z, state.z)
    assert(focused and not closed)
    viewer:onMapPanRelease(); near(model.x, state.x); near(model.y, state.y)
    assert(viewer.buttons.buttons[1][2].enabled_func())
    viewer.buttons.buttons[1][2].callback(); near(model.x, state.x+64/256)
    viewer.buttons.buttons[1][1].callback()
    -- Double-tap offsets must use the rotated canvas dimensions.
    viewer:onMapZoom(1, {pos={x=width/2+64, y=viewer.canvas.dimen.h/2-32}})
    eq(model.z, state.z+1)
    near(model.x, (state.x+64/256)*2); near(model.y, (state.y-32/256)*2)
    -- Fast and slow two-finger gestures share the same center and zoom once.
    model:reset()
    local function gesture(name, ges)
        local binding = viewer.ges_events[name]
        ges.ges = ges.ges or binding[1].ges
        viewer["on" .. (binding.event or name)](viewer, binding.args, ges)
    end
    local midpoint = {x=width/2+64, y=viewer.canvas.dimen.h/2-32}
    local refreshes = viewer.refresh_count
    gesture("MapMultiPan", {ges="outward_pan", pos=midpoint})
    eq(viewer.refresh_count, refreshes)
    gesture("MapSpread", {pos=midpoint})
    gesture("MapMultiPanRelease", {}) -- must not apply the fast gesture twice
    eq(model.z, state.z+1); eq(viewer.refresh_count, refreshes+1)
    near(model.x, (state.x+64/256)*2); near(model.y, (state.y-32/256)*2)
    gesture("MapPinch", {pos={x=width/2, y=viewer.canvas.dimen.h/2}})
    eq(model.z, state.z)
    model:reset()
    viewer.pan = {x=100,y=50}
    gesture("MapMultiPan", {ges="inward_pan", start_pos=midpoint, pos=midpoint})
    eq(model.z, state.z)
    gesture("MapMultiPanRelease", {})
    viewer:onMapPanRelease() -- no leftover single-finger movement
    eq(model.z, state.z-1)
    near(model.x, (state.x+64/256)/2); near(model.y, (state.y-32/256)/2)
    eq(browser_layouts, 1)
    key("MapBack"); assert(not focused and not viewer.buttons.key_events_enabled and not closed)
    key("MapBack"); assert(closed)
    viewer:highlightResult(); viewer:paintHighlight(bb,300,375)
    viewer:onCloseWidget(); eq(highlight_timer,nil); eq(viewer.highlight,nil)
    restore()
end)
