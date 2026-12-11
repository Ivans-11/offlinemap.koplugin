-- GeoPackage point-table discovery and bounded GeoPackageBinary/WKB decoding.
local Geo = require("offlinemap/geo")
local Projection = require("offlinemap/render/projection")
local ffi = require("ffi")
local Places = {}
local function quote(s) return '"' .. s:gsub('"','""') .. '"' end
local function uint(data,pos,little)
    assert(pos+3 <= #data)
    local a,b,c,d = data:byte(pos,pos+3)
    return little and a+b*256+c*65536+d*16777216 or d+c*256+b*65536+a*16777216
end
function Places.point(data,srs)
    assert(#data >= 29 and data:sub(1,3) == 'GP\0')
    local flags = data:byte(4)
    assert(flags < 32) -- Standard, non-reserved flags only.
    local little = flags%2 == 1
    local id = uint(data,5,little)
    if id >= 2147483648 then id=id-4294967296 end
    assert(id == srs)
    local envelope = math.floor(flags/2)%8
    local lengths = {[0]=0,32,48,48,64}
    assert(lengths[envelope])
    if flags >= 16 then return nil end -- Empty geometry.
    local pos = 9+lengths[envelope]
    local order = data:byte(pos); assert(order == 0 or order == 1)
    local kind = uint(data,pos+1,order == 1)
    assert(kind == 1 or kind == 1001 or kind == 2001 or kind == 3001)
    local dimensions = kind == 3001 and 4 or kind == 1 and 2 or 3
    assert(#data == pos+4+dimensions*8)
    local buffer = ffi.new("double[1]")
    local bytes = ffi.cast("uint8_t*",buffer)
    local function number(offset)
        for i=0,7 do
            bytes[i] = data:byte(offset+((order == 1) == ffi.abi("le") and i or 7-i))
        end
        return tonumber(buffer[0])
    end
    local x,y = number(pos+5),number(pos+13)
    assert(Geo.finite(x) and Geo.finite(y))
    return x,y
end
function Places.tables(db)
    if not db:rowexec("SELECT 1 FROM sqlite_master WHERE type='table' AND name='gpkg_geometry_columns'") then return {},0 end
    local stmt = db:prepare([[SELECT g.table_name,g.column_name,g.srs_id,s.organization,s.organization_coordsys_id
        FROM gpkg_geometry_columns g JOIN gpkg_contents c ON c.table_name=g.table_name
        JOIN gpkg_spatial_ref_sys s ON s.srs_id=g.srs_id
        WHERE c.data_type='features' AND upper(g.geometry_type_name)='POINT' ORDER BY g.table_name LIMIT 257]])
    local tables,skipped = {},0
    for row in stmt:rows() do
        assert(#tables+skipped < 256, "Too many GeoPackage point tables")
        local ok,crs = pcall(Projection.get,row[4],row[5])
        local columns = db:prepare("PRAGMA table_info(" .. quote(row[1]) .. ")")
        local names = {}
        for column in columns:rows() do
            local name = column[2]
            local key = name:lower()
            local language = key:match('^name[:_]([a-z][a-z])$')
            local priority = ({name=1, title=2, label=3, ["名称"]=4, ["地名"]=5})[key]
            if name ~= row[2] and (language or priority) then
                names[#names+1] = {column=name,lang=language or "",priority=priority or 0}
            end
        end
        columns:close()
        table.sort(names,function(a,b) return a.priority < b.priority or a.priority == b.priority and a.column < b.column end)
        if #names > 0 then
            if ok then tables[#tables+1] = {name=row[1],geometry=row[2],srs=tonumber(row[3]),crs=crs,names=names}
            else skipped=skipped+1 end
        end
    end
    stmt:close()
    return tables,skipped
end
function Places.each(db,tables,visit,z)
    local skipped = 0
    for _, entry in ipairs(tables) do
        local fields = {"substr(" .. quote(entry.geometry) .. ",1,129)"}
        for _, name in ipairs(entry.names) do fields[#fields+1] = "substr(" .. quote(name.column) .. ",1,4097)" end
        local stmt = db:prepare("SELECT " .. table.concat(fields,",") .. " FROM " .. quote(entry.name))
        local ok,err = pcall(function()
            for row in stmt:rows() do
                local names,first = {},nil
                for i,field in ipairs(entry.names) do
                    local value = row[i+1]
                    if type(value) == "string" and #value <= 4096 then
                        value = value:match('^%s*(.-)%s*$')
                        if value ~= "" and not names[field.lang] then names[field.lang]=value; first=first or value end
                    end
                end
                if first and row[1] then
                    local valid,lon,lat = pcall(function()
                        local blob = row[1]
                        local x,y = Places.point(ffi.string(blob[1],blob[2]),entry.srs)
                        if not x then return end
                        local lon,lat = entry.crs.inverse(x,y)
                        assert(Geo.finite(lon) and Geo.finite(lat) and lon >= -180 and lon <= 180 and math.abs(lat) <= Geo.max_lat)
                        return lon,lat
                    end)
                    if not valid then skipped=skipped+1
                    elseif lon then
                        visit{lon=lon,lat=lat,z=z,text=names[""] or names.en or first,names=names,tolerance=1e-7}
                    end
                end
            end
        end)
        stmt:close()
        if not ok then error(err,0) end
    end
    return skipped
end
return Places
