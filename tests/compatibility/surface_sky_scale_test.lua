-- Sky at the expanded zoom-out: above 500 m over the atmosphere base the game's physically based
-- sky is drawn from above its simulated atmosphere and turns black. On an expanded surface the
-- module scales AtmospherePlanetScale with the camera height above 500 m and hands the lightmodel's
-- own value back below it, on every other map, on vanilla restore and on unload.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function point(z) return { z = function() return z end } end

local function load_module(opts)
	opts = opts or {}
	local world = { eye_z = 30000, sea = 1008, sets = {}, threads = {}, deleted = {}, params = { AtmospherePlanetScale = 12000 } }
	local lightmodel = { atmosphere_planet_scale = 12000 }
	local surface = { CurrentLightmodel = { lightmodel } }
	world.surface, world.lightmodel = surface, lightmodel
	local globals = {
		hr = {},
		const = { Scale = { m = 100 } },
		camera = { GetEye = function() return point(world.eye_z) end },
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
		DeleteThread = function(t) world.deleted[#world.deleted + 1] = t end,
		CurrentMap = surface,
	}
	world.globals = globals
	local SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end },
		Config = { SURFACE_SKY_CLAMP = opts.enabled, ZOOM_FAR_TERRAIN = opts.view, OVERVIEW_STAR_SKY = opts.space,
			OVERVIEW_FAR_Z = 12000000 },
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_overview_render.lua", "t", env))()
	return SuperBigMap.OverviewRender, world
end

local function step(world, co)
	co = co or world.threads[#world.threads]
	assert(coroutine.resume(co))
	return coroutine.status(co)
end
local function last_set(world) return world.sets[#world.sets] end

local R, W = load_module()
local H = 500 * 100 -- the clamp height in game units

-- 1. The pure rule: untouched at or below 500 m, proportional above, nothing on bad input.
check(R.SKY_MAX_EYE_HEIGHT_M == 500, "clamp height is 500 m")
check(R.SkyScaleFor(1008 + H, 1008, 12000, H) == nil, "exactly 500 m keeps the lightmodel's scale")
check(R.SkyScaleFor(1008 + 100, 1008, 12000, H) == nil, "vanilla heights keep the lightmodel's scale")
check(R.SkyScaleFor(1008 - 500, 1008, 12000, H) == nil, "below the base keeps the lightmodel's scale")
check(R.SkyScaleFor(1008 + 2 * H, 1008, 12000, H) == 24000, "twice the height doubles the scale")
check(R.SkyScaleFor(120212, 1008, 12000, H) == 28609, "measured 1192 m case")
for _, bad in ipairs({ { nil, 1008, 12000, H }, { 1, nil, 12000, H }, { 1, 1, nil, H }, { 1, 1, 0, H }, { 1, 1, 12000, 0 } }) do
	check(R.SkyScaleFor(bad[1], bad[2], bad[3], bad[4]) == nil, "bad input must not set a scale")
end
-- The simulated camera altitude (height / scale) never exceeds the one at 500 m, up to the
-- integer scale's rounding (one scale unit).
for _, h in ipairs({ 1, H, H + 1, 3 * H, 108 * H }) do
	local scale = R.SkyScaleFor(1008 + h, 1008, 12000, H) or 12000
	check(h / (scale + 1) <= H / 12000, "simulated altitude capped at " .. h)
end

-- 2. Expanded surface: a per-frame thread; low camera sets nothing, a high one scales from the
-- lightmodel's value (never compounding its own), back low restores the value exactly once.
check(R.ApplySkyForMap(W.surface, "Surface", true) == true and #W.threads == 1, "expanded surface starts the sky thread")
check(R.ApplySkyForMap(W.surface, "Surface", true) == true and #W.threads == 1, "re-applying the same map keeps one thread")
W.eye_z = 1008 + 100 * 100
check(step(W) == "suspended" and #W.sets == 0, "vanilla-range camera: nothing set")
W.eye_z = 1008 + 2 * H
step(W)
check(#W.sets == 1 and last_set(W).name == "AtmospherePlanetScale" and last_set(W).value == 24000, "high camera scales")
step(W)
check(#W.sets == 1, "an unchanged camera sets nothing more")
W.eye_z = 1008 + 4 * H
step(W)
check(last_set(W).value == 48000, "scale comes from the lightmodel (12000), not the value set before")
-- A lightmodel change blends the live value back towards its own (here frozen mid-blend while
-- paused, as measured live: 22000); the next frame sets the camera's scale again.
W.params.AtmospherePlanetScale = 22000
step(W)
check(last_set(W).value == 48000 and W.params.AtmospherePlanetScale == 48000, "an outside write is corrected next frame")
local writes = #W.sets
W.globals.ChangingMap = true
W.eye_z = 1008 + 8 * H
step(W)
check(last_set(W).value == 48000, "nothing is set while a map change is in progress")
W.globals.ChangingMap = nil
W.lightmodel.atmosphere_planet_scale = 10000
step(W)
check(last_set(W).value == 80000, "a new lightmodel's scale is followed")
W.eye_z = 1008 + 10
step(W)
check(last_set(W).value == 10000 and #W.sets == writes + 2, "back in vanilla's range: the lightmodel's value once")
step(W)
check(#W.sets == writes + 2, "then nothing")
check(R.SkyStatus().active == true and R.SkyStatus().scaled == false, "status reports the running thread")

-- 3. Leaving the map: the thread ends and hands the value back.
W.eye_z = 1008 + 3 * H
step(W)
local underground = { CurrentLightmodel = { { atmosphere_planet_scale = 12000 } } }
W.globals.CurrentMap = underground
check(step(W) == "dead", "the thread ends when the map is no longer current")
check(last_set(W).value == 12000 and R.SkyStatus().active == false, "and restores the new map's lightmodel value")

-- 4. Every other map stops it and restores; vanilla restore, unload and configuration likewise.
W.globals.CurrentMap = W.surface
W.lightmodel.atmosphere_planet_scale = 12000
for _, case in ipairs({ { W.surface, "Surface", false, "vanilla surface" }, { underground, "Underground", true, "expanded underground" },
		{ nil, nil, false, "no map" } }) do
	R.ApplySkyForMap(W.surface, "Surface", true)
	W.eye_z = 1008 + 3 * H
	step(W)
	local thread = W.threads[#W.threads]
	local n = #W.sets
	check(R.ApplySkyForMap(case[1], case[2], case[3]) == false, case[4] .. ": off")
	check(#W.sets == n + 1 and last_set(W).value == 12000, case[4] .. ": lightmodel value restored")
	check(W.deleted[#W.deleted] == thread and R.SkyStatus().active == false, case[4] .. ": thread deleted")
end
R.ApplySkyForMap(W.surface, "Surface", true)
step(W)
R.RestoreVanillaBehavior()
check(last_set(W).value == 12000 and R.SkyStatus().active == false, "vanilla restore stops and restores")
local n = #W.sets
R.StopSky()
check(#W.sets == n, "stopping twice sets nothing")
do
	local R2, W2 = load_module({ enabled = false, view = false, space = false })
	check(R2.ApplySkyForMap(W2.surface, "Surface", true) == false and #W2.threads == 0, "all three features off: never started")
	local R3, W3 = load_module({ enabled = false })
	check(R3.ApplySkyForMap(W3.surface, "Surface", true) == true and #W3.threads == 1, "sky off, view on: the thread runs")
	W3.eye_z = 1008 + 3 * H
	step(W3)
	check(#W3.sets == 0, "sky off: the planet scale is never set")
end

-- 5. Wiring.
local lifecycle = read("Code/sbm_lifecycle.lua"):gsub("\r\n", "\n")
local fn = lifecycle:match("local function ApplyUndergroundDarknessState%(map%)(.-)\nend\n")
check(fn and fn:find("SafeCall(render.ApplySkyForMap, map, environment,\n\t\t\tState.expansion_session_active == true and IsModMap(map))", 1, true),
	"every map transition applies the sky, session-gated")
check(fn:find("local environment =", 1, true) < fn:find("render.ApplySkyForMap", 1, true), "after the environment is known")
local unload = lifecycle:match('RegisterOnce%("ModUnloadLua", function%(mod_id%)(.-)\nend%)')
check(unload and unload:find("SafeCall(render.StopSky)", 1, true), "unloading the mod restores the lightmodel value")
local restore = lifecycle:match("local RESTORE_ORDER = (%b{})")
check(restore and restore:find('"OverviewRender"', 1, true), "the vanilla restore phase reaches RestoreVanillaBehavior")
local config = read("Code/sbm_config.lua")
check(config:find("config.SurfaceSkyClamp = true", 1, true) and config:find("C.SURFACE_SKY_CLAMP = as_bool(config.SurfaceSkyClamp)", 1, true), "config key")
check(not read("Code/sbm_overview_render.lua"):find("MountFolder", 1, true), "no shader override: the atmosphere programs predate mod loading")

print("surface sky scale: " .. checks .. " checks passed")
