local base = assert(arg[2], "Pass the KOReader base source directory")
package.path = "./?.lua;" .. base .. "/?.lua;" .. base .. "/thirdparty/?.lua;" .. package.path
for i = 3, #arg do assert(loadfile(arg[i])) end -- parse every shipped Lua file
-- Host-only boundaries and the small assertion helpers shared by the suites.
local T = {dir=assert(arg[1], "Pass the fixture directory"), total=0}
require("ffi").loadlib = function(name)
    return require("ffi").load(assert(({sqlite3="libsqlite3.so.0", z="libz.so.1"})[name]))
end
-- No native RapidJSON on the host; accept only our exact fixture/demo metadata.
package.preload.rapidjson = function()
    return {decode=function(data)
        if data == '{"name":"OfflineMap synthetic test grid","attribution":"Synthetic test grid; no geographic map data."}' then
            return {name="OfflineMap synthetic test grid", attribution="Synthetic test grid; no geographic map data."}
        end
        assert(data == '{"name":"Test map","attribution":"Test source"}')
        return {name="Test map", attribution="Test source"}
    end}
end
function T.test(name, fn)
    fn()
    T.total = T.total + 1
    print("ok " .. T.total .. " - " .. name)
end
function T.eq(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
function T.near(a, b) assert(math.abs(a - b) < 1e-6) end
function T.readFixture(name)
    local f = assert(io.open(T.dir .. "/" .. name, "rb"))
    local data = f:read("*a"); f:close(); return data
end
function T.stubModules(stubs)
    local original = {}
    for name, stub in pairs(stubs) do
        original[name] = package.loaded[name]
        package.loaded[name] = stub
    end
    return function()
        for name in pairs(stubs) do package.loaded[name] = original[name] end
    end
end
for _, suite in ipairs({"sources", "osm", "core", "raster", "search", "integration"}) do
    assert(loadfile("tests/test_" .. suite .. ".lua"))(T)
end
print(string.format("Passed %d test groups; all plugin Lua files parse", T.total))
