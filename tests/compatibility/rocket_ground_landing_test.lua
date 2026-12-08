local surface, orbit = {height=45}, {height=800}
local globals = {CurrentMap=orbit, IsValid=function(obj) return obj.valid == true end}
SuperBigMap = {Config={FIX_ROCKET_LANDING_Z=true}, SectorGrid={IsModMap=function(map) return map == surface end},
	Engine={Global=function(k) return globals[k] end, SafeCall=function(fn, ...) return fn(...) end}}
dofile("Code/sbm_rocket_rules.lua")
local rules = SuperBigMap.RocketRules
local function point(x, y, z)
	return {x=x, y=y, z=function() return z end,
		SetTerrainZ=function(_, map) return point(x, y, map.height) end}
end
local function object(map, x)
	return {valid=true, pos=point(x, 7, 12), writes=0, GetMap=function() return map end,
		GetPos=function(self) return self.pos end,
		SetPos=function(self, pos) self.pos=pos; self.writes=self.writes+1 end}
end
local site, inbound = object(surface, 9), object(orbit, 5)
inbound.landing_site = site
rules.OnRocketLandAttempt(inbound)
assert(site.pos.z() == 45 and site.pos.x == 9 and site.pos.y == 7 and inbound.writes == 0)
local landed = object(surface, 5)
landed.landing_site = site
site.landing_pad = {valid=true}
rules.OnRocketLandAttempt(landed)
rules.OnRocketLanded(landed)
assert(site.writes == 1 and landed.writes == 0, "pad landings keep their native height")
site.landing_pad = nil
rules.OnRocketLanded(landed)
rules.OnRocketLanded(landed)
assert(landed.writes == 1 and landed.pos.z() == 45, "repeated landed events should not reposition the rocket")
local airborne = object(surface, 15)
airborne.IsRocketLanded = function() return false end
function surface:MapForEach(_, class, visit)
	visit(landed) -- a rocket may match both base classes
	if class == "UniversalRocketBase" then visit(airborne) end
end
surface.height = 73
rules.ResnapRocketsOnMap(surface)
assert(landed.writes == 2 and landed.pos.z() == 73 and site.writes == 2 and site.pos.z() == 73)
assert(airborne.writes == 0)
local vanilla = object(orbit, 9)
vanilla.landing_site = object(orbit, 11)
rules.OnRocketLandAttempt(vanilla)
rules.OnRocketLanded(vanilla)
assert(vanilla.writes == 0 and vanilla.landing_site.writes == 0)
SuperBigMap.Config.FIX_ROCKET_LANDING_Z = false
surface.height = 99
rules.OnRocketLandAttempt(landed)
rules.OnRocketLanded(landed)
rules.ResnapRocketsOnMap(surface)
assert(landed.writes == 2 and site.writes == 2)
print("rocket ground landing, post-stretch resnap and pad/airborne exclusions passed")
