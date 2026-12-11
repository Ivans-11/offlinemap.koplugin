local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local Geo = require("offlinemap/geo")
local MBTiles = require("offlinemap/formats/mbtiles")
local Model = require("offlinemap/model")

test("Mercator round trips, poles and TMS conversion", function()
    for _, z in ipairs({0, 8, 22}) do
        for _, point in ipairs({ {0, 0}, {116.4, 39.9}, {-179.9, -80}, {179.9, 80} }) do
            local x, y = Geo.project(point[1], point[2], z)
            local lon, lat = Geo.unproject(x, y, z)
            near(lon, point[1]); near(lat, point[2])
        end
    end
    eq(Geo.tmsRow(0, 3), 7); eq(Geo.tmsRow(7, 3), 0)
    eq(Geo.distance(8,47,8,47),0)
    assert(math.abs(Geo.distance(0,0,1,0)-111195.08) < 0.01)
    assert(math.abs(Geo.distance(179.9,0,-179.9,0)-22239.016) < 0.01)
    assert(Geo.finite(Geo.distance(0,0,180,0)))
    local x, y = Geo.normalize(-1, 100, 2)
    eq(x, 3); assert(y < 4)
    assert(not Geo.numbers("1,NaN,3", 3))
    assert(not Geo.numbers("1,,3", 3))
    eq(Geo.inBounds("8,47,9,48",8,47),true)
    eq(Geo.inBounds("8,47,9,48",10,47),false)
    eq(Geo.inBounds("170,-10,-170,10",179,0),true)
    eq(Geo.inBounds("170,-10,-170,10",0,0),false)
    eq(Geo.inBounds("170,-10,180,10",-180,0),true)
    eq(Geo.inBounds("broken",0,0),nil)
    eq(Geo.inBounds({0,10,5,-10},0,0),nil)
    local distance, pixels = Geo.scaleBar(0, 10, 256, 100)
    eq(distance, 10000); eq(pixels, 65)
    local north, north_pixels = Geo.scaleBar(60, 10, 256, 100)
    near(north, distance / 2); eq(north_pixels, pixels)
    local zoomed, zoomed_pixels = Geo.scaleBar(0, 11, 256, 100)
    near(zoomed, distance / 2); eq(zoomed_pixels, pixels)
    for _, lat in ipairs({-Geo.max_lat, 0, Geo.max_lat}) do
        for _, z in ipairs({0, 22}) do
            local meters, width = Geo.scaleBar(lat, z, 256, 100)
            assert(meters > 0 and width > 0 and width <= 100)
        end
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

test("viewport labels cross tile seams, avoid overlap and reuse cached anchors", function()
    local painted, reads, freed, created = {}, 0, 0, 0
    local restore = T.stubModules{
        ["ui/font"]={getFace=function() return {} end},
        ["ui/widget/textwidget"]={new=function(_, config)
            created=created+1
            return {
                getSize=function() return {w=60,h=14} end,
                paintTo=function(_, _, x, y) painted[#painted+1]={text=config.text,x=x,y=y} end,
                free=function() freed=freed+1 end,
            }
        end},
    }
    local model = Model.new({start={z=2,x=1,y=0.5},zooms={2},close=function() end,
        getTile=function(_, _, x) reads=reads+1; return x end},
        {render=function(_, x)
            return {free=function() end},nil,65536,{
                {text="Town",x=x==0 and 250 or 5,y=80,priority=2,rank=1,font_delta=1},
                {text="Road",x=x==0 and 250 or 5,y=92,priority=10,rank=1,font_delta=-1,centered=true},
            }
        end})
    local bb={paintRect=function() end,blitFrom=function() end}
    model:paintTo(bb,10,20,512,256)
    eq(reads,2); eq(#painted,1); eq(painted[1].text,"Town")
    assert(painted[1].x < 266 and painted[1].x+60 > 266) -- text spans the tile boundary
    local first_x, shaped = painted[1].x, created
    painted={}
    model:paintTo(bb,10,20,512,256)
    eq(reads,2); eq(#painted,1); eq(painted[1].x,first_x); eq(created,shaped)
    local previous_settings = G_reader_settings
    G_reader_settings = {readSetting=function(_, key) if key == "offlinemap_label_size" then return 18 end end}
    model:paintTo(bb,10,20,512,256)
    assert(created>shaped); shaped=created
    model:paintTo(bb,10,20,500,256)
    assert(created>shaped)
    G_reader_settings = previous_settings
    local fail = T.stubModules{["ui/font"]={getFace=function() error("font unavailable") end}}
    model:pan(1,0) -- changed view invalidates the retained label layout
    model:paintTo(bb,10,20,512,256)
    assert(model.last_error:find("font unavailable",1,true)); fail()
    model:close(); eq(freed,created); restore()
end)

local readFixture = T.readFixture
local Renderer = require("offlinemap/render/renderer")
local function tileData(name)
    local map = require("offlinemap/formats/mbtiles").open(dir .. "/" .. name .. ".mbtiles")
    local data = map:getTile(2, 1, 0)
    map:close()
    return data
end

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
    local freed_original, freed_scaled = 0, 0
    local original = {free=function() freed_original=freed_original+1 end}
    local scaled = {free=function() freed_scaled=freed_scaled+1 end}
    local result
    local restore = T.stubModules{
        ["ui/renderimage"] = {
            renderImageData=function() return original end,
            scaleBlitBuffer=function() return result end,
        },
        ["ffi/blitbuffer"] = {new=function() error("allocation failed") end},
    }
    local renderer = Renderer.new()
    local png = tileData("tms")
    local image, err = renderer:render(png,256)
    eq(image, nil); assert(err); eq(freed_original, 1)
    result = scaled
    image, err = renderer:render(png,256)
    eq(image, nil); assert(err); eq(freed_original, 2); eq(freed_scaled, 1)
    restore()
end)
test("MVT raw/gzip geometry and bounded decoding", function()
    local Vector = require("offlinemap/render/mvt")
    local Style = require("offlinemap/render/style")
    assert(Style.path("transportation",2,"primary",10))
    eq(Style.path("transportation",2,"footway",10),nil)
    assert(Style.path("transportation",2,"footway",16):find("stroke-dasharray",1,true))
    assert(Style.path("transportation",2,"primary",16) ~= Style.path("transportation",2,"residential",16))
    eq(Style.path("building",3,nil,10),nil)
    eq(Style.label("place",1,"village",8),nil)
    assert(Style.label("place",1,"city",8))
    local data = readFixture("tile.pbf")
    local svg = Vector.toSVG(data, 256)
    eq(Vector.toSVG(readFixture("tile.gz"), 256), svg)
    assert(svg:find('fill-rule="evenodd"', 1, true))
    assert(svg:find("M80.00 80.00 L80.00 176.00", 1, true)) -- polygon hole
    assert(svg:find("M-20.00 128.00 L276.00 128.00", 1, true)) -- tile buffer is clipped by SVG viewport
    assert(Vector.toSVG(data,256,"en",16):find("a2 2", 1, true)) -- points at detail zoom
    local _, road_labels = Vector.toSVG(data,256,"en",14)
    eq(#road_labels,1); eq(road_labels[1].text,"Main Road")
    eq(road_labels[1].x,128); assert(road_labels[1].centered)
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
