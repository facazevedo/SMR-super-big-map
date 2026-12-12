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
	world.msgs = {}
	local SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end,
			ChainOnMsg = function(name, fn) world.msgs[name] = fn end },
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
-- Where the chain root's axis (a point, 4096 = 1) and angle (arc-minutes) put a model direction
-- (+angle about +Z turns +X into +Y, as the engine does).
local function placed(root, v)
	local ax = unit({ root.axis.X, root.axis.Y, root.axis.Z })
	local a = math.rad(root.angle / 60)
	local c, s = math.cos(a), math.sin(a)
	local d = ax[1] * v[1] + ax[2] * v[2] + ax[3] * v[3]
	local x = { ax[2] * v[3] - ax[3] * v[2], ax[3] * v[1] - ax[1] * v[3], ax[1] * v[2] - ax[2] * v[1] }
	return { v[1] * c + x[1] * s + ax[1] * d * (1 - c), v[2] * c + x[2] * s + ax[2] * d * (1 - c), v[3] * c + x[3] * s + ax[3] * d * (1 - c) }
end
local function towards_eye(root) return unit({ EYE[1] - root.pos.X, EYE[2] - root.pos.Y, EYE[3] - root.pos.Z }) end
local function close(a, b, tol) tol = tol or 0.01 return math.abs(a[1] - b[1]) < tol and math.abs(a[2] - b[2]) < tol and math.abs(a[3] - b[3]) < tol end
local function angle(a, b) return math.acos(math.max(-1, math.min(1, a[1] * b[1] + a[2] * b[2] + a[3] * b[3]))) end

local R, Wd = load_module()

-- 1. The sky values: haze kept, stars shown.
check(R.SPACE_SKY_PLANET_RADIUS_M == 10 and R.SPACE_SKY_ATMOSPHERE_HEIGHT_M == 1500, "10 m planet, 1.5 km atmosphere")
check(R.SPACE_SKY_STARS == 4.0 and R.SPACE_SKY_MILKY_WAY == 2.0 and R.SPACE_SKY_MIN_MILKY_WAY == nil,
	"distinct stars and a Milky Way halfway between 1246 (0.4, too faint) and the game's night 7 (exaggerated)")
check(R.SPACE_SKY_PLANET_SCALE == nil, "1228's scale 10 (it took the haze away) is gone")
local by = {}
for _, e in ipairs(R.SpaceSkyParams(NOON, 100, 248815)) do by[e[1]] = e end
check(by.AtmospherePlanetScale[2] == 12000 and by.AtmospherePlanetScale[3] == 248815, "scale: the zoom-out rule's (the haze)")
check(by.AtmospherePlanetRadius[2] == 3389500 and by.AtmospherePlanetRadius[3] == 10, "radius: game units to metres, then 10 m")
check(by.AtmosphereHeight[2] == 10000 and by.AtmosphereHeight[3] == 1500, "height: 10 km to 1.5 km")
check(by.StarsIntensity[3] == 4.0 and by.MilkyWayIntensity[3] == 2.0, "noon: the overview's stars and faint Milky Way")
local n = {}
for _, e in ipairs(R.SpaceSkyParams(NIGHT, 100)) do n[e[1]] = e end
check(n.AtmospherePlanetScale[3] == 12000, "no zoom-out scale: the lightmodel's")
check(n.StarsIntensity[3] == 4.0 and n.MilkyWayIntensity[3] == 2.0 and n.MilkyWayIntensity[2] == 7.0,
	"night: the same sky, the lightmodel's Milky Way 7 not kept")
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
check(Wd.params.StarsIntensity == 4.0 and Wd.params.MilkyWayIntensity == 2.0, "overview: stars and a faint Milky Way")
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
-- Static Mars on the plain globe: the colony's point (45S 120W) faces the camera, north up the screen.
local colony_model = R.ModelColonyFrame(45, -120)
check(root.axis and root.angle and leaf.angle == nil, "the chain root is turned")
check(close(placed(root, colony_model), towards_eye(root)), "static: the colony's point faces the camera")
local static_angle = root.angle
check(leaf.color and leaf.color.r == 100 and leaf.color.g == 100 and leaf.color.b == 100, "day: lit by the game's sun as it is")
check(Wd.params.StarsPoleAlt == 900 and Wd.params.StarsRotation == 3000, "overview: the Milky Way turned behind the globe")
local made = #Wd.objects
Wd.time = 360000 + 7200
step(Wd)
check(#Wd.objects == made and root.angle == static_angle and Wd.params.StarsRotation == 3000, "time passes: Mars stays put, nothing re-created")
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
-- Admire Mars's animation moves the camera with the globe frozen in place.
local made_f, center_f = #Wd.objects, R.GlobeStatus().center
check(R.SetGlobeFrozen(true) == true and R.GlobeStatus().frozen == true, "the globe can be frozen")
Wd.eye = { EYE[1], EYE[2] - 900000, EYE[3] + 500000 }
step(Wd)
local c_f = R.GlobeStatus().center
check(#Wd.objects == made_f and live(Wd) == 3 and c_f[1] == center_f[1] and c_f[2] == center_f[2] and c_f[3] == center_f[3]
	and R.GlobeStatus().radius > 0, "frozen: the camera pulls back, the globe stays put (centre and radius reported)")
R.SetGlobeFrozen(false)
Wd.eye = { EYE[1], EYE[2] - 300000, EYE[3] }
step(Wd)
check(#Wd.objects == made_f and R.GlobeStatus().frozen == false, "unfrozen at the same eye: the same globe, nothing re-created")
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
-- The engine's Lua divides integers as integers (standard Lua here does not): the fraction of the
-- minute must be promoted, or Rotating Mars turns in steps once per game minute (measured live:
-- 196 frames, dm stuck at 845.000 while game time ran on, 8 jumps in 4 s).
local src_r = read("Code/sbm_overview_render.lua")
check(src_r:find("fraction = ((game_time - day_start) % minute_ms + 0.0) / minute_ms", 1, true)
	and not src_r:find("fraction = ((game_time - day_start) % minute_ms) / minute_ms", 1, true), "a continuous turn: the fraction is a float")
check(src_r:find("return (hr.TODSunriseTime + hr.TODSunsetTime) / 2.0", 1, true), "noon a float too")
-- Sol 1 starts in the morning while DayStart is the game's start, not midnight (measured live:
-- 498 minutes after DayStart at 14:18); the clock decides the minute.
check(R.DayMinute(14, 18, 498 * 500, 0, 500) == 858, "sol 1: 14:18 is minute 858, not 498")
check(R.DayMinute(23, 59, 0, 0, 500) == 1439 and R.DayMinute(nil, 0, 0, 0, 500) == nil, "end of the sol; no clock: none")
-- The globe's pose (side-on like the game's Options film): the pure rules.
check(R.GlobeSpin == nil, "the old turn about the sky's vertical is gone (it showed the icy north)")
local E, Cn = { 0, -100, 100 }, { 0, 0, 0 }
local Fv = unit({ E[1] - Cn[1], E[2] - Cn[2], E[3] - Cn[3] })
local Uv = unit({ 0 - Fv[1] * Fv[3], 0 - Fv[2] * Fv[3], 1 - Fv[3] * Fv[3] }) -- up the screen: +Z without its part along F
local function apply(m, v) return { m[1][1] * v[1] + m[1][2] * v[2] + m[1][3] * v[3], m[2][1] * v[1] + m[2][2] * v[2] + m[2][3] * v[3], m[3][1] * v[1] + m[3][2] * v[2] + m[3][3] * v[3] } end
local cm, nm = R.ModelColonyFrame(45, -120)
check(close(cm, { math.cos(math.rad(-45)) * math.cos(math.rad(120)), math.cos(math.rad(-45)) * math.sin(math.rad(120)), math.sin(math.rad(-45)) }, 1e-9),
	"the colony on the model: 45S at angle +120 for 120W")
for _, minute in ipairs({ 0, 360, 720, 1080 }) do
	local m = R.GlobeOrientation("static", 45, -120, E, Cn, minute, 720)
	check(close(apply(m, cm), Fv, 1e-6), "static at minute " .. minute .. ": the colony faces the camera")
end
local m70 = R.GlobeOrientation("static", -10, 70, E, Cn, 0, 720)
check(close(apply(m70, (R.ModelColonyFrame(-10, 70))), Fv, 1e-6), "another site (10N 70E): its own point in the middle")
local pole_up = apply(R.GlobeOrientation("rotating", 45, -120, E, Cn, 900, 720), { 0, 0, 1 })
check(close(pole_up, Uv, 1e-6), "rotating: the pole up the screen")
-- Rotating Mars's sun: front left, lighting 85% of the disc seen.
local function dot3(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
check(R.GLOBE_ROTATING_LIT == 0.85, "85% of the disc in sunlight, a 15% crescent of shadow on the right")
local Sv = R.RotatingSunToward(Fv)
check(math.abs(dot3(Sv, Fv) - 0.7) < 1e-9 and Sv[1] > 0.7 and math.abs(dot3(Sv, Sv) - 1) < 1e-9,
	"the sun 46 degrees off the line of sight ((1 + cos) / 2 = 0.85), towards the screen's left (+X)")
local Spv = unit({ Sv[1] - Uv[1] * dot3(Sv, Uv), Sv[2] - Uv[2] * dot3(Sv, Uv), Sv[3] - Uv[3] * dot3(Sv, Uv) })
local Qv = { Uv[2] * Spv[3] - Uv[3] * Spv[2], Uv[3] * Spv[1] - Uv[1] * Spv[3], Uv[1] * Spv[2] - Uv[2] * Spv[1] }
local noon = apply(R.GlobeOrientation("rotating", 45, -120, E, Cn, 720, 720), cm)
check(math.abs(dot3(noon, Spv) - math.cos(math.rad(45))) < 1e-6 and noon[1] > 0, "rotating, noon: the colony towards the sun (front left)")
local dusk = apply(R.GlobeOrientation("rotating", 45, -120, E, Cn, 1080, 720), cm)
check(math.abs(dot3(dusk, Spv)) < 1e-6 and math.abs(dot3(dusk, Qv) + math.cos(math.rad(45))) < 1e-6,
	"rotating, dusk: a quarter turn on from the sun")
local turn_a = apply(R.GlobeOrientation("rotating", 45, -120, E, Cn, 800, 720), cm)
local turn_b = apply(R.GlobeOrientation("rotating", 45, -120, E, Cn, 800 + 1440, 720), cm)
check(close(turn_a, turn_b, 1e-9), "one full turn per sol")
-- The axis/angle form gives the same rotation.
local m = R.GlobeOrientation("rotating", 45, -120, E, Cn, 950, 720)
local ax, a = R.AxisAngle(m)
check(close(placed({ axis = { X = ax[1], Y = ax[2], Z = ax[3] }, angle = math.deg(a) * 60 }, cm), apply(m, cm), 1e-6), "axis and angle as the engine turns")
local ax0, a0 = R.AxisAngle({ { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 } })
check(a0 == 0 and ax0[3] == 1, "no turn: angle 0")
local ax180, a180 = R.AxisAngle({ { 1, 0, 0 }, { 0, -1, 0 }, { 0, 0, -1 } })
check(math.abs(a180 - math.pi) < 1e-6 and math.abs(math.abs(ax180[1]) - 1) < 1e-6, "a half turn about X")

-- The sun on the globe (the direction its light travels; +X is the screen's left).
local function near(a, b) return math.abs(a[1] - b[1]) < 1e-9 and math.abs(a[2] - b[2]) < 1e-9 and math.abs(a[3] - b[3]) < 1e-9 end
local V = { 0, 0.5, -math.sqrt(0.75) }
local rs = R.GlobeSun("rotating", V, 0, 720)
check(near(rs, R.GlobeSun("rotating", V, 900, 720)) and rs[1] < -0.7 and math.abs((rs[1] * V[1] + rs[2] * V[2] + rs[3] * V[3]) - 0.7) < 1e-9,
	"rotating: the same sun all sol, from the front left (its light travels right and away from the camera)")
check(near(R.GlobeSun("rotating", nil, 0, 720), { -1, 0, 0 }), "no view: from the left")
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
	local fe0 = towards_eye(Ws.objects[1])
	local ls = calls.light[1] and calls.light[1].sun
	check(#calls.light == 1 and ls[1] < -0.7 and math.abs(-(ls[1] * fe0[1] + ls[2] * fe0[2] + ls[3] * fe0[3]) - 0.7) < 1e-3
		and calls.light[1].n == 2 and calls.light[1].guim == 100, "rotating: lit from the front left (85% of the disc), in metres")
	check(calls.terraform == 1, "the colony's terraforming on the globe")
	local function frame_of(root)
		local f = towards_eye(root)
		local u = unit({ -f[1] * f[3], -f[2] * f[3], 1 - f[3] * f[3] })
		local sv = Rs.RotatingSunToward(f)
		local sp = unit({ sv[1] - u[1] * dot3(sv, u), sv[2] - u[2] * dot3(sv, u), sv[3] - u[3] * dot3(sv, u) })
		return sp, { u[2] * sp[3] - u[3] * sp[2], u[3] * sp[1] - u[1] * sp[3], u[1] * sp[2] - u[2] * sp[1] }
	end
	local sp_w, q_w = frame_of(Ws.objects[1])
	check(math.abs(dot3(placed(Ws.objects[1], colony_model), sp_w) - math.cos(math.rad(45))) < 0.01, "rotating, noon: 120W faces the sun")
	Ws.time = 1080 * 500
	step(Ws)
	local at_dusk = placed(Ws.objects[1], colony_model)
	check(math.abs(dot3(at_dusk, sp_w)) < 0.01 and dot3(at_dusk, q_w) < -0.6 and #calls.light == 1,
		"rotating, dusk: a quarter turn on; the sun did not move")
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

-- 5c. Globes stored in saves (1233-1240 saved the shader meshes; a 1235 autosave held 8 meshes and
-- 6 chain objects): removed when the surface becomes active, and the globe never saved again.
do
	local Rg, Wg = load_module()
	local function obj(entity, scale, z, parent)
		local o = { entity = entity, scale = scale, z = z, parent = parent, attaches = {}, valid = true }
		function o:GetEntity() return self.entity end
		function o:GetScale() return self.scale end
		function o:GetParent() return self.parent end
		function o:GetPos() local zz = self.z return { z = function() return zz end } end
		function o:GetAttaches() return self.attaches end
		if parent then parent.attaches[#parent.attaches + 1] = o end
		return o
	end
	local root = obj("InvisibleObject", 1322, -3600000)
	local link = obj("InvisibleObject", 1322, -3600000, root)
	local leaf = obj("InvisibleObject", 1322, -3600000, link)
	local mesh1, mesh2 = obj("", 100, -3600000, leaf), obj("", 100, -3600000, leaf)
	local holder = obj("InvisibleObject", 101, -3600000, leaf)
	local cloud = obj("", 100, -3600000, holder)
	local plain_root = obj("InvisibleObject", 1322, -3600000)
	local plain_leaf = obj("PlanetMars", 1322, -3600000, obj("InvisibleObject", 1322, -3600000, plain_root))
	local keep_small = obj("InvisibleObject", 100, -50000)        -- not the globe's scale
	local keep_above = obj("InvisibleObject", 1322, 25000)        -- above the map
	local keep_other = obj("Rocket", 1322, -3600000)              -- another entity
	local shapeshifters = { root, plain_root, keep_small, keep_above, keep_other }
	Wg.surface.MapForEach = function(_, _, class, fn)
		assert(class == "Shapeshifter")
		for _, o in ipairs(shapeshifters) do fn(o) end
	end
	-- Every piece of a globe is recognised (the live census skips them: they sit off the map and are
	-- not terrain decoration); nothing else is.
	check(type(Rg.IsGlobePiece) == "function", "IsGlobePiece is public")
	for _, o in ipairs({ root, link, leaf, mesh1, mesh2, holder, cloud, plain_root, plain_leaf }) do
		check(Rg.IsGlobePiece(o) == true, "a globe piece is recognised")
	end
	for _, o in ipairs({ keep_small, keep_above, keep_other }) do
		check(Rg.IsGlobePiece(o) == false, "an ordinary object is not a globe piece")
	end
	check(Rg.IsGlobePiece(nil) == false, "nothing is not a globe piece")
	local removed = Rg.RemoveSavedGlobes(Wg.surface)
	check(removed == 10, "two stored chains with their meshes, links and cloud layer: 10 pieces")
	for _, o in ipairs({ root, link, leaf, mesh1, mesh2, holder, cloud, plain_root, plain_leaf }) do
		check(o.valid == false, "stored globe piece removed")
	end
	check(keep_small.valid and keep_above.valid and keep_other.valid, "nothing else is touched")
	check(Rg.RemoveSavedGlobes({}) == 0, "a map without objects: nothing")
	-- Becoming active cleans; the live globe is the module's own and stays.
	local stale = obj("InvisibleObject", 1322, -3600000)
	shapeshifters = { stale }
	Rg.ApplySkyForMap(Wg.surface, "Surface", true)
	check(stale.valid == false, "an expanded surface becoming active removes what a save stored")
	Wg.overview = true
	step(Wg)
	check(live(Wg) == 3, "then the module's own globe")
	shapeshifters = { Wg.objects[1] }
	Wg.objects[1].GetEntity = function() return "InvisibleObject" end
	Wg.objects[1].GetScale = function() return 1322 end
	Wg.objects[1].GetParent = function() return nil end
	Wg.objects[1].GetPos = function() return { z = function() return -3600000 end } end
	Wg.objects[1].GetAttaches = function() return {} end
	check(Rg.RemoveSavedGlobes(Wg.surface) == 0 and Wg.objects[1].valid, "the live globe is never taken for a stored one")
	check(Rg.IsGlobePiece(Wg.objects[1]) == true, "the live globe's root is a globe piece")
	-- Saving takes the globe down; the next frame builds it again.
	check(type(Wg.msgs.SaveGameStart) == "function", "hooked to SaveGameStart")
	Wg.msgs.SaveGameStart({})
	check(live(Wg) == 0, "before the game is saved: no globe on the map")
	step(Wg)
	check(live(Wg) == 3, "after: built again")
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
	check(W6.params.MilkyWayIntensity == 2.0 and W6.params.StarsIntensity == 4.0, "night: the Milky Way lowered from the lightmodel's 7")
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
