-- Local OSM XML/PBF provider. Import cache is built explicitly, never by cover lookup.
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local SQ3 = require("lua-ljsqlite3/init")
local Import = require("offlinemap/formats/osm_import")
local Style = require("offlinemap/render/style")
local OSM = {}
OSM.__index = OSM
local function location(path)
    local attr=assert(require("libs/libkoreader-lfs").attributes(path))
    assert(attr.size<=Import.max_bytes,_("OSM exceeds the 64 MiB file limit."))
    local stamp=table.concat({2,attr.size,attr.modification,attr.change},':')
    local directory=require('datastorage'):getDataDir()..'/cache/offlinemap'
    return directory..'/'..require('ffi/sha2').md5(path)..'.osm.sqlite3',stamp,directory
end
function OSM.ready(path)
    local filename,stamp=location(path)
    local db
    local ok=pcall(function()
        db=SQ3.open(filename,'ro')
        assert(db:rowexec("SELECT value FROM metadata WHERE key='signature'")==stamp)
    end)
    if db then db:close() end
    return ok
end
function OSM.prepare(path)
    if OSM.ready(path) then return true end
    local filename,stamp,directory=location(path)
    require('util').makePath(directory)
    local temporary=filename..'.part'
    os.remove(temporary)
    local db
    local ok,err=pcall(function()
        db=SQ3.open(temporary)
        Import.build(db,path)
        assert(select(2,location(path))==stamp,_("Map changed during preparation. Please try again."))
        local stmt=db:prepare('INSERT INTO metadata VALUES(?,?)')
        stmt:bind('signature',stamp):step();stmt:close()
        db:close();db=nil
        assert(os.rename(temporary,filename))
    end)
    if db then db:close() end
    if not ok then os.remove(temporary);error(err,0) end
    return true
end
function OSM.open(path)
    assert(OSM.ready(path),_("Open this OSM file once to prepare its map cache."))
    local format=path:lower():match('%.pbf$') and 'osm.pbf' or 'osm'
    local self=setmetatable({path=path,format=format,kind='vector',zooms={}},OSM)
    local ok,err=pcall(function()
        self.db=SQ3.open(location(path),'ro')
        self.db:exec('PRAGMA cache_size=-2048')
        local meta={}
        local stmt=self.db:prepare('SELECT key,value FROM metadata')
        for row in stmt:rows() do meta[row[1]]=tonumber(row[2]) end
        stmt:close()
        for z=math.max(0,meta.z-2),20 do self.zooms[#self.zooms+1]=z end
        self.start={z=meta.z,x=meta.x*2^meta.z,y=meta.y*2^meta.z}
        self.skipped=meta.skipped
        if meta.minx and meta.miny and meta.maxx and meta.maxy then
            local west,north=Geo.unproject(meta.minx,meta.miny,0)
            local east,south=Geo.unproject(meta.maxx,meta.maxy,0)
            self.bounds={west,south,east,north}
        end
        self.name=path:match('([^/]+)$') or 'OSM Map'
    end)
    if not ok then self:close();error(err,0) end
    return self
end
function OSM:getTile(z,x,y)
    if y<0 or y>=2^z then return nil end
    return {vector_source=self,z=z,x=x%2^z,y=y}
end
function OSM:toSVG(tile,size,language)
    local Settings=require('offlinemap/settings')
    local max_features,max_vertices=Settings.get('features'),Settings.get('vertices')
    local n=2^tile.z
    local cell=Import.cell(tile.x/n,tile.y/n,tile.z)
    local ancestors={}
    for i=0,#cell-1 do ancestors[#ancestors+1]="'"..cell:sub(1,i).."'" end
    -- Descendant cells form a contiguous prefix range; ancestors catch larger objects
    -- crossing the viewport. Prefixes contain only digits generated above.
    local cells="(b.cell>='"..cell.."' AND b.cell<'"..cell.."4')"
    if #ancestors>0 then cells=cells..' OR b.cell IN ('..table.concat(ancestors,',')..')' end
    local stmt=self.db:prepare([[SELECT f.id,f.kind,f.layer,f.geometry,f.x,f.y,f.class FROM boxes b
        JOIN features f ON f.id=b.id WHERE (]]..cells..[[)
        AND b.minx<=? AND b.maxx>=? AND b.miny<=? AND b.maxy>=?
        ORDER BY f.kind DESC, CASE f.layer WHEN 'landuse' THEN 0 WHEN 'water' THEN 1 ELSE 2 END,f.id LIMIT ?]])
    local names=self.db:prepare([[SELECT text FROM names WHERE id=? ORDER BY
        CASE WHEN lang=? THEN 0 WHEN lang='' THEN 1 WHEN lang='en' THEN 2 ELSE 3 END,lang LIMIT 1]])
    local parts,labels={},{}
    local vertices,count,bytes=0,0,0
    local ok,err=pcall(function()
        stmt:bind((tile.x+1)/n,tile.x/n,(tile.y+1)/n,tile.y/n,max_features+1)
        for row in stmt:rows() do
            count=count+1
            if count>max_features then error(_.format('Tile exceeds the feature limit (%d).',max_features),0) end
            local kind,layer=tonumber(row[2]),row[3]
            local style=Style.path(layer,kind,row[7],tile.z)
            local priority,font_delta=Style.label(layer,kind,row[7],tile.z)
            local path,anchor={},nil
            for ring in row[4]:gmatch('[^|]+') do
                local first,px,py=true,nil,nil
                for x,y in ring:gmatch('([^,;]+),([^;]+)') do
                    vertices=vertices+1
                    if vertices>max_vertices then error(_.format('Tile exceeds the vertex limit (%d).',max_vertices),0) end
                    x,y=(tonumber(x)*n-tile.x)*size,(tonumber(y)*n-tile.y)*size
                    if style then
                        if kind==1 then path[#path+1]=string.format('M%.2f %.2fa2 2 0 1 0 4 0a2 2 0 1 0-4 0Z',x-2,y)
                        else path[#path+1]=string.format('%s%.2f %.2f',first and 'M' or 'L',x,y) end
                    end
                    if priority and style and kind==2 and px then anchor=Style.lineAnchor(anchor,px,py,x,y,size) end
                    px,py=x,y
                    first=false
                end
                if style and kind==3 then path[#path+1]='Z' end
            end
            if style then
                local element='<path '..style..' d="'..table.concat(path,' ')..'"/>'
                bytes=bytes+#element
                if bytes>4*1024*1024-512 then error(_("Rendered tile exceeds the 4 MiB SVG limit."),0) end
                parts[#parts+1]=element
            end
            if priority and (style or kind==1) then
                local x,y=(tonumber(row[5])*n-tile.x)*size,(tonumber(row[6])*n-tile.y)*size
                if kind==2 then x,y=anchor and anchor.x or -1,anchor and anchor.y or -1 end
                if x>=0 and y>=0 and x<size and y<size then
                    local name=names:reset():bind(row[1],language):step()
                    if name then labels[#labels+1]={x=x,y=y,text=name[1],place=layer=='place',
                        priority=priority,font_delta=font_delta,rank=100,centered=kind==2} end
                end
            end
        end
    end)
    stmt:close();names:close()
    if not ok then error(err,0) end
    if count==0 then return nil end
    Style.sortLabels(labels)
    for i=#labels,65,-1 do labels[i]=nil end
    return string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">',size,size,size,size)
        ..'<rect width="100%" height="100%" fill="white"/><g fill-rule="evenodd" stroke-linejoin="round" stroke-linecap="round">'
        ..table.concat(parts)..'</g></svg>',labels
end
function OSM:eachPlace(visit)
    local stmt=self.db:prepare([[SELECT f.id,f.x,f.y,n.lang,n.text FROM features f JOIN names n ON n.id=f.id
        ORDER BY f.id,n.lang]])
    local current
    local function emit()
        if current then
            current.text=current.names[''] or current.names.en or current.first
            current.first=nil;visit(current)
        end
    end
    local ok,err=pcall(function()
        for row in stmt:rows() do
            if not current or current.id~=row[1] then
                emit()
                local lon,lat=Geo.unproject(tonumber(row[2]),tonumber(row[3]),0)
                current={id=row[1],lon=lon,lat=lat,z=math.max(self.start.z,17),names={},tolerance=1e-7,first=row[5]}
            end
            current.names[row[4]]=row[5]
        end
        emit()
    end)
    stmt:close();if not ok then error(err,0) end
    return self.skipped
end
function OSM:info()
    return {name=self.name,format=self.format,kind=self.kind,zooms=self.zooms,attribution='© OpenStreetMap contributors',skipped=self.skipped,bounds=self.bounds}
end
function OSM:close() if self.db then self.db:close();self.db=nil end end
return OSM
