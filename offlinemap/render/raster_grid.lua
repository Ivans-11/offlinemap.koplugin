-- Adapt native raster matrices to the shared XYZ view. No database or UI code.
local Geo = require("offlinemap/geo")
local Projection = require("offlinemap/render/projection")
local Grid = {}
Grid.__index = Grid
local function rounded(value)
    local n = math.floor(value+0.5)
    if math.abs(value-n) < 1e-6 then return n end
end
function Grid.new(crs, bounds, levels, read)
    local self = setmetatable({crs=crs, bounds=bounds, levels=levels, read=read, zooms={}}, Grid)
    table.sort(levels, function(a,b) return a.px*a.py > b.px*b.py end)
    local minz, maxz, aligned_levels = 22, 0, {}
    for _, level in ipairs(levels) do
        local cx = bounds.minx+(level.first_x+0.5)*level.tw*level.px
        local cy = bounds.maxy-(level.first_y+0.5)*level.th*level.py
        local z, lon, lat = Projection.zoom(crs,cx,cy,level.px,level.py)
        level.zoom = z
        minz, maxz = math.min(minz,z), math.max(maxz,z)
        if not self.start or z < self.start.z then
            local x,y = Geo.project(lon,lat,z)
            self.start = {z=z,x=x,y=y}
        end
        -- Exact existing XYZ grids retain their original encoded-byte path.
        local span = Projection.world/2^z
        if crs.code == 3857 and level.tw == 256 and level.th == 256
            and math.abs(level.px*256/span-1) < 1e-8 and math.abs(level.py*256/span-1) < 1e-8 then
            level.x0 = rounded((bounds.minx+Projection.world/2)/span)
            level.y0 = rounded((Projection.world/2-bounds.maxy)/span)
        end
        if level.x0 and level.y0 then aligned_levels[z] = true end
    end
    local all_aligned = true
    for _, level in ipairs(levels) do if not level.x0 or not level.y0 then all_aligned = false end end
    for z=minz,maxz do
        if not all_aligned or aligned_levels[z] then self.zooms[#self.zooms+1] = z end
    end
    return self
end
function Grid:level(z, x, y)
    -- Compare source resolution at the requested latitude, not just the file's center.
    local lon,lat = Geo.unproject(x+0.5,y+0.5,z)
    local sx,sy = self.crs.forward(lon,lat)
    local wanted_x, wanted_y
    if sx then
        local lx,ly = Geo.unproject(x+0.5+1/256,y+0.5,z)
        local ax,ay = self.crs.forward(lx,ly)
        lx,ly = Geo.unproject(x+0.5,y+0.5+1/256,z)
        local bx,by = self.crs.forward(lx,ly)
        if ax and bx then
            wanted_x = math.max(math.abs(ax-sx),math.abs(bx-sx))
            wanted_y = math.max(math.abs(ay-sy),math.abs(by-sy))
        end
    end
    local best, distance = self.levels[1], math.huge
    for _, level in ipairs(self.levels) do
        local score = math.abs(level.zoom-z)
        if wanted_x and wanted_x > 0 and wanted_y > 0 then
            score = math.max(math.abs(math.log(level.px/wanted_x)),math.abs(math.log(level.py/wanted_y)))
        end
        if score <= distance then best,distance = level,score end
    end
    return best
end
function Grid:tile(z,x,y)
    if y < 0 or y >= 2^z then return nil end
    x = x % 2^z
    local level = self:level(z,x,y)
    if level.x0 and level.y0 and level.zoom == z then
        local col,row = x-level.x0,y-level.y0
        if col < 0 or row < 0 or col >= level.width or row >= level.height then return nil end
        return self.read(level,col,row)
    end
    return {raster_grid=self, level=level, z=z, x=x, y=y}
end
-- Pixel-center inverse mapping prevents seams between neighboring output tiles.
function Grid:mapper(request, size)
    local level, bounds, crs = request.level, self.bounds, self.crs
    local xs, ys = {}, {}
    for i=0,size-1 do
        if crs.code == 3857 then
            xs[i] = ((request.x+(i+0.5)/size)/2^request.z*Projection.world-Projection.world/2-bounds.minx)/level.px
            ys[i] = (bounds.maxy-Projection.world/2+(request.y+(i+0.5)/size)/2^request.z*Projection.world)/level.py
        else
            xs[i] = Geo.unproject(request.x+(i+0.5)/size,request.y,request.z)
            ys[i] = select(2,Geo.unproject(request.x,request.y+(i+0.5)/size,request.z))
        end
    end
    if crs.separable and crs.code ~= 3857 then
        for i=0,size-1 do
            xs[i] = (crs.forward(xs[i],0)-bounds.minx)/level.px
            ys[i] = (bounds.maxy-select(2,crs.forward(0,ys[i])))/level.py
        end
    end
    local width, height = level.width*level.tw, level.height*level.th
    if crs.separable then
        -- Independent axes need rounding/bounds checks only once per row or column.
        local cols, rows = {}, {}
        local function pixel(value, limit, tile_size)
            if not Geo.finite(value) then return end
            value = math.floor(value+1e-7)
            if value < 0 or value >= limit then return end
            local tile = math.floor(value/tile_size)
            return tile, math.floor(value-tile*tile_size)
        end
        for i=0,size-1 do
            cols[i], xs[i] = pixel(xs[i],width,level.tw)
            rows[i], ys[i] = pixel(ys[i],height,level.th)
        end
        return function(x,y)
            if cols[x] and rows[y] then return cols[x],rows[y],xs[x],ys[y] end
        end
    end
    return function(x,y)
        local sx,sy = crs.forward(xs[x],ys[y])
        if not sx then return end
        local px,py = (sx-bounds.minx)/level.px,(bounds.maxy-sy)/level.py
        if not Geo.finite(px) or not Geo.finite(py) then return end
        -- Round-off at exact pixel boundaries must not select the previous pixel.
        px,py = math.floor(px+1e-7),math.floor(py+1e-7)
        if px < 0 or py < 0
            or px >= width or py >= height then return end
        local col,row = math.floor(px/level.tw),math.floor(py/level.th)
        return col,row,math.floor(px-col*level.tw),math.floor(py-row*level.th)
    end
end
return Grid
