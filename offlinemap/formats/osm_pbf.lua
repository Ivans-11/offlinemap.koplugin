-- OSM PBF blocks -> the same object events as osm_xml. No complete map in memory.
local _ = require('offlinemap/i18n')
local ffi = require('ffi')
local PBF = {}
local U64,I64=ffi.typeof('uint64_t'),ffi.typeof('int64_t')
local function check(ok,message,...)
    if not ok then error(_.format(message or 'Invalid or incomplete OSM PBF.',...),0) end
end
local function reader(s) return {s=s,p=1} end
local function uint(r)
    local value,factor=U64(0),U64(1)
    for i=1,10 do
        local b=r.s:byte(r.p);r.p=r.p+1
        check(b and (i<10 or b<=1))
        value=value+factor*(b%128)
        if b<128 then return value end
        factor=factor*128
    end
    check(false)
end
local function number(v)
    check(v and v<=U64(9007199254740991))
    return tonumber(v)
end
local function signed(v) return ffi.cast(I64,v) end
local function zig(v)
    local half=ffi.cast(I64,v/U64(2))
    return v%U64(2)==0 and half or -half-1
end
local function decimal(v) return tostring(v):gsub('ULL$',''):gsub('LL$','') end
local function fields(s,visit)
    local r=reader(s)
    local count=0
    while r.p<=#s do
        count=count+1;check(count<=262144,"OSM PBF message exceeds the field limit.")
        local key=number(uint(r));local n,w=math.floor(key/8),key%8
        check(n>0 and n<536870912)
        local v
        if w==0 then v=uint(r)
        elseif w==2 then
            local size=number(uint(r));check(size<=#s-r.p+1)
            v=s:sub(r.p,r.p+size-1);r.p=r.p+size
        elseif w==1 or w==5 then
            local size=w==1 and 8 or 4;check(size<=#s-r.p+1);r.p=r.p+size
        else check(false) end
        visit(n,w,v)
    end
end
local function scalar(w,v) check(w==0);return v end
local function bytes(w,v) check(w==2);return v end
-- Keep packed arrays as byte strings; decode one value at a time, even for DenseNodes.
local function repeated(t,n,w,v)
    check(w==2 or w==0)
    t[n]=t[n] or {};check(#t[n]<65536,"OSM PBF message exceeds the field limit.");t[n][#t[n]+1]={w,v}
end
local function values(parts)
    local i,r=0,nil
    return function()
        while true do
            if r and r.p<=#r.s then return uint(r) end
            i=i+1;local part=parts and parts[i]
            if not part then return end
            if part[1]==0 then r=nil;return part[2] end
            r=reader(part[2])
        end
    end
end
local function delta(previous,value)
    local diff=zig(value);local result=previous+diff
    check((diff>=0 and result>=previous) or (diff<0 and result<previous))
    return result
end
local function primitive(data,sink)
    local strings,groups={},{}
    local gran,lat_offset,lon_offset=100,0,0
    local has_strings=false
    fields(data,function(n,w,v)
        if n==1 then
            check(not has_strings);has_strings=true
            fields(bytes(w,v),function(k,wire,s)
                if k==1 then
                    check(#strings<262144,'OSM PBF string table exceeds the supported limit.')
                    strings[#strings+1]=bytes(wire,s)
                end
            end)
        elseif n==2 then groups[#groups+1]=bytes(w,v);check(#groups<=65536)
        elseif n==17 then gran=number(scalar(w,v));check(gran>0 and gran<=2147483647)
        elseif n==19 then lat_offset=tonumber(signed(scalar(w,v)))
        elseif n==20 then lon_offset=tonumber(signed(scalar(w,v))) end
    end)
    check(has_strings and strings[1]=='')
    local function str(v)
        local s=strings[number(v)+1];check(s~=nil);return s
    end
    local function coord(v,offset) check(v~=nil);return (offset+gran*tonumber(v))*1e-9 end
    local function tags(arrays)
        local keys,vals=values(arrays[2]),values(arrays[3])
        while true do
            local k,v=keys(),vals();if not k then check(not v);break end
            check(v~=nil);sink.tag{k=str(k),v=str(v)}
        end
    end
    local function object(kind,data)
        local a,arrays={},{}
        fields(data,function(n,w,v)
            if n==1 or (kind=='node' and (n==8 or n==9)) then a[n]=scalar(w,v)
            elseif n==2 or n==3 or (kind~='node' and (n==8 or n==9 or n==10)) then repeated(arrays,n,w,v)
            elseif n==4 then
                fields(bytes(w,v),function(k,wire,x)
                    if k==6 then check(number(scalar(wire,x))==1,'OSM PBF history or deleted objects are not supported.') end
                end)
            end
        end)
        check(a[1]~=nil)
        local id=kind=='node' and zig(a[1]) or signed(a[1])
        sink.begin(kind,{id=decimal(id),lat=kind=='node' and coord(a[8] and zig(a[8]),lat_offset),
            lon=kind=='node' and coord(a[9] and zig(a[9]),lon_offset)})
        tags(arrays)
        local previous=I64(0)
        if kind=='way' then
            for v in values(arrays[8]) do previous=delta(previous,v);sink.reference{ref=decimal(previous)} end
        elseif kind=='relation' then
            local roles,ids,types=values(arrays[8]),values(arrays[9]),values(arrays[10])
            while true do
                local v,role,typ=ids(),roles(),types()
                if not v then check(not role and not typ);break end
                check(role~=nil and typ~=nil)
                local kind=({'node','way','relation'})[number(typ)+1];check(kind)
                previous=delta(previous,v);sink.reference{ref=decimal(previous),role=str(role),type=kind}
            end
        end
        sink.finish()
    end
    local function dense(data)
        local arrays={}
        fields(data,function(n,w,v)
            if n==1 or n==8 or n==9 or n==10 then repeated(arrays,n,w,v)
            elseif n==5 then
                fields(bytes(w,v),function(k,wire,x) if k==6 then
                    local visible={};repeated(visible,6,wire,x)
                    for flag in values(visible[6]) do check(number(flag)==1,'OSM PBF history or deleted objects are not supported.') end
                end end)
            end
        end)
        local ids,lats,lons,kv=values(arrays[1]),values(arrays[8]),values(arrays[9]),values(arrays[10])
        local id,lat,lon=I64(0),I64(0),I64(0)
        local key=kv();local tagged=key~=nil
        while true do
            local i,y,x=ids(),lats(),lons()
            if not i then check(not y and not x and key==nil);break end
            check(y~=nil and x~=nil);id=delta(id,i);lat=delta(lat,y);lon=delta(lon,x)
            sink.begin('node',{id=decimal(id),lat=coord(lat,lat_offset),lon=coord(lon,lon_offset)})
            if tagged then
                while true do
                    check(key~=nil)
                    if key==0 then key=kv();break end
                    local value=kv();check(value~=nil);sink.tag{k=str(key),v=str(value)}
                    key=kv()
                end
            end
            sink.finish()
        end
    end
    for _,group in ipairs(groups) do
        fields(group,function(n,w,v)
            if n==1 then object('node',bytes(w,v))
            elseif n==2 then dense(bytes(w,v))
            elseif n==3 then object('way',bytes(w,v))
            elseif n==4 then object('relation',bytes(w,v)) end
        end)
    end
end
local function header(data,sink)
    local schema=false
    fields(data,function(n,w,v)
        if n==4 then
            local feature=bytes(w,v)
            check(feature=='OsmSchema-V0.6' or feature=='DenseNodes','Unsupported required OSM PBF feature: %s.',feature)
            if feature=='OsmSchema-V0.6' then schema=true end
        elseif n==1 then
            local b={}
            fields(bytes(w,v),function(k,wire,x) if k>=1 and k<=4 then b[k]=tonumber(zig(scalar(wire,x)))*1e-9 end end)
            sink.bounds{minlon=b[1],maxlon=b[2],maxlat=b[3],minlat=b[4]}
        end
    end)
    check(schema)
end
function PBF.objects(file,sink)
    local seen=false
    local function read(n) local s=file:read(n);check(s and #s==n);return s end
    while true do
        local prefix=file:read(4);if not prefix then break end
        check(#prefix==4)
        local a,b,c,d=prefix:byte(1,4);local length=((a*256+b)*256+c)*256+d
        check(length>0 and length<65536,'OSM PBF block header exceeds the supported limit.')
        local kind,size
        fields(read(length),function(n,w,v)
            if n==1 then kind=bytes(w,v) elseif n==3 then size=number(scalar(w,v)) end
        end)
        check(kind and size and size>0)
        check(size<=16*1024*1024,'OSM PBF block exceeds the 16 MiB limit.')
        local raw,compressed,expected,encoding
        fields(read(size),function(n,w,v)
            if n==2 then expected=number(scalar(w,v))
            elseif n==1 or (n>=3 and n<=7) then
                check(not encoding);encoding=n
                if n==1 then raw=bytes(w,v) elseif n==3 then compressed=bytes(w,v)
                else check(false,'Unsupported OSM PBF compression; only raw and zlib are supported.') end
            end
        end)
        if compressed then
            check(expected and expected>0 and expected<=16*1024*1024,'OSM PBF block exceeds the 16 MiB limit.')
            local ok,result=pcall(require('ffi/zlib').zlib_uncompress,compressed,expected)
            check(ok and #result==expected,'OSM PBF zlib data is invalid or incomplete.');raw=result
        end
        check(raw and #raw>0 and (not expected or #raw==expected))
        if kind=='OSMHeader' then check(not seen);header(raw,sink);seen=true
        elseif kind=='OSMData' then check(seen);primitive(raw,sink)
        else check(false,'Unsupported OSM PBF block type: %s.',kind) end
    end
    check(seen)
end
return PBF
