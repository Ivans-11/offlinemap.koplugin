-- Bounded OSM XML -> indexed local geometry. One source object is held at a time.
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Import = {max_bytes=64*1024*1024, max_object_refs=20000, max_tags=256}
local function check(ok,message,...)
    if not ok then error(_.format(message or "Invalid or unsupported OSM XML.",...),0) end
end
local function id(s)
    check(type(s)=="string" and s:match('^%-?%d+$') and #s<=20)
    return s
end
local function category(tags,closed)
    if tags.area=='no' then closed=false end
    local area=closed and (tags.building or tags.landuse or tags.leisure or tags.natural
        or tags.water or tags.waterway=='riverbank' or tags.amenity or tags.area=='yes')
    if tags.building then return area and 3 or 2,"building" end
    if tags.natural=='water' or tags.water or tags.waterway then return area and 3 or 2,"water" end
    if tags.highway or tags.railway then return 2,"transportation" end
    if tags.boundary then return 2,"boundary" end
    if area then return 3,"landuse" end
    if tags.barrier then return 2,"barrier" end
end
-- A quadtree prefix needs only an ordinary SQLite index (KOReader has no RTree).
-- Each feature occupies its smallest containing cell, with no geometry duplication.
function Import.cell(x,y,z)
    local path={}
    x,y=Geo.clamp(x,0,1-2^-24),Geo.clamp(y,0,1-2^-24)
    for i=1,z do
        x,y=x*2,y*2
        local col,row=math.floor(x),math.floor(y)
        path[i]=tostring(col+row*2);x,y=x-col,y-row
    end
    return table.concat(path)
end
local function pack(points)
    local result={}
    for _,p in ipairs(points) do result[#result+1]=string.format('%.14g,%.14g',p.x,p.y) end
    return table.concat(result,';')
end
local function rings(ways)
    local endpoints={}
    for i,w in ipairs(ways) do
        for _,endpoint in ipairs({w[1].id,w[#w].id}) do
            endpoints[endpoint]=endpoints[endpoint] or {}; table.insert(endpoints[endpoint],i)
        end
    end
    local result,used={},{}
    for i,w in ipairs(ways) do
        if not used[i] then
            used[i]=true
            local ring={}; for _,p in ipairs(w) do ring[#ring+1]=p end
            while ring[1].id~=ring[#ring].id do
                local next_id
                for _,candidate in ipairs(endpoints[ring[#ring].id] or {}) do
                    if not used[candidate] then check(not next_id,"OSM multipolygon has ambiguous rings."); next_id=candidate end
                end
                check(next_id,"OSM multipolygon has incomplete rings.")
                used[next_id]=true; local part=ways[next_id]
                if part[1].id==ring[#ring].id then
                    for j=2,#part do ring[#ring+1]=part[j] end
                else for j=#part-1,1,-1 do ring[#ring+1]=part[j] end end
                check(#ring<=Import.max_object_refs,"OSM object exceeds the reference limit.")
            end
            check(#ring>=4,"OSM multipolygon has incomplete rings.")
            result[#result+1]=ring
        end
    end
    return result
end
function Import.build(db,path)
    local Settings = require("offlinemap/settings")
    local max_objects, max_refs = Settings.get("osm_objects"), Settings.get("osm_refs")
    db:exec([[PRAGMA journal_mode=OFF; PRAGMA cache_size=-2048; BEGIN;
        CREATE TABLE nodes(id TEXT PRIMARY KEY,x REAL,y REAL);
        CREATE TABLE ways(id TEXT PRIMARY KEY,kind INTEGER,layer TEXT);
        CREATE TABLE refs(way TEXT,seq INTEGER,node TEXT,PRIMARY KEY(way,seq));
        CREATE TABLE relations(id TEXT PRIMARY KEY,layer TEXT);
        CREATE TABLE members(relation TEXT,seq INTEGER,way TEXT,role TEXT,PRIMARY KEY(relation,seq));
        CREATE TABLE features(id INTEGER PRIMARY KEY,kind INTEGER,layer TEXT,geometry TEXT,x REAL,y REAL);
        CREATE TABLE boxes(id INTEGER PRIMARY KEY,cell TEXT,minx REAL,maxx REAL,miny REAL,maxy REAL);
        CREATE INDEX box_cell ON boxes(cell);
        CREATE TABLE names(id INTEGER,lang TEXT,text TEXT);
        CREATE INDEX name_id ON names(id);
        CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);
    ]])
    local stmts={}
    local function prepare(sql) local stmt=db:prepare(sql); stmts[#stmts+1]=stmt; return stmt end
    local node=prepare('INSERT INTO nodes VALUES(?,?,?)')
    local way=prepare('INSERT INTO ways VALUES(?,?,?)')
    local ref=prepare('INSERT INTO refs VALUES(?,?,?)')
    local relation=prepare('INSERT INTO relations VALUES(?,?)')
    local member=prepare('INSERT INTO members VALUES(?,?,?,?)')
    local feature=prepare('INSERT INTO features VALUES(?,?,?,?,?,?)')
    local box=prepare('INSERT INTO boxes VALUES(?,?,?,?,?,?)')
    local name=prepare('INSERT INTO names VALUES(?,?,?)')
    local seq,objects,references,skipped=0,0,0,0
    local minx,miny,maxx,maxy=1,1,0,0
    local function add(kind,layer,parts,tags)
        seq=seq+1
        local x0,y0,x1,y1=1,1,0,0
        local encoded={}
        for _,points in ipairs(parts) do
            encoded[#encoded+1]=pack(points)
            for _,p in ipairs(points) do x0=math.min(x0,p.x);x1=math.max(x1,p.x);y0=math.min(y0,p.y);y1=math.max(y1,p.y) end
        end
        feature:reset():bind(seq,kind,layer,table.concat(encoded,'|'),(x0+x1)/2,(y0+y1)/2):step()
        local a,b=Import.cell(x0,y0,20),Import.cell(x1,y1,20)
        local length=0
        while length<20 and a:sub(length+1,length+1)==b:sub(length+1,length+1) do length=length+1 end
        box:reset():bind(seq,a:sub(1,length),x0,x1,y0,y1):step()
        if tags then
            for key,value in pairs(tags) do
                if key=='name' or key:match('^name:') then name:reset():bind(seq,key=='name' and '' or key:sub(6),value):step() end
            end
        end
        return seq
    end
    -- Names are kept separately until way and relation references have been resolved.
    db:exec('CREATE TABLE objectnames(object TEXT,lang TEXT,text TEXT); CREATE INDEX object_name ON objectnames(object)')
    local objectname=prepare('INSERT INTO objectnames VALUES(?,?,?)')
    local function saveNames(object,tags)
        for k,v in pairs(tags) do
            if k=='name' or k:match('^name:') then objectname:reset():bind(object,k=='name' and '' or k:sub(6),v):step() end
        end
    end
    local copy_names=prepare('INSERT INTO names SELECT ?,lang,text FROM objectnames WHERE object=?')
    local current,bounds
    local file=assert(io.open(path,'rb'))
    local parsed,err=pcall(require('offlinemap/osmxml').read,file,function(tag,a,depth)
        if depth==2 and tag=='bounds' then
            local west,south,east,north=tonumber(a.minlon),tonumber(a.minlat),tonumber(a.maxlon),tonumber(a.maxlat)
            check(Geo.finite(west) and Geo.finite(south) and Geo.finite(east) and Geo.finite(north)
                and west>=-180 and east<=180 and south>=-90 and north<=90 and west<east and south<north)
            local x0,y0=Geo.project(west,north,0)
            local x1,y1=Geo.project(east,south,0)
            bounds={x0,y0,x1,y1}
        elseif depth==2 and (tag=='node' or tag=='way' or tag=='relation') then
            objects=objects+1;check(objects<=max_objects,"OSM exceeds the object limit (%d).",max_objects)
            current={type=tag,id=id(a.id),tags={},tag_count=0,refs={},visible=a.visible~='false'}
            if tag=='node' then
                local lon,lat=tonumber(a.lon),tonumber(a.lat)
                check(Geo.finite(lon) and Geo.finite(lat) and math.abs(lon)<=180 and math.abs(lat)<=90)
                current.x,current.y=Geo.project(lon,lat,0)
                minx=math.min(minx,current.x);maxx=math.max(maxx,current.x);miny=math.min(miny,current.y);maxy=math.max(maxy,current.y)
            end
        elseif depth==3 and current then
            if tag=='tag' then
                current.tag_count=current.tag_count+1
                check(current.tag_count<=Import.max_tags,"OSM object exceeds the 256 tag limit.")
                check(a.k and a.v and #a.k<=256 and #a.v<=4096)
                current.tags[a.k]=a.v
            elseif tag=='nd' or tag=='member' then
                references=references+1;check(references<=max_refs,"OSM exceeds the reference limit (%d).",max_refs)
                check(#current.refs<Import.max_object_refs,"OSM object exceeds the reference limit.")
                current.refs[#current.refs+1]={id=id(a.ref),type=a.type,role=a.role or ''}
            end
        end
    end,function(tag,depth)
        if depth~=2 or not current or tag~=current.type then return end
        local c=current;current=nil
        if not c.visible then return end
        if tag=='node' then
            node:reset():bind(c.id,c.x,c.y):step()
            local named=false
            for k in pairs(c.tags) do if k=='name' or k:match('^name:') then named=true;break end end
            if named or c.tags.place or c.tags.amenity or c.tags.shop or c.tags.tourism then
                add(1,c.tags.place and 'place' or 'poi',{{{x=c.x,y=c.y}}},c.tags)
            end
        elseif tag=='way' and #c.refs>=2 then
            local kind,layer=category(c.tags,c.refs[1].id==c.refs[#c.refs].id)
            way:reset():bind(c.id,kind,layer):step()
            for i,r in ipairs(c.refs) do ref:reset():bind(c.id,i,r.id):step() end
            saveNames('w'..c.id,c.tags)
        elseif tag=='relation' and c.tags.type=='multipolygon' then
            local _,layer=category(c.tags,true)
            relation:reset():bind(c.id,layer):step()
            saveNames('r'..c.id,c.tags)
            for i,r in ipairs(c.refs) do
                if r.type=='way' and (r.role=='' or r.role=='outer' or r.role=='inner') then
                    member:reset():bind(c.id,i,r.id,r.role=='inner' and 'inner' or 'outer'):step()
                end
            end
        elseif tag=='relation' then skipped=skipped+1
        end
    end)
    file:close();if not parsed then error(err,0) end
    check(objects>0 and minx<=maxx,"OSM contains no usable coordinates.")
    local points=prepare('SELECT r.node,n.x,n.y FROM refs r LEFT JOIN nodes n ON n.id=r.node WHERE r.way=? ORDER BY r.seq')
    local function readWay(id)
        local result={}
        for row in points:reset():bind(id):rows() do
            if not row[2] or not row[3] then return nil end
            result[#result+1]={id=row[1],x=tonumber(row[2]),y=tonumber(row[3])}
        end
        if #result>=2 then return result end
    end
    db:exec('CREATE TABLE consumed(way TEXT PRIMARY KEY)')
    local consumed=prepare('INSERT OR IGNORE INTO consumed VALUES(?)')
    local rels=prepare('SELECT id,layer FROM relations')
    local members=prepare('SELECT m.way,m.role,w.layer FROM members m LEFT JOIN ways w ON w.id=m.way WHERE relation=? ORDER BY seq')
    for r in rels:rows() do
        local outer,inner,ids,layer,valid,total={},{},{},r[2],true,0
        for m in members:reset():bind(r[1]):rows() do
            local ps=readWay(m[1]);if not ps then valid=false;break end
            total=total+#ps;if total>Import.max_object_refs then valid=false;break end
            if m[2]=='outer' then outer[#outer+1]=ps;layer=layer or m[3] else inner[#inner+1]=ps end
            ids[#ids+1]=m[1]
        end
        if valid and #outer>0 and layer then
            local ok,parts=pcall(function()
                local parts=rings(outer)
                for _,ring in ipairs(rings(inner)) do parts[#parts+1]=ring end
                return parts
            end)
            if ok then
                local fid=add(3,layer,parts)
                copy_names:reset():bind(fid,'r'..r[1]):step()
                for _,id in ipairs(ids) do consumed:reset():bind(id):step() end
            else skipped=skipped+1 end
        else skipped=skipped+1 end
    end
    local ways=prepare('SELECT id,kind,layer FROM ways WHERE kind IS NOT NULL AND id NOT IN (SELECT way FROM consumed)')
    for w in ways:rows() do
        local ps=readWay(w[1])
        if ps then local fid=add(tonumber(w[2]),w[3],{ps});copy_names:reset():bind(fid,'w'..w[1]):step()
        else skipped=skipped+1 end
    end
    for _,stmt in ipairs(stmts) do stmt:close() end
    -- Extracts retain remote nodes referenced by ways: honor the requested region
    -- for the initial view, while retaining all available geometry for browsing.
    if bounds then minx,miny,maxx,maxy=unpack(bounds) end
    local z=Geo.clamp(math.floor(math.log(1/math.max(maxx-minx,maxy-miny,1/2^18))/math.log(2)),0,18)
    local meta=db:prepare('INSERT INTO metadata VALUES(?,?)')
    for k,v in pairs({x=(minx+maxx)/2,y=(miny+maxy)/2,z=z,skipped=skipped}) do meta:reset():bind(k,tostring(v)):step() end
    meta:close()
    db:exec('DROP TABLE nodes; DROP TABLE refs; DROP TABLE ways; DROP TABLE objectnames; DROP TABLE relations; DROP TABLE members; DROP TABLE consumed; COMMIT; VACUUM;')
end
return Import
