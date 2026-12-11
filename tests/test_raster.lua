local T = ...
local eq, near = T.eq, T.near
local Projection = require("offlinemap/render/projection")
local Grid = require("offlinemap/render/raster_grid")
T.test("CRS transforms agree with independent control points", function()
    local cases = {
        {3857, 180,0,20037508.342789244,0},
        {4326, 116.4,39.9,116.4,39.9},
        {32631, 3,0,500000,0},
        {32756, 153,0,500000,10000000},
        -- PROJ reference coordinates (meters), northern/southern and dateline zones.
        {32631,2.2945,48.8584,448252.0013753649,5411954.909947274},
        {32756,151.2093,-33.8688,334368.63364809693,6250948.345385009},
        {32601,-179,70,423669.3425896298,7767125.170949824},
        {32660,179,70,576330.6574103712,7767125.170949824},
    }
    for _, p in ipairs(cases) do
        local crs = Projection.get("EPSG",p[1])
        local x,y = crs.forward(p[2],p[3]); assert(math.abs(x-p[4]) < 0.02 and math.abs(y-p[5]) < 0.02)
        local lon,lat = crs.inverse(x,y); near(lon,p[2]); near(lat,p[3])
    end
    assert(not pcall(Projection.get,"EPSG",26711)) -- NAD27 cannot be treated as WGS84 UTM
end)
T.test("raster reprojection stitches rectangular tiles and releases images on failure", function()
    -- Real KOReader BlitBuffers; only the image codec is replaced by a coordinate pattern.
    local restore = T.stubModules{["ffi/util"]={}}
    local BB = require("ffi/blitbuffer")
    restore()
    local W = Projection.world
    local reads, freed, failure = 0,0,false
    local grid = Grid.new(Projection.get("EPSG",3857),{minx=-W/2-W/16,maxy=W/2+W/16},
        {{level=17,width=5,height=3,tw=128,th=256,px=W/512,py=W/512,first_x=0,first_y=0}},
        function(_,x,y) reads=reads+1; return {x=x,y=y} end)
    local renderer = {BB=BB,dimensions=function() return 128,256 end,
        render=function(_,data)
            return {getPixel=function(_,x,y)
                if failure then error("pixel failure") end
                return BB.Color8((data.x*128+x+data.y*256+y)%251)
            end, free=function() freed=freed+1 end}
        end}
    local Warp = require("offlinemap/render/raster_warp")
    local request = grid:tile(0,0,0)
    local image, err = Warp.render(renderer,request,256)
    assert(image and not err)
    for y=0,255,17 do
        for x=0,255,13 do eq(image:getPixel(x,y).a,(66+2*x+2*y)%251) end
    end
    eq(reads,15); eq(freed,reads); image:free()
    failure=true
    image,err = Warp.render(renderer,request,256)
    eq(image,nil); assert(err:find("pixel failure",1,true)); eq(freed,reads)
    grid.read=function() return nil end
    image,err = Warp.render(renderer,request,256); eq(image,nil); eq(err,nil)
end)
T.test("geographic grids resample latitude and locate missing tiles without shifting neighbors", function()
    local grid = Grid.new(Projection.get("EPSG",4326),{minx=-180,maxy=90},
        {{level=5,width=2,height=1,tw=256,th=256,px=360/512,py=180/256,first_x=0,first_y=0}},
        function() end)
    local map = grid:mapper(grid:tile(1,0,0),256)
    local col,row,x,y = map(255,255)
    eq(col,0); eq(row,0); eq(x,255); eq(y,127)
    col,row,x,y = grid:mapper(grid:tile(1,1,0),256)(0,255)
    eq(col,1); eq(row,0); eq(x,0); eq(y,127)
    col,row,x,y = map(0,0)
    eq(y,7) -- Mercator's northern edge is ~85 degrees, not the geographic pole.
end)
T.test("GeoPackage reprojection runs through the shared renderer and model cache", function()
    local Renderer = require("offlinemap/render/renderer")
    local BB = require("ffi/blitbuffer")
    local source = BB.new(256,256,BB.TYPE_BB8)
    source:fill(BB.COLOR_WHITE)
    local decoded = 0
    local restore = T.stubModules{["ui/renderimage"]={
        renderImageData=function(_,data,_,_,w,h)
            assert(Renderer.dimensions(data)); eq(w,256); eq(h,256)
            decoded=decoded+1
            return source:copy()
        end,
        scaleBlitBuffer=function(_,image) return image end,
    }}
    local map = require("offlinemap/map_source").open(T.dir .. "/geographic.gpkg")
    local model = require("offlinemap/model").new(map,Renderer.new(map:info()))
    local image = assert(model:tile(1,0,0))
    eq(image:getPixel(0,0).a,255); eq(image:getPixel(255,255).a,255)
    eq(model:tile(1,0,0),image); eq(decoded,1)
    model:close(); source:free(); restore()
end)
