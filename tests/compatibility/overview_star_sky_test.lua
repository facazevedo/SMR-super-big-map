-- Stars and the Milky Way around the map in the overview of an expanded surface (owner request
-- 2026-11-06, after the Invisible Terrain mod's asteroid belt). The overview camera looks down past
-- the map's edge at the sky below the horizon, which the physically based sky draws as the dark
-- simulated planet. The asteroid lightmodel shows space there because its camera is far above a
-- small planet (planet scale 10, radius 100 km). In the settled overview the module sets those two
-- values and at least vanilla's night star / Milky Way strength (3 / 7), re-sets them after a
-- lightmodel blend, and hands every value back on leaving the overview, the map, or the mod.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function point(z) return { z = function() return z end } end

-- TheMartian_Noon and TheMartian/ColdWave night values as read from the game (2026-11-06).
local NOON = { atmosphere_planet_scale = 12000, atmosphere_planet_radius = 338950000, stars_intensity = 0.0, mw_intensity = 0.0 }
local NIGHT = { atmosphere_planet_scale = 12000, atmosphere_planet_radius = 338950000, stars_intensity = 3.0, mw_intensity = 7.0 }
local BRIGHT = { atmosphere_planet_scale = 22000, atmosphere_planet_radius = 338950000, stars_intensity = 10.0, mw_intensity = 1.0 }

local function load_module(opts)
	opts = opts or {}
	local world = { eye_z = 1040000, sea = 1020, sets = {}, threads = {}, overview = false,
		params = { AtmospherePlanetScale = 12000, AtmospherePlanetRadius = 3389500, StarsIntensity = 0.0, MilkyWayIntensity = 0.0 } }
	local surface = { CurrentLightmodel = { opts.lightmodel or NOON } }
	world.surface = surface
	local globals = {
		hr = {},
		const = { Scale = { m = 100 } },
		camera = { GetEye = function() return point(world.eye_z) end },
		IsOverviewMode = function() return world.overview end,
		GetSceneParam = function(view, name)
			assert(view == 1)
			if name == "AtmosphereSeaLevel" then return world.sea end
			return world.params[name]
		end,
		SetSceneParam = function(view, name, value, time)
			assert(view == 1 and time == 0)
			world.sets[#world.sets + 1] = { name = name, value = value }
			world.params[name] = value
		end,
		MulDivRound = function(a, b, c) return (a * b + c // 2) // c end,
		CreateRealTimeThread = function(fn)
			local co = coroutine.create(fn)
			world.threads[#world.threads + 1] = co
			return co
		end,
		WaitNextFrame = function() coroutine.yield() end,
		DeleteThread = function() end,
		CurrentMap = surface,
	}
	world.globals = globals
	local SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end },
		Config = { SURFACE_SKY_CLAMP = opts.sky, ZOOM_FAR_TERRAIN = false, OVERVIEW_STAR_SKY = opts.space,
			OVERVIEW_FAR_Z = 12000000 },
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_overview_render.lua", "t", env))()
	return SuperBigMap.OverviewRender, world
end

local function step(world)
	local co = world.threads[#world.threads]
	assert(coroutine.resume(co))
	return coroutine.status(co)
end
local function sets_of(world, name)
	local n = 0
	for _, s in ipairs(world.sets) do if s.name == name then n = n + 1 end end
	return n
end

-- 1. The pure rule: the asteroid lightmodel's planet, at least vanilla's night stars.
local R, W = load_module()
check(R.SPACE_SKY_PLANET_SCALE == 10 and R.SPACE_SKY_PLANET_RADIUS_M == 100000, "the asteroid lightmodel's planet (scale 10, 100 km)")
check(R.SPACE_SKY_MIN_STARS == 3.0 and R.SPACE_SKY_MIN_MILKY_WAY == 7.0, "vanilla's night stars and Milky Way")
local p = R.SpaceSkyParams(NOON, 100)
check(#p == 4, "four parameters")
local by = {}
for _, e in ipairs(p) do by[e[1]] = e end
check(by.AtmospherePlanetScale[2] == 12000 and by.AtmospherePlanetScale[3] == 10, "scale: lightmodel 12000, overview 10")
check(by.AtmospherePlanetRadius[2] == 3389500 and by.AtmospherePlanetRadius[3] == 100000, "radius: game units to metres")
check(by.StarsIntensity[2] == 0.0 and by.StarsIntensity[3] == 3.0, "noon stars raised to 3")
check(by.MilkyWayIntensity[2] == 0.0 and by.MilkyWayIntensity[3] == 7.0, "noon Milky Way raised to 7")
local b = {}
for _, e in ipairs(R.SpaceSkyParams(BRIGHT, 100)) do b[e[1]] = e end
check(b.StarsIntensity[3] == 10.0 and b.MilkyWayIntensity[3] == 7.0, "a brighter lightmodel value is kept")
check(R.SpaceSkyParams({ stars_intensity = 1 }, 100) == nil and R.SpaceSkyParams(nil, 100) == nil, "no atmosphere: nothing")
local props = { GetProperty = function(_, id) return NIGHT[id] end }
check(#R.SpaceSkyParams(props, 100) == 4, "a preset read through GetProperty")

-- 2. Settled overview only.
check(R.InSettledOverview() == false, "not in the overview")
W.overview = true
W.globals.CameraTransitionThread = {}
check(R.InSettledOverview() == false, "the camera is still moving into the overview")
W.globals.CameraTransitionThread = nil
check(R.InSettledOverview() == true, "settled overview")
W.overview = false

-- 3. The frame thread: space in the overview, the zoom-out sky elsewhere.
check(R.ApplySkyForMap(W.surface, "Surface", true) == true, "the thread starts on an expanded surface")
step(W)
check(W.params.AtmospherePlanetScale > 12000 and W.params.StarsIntensity == 0.0, "zoomed out, no overview: the zoom-out sky")
W.overview = true
step(W)
check(W.params.AtmospherePlanetScale == 10 and W.params.AtmospherePlanetRadius == 100000, "overview: camera in space")
check(W.params.StarsIntensity == 3.0 and W.params.MilkyWayIntensity == 7.0, "overview: stars and Milky Way")
check(R.SkyStatus().space == true, "status reports the space sky")
local n = #W.sets
step(W)
check(#W.sets == n, "nothing re-set while the values hold")
W.params.AtmospherePlanetScale, W.params.StarsIntensity = 12000, 0.0 -- a lightmodel blend (next hour)
step(W)
check(W.params.AtmospherePlanetScale == 10 and W.params.StarsIntensity == 3.0, "re-set after a lightmodel blend")
check(#W.sets == n + 2, "only the two moved values")
W.eye_z = 1020 + 3 * 50000
step(W)
check(W.params.AtmospherePlanetScale == 10, "the zoom-out sky does not run in the overview")
-- Camera moving out of the overview: the lightmodel's values, then the zoom-out sky.
W.globals.CameraTransitionThread = {}
step(W)
check(W.params.AtmospherePlanetRadius == 3389500 and W.params.StarsIntensity == 0.0 and W.params.MilkyWayIntensity == 0.0,
	"leaving: radius, stars and Milky Way back to the lightmodel's")
check(W.params.AtmospherePlanetScale == 36000, "leaving high up: the zoom-out sky's scale again")
check(R.SkyStatus().space == false, "status: no space sky")
W.globals.CameraTransitionThread, W.overview = nil, false
W.eye_z = 30000
step(W)
check(W.params.AtmospherePlanetScale == 12000, "low again: the lightmodel's scale")

-- 4. Night: vanilla's own values stay, the planet still goes.
do
	local R2, W2 = load_module({ lightmodel = NIGHT })
	W2.params.StarsIntensity, W2.params.MilkyWayIntensity = 3.0, 7.0
	R2.ApplySkyForMap(W2.surface, "Surface", true)
	W2.overview = true
	step(W2)
	check(sets_of(W2, "StarsIntensity") == 0 and sets_of(W2, "MilkyWayIntensity") == 0, "night: stars already at night strength")
	check(W2.params.AtmospherePlanetScale == 10 and W2.params.AtmospherePlanetRadius == 100000, "night: camera in space")
	-- Leaving the map: a value the next map's lightmodel already set is left alone.
	W2.params.AtmospherePlanetRadius = 777
	W2.globals.CurrentMap = { CurrentLightmodel = { NOON } }
	check(step(W2) == "dead", "another map: the thread ends")
	check(W2.params.AtmospherePlanetRadius == 777, "the next map's own value is left alone")
	check(W2.params.AtmospherePlanetScale == 12000, "the value still held is handed back")
end

-- 5. Other maps and switches.
do
	local R3, W3 = load_module()
	W3.overview = true
	check(R3.ApplySkyForMap(W3.surface, "Underground", true) == false and #W3.threads == 0, "underground: never")
	check(R3.ApplySkyForMap(W3.surface, "Surface", false) == false and #W3.threads == 0, "vanilla-size map: never")
	check(#W3.sets == 0, "no parameter set on those maps")
	local R4, W4 = load_module({ space = false })
	R4.ApplySkyForMap(W4.surface, "Surface", true)
	W4.overview = true
	step(W4)
	check(W4.params.AtmospherePlanetScale ~= 10 and W4.params.StarsIntensity == 0.0, "configuration off: the overview sky is untouched")
	local R5, W5 = load_module({ sky = false })
	R5.ApplySkyForMap(W5.surface, "Surface", true)
	W5.overview = true
	step(W5)
	check(W5.params.AtmospherePlanetScale == 10, "the star sky does not need the zoom-out sky switch")
	R5.RestoreVanillaBehavior()
	check(W5.params.AtmospherePlanetScale == 12000 and W5.params.AtmospherePlanetRadius == 3389500
		and W5.params.StarsIntensity == 0.0 and W5.params.MilkyWayIntensity == 0.0, "vanilla restore hands every value back")
end

-- 6. Wiring.
local config = read("Code/sbm_config.lua")
check(config:find("config.OverviewStarSky = true", 1, true) and config:find("C.OVERVIEW_STAR_SKY = as_bool(config.OverviewStarSky)", 1, true),
	"config key, on by default")
local src = read("Code/sbm_overview_render.lua"):gsub("\r\n", "\n")
check(src:find("\tOverviewRender.RestoreSpaceSky(Global(\"CurrentMap\"))\n", 1, true), "stopping the thread restores the sky")

print("overview star sky: " .. checks .. " checks passed")
