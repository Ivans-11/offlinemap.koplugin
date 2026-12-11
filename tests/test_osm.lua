local T = ...
local test, eq, near, dir = T.test, T.eq, T.near, T.dir
local Source = require('offlinemap/map_source')
local Import = require('offlinemap/formats/osm_import')
local function write(path,data)
    local file=assert(io.open(path,'wb'));file:write(data);file:close()
end

test('OSM streaming XML handles boundaries and entities and rejects unsafe or incomplete input',function()
    local XML=require('offlinemap/formats/osm_xml')
    local function parse(data,chunk)
        local position,names=1,{}
        XML.read({read=function()
            if position>#data then return end
            local value=data:sub(position,position+chunk-1);position=position+chunk;return value
        end},function(tag,a) if tag=='tag' then names[#names+1]=a.v end end,function() end)
        return names
    end
    local xml='<?xml version="1.0"?><!-- comment > --><osm version="0.6"><node id="1" lat="0" lon="0">'
        ..'<tag k="name" v="A &amp; B &quot;C&quot; &#x4e2d;&#25991; &#x1F600;"/></node></osm>'
    for _,chunk in ipairs({1,7,32768}) do eq(parse(xml,chunk)[1],'A & B "C" 中文 😀') end
    for _,data in ipairs({'<osm version="0.6">','<!DOCTYPE osm><osm version="0.6"/>',
        '<osm version="0.6"><node></osm>', '<osm version="0.6"><tag v="&unknown;"/></osm>',
        '<osm version="0.6"><tag v="unescaped &"/></osm>', '<osm version="0.5"/>',
        '<osm version="0.6"><tag v="'..string.rep('x',140000)..'"/></osm>'}) do
        assert(not pcall(parse,data,32768))
    end
end)

test('OSM cache resolves ways and multipolygon holes, searches names and preserves cache on failure',function()
    local path=dir..'/small.osm'
    -- Out-of-order ways, reversed segments, an inner ring and a missing node.
    local xml=[[<osm version="0.6">
      <bounds minlon="-1" minlat="-1" maxlon="1" maxlat="1"/>
      <way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/></way>
      <way id="11"><nd ref="1"/><nd ref="4"/><nd ref="3"/></way>
      <way id="12"><nd ref="5"/><nd ref="6"/><nd ref="7"/><nd ref="5"/></way>
      <way id="13"><nd ref="1"/><nd ref="3"/><tag k="highway" v="path"/><tag k="name" v="Across"/></way>
      <way id="14"><nd ref="1"/><nd ref="999"/><tag k="highway" v="path"/></way>
      <relation id="20"><member type="way" ref="11" role="outer"/>
        <member type="way" ref="10" role="outer"/><member type="way" ref="12" role="inner"/>
        <tag k="type" v="multipolygon"/><tag k="natural" v="water"/><tag k="name" v="Lake"/>
        <tag k="name:zh" v="测试湖泊"/></relation>
      <relation id="21"><member type="way" ref="14" role="outer"/>
        <tag k="type" v="multipolygon"/><tag k="building" v="yes"/></relation>
      <node id="1" lat="-1" lon="-1"/><node id="2" lat="-1" lon="1"/>
      <node id="3" lat="1" lon="1"/><node id="4" lat="1" lon="-1"/>
      <node id="5" lat="-0.1" lon="-0.1"/><node id="6" lat="0.1" lon="0.1"/>
      <node id="7" lat="-0.1" lon="0.1"/><node id="8" lat="40" lon="116"/>
      <node id="9007199254740993" lat="0" lon="0"><tag k="name:fr" v="Café &amp; thé"/></node>
    </osm>]]
    write(path,xml)
    local revision,size=1,#xml
    local restore=T.stubModules{
        util={makePath=function() end},datastorage={getDataDir=function() return dir end},
        ['libs/libkoreader-lfs']={attributes=function() return {size=size,modification=revision,change=revision} end},
        ['document/documentregistry']={closeDocument=function() return 0 end},
    }
    assert(not Source.ready(path));assert(not pcall(Source.open,path))
    local document=require('offlinemap/document'):new{file=path}
    eq(document:getProps().title,'small.osm');eq(document:getCoverPageImage(),nil);document:close();document:close()
    assert(not Source.ready(path)) -- browsing files must not start importing
    Source.prepare(path);assert(Source.ready(path))
    local filename=dir..'/cache/offlinemap/'..require('ffi/sha2').md5(path)..'.osm.sqlite3'
    local old=require('lua-ljsqlite3/init').open(filename)
    old:exec("UPDATE metadata SET value='1:' || substr(value,3) WHERE key='signature'");old:close()
    assert(not Source.ready(path)) -- old caches lack road/place classes and must be rebuilt
    Source.prepare(path)
    local map=Source.open(path)
    eq(Source.contains(map,0,0),true); eq(Source.contains(map,170,70),false)
    near(map.start.x/2^map.start.z,0.5);near(map.start.y/2^map.start.z,0.5)
    eq(tonumber(map.db:rowexec('SELECT count(*) FROM features')),3);eq(map.skipped,2)
    eq(map.db:rowexec("SELECT class FROM features WHERE layer='transportation'"),'path')
    assert(not pcall(map.db.exec,map.db,'DELETE FROM features'))
    eq(map:getTile(1,0,-1),nil);eq(map:getTile(1,-1,0).x,1)
    local svg=map:toSVG(map:getTile(0,0,0),256,'zh')
    assert(svg:find('fill-rule="evenodd"',1,true));eq(select(2,svg:gsub('Z','')),2) -- water rings; POI dots wait until z14
    -- A spanning feature must be found via its ancestor cell in all four quadrants.
    for x=127,128 do for y=127,128 do assert(map:toSVG(map:getTile(8,x,y),256,'zh')) end end
    -- The descriptor path must reach the shared renderer, including budget errors.
    local Renderer=require('offlinemap/render/renderer')
    local render_restore=T.stubModules{['ffi/util']={}}
    local BB=require('ffi/blitbuffer');render_restore()
    local renderer=setmetatable({vector=true,BB=BB,RenderImage={
        renderImageData=function(_,data) assert(data:find('<svg',1,true));return BB.new(256,256,BB.TYPE_BB8) end,
        scaleBlitBuffer=function(_,image) return image end,
    }}, {__index=Renderer})
    local rendered=assert(renderer:render(map:getTile(1,0,0),256,1));rendered:free()
    render_restore=T.stubModules{['offlinemap/settings']={get=function() return 1 end}}
    local image,err=renderer:render(map:getTile(0,0,0),256,0)
    eq(image,nil);assert(err:find('limit',1,true));render_restore()
    local places={};map:eachPlace(function(p) places[p.text]=p end)
    eq(places.Lake.names.zh,'测试湖泊');near(places.Lake.lon,0);near(places.Lake.lat,0)
    assert(places['Café & thé']);map:close()
    local found=require('offlinemap/search/query').find(path,'测试湖','zh',string.lower,{lon=0,lat=0})
    eq(#found.items,1);eq(found.items[1].text,'测试湖泊')
    local build=Import.build
    Import.build=function() error('unexpected rebuild') end
    Source.prepare(path);Import.build=build
    -- Failed replacement and size/complexity limits never make a partial cache current.
    revision=2;write(path,'<osm version="0.6">')
    assert(not pcall(Source.prepare,path));assert(not Source.ready(path))
    revision=1;assert(Source.ready(path))
    revision=2;write(path,xml)
    for _,limit in ipairs({'max_object_refs','max_tags','max_bytes'}) do
        local previous=Import[limit];Import[limit]=1
        assert(not pcall(Source.prepare,path),limit);Import[limit]=previous
    end
    local Settings=require('offlinemap/settings')
    for key,message in pairs({osm_objects='OSM exceeds the object limit (1).',osm_refs='OSM exceeds the reference limit (1).'}) do
        local reset=T.stubModules{['offlinemap/settings']={get=function(name)
            return name==key and 1 or Settings.get(name)
        end}}
        local ok,err=pcall(Source.prepare,path)
        assert(not ok);eq(err,message);reset()
        assert(not Source.ready(path))
    end
    Source.prepare(path);assert(Source.ready(path))
    local reset=T.stubModules{['offlinemap/settings']={get=function() error('cached maps do not read import limits') end}}
    Source.prepare(path);map=Source.open(path);map:close();reset()
    restore()
end)


test('OSM PBF raw/zlib blocks preserve 64-bit references and share rendering, search and cache limits',function()
    local restore=T.stubModules{
        util={makePath=function() end},datastorage={getDataDir=function() return dir end},
        ['libs/libkoreader-lfs']={attributes=function() return {size=1000,modification=1,change=1} end},
    }
    local Settings=require('offlinemap/settings')
    for key,message in pairs({osm_objects='OSM exceeds the object limit (1).',osm_refs='OSM exceeds the reference limit (1).'}) do
        local reset=T.stubModules{['offlinemap/settings']={get=function(name) return name==key and 1 or Settings.get(name) end}}
        local ok,err=pcall(Source.prepare,dir..'/raw.pbf');assert(not ok);eq(err,message)
        assert(not Source.ready(dir..'/raw.pbf'));reset()
    end
    local previous
    for _,name in ipairs({'raw.pbf','compressed.osm.pbf'}) do
        local path=dir..'/'..name
        Source.prepare(path);assert(Source.ready(path))
        local map=Source.open(path)
        eq(tonumber(map.db:rowexec('SELECT count(*) FROM features')),3);eq(map.skipped,0)
        eq(map.format,'osm.pbf');assert(require('offlinemap/render/renderer').supports(map:info()))
        local svg=map:toSVG(map:getTile(0,0,0),256,'zh')
        if previous then eq(svg,previous) end;previous=svg
        local points={};map:eachPlace(function(p) points[p.text]=p end)
        near(points.Tower.lat,0.000998);near(points.Tower.lon,-0.000997)
        near(points.Lake.lon,0.000003);eq(points.Lake.names.zh,'测试湖泊')
        near(points.Corner.lat,-1.000002);near(points.Corner.lon,-0.999997)
        map:close()
        local found=require('offlinemap/search/query').find(path,'测试湖','zh',string.lower,{lon=0,lat=0})
        eq(#found.items,1);eq(found.items[1].text,'测试湖泊')
    end
    Source.prepare(dir..'/tagless.pbf')
    local tagless=Source.open(dir..'/tagless.pbf')
    eq(tonumber(tagless.db:rowexec('SELECT count(*) FROM features')),0);tagless:close()
    for _,name in ipairs({'feature','truncated','no-header','strings','array','varint','header-size','compression','inflate-size','zlib','dense-tags','string-id','deleted','delta-overflow'}) do
        local path=dir..'/bad-'..name..'.pbf'
        assert(not pcall(Source.prepare,path),name);assert(not Source.ready(path))
    end
    restore()
end)
