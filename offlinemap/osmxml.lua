-- Streaming subset of XML used by OSM 0.6. No DTDs or external entities.
local _ = require("offlinemap/i18n")
local XML = {}
local function check(ok)
    if not ok then error(_("Invalid or unsupported OSM XML."),0) end
end
local function utf8(n)
    check(n and n > 0 and n <= 1114111 and not (n >= 55296 and n <= 57343))
    if n < 128 then return string.char(n)
    elseif n < 2048 then return string.char(192+math.floor(n/64),128+n%64)
    elseif n < 65536 then return string.char(224+math.floor(n/4096),128+math.floor(n/64)%64,128+n%64)
    else return string.char(240+math.floor(n/262144),128+math.floor(n/4096)%64,128+math.floor(n/64)%64,128+n%64) end
end
local entities = {amp="&",lt="<",gt=">",quot='"',apos="'"}
local function decode(s)
    check(not s:find("<",1,true))
    return (s:gsub('&([^;]*);',function(entity)
        if entities[entity] then return entities[entity] end
        local hex = entity:match('^#x(%x+)$')
        local dec = entity:match('^#(%d+)$')
        check(hex or dec)
        return utf8(tonumber(hex or dec,hex and 16 or 10))
    end))
end
function XML.read(file,start,finish)
    local buffer, pos, eof, stack = "",1,false,{}
    local root, closed = false,false
    local function more()
        buffer=buffer:sub(pos);pos=1
        local chunk=file:read(32768)
        if chunk then buffer=buffer..chunk else eof=true end
        check(#buffer <= 131072)
    end
    more()
    buffer=buffer:gsub('^\239\187\191','')
    while true do
        local first=buffer:find('<',pos,true)
        if not first then
            check(not buffer:sub(pos):find('%S'))
            buffer="";pos=1
            if eof then break end
            more()
        else
            check(not buffer:sub(pos,first-1):find('%S'))
            pos=first
            local stop
            if buffer:sub(pos,pos+3)=='<!--' then
                stop=buffer:find('-->',pos+4,true)
                if stop then stop=stop+2 end
            elseif buffer:sub(pos,pos+1)=='<?' then
                stop=buffer:find('?>',pos+2,true)
                if stop then stop=stop+1 end
            else
                local quote
                for i=pos+1,#buffer do
                    local c=buffer:byte(i)
                    if quote then if c==quote then quote=nil end
                    elseif c==34 or c==39 then quote=c
                    elseif c==62 then stop=i; break end
                end
            end
            if not stop then check(not eof); more()
            else
                local token=buffer:sub(pos,stop)
                pos=stop+1
                if token:sub(1,4)=='<!--' then -- ignore comments
                elseif token:sub(1,2)=='<?' then check(not root and token:match('^<%?xml%s'))
                elseif token:sub(1,2)=='</' then
                    local name=token:match('^</([%w_:.-]+)%s*>$')
                    check(name and stack[#stack]==name)
                    finish(name,#stack); stack[#stack]=nil
                    if #stack==0 then closed=true end
                else
                    local name,rest=token:match('^<([%w_:.-]+)(.*)>$')
                    check(name and not closed)
                    local empty=rest:match('/%s*$')~=nil
                    if empty then rest=rest:gsub('/%s*$','') end
                    local attrs={}
                    while rest:find('%S') do
                        local key,q,pos=rest:match('^%s+([%w_:.-]+)%s*=%s*([\'"])()')
                        check(key and not attrs[key])
                        local last=rest:find(q,pos,true); check(last)
                        local value=rest:sub(pos,last-1)
                        -- Reject unescaped ampersands before entity expansion.
                        check(not value:gsub('&[^;]*;',''):find('&',1,true))
                        attrs[key]=decode(value); rest=rest:sub(last+1)
                    end
                    if not root then check(name=='osm' and attrs.version=='0.6'); root=true end
                    stack[#stack+1]=name; check(#stack <= 4)
                    start(name,attrs,#stack)
                    if empty then
                        finish(name,#stack); stack[#stack]=nil
                        if #stack==0 then closed=true end
                    end
                end
            end
        end
    end
    check(root and closed and #stack==0)
end
-- Both OSM readers emit the same bounded object events to the importer.
function XML.objects(file,sink)
    local current
    XML.read(file,function(tag,a,depth)
        if depth==2 then
            if tag=='bounds' then sink.bounds(a)
            elseif tag=='node' or tag=='way' or tag=='relation' then
                current=tag;sink.begin(tag,a)
            end
        elseif depth==3 and current then
            if tag=='tag' then sink.tag(a)
            elseif tag=='nd' or tag=='member' then sink.reference(a) end
        end
    end,function(tag,depth)
        if depth==2 and tag==current then sink.finish();current=nil end
    end)
end
return XML
