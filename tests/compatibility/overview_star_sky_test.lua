-- The overview of an expanded surface (owner requests 2026-11-06, after the Invisible Terrain mod's
-- asteroid belt): stars and the Milky Way around the map day or night, the map's haze kept, and a
-- small Mars globe behind the map holding it entirely, a little low. Mars stands still; the sun's
-- light moves over it and its face goes dark at night. The Milky Way is turned (once, fixed) to
-- cross behind the globe.
-- Sky: the simulated planet shrinks to 10 m and the simulated atmosphere to 1.5 km, stars / Milky
-- Way at least vanilla's night 3 / 7, the planet scale follows the zoom-out rule (the haze). 1228's
-- asteroid values (scale 10, 100 km planet) showed stars but took the haze away (measured).
-- Globe: the game's PlanetMars (10 m) in a chain of scaled objects (2047% cap each), centred on the
-- narrowest view cone holding the four map corners, below the map's lowest point, never saved.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function P(x, y, z)
	return { x = function() return x end, y = function() return y end, z = function() return z end, X = x, Y = y, Z = z }
end

-- Lightmodels as read from the game (2026-11-06).
local NOON = { atmosphere_planet_scale = 12000, atmosphere_planet_radius = 338950000, atmosphere_height = 1000000,
	stars_intensity = 0.0, mw_intensity = 0.0, stars_rotation = 2000, stars_pole_alt = 481 }
local NIGHT = { atmosphere_planet_scale = 12000, atmosphere_planet_radius = 338950000, atmosphere_height = 1000000,
	stars_intensity = 3.0, mw_intensity = 7.0, stars_rotation = 2000, stars_pole_alt = 481 }

-- The measured overview camera on the 819200-unit map at 45S120W.
local EYE = { 409600, -216156, 1037749 }
local W = 819200

local function load_module(opts)
	opts = opts or {}
	local world = { eye = EYE, sea = 1020, sets = {}, threads = {}, overview = false, objects = {}, done = {}, time = 0,
		params = { AtmospherePlanetScale = 12000, AtmospherePlanetRadius = 3389500, AtmosphereHeight = 10000,
			StarsIntensity = 0.0, MilkyWayIntensity = 0.0, StarsRotation = 2000, StarsPoleAlt = 481 } }
	local surface = { CurrentLightmodel = { opts.lightmodel or NOON } }
	world.surface = surface
	local const = { Scale = { m = 100 }, DayDuration = 720000, MinuteDuration = 500, efCollision = 1, efApplyToGrids = 2, efSelectable = 4,
		efSunShadow = 8, efLightShadow = 16, gofPermanent = 32 }
	local function place(class, _, map)
		local o = { class = class, map = map, ef = 63, gof = 63, valid = true }
		function o:ChangeEntity(e) self.entity = e end
		function o:ClearEnumFlags(f) self.ef = self.ef & ~f end
		function o:ClearGameFlags(f) self.gof = self.gof & ~f end
		function o:SetScale(s) self.scale = s end
		function o:Attach(child) child.parent = self end
		function o:SetPos(p) self.pos = p end
		function o:SetAxis(a) self.axis = a end
		function o:SetAngle(a, t) self.angle, self.angle_time = a, t end
		function o:SetColorModifier(c) self.color = c end
		world.objects[#world.objects + 1] = o
		return o
	end
	local globals = {
		hr = { TODSunriseTime = 230, TODSunsetTime = 1210, TODSunMaxElevation = 60 * 60 },
		const = const,
		point = P,
		camera = { GetEye = function() return P(world.eye[1], world.eye[2], world.eye[3]) end },
		terrain = {
			GetMapSize = function(map) assert(map == surface, "map size of the expanded surface"); return W, W end,
			GetHeight = function(map, p) assert(map == surface, "heights read from the surface map, never the implicit one"); return 25000 end,
		},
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
		PlaceObject = place,
		DoneObject = function(o) o.valid = false; world.done[#world.done + 1] = o end,
		IsValid = function(o) return type(o) == "table" and o.valid == true end,
		GetEntityBSphere = function(e) assert(e == "PlanetMars"); return P(0, 0, 0), 1000 end,
		GameTime = function() return world.time end,
		-- The game's clock; its time-of-day model (hr) puts sunrise at 03:50 and sunset at 20:10.
		GetTimeOfDay = function()
			if world.hour then return world.hour, world.minute or 0 end
			if world.time then local mins = (world.time // 500) % 1440 return mins // 60, mins % 60 end
			return 12, 0
		end,
		-- The current light's direction points down day and night (measured), never the sun's height.
		GetVisualSunDir = function() return -0.7, -0.46, -0.53 end,
		RGB = function(r, g, b) return { r = r, g = g, b = b } end,
		CurrentMap = surface,
		g_CurrentMapParams = { longitude = -120, latitude = 45 },
		DayStart = 0,
	}
	world.globals = globals
	local SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end },
		Config = { SURFACE_SKY_CLAMP = opts.sky, ZOOM_FAR_TERRAIN = false, OVERVIEW_STAR_SKY = opts.space,
			OVERVIEW_MARS_GLOBE = opts.globe, OVERVIEW_FAR_Z = 12000000 },
		-- Options -> Mods -> Super Big Map -> Background (sbm_background_option).
		BackgroundOption = {
			IsMars = function() return world.mars ~= false end,
			Mode = function() if world.mars == false then return "classic" end return world.mode or "static" end,
		},
		GlobeShader = opts.shader,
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
local function live(world)
	local n = 0
	for _, o in ipairs(world.objects) do if o.valid then n = n + 1 end end
	return n
end
local function unit(v) local l = math.sqrt(v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2); return { v[1] / l, v[2] / l, v[3] / l } end
local function angle(a, b) return math.acos(math.max(-1, math.min(1, a[1] * b[1] + a[2] * b[2] + a[3] * b[3]))) end

local R, Wd = load_module()

-- 1. The sky values: haze kept, stars shown.
check(R.SPACE_SKY_PLANET_RADIUS_M == 10 and R.SPACE_SKY_ATMOSPHERE_HEIGHT_M == 1500, "10 m planet, 1.5 km atmosphere")
check(R.SPACE_SKY_MIN_STARS == 3.0 and R.SPACE_SKY_MIN_MILKY_WAY == 7.0, "vanilla's night stars and Milky Way")
check(R.SPACE_SKY_PLANET_SCALE == nil, "1228's scale 10 (it took the haze away) is gone")
local by = {}
for _, e in ipairs(R.SpaceSkyParams(NOON, 100, 248815)) do by[e[1]] = e end
check(by.AtmospherePlanetScale[2] == 12000 and by.AtmospherePlanetScale[3] == 248815, "scale: the zoom-out rule's (the haze)")
check(by.AtmospherePlanetRadius[2] == 3389500 and by.AtmospherePlanetRadius[3] == 10, "radius: game units to metres, then 10 m")
check(by.AtmosphereHeight[2] == 10000 and by.AtmosphereHeight[3] == 1500, "height: 10 km to 1.5 km")
check(by.StarsIntensity[3] == 3.0 and by.MilkyWayIntensity[3] == 7.0, "noon stars raised")
local n = {}
for _, e in ipairs(R.SpaceSkyParams(NIGHT, 100)) do n[e[1]] = e end
check(n.AtmospherePlanetScale[3] == 12000, "no zoom-out scale: the lightmodel's")
check(R.SpaceSkyParams({ atmosphere_planet_scale = 1 }, 100) == nil, "an incomplete atmosphere: nothing")

-- 2. The narrowest cone and the globe's placement for the measured overview camera.
do
	local axis, a = R.EnclosingCone({ unit({ 1, 0, -1 }), unit({ -1, 0, -1 }), unit({ 0, 0, -1 }) })
	check(math.abs(axis[3] + 1) < 1e-9 and math.abs(a - math.pi / 4) < 1e-9, "cone through two opposite directions")
	local corners = { { 0, 0, 25000 }, { W, 0, 25000 }, { 0, W, 25000 }, { W, W, 25000 } }
	local center, radius = R.GlobePlacement(EYE, corners, 5000, 1.04, 1.5)
	check(center and radius > 0, "placement found")
	local axis2 = unit({ center[1] - EYE[1], center[2] - EYE[2], center[3] - EYE[3] })
	local half = math.asin(radius / math.sqrt((center[1] - EYE[1]) ^ 2 + (center[2] - EYE[2]) ^ 2 + (center[3] - EYE[3]) ^ 2))
	for i, c in ipairs(corners) do
		check(angle(axis2, unit({ c[1] - EYE[1], c[2] - EYE[2], c[3] - EYE[3] })) < half, "map corner " .. i .. " inside the globe's disc")
	end
	check(center[3] + radius < 5000, "the whole globe below the map's lowest point")
	check(math.abs(center[1] - W / 2) < 1, "centred left-right")
	-- "A bit down": the map is wider at its near (bottom) edge, so the centre of the disc sits
	-- nearer to the camera than the map's middle does.
	local t = (EYE[3] - 25000) / -axis2[3]
	check(EYE[2] + axis2[2] * t < W / 2, "the globe sits lower on screen than the map's middle")
	check(half > math.rad(20) and half < math.rad(45), "a small Mars: about 20-45 degrees")
	check(R.GlobePlacement({ 0, 0, 0 }, { { 1, 0, 10 }, { 0, 1, 10 } }, -1, 1.04, 1.5) == nil, "never above the eye")
end

-- 3. Scales: the fewest objects within the engine's 2047% cap.
local s1 = R.GlobeScales(10)
check(#s1 == 1 and s1[1] == 1000, "ratio 10: one object at 1000%")
local s3 = R.GlobeScales(2300)
check(#s3 == 3 and s3[1] == 1320, "ratio 2300 (23 km): three at 1320%")
check(R.GlobeScales(1e7) == nil, "beyond three objects: none")

-- 4. Light on the still globe: full by day, a dark face at night, a smooth change at twilight.
check(R.GlobeAngle == nil, "Mars does not turn (owner: \"Mars would not rotate\")")
check(R.GlobeShade(0.7) == 100 and R.GlobeShade(0.05) == 100, "day: the engine's neutral modifier")
check(R.GlobeShade(-0.5) == 12 and R.GlobeShade(-0.12) == 12, "night: the dark face")
local tw = R.GlobeShade(-0.035)
check(tw > 12 and tw < 100, "twilight: in between")
check(R.GlobeShade(-0.1) <= R.GlobeShade(-0.05) and R.GlobeShade(-0.05) <= R.GlobeShade(0.0), "darker as the sun sinks")
check(R.GlobeShade(nil) == 100, "no sun: untouched")
local function sun(h, m) return R.SunHeightSin(h * 60 + m, 230, 1210, 60) end
check(math.abs(sun(3, 50)) < 1e-9 and math.abs(sun(20, 10)) < 1e-9, "on the horizon at sunrise and sunset")
check(math.abs(sun(12, 0) - math.sin(math.rad(60))) < 1e-9, "60 degrees at noon")
check(sun(7, 34) > 0.5 and R.GlobeShade(sun(7, 34)) == 100, "07:34: lit (the light-direction read made it dark here)")
check(sun(2, 4) < -0.12 and R.GlobeShade(sun(2, 4)) == 12, "02:04: night, dark")
check(sun(21, 0) < 0 and sun(21, 0) > sun(23, 0), "after sunset: sinking")
check(R.SunHeightSin(600, 230, 230, 60) == nil and R.SunHeightSin(nil, 230, 1210, 60) == nil, "bad input: none")
check(R.SPACE_SKY_STARS_POLE_ALT == 900 and R.SPACE_SKY_STARS_ROTATION == 3000, "the Milky Way across the globe (measured)")
local mw = {}
for _, e in ipairs(R.SpaceSkyParams(NOON, 100)) do mw[e[1]] = e end
check(mw.StarsPoleAlt[2] == 481 and mw.StarsPoleAlt[3] == 900, "pole altitude: lightmodel 48.1 deg, overview 90 deg")
check(mw.StarsRotation[2] == 2000 and mw.StarsRotation[3] == 3000, "rotation: lightmodel 200 deg, overview 300 deg")

-- 5. The frame thread: sky and globe in the settled overview, all handed back on leaving.
check(R.ApplySkyForMap(Wd.surface, "Surface", true) == true, "the thread starts on an expanded surface")
step(Wd)
check(live(Wd) == 0 and Wd.params.AtmospherePlanetRadius == 3389500, "not in the overview: no globe, vanilla planet")
Wd.overview = true
Wd.globals.CameraTransitionThread = {}
step(Wd)
check(live(Wd) == 0, "the camera still moving in: no globe yet")
Wd.globals.CameraTransitionThread = nil
Wd.time = 360000
step(Wd)
check(Wd.params.AtmospherePlanetRadius == 10 and Wd.params.AtmosphereHeight == 1500, "overview: tiny planet, shallow air")
check(Wd.params.StarsIntensity == 3.0 and Wd.params.MilkyWayIntensity == 7.0, "overview: stars and Milky Way")
check(Wd.params.AtmospherePlanetScale > 12000, "overview: the zoom-out scale, so the map keeps its haze")
check(live(Wd) == 3, "the globe: three linked objects")
local root, leaf = Wd.objects[1], Wd.objects[3]
check(leaf.entity == "PlanetMars" and root.entity == "InvisibleObject" and Wd.objects[2].entity == "InvisibleObject", "Mars at the end of the chain")
check(Wd.objects[2].parent == root and leaf.parent == Wd.objects[2], "each attached to the one before")
check(root.pos and root.pos.Z < 25000 and not root.parent, "the root placed below the map")
for _, o in ipairs(Wd.objects) do
	check(o.map == Wd.surface and o.gof & 32 == 0 and o.ef & 31 == 0, "never saved, never collides, selects or casts shadows")
	check(o.scale > 100 and o.scale <= 2047, "scaled within the engine's cap")
end
-- Static Mars on the plain globe: turned once so the colony's meridian (120W) faces the camera,
-- then still. The camera is straight -Y from the globe (angle -90): -90 + (-120) = -210 = 150 deg.
check(root.axis and root.axis.Z == 4096 and root.angle == 150 * 60 and leaf.angle == nil, "static: the colony's meridian faces the camera")
check(leaf.color and leaf.color.r == 100 and leaf.color.g == 100 and leaf.color.b == 100, "day: lit by the game's sun as it is")
check(Wd.params.StarsPoleAlt == 900 and Wd.params.StarsRotation == 3000, "overview: the Milky Way turned behind the globe")
local made = #Wd.objects
Wd.time = 360000 + 7200
step(Wd)
check(#Wd.objects == made and root.angle == 150 * 60 and Wd.params.StarsRotation == 3000, "time passes: Mars stays put, nothing re-created")
Wd.hour, Wd.minute = 2, 4
step(Wd)
check(leaf.color.r == 12 and #Wd.objects == made, "night: the face goes dark")
Wd.hour, Wd.minute = 20, 20
step(Wd)
check(leaf.color.r > 12 and leaf.color.r < 100, "dusk: fading")
Wd.hour, Wd.minute = 7, 34
step(Wd)
check(leaf.color.r == 100, "morning: lit again")
step(Wd)
check(#Wd.objects == made, "a still camera keeps the globe")
Wd.eye = { EYE[1], EYE[2] - 300000, EYE[3] }
step(Wd)
check(#Wd.objects == made + 3 and live(Wd) == 3, "the camera moved: the globe is placed again")
Wd.params.AtmosphereHeight = 10000 -- a lightmodel blend (next hour)
step(Wd)
check(Wd.params.AtmosphereHeight == 1500, "re-set after a lightmodel blend")
Wd.globals.CameraTransitionThread = {}
step(Wd)
check(live(Wd) == 0, "leaving the overview: the globe goes")
check(Wd.params.AtmospherePlanetRadius == 3389500 and Wd.params.AtmosphereHeight == 10000
	and Wd.params.StarsIntensity == 0.0 and Wd.params.MilkyWayIntensity == 0.0,
	"leaving: the lightmodel's values")
local rotations = {}
for _, set in ipairs(Wd.sets) do if set.name == "StarsRotation" then rotations[#rotations + 1] = set.value end end
check(#rotations >= 2 and rotations[1] == 3000 and rotations[#rotations] == 2000, "the star field: one fixed orientation, then the lightmodel's")
for k = 2, #rotations - 1 do check(rotations[k] == 3000, "the star field never moves in the overview") end
check(Wd.params.StarsPoleAlt == 481, "leaving: the lightmodel's pole")
Wd.globals.CameraTransitionThread, Wd.overview = nil, false

-- 5a. Rotating Mars and Static Mars (owner 2026-11-06), the pure rules.
-- The minute of the sol from the game clock's day start.
check(R.DayMinute(7, 29, 1000, 0, 500) == 449, "the clock's 07:29")
check(R.DayMinute(7, 29, 1250, 0, 500) == 449.5, "half a minute on, from game time")
-- Sol 1 starts in the morning while DayStart is the game's start, not midnight (measured live:
-- 498 minutes after DayStart at 14:18); the clock decides the minute.
check(R.DayMinute(14, 18, 498 * 500, 0, 500) == 858, "sol 1: 14:18 is minute 858, not 498")
check(R.DayMinute(23, 59, 0, 0, 500) == 1439 and R.DayMinute(nil, 0, 0, 0, 500) == nil, "end of the sol; no clock: none")
-- Rotating: at noon the colony's longitude faces the sun (on the left, +X, angle 0); one turn per
-- sol, the near side moving left to right (the angle decreases).
local L = -120
local function colony_angle(spin) return (-L + spin) % 360 end -- the colony sits at -L on the model
check(colony_angle(R.GlobeSpin("rotating", L, 720, 720)) == 0, "rotating, noon: the colony faces the sun")
check(colony_angle(R.GlobeSpin("rotating", L, 1080, 720)) == 270, "rotating, dusk: the colony faces the camera (-90)")
check(colony_angle(R.GlobeSpin("rotating", L, 0, 720)) == 180, "rotating, midnight: the colony on the far right, in the dark")
check(colony_angle(R.GlobeSpin("rotating", L, 360, 720)) == 90, "rotating, dawn: the colony behind, coming round")
check(math.abs(R.GlobeSpin("rotating", L, 720 + 1440, 720) - R.GlobeSpin("rotating", L, 720, 720)) < 1e-9, "one full turn per sol")
local a1, a2 = R.GlobeSpin("rotating", L, 800, 720), R.GlobeSpin("rotating", L, 801, 720)
check(math.abs(((a1 - a2) % 360) - 0.25) < 1e-9, "a quarter degree per game minute, driven by game time (so by game speed)")
-- Static: the colony's meridian faces the camera, whatever the time.
check(colony_angle(R.GlobeSpin("static", L, 0, 720, -90)) == 270 and colony_angle(R.GlobeSpin("static", L, 900, 720, -90)) == 270,
	"static: the colony's longitude in the middle, all sol")
check((-70 + R.GlobeSpin("static", 70, 0, 720, -90)) % 360 == 270, "a colony at 70E: its own longitude faces the camera")
check(R.GlobeSpin("static", 70, 0, 720, -90) ~= R.GlobeSpin("static", L, 0, 720, -90), "a different longitude turns Mars differently")
-- The sun on the globe (the direction its light travels; +X is the screen's left).
local function near(a, b) return math.abs(a[1] - b[1]) < 1e-9 and math.abs(a[2] - b[2]) < 1e-9 and math.abs(a[3] - b[3]) < 1e-9 end
check(near(R.GlobeSun("rotating", nil, 0, 720), { -1, 0, 0 }) and near(R.GlobeSun("rotating", nil, 900, 720), { -1, 0, 0 }),
	"rotating: always from the left")
local V = { 0, 0.5, -math.sqrt(0.75) }
check(near(R.GlobeSun("static", V, 720, 720), V), "static, noon: exactly from behind the camera")
check(near(R.GlobeSun("static", V, 1080, 720), { -1, 0, 0 }), "static, dusk: from the left (west)")
check(near(R.GlobeSun("static", V, 0, 720), { 0, -0.5, math.sqrt(0.75) }), "static, midnight: from behind Mars (the face seen is dark)")
check(near(R.GlobeSun("static", V, 360, 720), { 1, 0, 0 }), "static, dawn: from the right (east)")
local seen = { -V[1], -V[2], -V[3] } -- the face the camera sees
local function lit(sun) return -(sun[1] * seen[1] + sun[2] * seen[2] + sun[3] * seen[3]) end
check(lit(R.GlobeSun("static", V, 0, 720)) < 0, "static, midnight: the face seen is not lit (measured live: it was, turning about +Z)")

-- 5a'. The shader globe in the frame thread: built from the globe shader, turned and lit per mode.
do
	local calls = { built = 0, light = {}, terraform = 0 }
	local fake = {
		Ensure = function() return true end,
		Build = function(map, parent)
			calls.built = calls.built + 1
			calls.parent = parent
			calls.holder = { valid = true, kind = "holder" }
			return { { valid = true, kind = "proc" }, { valid = true, kind = "proc" } }, { calls.holder }
		end,
		SetLight = function(list, sun, center, radius, guim) calls.light[#calls.light + 1] = { sun = sun, n = #list, radius = radius, guim = guim } end,
		Terraform = function() return { water = 0, vegetation = 0, temperature = 0, atmosphere = 0 } end,
		SetTerraform = function() calls.terraform = calls.terraform + 1 end,
	}
	local Rs, Ws = load_module({ shader = fake })
	Ws.globals.RealTime = function() return Ws.real or 0 end
	Ws.mode = "rotating"
	Rs.ApplySkyForMap(Ws.surface, "Surface", true)
	Ws.overview = true
	Ws.time = 720 * 500 -- noon
	step(Ws)
	check(calls.built == 1 and live(Ws) == 3, "rotating: the chain plus the shader meshes")
	local gs = Rs.GlobeStatus()
	check(gs.objects == 3 and gs.renderables == 2 and gs.extra == 1 and gs.mode == "rotating" and gs.procedural_failed == false,
		"GlobeStatus reports the chain, the meshes, the cloud holder and the mode")
	local leaf_s = Ws.objects[3]
	check(leaf_s.entity == "InvisibleObject" and calls.parent == leaf_s, "the plain entity is hidden; the meshes hang on the chain's end")
	check(#calls.light == 1 and near(calls.light[1].sun, { -1, 0, 0 }) and calls.light[1].n == 2 and calls.light[1].guim == 100,
		"rotating: lit from the left, in metres")
	check(calls.terraform == 1, "the colony's terraforming on the globe")
	check(Ws.objects[1].angle == 240 * 60, "rotating, noon: turned by -120 (= 240) deg, so 120W faces the sun")
	Ws.time = 1080 * 500
	step(Ws)
	check(Ws.objects[1].angle == 150 * 60 and #calls.light == 1, "rotating, dusk: a quarter turn on (-210 = 150 deg); the sun did not move")
	check(leaf_s.color == nil, "the shader globe takes no colour modifier")
	Ws.real = 6000
	step(Ws)
	check(calls.terraform == 2, "terraforming refreshed every few seconds")
	Rs.RefreshGlobeTerraform()
	step(Ws)
	check(calls.terraform == 3, "a refresh request (the Complete Terraforming button) reads them on the next frame")
	Ws.mode = "static"
	step(Ws)
	check(calls.built == 2 and Ws.objects[1].angle ~= nil, "switching mode builds the globe again")
	check(#calls.light == 2 and math.abs(calls.light[2].sun[1] + 1) < 1e-6, "static at dusk: from the left")
	Ws.time = 0
	step(Ws)
	check(#calls.light == 3 and calls.light[3].sun[3] > 0, "static at midnight: the light comes up from behind Mars")
	Ws.globals.CameraTransitionThread = {}
	step(Ws)
	check(live(Ws) == 0, "leaving the overview removes the chain and the shader meshes")
	check(calls.holder.valid == false, "and the cloud holder")
	-- No shader (or it failed): the plain globe, Static Mars shaded at night.
	local nofake = { Ensure = function() return false, "test" end }
	local Rn, Wn = load_module({ shader = nofake })
	Rn.ApplySkyForMap(Wn.surface, "Surface", true)
	Wn.overview = true
	step(Wn)
	check(live(Wn) == 3 and Wn.objects[3].entity == "PlanetMars", "no shader: the plain globe")
	local broken = { Ensure = function() return true end, Build = function() error("engine refused") end }
	local Rb, Wb = load_module({ shader = broken })
	Rb.ApplySkyForMap(Wb.surface, "Surface", true)
	Wb.overview = true
	check(step(Wb) == "suspended" and Wb.objects[3].entity == "PlanetMars", "a failing build falls back to the plain globe")
end

-- 5b. Background: Classic is the overview as published (the game's own sky, no globe); the choice
-- applies on the next frame, both ways.
do
	local R9, W9 = load_module()
	R9.ApplySkyForMap(W9.surface, "Surface", true)
	W9.overview = true
	step(W9)
	check(live(W9) == 3 and W9.params.AtmospherePlanetRadius == 10, "Mars (the default): globe and star sky")
	W9.mars = false
	step(W9)
	check(live(W9) == 0, "Classic: no globe")
	check(W9.params.AtmospherePlanetScale == 12000 and W9.params.AtmospherePlanetRadius == 3389500
		and W9.params.AtmosphereHeight == 10000 and W9.params.StarsIntensity == 0.0 and W9.params.StarsRotation == 2000,
		"Classic: every sky value is the lightmodel's, the zoom-out scale included")
	local n9 = #W9.sets
	step(W9)
	check(#W9.sets == n9 and #W9.objects == 3, "Classic holds: nothing set, nothing placed")
	W9.mars = true
	step(W9)
	check(live(W9) == 3 and W9.params.AtmospherePlanetRadius == 10, "back to Mars")
	W9.mars, W9.overview = false, false
	W9.globals.CameraTransitionThread = nil
	W9.eye = { EYE[1], EYE[2], 1020 + 3 * 50000 }
	step(W9)
	check(W9.params.AtmospherePlanetScale > 12000, "Classic keeps the zoom-out sky outside the overview")
end

-- 6. Other maps, switches, restores.
do
	local R3, W3 = load_module()
	W3.overview = true
	check(R3.ApplySkyForMap(W3.surface, "Underground", true) == false and #W3.threads == 0, "underground: never")
	check(R3.ApplySkyForMap(W3.surface, "Surface", false) == false and #W3.threads == 0, "vanilla-size map: never")
	check(#W3.sets == 0 and #W3.objects == 0, "nothing set or placed on those maps")
	local R4, W4 = load_module({ globe = false })
	R4.ApplySkyForMap(W4.surface, "Surface", true)
	W4.overview = true
	step(W4)
	check(#W4.objects == 0 and W4.params.AtmospherePlanetRadius == 10, "globe off: stars only")
	local R5, W5 = load_module({ space = false })
	R5.ApplySkyForMap(W5.surface, "Surface", true)
	W5.overview = true
	step(W5)
	check(#W5.objects == 0 and W5.params.StarsIntensity == 0.0, "star sky off: the overview is untouched")
	local R6, W6 = load_module({ lightmodel = NIGHT })
	W6.params.StarsIntensity, W6.params.MilkyWayIntensity = 3.0, 7.0
	R6.ApplySkyForMap(W6.surface, "Surface", true)
	W6.overview = true
	step(W6)
	check(live(W6) == 3, "night: the globe too")
	W6.params.AtmosphereHeight = 777
	W6.globals.CurrentMap = { CurrentLightmodel = { NOON } }
	check(step(W6) == "dead", "another map: the thread ends")
	check(live(W6) == 0, "the globe is removed")
	check(W6.params.AtmosphereHeight == 777, "the next map's own value is left alone")
	check(W6.params.AtmospherePlanetRadius == 3389500, "a value still held is handed back")
	local R7, W7 = load_module()
	R7.ApplySkyForMap(W7.surface, "Surface", true)
	W7.overview = true
	step(W7)
	R7.RestoreVanillaBehavior()
	check(live(W7) == 0 and W7.params.AtmospherePlanetRadius == 3389500 and W7.params.AtmosphereHeight == 10000,
		"vanilla restore removes the globe and hands every value back")
	-- A failing engine call inside the globe step never escapes the thread (a "Mod Flagged" warning).
	local R8, W8 = load_module()
	W8.globals.PlaceObject = function() error("engine refused") end
	R8.ApplySkyForMap(W8.surface, "Surface", true)
	W8.overview = true
	check(step(W8) == "suspended" and W8.params.AtmospherePlanetRadius == 10, "a globe failure leaves the thread and sky running")
end

-- 7. Wiring.
local config = read("Code/sbm_config.lua")
check(config:find("config.OverviewStarSky = true", 1, true) and config:find("C.OVERVIEW_STAR_SKY = as_bool(config.OverviewStarSky)", 1, true),
	"star sky config key, on by default")
check(config:find("config.OverviewMarsGlobe = true", 1, true) and config:find("C.OVERVIEW_MARS_GLOBE = as_bool(config.OverviewMarsGlobe)", 1, true),
	"globe config key, on by default")
local src = read("Code/sbm_overview_render.lua"):gsub("\r\n", "\n")
check(src:find("\tOverviewRender.RestoreSpaceSky(Global(\"CurrentMap\"))\n", 1, true), "stopping the thread restores the sky")
check(src:find("pcall(OverviewRender.StepGlobe, map)", 1, true), "the globe step is protected")
check(src:find("local ok, list, extra = pcall(shader.Build, map, parent)", 1, true), "building the shader globe is protected")
check(not src:find("GetHeight(pt(", 1, true), "terrain heights always name the map (release raises without it)")
check(src:find("if OverviewRender.MarsBackground() then\n\t\t\t\t\t\tOverviewRender.StepSpaceSky(map)", 1, true), "the globe and star sky only with the Mars background")

print("overview star sky: " .. checks .. " checks passed")
