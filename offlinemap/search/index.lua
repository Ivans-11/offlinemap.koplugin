local _ = require("offlinemap/i18n")
local Source = require("offlinemap/map_source")
local SQ3 = require("lua-ljsqlite3/init")
local Index = {}
Index.__index = Index

local function signature(path)
    local attr = assert(require("libs/libkoreader-lfs").attributes(path))
    return table.concat({ 2, attr.size, attr.modification, attr.change }, ":")
end

local function build(db, path, stamp, lowercase, map_id)
    db:exec([[PRAGMA journal_mode=MEMORY; PRAGMA cache_size=-1024;
        BEGIN;
        CREATE TABLE metadata (signature TEXT, skipped INTEGER);
        CREATE TABLE places (id INTEGER PRIMARY KEY, name TEXT, lon REAL, lat REAL, z INTEGER);
        CREATE INDEX place_location ON places(name, lon);
        CREATE TABLE aliases (id INTEGER PRIMARY KEY, place_id INTEGER, lang TEXT, text TEXT, norm TEXT,
            UNIQUE(place_id, lang, text));
        CREATE VIRTUAL TABLE names USING fts5(norm, content='aliases', content_rowid='id',
            tokenize='trigram case_sensitive 1');]])
    local map = Source.open(path,map_id)
    local skipped = 0
    local ok, err = pcall(function()
        assert(Source.searchable(map), _("This map has no searchable place names."))
        local existing = db:prepare([[SELECT id FROM places WHERE name=? AND lon BETWEEN ? AND ?
            AND lat BETWEEN ? AND ? ORDER BY id LIMIT 1]])
        local place = db:prepare("INSERT INTO places(id,name,lon,lat,z) VALUES(?,?,?,?,?)")
        local alias = db:prepare("INSERT OR IGNORE INTO aliases(place_id,lang,text,norm) VALUES(?,?,?,?)")
        local next_id = 0
        skipped = Source.eachPlace(map,function(point)
            local lon,lat,z = point.lon,point.lat,point.z
            local tolerance = point.tolerance
            local row = existing:reset():bind(point.text, lon-tolerance, lon+tolerance,
                lat-tolerance, lat+tolerance):step()
            local id = row and tonumber(row[1])
            existing:reset()
            if not id then
                next_id = next_id + 1
                id = next_id
                place:reset():bind(id, point.text, lon, lat, z):step()
            end
            for lang, text in pairs(point.names) do
                alias:reset():bind(id, lang, text, lowercase(text)):step()
            end
        end)
        existing:close(); place:close(); alias:close()
        assert(signature(path) == stamp, _("Map changed during search. Please try again."))
        db:exec("INSERT INTO names(names) VALUES('rebuild')")
        local meta = db:prepare("INSERT INTO metadata VALUES(?,?)")
        meta:bind(stamp, skipped):step(); meta:close()
        db:exec("COMMIT")
    end)
    map:close()
    if not ok then error(err, 0) end
    return skipped
end

function Index.open(path, lowercase, map_id, cached_only)
    local directory = require("datastorage"):getDataDir() .. "/cache/offlinemap"
    if not cached_only then require("util").makePath(directory) end
    local filename = directory .. "/" .. require("ffi/sha2").md5(map_id == nil and path or path .. "\0" .. tostring(map_id)) .. ".sqlite3"
    local stamp = signature(path)
    local db, skipped
    local ready = pcall(function()
        db = SQ3.open(filename, "ro")
        local saved
        saved, skipped = db:rowexec("SELECT signature,skipped FROM metadata")
        assert(saved == stamp)
    end)
    if not ready then
        if db then db:close(); db = nil end
        if cached_only then return nil end
        -- A cancelled build only leaves this disposable file, never a partial index.
        local temporary = filename .. ".part"
        os.remove(temporary)
        local ok, err = pcall(function()
            db = SQ3.open(temporary)
            skipped = build(db, path, stamp, lowercase, map_id)
            db:close(); db = nil
            assert(os.rename(temporary, filename))
            db = SQ3.open(filename, "ro")
        end)
        if not ok then
            if db then db:close() end
            os.remove(temporary)
            error(err, 0)
        end
    end
    db:exec("PRAGMA cache_size=-1024")
    return setmetatable({ db = db, skipped = tonumber(skipped), reused = ready }, Index)
end

function Index.ready(path, map_id)
    local ok, index = pcall(Index.open, path, nil, map_id, true)
    if ok and index then index:close(); return true end
    return false
end

function Index:find(query, language, lon, lat)
    -- Great-circle proximity from a unit-sphere dot product (larger is nearer).
    -- KOReader's SQLite has native math functions, so no Lua callbacks are needed.
    local radians = math.pi / 180
    local _, characters = query:gsub("[^\128-\191]", "")
    -- FTS5 trigrams cannot accelerate one- or two-character substring searches.
    local indexed = characters >= 3
    local sql = [[WITH matches AS (
        SELECT a.place_id, min(CASE WHEN a.norm=?1 THEN 0 WHEN instr(a.norm,?1)=1 THEN 1 ELSE 2 END) AS score
        FROM aliases a ]] .. (indexed and "JOIN names ON names.rowid=a.id WHERE names MATCH ?3 AND " or "WHERE ") .. [[
        instr(a.norm,?1)>0 GROUP BY a.place_id)
        SELECT p.id, p.lon, p.lat, p.z, score,
            (SELECT text FROM aliases WHERE place_id=p.id ORDER BY
                CASE WHEN lang=?2 THEN 0 WHEN lang='' THEN 1 WHEN lang='en' THEN 2 ELSE 3 END, lang, text LIMIT 1)
        FROM matches JOIN places p ON p.id=matches.place_id
        ORDER BY score, (sin(radians(p.lat))*?5 + cos(radians(p.lat))*?6*cos(radians(p.lon-?4))) DESC,
            p.name, p.id LIMIT 51]]
    local stmt = self.db:prepare(sql)
    stmt:bind(query, language, '"' .. query:gsub('"', '""') .. '"', lon, math.sin(lat*radians), math.cos(lat*radians))
    local items = {}
    for row in stmt:rows() do
        items[#items + 1] = { text = row[6], lon = tonumber(row[2]), lat = tonumber(row[3]), z = tonumber(row[4]) }
    end
    stmt:close()
    local limited = #items > 50
    items[51] = nil
    return { items = items, skipped = self.skipped, limited = limited }
end

function Index:close() self.db:close() end
return Index
