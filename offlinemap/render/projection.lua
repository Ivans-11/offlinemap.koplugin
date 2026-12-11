-- Source CRS transforms. Arguments/results are x/easting, y/northing;
-- geographic coordinates always use longitude, latitude (GeoPackage tile order).
local _ = require("offlinemap/i18n")
local Geo = require("offlinemap/geo")
local Projection = { world = 2 * math.pi * 6378137 }
local rad, deg = math.pi / 180, 180 / math.pi
local function utm(zone, south)
    local a, e2, k = 6378137, 0.0066943799901413165, 0.9996
    local ep2, lon0 = e2 / (1-e2), (zone*6-183)*rad
    local function meridian(p)
        return a*((1-e2/4-3*e2^2/64-5*e2^3/256)*p
            -(3*e2/8+3*e2^2/32+45*e2^3/1024)*math.sin(2*p)
            +(15*e2^2/256+45*e2^3/1024)*math.sin(4*p)-35*e2^3/3072*math.sin(6*p))
    end
    return {
        forward = function(lon, lat)
            local p, dl = lat*rad, ((lon*rad-lon0+math.pi) % (2*math.pi))-math.pi
            -- The truncated Transverse Mercator series is local to a UTM zone.
            -- Include a margin for edge tiles, but never wrap the far side of Earth into it.
            if math.abs(dl) > 6*rad or lat < -80.5 or lat > 84.5 then return nil end
            local s, c, t = math.sin(p), math.cos(p), math.tan(p)^2
            local n, cc, aa = a/math.sqrt(1-e2*s*s), ep2*c*c, dl*c
            local x = 500000+k*n*(aa+(1-t+cc)*aa^3/6+(5-18*t+t*t+72*cc-58*ep2)*aa^5/120)
            local y = k*(meridian(p)+n*math.tan(p)*(aa^2/2+(5-t+9*cc+4*cc^2)*aa^4/24
                +(61-58*t+t*t+600*cc-330*ep2)*aa^6/720))
            return x, y+(south and 10000000 or 0)
        end,
        inverse = function(x, y)
            y = y-(south and 10000000 or 0)
            local mu = y/k/(a*(1-e2/4-3*e2^2/64-5*e2^3/256))
            local e1 = (1-math.sqrt(1-e2))/(1+math.sqrt(1-e2))
            local p = mu+(3*e1/2-27*e1^3/32)*math.sin(2*mu)
                +(21*e1^2/16-55*e1^4/32)*math.sin(4*mu)
                +151*e1^3/96*math.sin(6*mu)+1097*e1^4/512*math.sin(8*mu)
            local s, c, tan = math.sin(p), math.cos(p), math.tan(p)
            local n, r = a/math.sqrt(1-e2*s*s), a*(1-e2)/(1-e2*s*s)^1.5
            local t, cc, d = tan*tan, ep2*c*c, (x-500000)/(n*k)
            local lat = p-n*tan/r*(d*d/2-(5+3*t+10*cc-4*cc*cc-9*ep2)*d^4/24
                +(61+90*t+298*cc+45*t*t-252*ep2-3*cc*cc)*d^6/720)
            local lon = lon0+(d-(1+2*t+cc)*d^3/6+(5-2*cc+28*t-3*cc*cc+8*ep2+24*t*t)*d^5/120)/c
            return lon*deg, lat*deg
        end,
    }
end
function Projection.get(organization, code)
    code = tonumber(code)
    if type(organization) == "string" and organization:upper() == "EPSG" then
        if code == 3857 then
            return {code=code, separable=true,
                forward=function(lon, lat)
                    if math.abs(lat) >= 90 then return nil end
                    return lon*Projection.world/360, math.log(math.tan(math.pi/4+lat*rad/2))*6378137
                end,
                inverse=function(x,y) return x/Projection.world*360, (2*math.atan(math.exp(y/6378137))-math.pi/2)*deg end}
        elseif code == 4326 then
            return {code=code, separable=true,
                forward=function(lon,lat) return lon,lat end, inverse=function(x,y) return x,y end}
        elseif code and code == math.floor(code) and ((code >= 32601 and code <= 32660) or (code >= 32701 and code <= 32760)) then
            local result = utm(code % 100, code >= 32700)
            result.code = code
            return result
        end
    end
    error(_.format("Unsupported coordinate system: %s:%s.", tostring(organization), tostring(code)), 0)
end
-- Estimate a native pixel's footprint in the common Mercator view at this location.
function Projection.zoom(crs, x, y, px, py)
    local lon, lat = crs.inverse(x, y)
    assert(Geo.finite(lon) and Geo.finite(lat) and math.abs(lat) < 90, _("Invalid map coordinates."))
    local gx, gy = Geo.project(lon,lat,0)
    local lx, ly = crs.inverse(x+px,y)
    local xx, xy = Geo.project(lx,ly,0)
    lx, ly = crs.inverse(x,y+py)
    local yx, yy = Geo.project(lx,ly,0)
    local footprint = math.max(math.sqrt((xx-gx)^2+(xy-gy)^2), math.sqrt((yx-gx)^2+(yy-gy)^2))
    assert(Geo.finite(footprint) and footprint > 0, _("Invalid map coordinates."))
    return Geo.clamp(math.floor(math.log(1/(256*footprint))/math.log(2)+0.5),0,22), lon, lat
end
return Projection
