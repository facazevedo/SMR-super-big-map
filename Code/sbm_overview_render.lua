-- Super Big Map -- overview render-distance patch.
--
-- In overview mode the camera pulls far back, so the engine's default FarZ and
-- shadow ranges clip the now-distant terrain. While overview is active this module
-- pushes FarZ and the shadow ranges out (via the reversible hr table.change/restore)
-- and restores them on exit. Apply(true/false) is driven by the overview-mode flow
-- in sbm_lifecycle; RestoreVanillaBehavior forces the vanilla render distance back.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

local Engine = SuperBigMap.Engine
local Global = Engine.Global
local Config = SuperBigMap.Config or {}

local OVERVIEW_FAR_Z = (type(Config.OVERVIEW_FAR_Z) == "number") and Config.OVERVIEW_FAR_Z or 12000000
-- Sun shadows reach the whole expanded map and no further (sbm_config OverviewShadowRange): with the
-- far plane's range the engine's shadow maths asserted (reShadowmapMath.cpp(183)) when generation
-- switched maps under the overview camera. Measured at dawn: the map's shadows unchanged at 2,000,000.
local OVERVIEW_SHADOW_RANGE = (type(Config.OVERVIEW_SHADOW_RANGE) == "number") and Config.OVERVIEW_SHADOW_RANGE or 2000000
local OVERVIEW_HR_KEY = "SuperBigMapOverview"

local overview_render_distance_active = false
local overview_render_original_hr = false

local OverviewRender = {}

function OverviewRender.IsActive()
	return overview_render_distance_active == true
end

function OverviewRender.Apply(enable)
	local hr = Global("hr")
	if type(hr) ~= "table" then
		return
	end

	if enable then
		if overview_render_distance_active then
			hr.FarZ = OVERVIEW_FAR_Z
			hr.ShadowRangeOverride = OVERVIEW_SHADOW_RANGE
			hr.ShadowFadeOutRangePercent = 0
			return
		end

		overview_render_original_hr = {
			FarZ = hr.FarZ,
			ShadowRangeOverride = hr.ShadowRangeOverride,
			ShadowFadeOutRangePercent = hr.ShadowFadeOutRangePercent,
		}

		local table_api = Global("table")
		local changed = false
		if table_api and type(table_api.change) == "function" then
			changed = pcall(table_api.change, hr, OVERVIEW_HR_KEY, {
				FarZ = OVERVIEW_FAR_Z,
				ShadowRangeOverride = OVERVIEW_SHADOW_RANGE,
				ShadowFadeOutRangePercent = 0,
			})
		end

		if not changed then
			hr.FarZ = OVERVIEW_FAR_Z
			hr.ShadowRangeOverride = OVERVIEW_SHADOW_RANGE
			hr.ShadowFadeOutRangePercent = 0
		end
		overview_render_distance_active = true
	else
		if not overview_render_distance_active then
			return
		end

		local table_api = Global("table")
		local restored = false
		if table_api and type(table_api.restore) == "function" then
			restored = pcall(table_api.restore, hr, OVERVIEW_HR_KEY)
		end

		if not restored and overview_render_original_hr then
			hr.FarZ = overview_render_original_hr.FarZ
			hr.ShadowRangeOverride = overview_render_original_hr.ShadowRangeOverride
			hr.ShadowFadeOutRangePercent = overview_render_original_hr.ShadowFadeOutRangePercent
		end
		overview_render_distance_active = false
		overview_render_original_hr = false
	end
end

-- The game resets eye adaptation (hr.AutoExposureReset) inside ChangeCurrentMapSlot so the new
-- map appears correctly exposed at once. On expanded maps that reset is consumed on a frame
-- before the new scene is rendering, so adaptation starts from a wrong value and eases in over
-- about two seconds: the surface came back washed out or too dark (owner report 2026-09-28;
-- vanilla shows no ramp). Re-issue the same reset once the scene renders. A reset on a settled
-- scene changes nothing (measured), so the second one only covers slow first frames.
OverviewRender.EXPOSURE_RESYNC_FRAMES = { 6, 10 }

function OverviewRender.ResyncExposureAfterMapSwitch(map)
	local hr = Global("hr")
	if type(hr) ~= "table" or type(hr.AutoExposureReset) ~= "number" then return false end
	-- Eye adaptation off: the game's own reset is a no-op too.
	if hr.AutoExposureMode ~= nil and hr.AutoExposureMode ~= 1 then return false end
	local create_thread = Global("CreateRealTimeThread")
	local wait_frame = Global("WaitNextFrame")
	if type(create_thread) ~= "function" or type(wait_frame) ~= "function" then return false end
	create_thread(function()
		for _, frames in ipairs(OverviewRender.EXPOSURE_RESYNC_FRAMES) do
			wait_frame(frames)
			-- Another switch started or finished meanwhile: the game resets for that one.
			if Global("CurrentMap") ~= map or Global("ChangingMap") then return end
			hr.AutoExposureReset = 1
		end
	end)
	return true
end

-- Sky at the expanded zoom-out (owner report 2026-11-06: "the sky is not displaying correctly").
-- The game's physically based sky places the camera at (eye height above the atmosphere base) /
-- AtmospherePlanetScale in its simulated atmosphere, whose top is 10 km. Vanilla's camera zooms out
-- to 600 m and stays below about 525 m over its look-at point, about 4 km up in that atmosphere.
-- The mod's Max Zoom Level lifts it to kilometres, above the top, and the daytime sky turned black
-- like space (noon sky luma 98 at 260 m, 18 at 1000 m, 7 at 1200 m; vanilla 92-122).
--
-- While an expanded surface is current, the planet scale follows the camera: above
-- SKY_MAX_EYE_HEIGHT it grows in proportion to the height, so the simulated camera never rises
-- above where vanilla's can be, and every distance through the atmosphere (the terrain's haze)
-- shrinks by the same factor. At or below that height the lightmodel's own value is untouched.
-- Measured at 1192 m: sky luma 7.4 -> 98.4 with clear terrain. (Shader overrides cannot do this:
-- the atmosphere programs are built before any mod loads; see commit 04149ab.)
OverviewRender.SKY_MAX_EYE_HEIGHT_M = 500
OverviewRender.SKY_SCALE_PARAM = "AtmospherePlanetScale"

local sky_state = { thread = false, map = false, scaled = false, base = false, space = false }

local function SkyEnabled()
	local value = Config.SURFACE_SKY_CLAMP
	if value == nil then return true end
	return value == true
end

-- Pure: the planet scale for a camera at eye_z over an atmosphere base at sea_level (game units),
-- or nil when the lightmodel's own base_scale must stay.
function OverviewRender.SkyScaleFor(eye_z, sea_level, base_scale, max_height_units)
	if type(eye_z) ~= "number" or type(sea_level) ~= "number" or type(base_scale) ~= "number"
		or type(max_height_units) ~= "number" or max_height_units <= 0 or base_scale <= 0 then
		return nil
	end
	local height = eye_z - sea_level
	if height <= max_height_units then return nil end
	local mul_div_round = Global("MulDivRound")
	if type(mul_div_round) == "function" then return mul_div_round(base_scale, height, max_height_units) end
	return math.floor(base_scale * height / max_height_units + 0.5)
end

-- The lightmodel's own planet scale (what vanilla shows), not the value this module last set.
local function LightmodelPlanetScale(map)
	local lm = type(map) == "table" and type(map.CurrentLightmodel) == "table" and map.CurrentLightmodel[1]
	local value = type(lm) == "table" and (lm.atmosphere_planet_scale
		or (type(lm.GetProperty) == "function" and lm:GetProperty("atmosphere_planet_scale")))
	return type(value) == "number" and value > 0 and value or nil
end

-- One frame: set the scale for the current eye, or hand the value back to the lightmodel once
-- the camera is low enough again. Returns the value set, or nil.
function OverviewRender.StepSky(map)
	local get_param, set_param = Global("GetSceneParam"), Global("SetSceneParam")
	local camera_api = Global("camera")
	if type(get_param) ~= "function" or type(set_param) ~= "function"
		or type(camera_api) ~= "table" or type(camera_api.GetEye) ~= "function" then
		return nil
	end
	local base = LightmodelPlanetScale(map)
	local ok_eye, eye = pcall(camera_api.GetEye)
	local ok_sea, sea = pcall(get_param, 1, "AtmosphereSeaLevel")
	local const_tbl = Global("const")
	local guim = type(const_tbl) == "table" and type(const_tbl.Scale) == "table" and const_tbl.Scale.m or 100
	local eye_z = ok_eye and eye and type(eye.z) == "function" and eye:z() or nil
	local scale = base and ok_sea and OverviewRender.SkyScaleFor(eye_z, sea, base,
		OverviewRender.SKY_MAX_EYE_HEIGHT_M * guim)
	if scale then
		-- Compare with the live value, not the one set last: a lightmodel change (a new map, a
		-- dust storm) blends the parameter back towards its own value over game time.
		local ok_live, live = pcall(get_param, 1, OverviewRender.SKY_SCALE_PARAM)
		if not ok_live or live ~= scale then
			pcall(set_param, 1, OverviewRender.SKY_SCALE_PARAM, scale, 0)
		end
		sky_state.scaled = scale
		sky_state.base = base
		return scale
	end
	if sky_state.scaled then
		-- Back within vanilla's range: the lightmodel's value, exactly as it set it.
		pcall(set_param, 1, OverviewRender.SKY_SCALE_PARAM, base or sky_state.base, 0)
		sky_state.scaled = false
	end
	return nil
end

-- The overview of an expanded surface: a hazy map floating in front of a small Mars, with stars
-- and the Milky Way around it, day or night (owner requests 2026-11-06, after the Invisible Terrain
-- mod's asteroid belt: "show the stars and galaxies when in overview mode", then "bring the haze
-- back while showing the stars", then "a small Mars in the background with the floating terrain as
-- if it were a snippet zoomed of the terrain", "completely inside the image of the planet", "a bit
-- down").
--
-- Sky. The overview camera looks steeply down, so past the map's edge it sees the sky below the
-- horizon, which the physically based sky draws as its simulated planet: dark ground under haze.
-- Three values change, only while the overview is settled: the simulated planet shrinks to 10 m
-- (it no longer blocks those rays), the simulated atmosphere is 1.5 km deep instead of 10 km (rays
-- into space cross little air, so space stays near black, while the short path to the terrain still
-- carries the haze), and stars / Milky Way are fixed (SPACE_SKY_STARS / _MILKY_WAY below). The planet
-- scale keeps the zoom-out rule above (SkyScaleFor), so the haze on the map is the zoomed-out one.
-- Measured at noon, 45S120W: terrain colour saturation 58 (1227: 67-79, hazy; 1228's space sky: 72),
-- space luma 37 with a full star field (1227: no stars). 1228's asteroid values (scale 10, 100 km
-- planet) showed the stars but took the haze away; radius 10 m alone left space dusty brown.
--
-- Mars. The game's PlanetMars globe (the colony-site screen's, 10 m across) is placed far behind
-- the map, inside a chain of scaled objects (one object scales to at most 2047%, three nest to
-- 85 km). It is centred on the smallest circle of view that holds all four map corners, so the
-- whole map sits on the globe and the globe sits a little low (the map is wider at the bottom),
-- and it always stays below the map's lowest point. It is never saved (no gofPermanent), never
-- collides, selects or casts shadows, and is removed when the overview is left. With the mod's globe
-- shader (sbm_globe_shader) it carries its own sun (Rotating / Static Mars below); without it the plain
-- entity stands still in the scene's light (GlobeShade below).
OverviewRender.SPACE_SKY_PLANET_RADIUS_M = 10
OverviewRender.SPACE_SKY_ATMOSPHERE_HEIGHT_M = 1500
-- Stars and Milky Way as a camera exposed for a sunlit planet sees them (owner 2026-11-07: "make ...
-- sky realistic", after "is the milky way exaggerated now": it was, at the game's night strength 7
-- with stars at 3 the band's brown dust lanes dominated and the faint stars greyed space). Fixed day
-- and night, so the lightmodel's own night values (up to 7) do not raise them. The Milky Way: 1246's
-- 0.4 was too faint, so "a midterm between those two" (0.4 and 7): 2.0.
OverviewRender.SPACE_SKY_STARS = 4.0
OverviewRender.SPACE_SKY_MILKY_WAY = 2.0
-- The Milky Way beside the globe (owner 2026-11-06: "why I don't see the milky way in the sky behind
-- mars", "the star field doesn't need to move"). The band is fixed in the game's sky (pole altitude
-- 48.1 deg, rotation 200.0 deg in every Martian lightmodel) and fell behind the globe or out of the
-- overview's view. A sweep of 18 orientations at night (45S120W) put it on both sides of the globe,
-- crossing diagonally behind Mars, at pole altitude 90.0 deg and rotation 300.0 deg (tenths of a
-- degree below). Fixed: the star field does not move.
OverviewRender.SPACE_SKY_STARS_POLE_ALT = 900
OverviewRender.SPACE_SKY_STARS_ROTATION = 3000
OverviewRender.GLOBE_ENTITY = "PlanetMars"
OverviewRender.GLOBE_LINK_ENTITY = "InvisibleObject"
OverviewRender.GLOBE_LEVELS = 3
OverviewRender.GLOBE_MAX_SCALE = 2047
OverviewRender.GLOBE_MARGIN = 1.04 -- the corners' angle from the globe's centre, plus 4%
OverviewRender.GLOBE_GAP_FACTOR = 1.5 -- globe surface behind the map: 1.5 x the eye's distance to it

local function SpaceSkyEnabled()
	local value = Config.OVERVIEW_STAR_SKY
	if value == nil then return true end
	return value == true
end

local function GlobeEnabled()
	local value = Config.OVERVIEW_MARS_GLOBE
	if value == nil then return true end
	return value == true
end

local function NumberProperty(lm, id)
	if type(lm) ~= "table" then return nil end
	local value = rawget(lm, id)
	if value == nil then value = lm[id] end
	if value == nil and type(lm.GetProperty) == "function" then
		local ok, v = pcall(lm.GetProperty, lm, id)
		value = ok and v or nil
	end
	return type(value) == "number" and value or nil
end

-- Pure: { {param, lightmodel value, overview value}, ... } for a lightmodel, or nil. zoom_scale is
-- the zoom-out rule's planet scale for the current eye (nil: the lightmodel's own).
function OverviewRender.SpaceSkyParams(lm, guim, zoom_scale)
	local scale = NumberProperty(lm, "atmosphere_planet_scale")
	local radius = NumberProperty(lm, "atmosphere_planet_radius")
	local height = NumberProperty(lm, "atmosphere_height")
	if not scale or not radius or not height then return nil end
	local stars = NumberProperty(lm, "stars_intensity") or 0.0
	local milky_way = NumberProperty(lm, "mw_intensity") or 0.0
	local pole_alt = NumberProperty(lm, "stars_pole_alt") or 481
	local rotation = NumberProperty(lm, "stars_rotation") or 0
	return {
		{ "AtmospherePlanetScale", scale, zoom_scale or scale },
		-- The lightmodel stores lengths in game units; the scene parameters are in metres.
		{ "AtmospherePlanetRadius", math.floor(radius / guim + 0.5), OverviewRender.SPACE_SKY_PLANET_RADIUS_M },
		{ "AtmosphereHeight", math.floor(height / guim + 0.5), OverviewRender.SPACE_SKY_ATMOSPHERE_HEIGHT_M },
		{ "StarsIntensity", stars, OverviewRender.SPACE_SKY_STARS },
		{ "MilkyWayIntensity", milky_way, OverviewRender.SPACE_SKY_MILKY_WAY },
		{ "StarsPoleAlt", pole_alt, OverviewRender.SPACE_SKY_STARS_POLE_ALT },
		{ "StarsRotation", rotation, OverviewRender.SPACE_SKY_STARS_ROTATION },
	}
end

local function SameValue(a, b)
	if type(a) ~= "number" or type(b) ~= "number" then return false end
	return math.abs(a - b) <= 1e-4 * math.max(1, math.abs(b))
end

-- The overview proper: entered and settled (its camera transitions keep the sky they started with).
function OverviewRender.InSettledOverview()
	local is_overview = Global("IsOverviewMode")
	if type(is_overview) ~= "function" then return false end
	local ok, active = pcall(is_overview)
	return ok and active == true and not Global("CameraTransitionThread")
end

local function Guim()
	local const_tbl = Global("const")
	return type(const_tbl) == "table" and type(const_tbl.Scale) == "table" and const_tbl.Scale.m or 100
end

-- Vectors as {x, y, z} number tables (floats), for the pure placement maths.
local function Sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
local function Add(a, b) return { a[1] + b[1], a[2] + b[2], a[3] + b[3] } end
local function Mul(a, k) return { a[1] * k, a[2] * k, a[3] * k } end
local function Dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function Cross(a, b) return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] } end
local function Len(a) return math.sqrt(Dot(a, a)) end
local function Unit(a) local l = Len(a); if l <= 0 then return nil end return Mul(a, 1.0 / l) end
local function Angle(a, b) return math.acos(math.max(-1.0, math.min(1.0, Dot(a, b)))) end

-- Pure: the narrowest cone from the eye that holds every direction (unit vectors): its axis and
-- half-angle. Candidates are the cones through two directions (axis halfway) and through three
-- (axis equally far from all three); the narrowest one containing all wins.
function OverviewRender.EnclosingCone(dirs)
	local best_axis, best_angle = nil, math.huge
	local function try(axis)
		if not axis then return end
		local angle = 0
		for _, d in ipairs(dirs) do angle = math.max(angle, Angle(axis, d)) end
		if angle < best_angle - 1e-9 then best_axis, best_angle = axis, angle end
	end
	for i = 1, #dirs do
		for j = i + 1, #dirs do
			try(Unit(Add(dirs[i], dirs[j])))
			for k = j + 1, #dirs do
				local n = Unit(Cross(Sub(dirs[j], dirs[i]), Sub(dirs[k], dirs[i])))
				if n then
					if Dot(n, dirs[i]) < 0 then n = Mul(n, -1) end
					try(n)
				end
			end
		end
	end
	return best_axis, best_angle
end

-- Pure: where the globe goes for an eye and the map's corners ({x, y, z}, game units). min_z is the
-- map's lowest point. Returns centre {x, y, z} and radius, or nil.
function OverviewRender.GlobePlacement(eye, corners, min_z, margin, gap_factor)
	local dirs = {}
	for _, c in ipairs(corners) do
		local d = Unit(Sub(c, eye))
		if not d then return nil end
		dirs[#dirs + 1] = d
	end
	local axis, angle = OverviewRender.EnclosingCone(dirs)
	if not axis or axis[3] >= 0 then return nil end -- the globe must lie below the eye
	local half = math.min(angle * margin, math.rad(80))
	local s = math.sin(half)
	-- Distance along the axis down to the map's level, then the gap behind it.
	local to_map = (eye[3] - min_z) / -axis[3]
	local gap = to_map * gap_factor
	for _ = 1, 40 do
		local L = (to_map + gap) / (1 - s) -- the near surface is at to_map + gap
		local R = L * s
		local center = Add(eye, Mul(axis, L))
		if center[3] + R < min_z then return center, R end
		gap = gap * 1.25 -- the globe would reach up into the map: push it further back
	end
	return nil
end

local globe_state = { objects = false, renderables = false, extra = false, center = false, radius = false, shade = false,
	angle = false, sun = false, mode = false, terraform_at = false, procedural_failed = false, frozen = false }

-- Admire Mars (sbm_admire_mars) moves the camera to animate the map back into Mars: meanwhile the
-- globe stays where it is instead of following the camera.
function OverviewRender.SetGlobeFrozen(frozen)
	globe_state.frozen = frozen == true
	return globe_state.frozen
end

-- Light on the globe (owner 2026-11-06: "for the planet to become dark, I would need to see the sun
-- rotating and making shadows on the planet behind the scenario, while Mars would not rotate. the sun
-- would translate instead"). The globe stands still. By day the game's own sun lights it from its
-- real direction, so the lit side follows the sun across the sol (east half at dawn, the face at
-- noon, west at dusk: seen live). At night the game lights the scene with its night light from
-- above, which lit the whole face blue; the real sun is then below the horizon, behind Mars, so the
-- face turns dark: a colour modifier follows the sun's height from full light at +3 degrees down to
-- the night shade at -7 degrees. 100 is the engine's neutral modifier (RGB 100,100,100, read from the
-- game). The height comes from the game's time-of-day model on its clock (GetTimeOfDay, sunrise
-- hr.TODSunriseTime 03:50, sunset hr.TODSunsetTime 20:10, peak hr.TODSunMaxElevation 60 deg; the game's
-- IsDarkHour agrees). GetVisualSunDir is the current light's direction (the night light at night),
-- which points down day and night (measured: z -0.53 at 02:04 and at 07:34), so it cannot tell.
OverviewRender.GLOBE_NIGHT_SHADE = 12
OverviewRender.GLOBE_SHADE_FULL_SIN = 0.05 -- about +3 degrees
OverviewRender.GLOBE_SHADE_DARK_SIN = -0.12 -- about -7 degrees

-- Pure: the sine of the sun's height at minute t of the day (0..1439), for sunrise/sunset minutes and
-- the noon elevation (degrees): a sine arch by day, the same arch below the horizon by night.
function OverviewRender.SunHeightSin(t, rise, set, max_deg)
	if type(t) ~= "number" or type(rise) ~= "number" or type(set) ~= "number" or set <= rise then return nil end
	max_deg = type(max_deg) == "number" and max_deg or 60
	local day = set - rise
	local elev
	if t >= rise and t <= set then
		elev = max_deg * math.sin(math.pi * (t - rise) / day)
	else
		local night = 1440 - day
		elev = -max_deg * math.sin(math.pi * ((t - set) % 1440) / night)
	end
	return math.sin(math.rad(elev))
end

local function SunHeightNow()
	local tod, hr = Global("GetTimeOfDay"), Global("hr")
	if type(tod) ~= "function" or type(hr) ~= "table" then return nil end
	local ok, h, m = pcall(tod)
	if not ok or type(h) ~= "number" then return nil end
	local max_elev = type(hr.TODSunMaxElevation) == "number" and hr.TODSunMaxElevation / 60.0 or 60
	return OverviewRender.SunHeightSin(h * 60 + (m or 0), hr.TODSunriseTime, hr.TODSunsetTime, max_elev)
end

-- Pure: the modifier level (GLOBE_NIGHT_SHADE..100) for the sine of the sun's height.
function OverviewRender.GlobeShade(sun_sin)
	if type(sun_sin) ~= "number" then return 100 end
	local lo, hi = OverviewRender.GLOBE_SHADE_DARK_SIN, OverviewRender.GLOBE_SHADE_FULL_SIN
	local t = math.max(0.0, math.min(1.0, (sun_sin - lo) / (hi - lo)))
	t = t * t * (3 - 2 * t)
	local floor = OverviewRender.GLOBE_NIGHT_SHADE
	return math.floor(floor + (100 - floor) * t + 0.5)
end

function OverviewRender.HideGlobe()
	local objects, renderables, extra = globe_state.objects, globe_state.renderables, globe_state.extra
	globe_state.objects, globe_state.renderables, globe_state.extra = false, false, false
	globe_state.center, globe_state.radius, globe_state.shade = false, false, false
	globe_state.angle, globe_state.sun, globe_state.mode, globe_state.terraform_at = false, false, false, false
	local done, is_valid = Global("DoneObject"), Global("IsValid")
	local function remove(o)
		if type(done) == "function" and (type(is_valid) ~= "function" or is_valid(o)) then pcall(done, o) end
	end
	for _, r in ipairs(renderables or {}) do remove(r) end
	for i = #(extra or {}), 1, -1 do remove(extra[i]) end
	if not objects then return false end
	for i = #objects, 1, -1 do remove(objects[i]) end
	return true
end

-- Globe pieces stored in saves (owner 2026-11-07: "old save games should work without any problem").
-- 1233-1240 marked the chain objects as not saved, but the shader meshes (ProcRenderable, an Object)
-- were saved like any building: a 1235 autosave made in the overview held a whole globe, 4 meshes
-- and 3 chain objects (measured; the game's Maps table lists each map twice, by index and by
-- itself, so iterate it with ipairs when counting), which load as a second globe that never goes.
-- Now the globe is taken down before every save (SaveGameStart; the next frame builds it again) and, whenever an expanded surface
-- becomes active, anything an earlier version stored is removed: every unattached chain root -- a
-- Shapeshifter of the globe's entities at 1000% or more (the chain's levels are about 1300%), below
-- the map -- with everything attached to it.
local function CollectTree(o, out)
	out[#out + 1] = o
	local ok, list = pcall(o.GetAttaches, o)
	for _, child in ipairs(ok and type(list) == "table" and list or {}) do CollectTree(child, out) end
end

local function IsStoredGlobeRoot(o)
	local ok_e, entity = pcall(o.GetEntity, o)
	local ok_s, scale = pcall(o.GetScale, o)
	local ok_p, parent = pcall(o.GetParent, o)
	local ok_z, pos = pcall(o.GetPos, o)
	return ok_e and (entity == OverviewRender.GLOBE_ENTITY or entity == OverviewRender.GLOBE_LINK_ENTITY)
		and ok_s and type(scale) == "number" and scale >= 1000 and not (ok_p and parent)
		and ok_z and pos and pos:z() < 0 or false
end

-- True for any piece of a globe (the live one or one a save stored): an object whose topmost parent
-- is a globe chain root. The globe sits off the map below it; it is not terrain decoration.
function OverviewRender.IsGlobePiece(o)
	if type(o) ~= "table" then return false end
	local root, depth = o, 0
	while depth < 16 do
		local ok, parent = pcall(root.GetParent, root)
		if not ok or not parent then break end
		root, depth = parent, depth + 1
	end
	for _, own in ipairs(globe_state.objects or {}) do
		if own == root then return true end
	end
	return IsStoredGlobeRoot(root)
end

function OverviewRender.RemoveSavedGlobes(map)
	if type(map) ~= "table" or type(map.MapForEach) ~= "function" then return 0 end
	local own = {}
	for _, o in ipairs(globe_state.objects or {}) do own[o] = true end
	local roots = {}
	map:MapForEach("map", "Shapeshifter", function(o)
		if own[o] then return end
		if IsStoredGlobeRoot(o) then
			roots[#roots + 1] = o
		end
	end)
	local pieces = {}
	for _, root in ipairs(roots) do CollectTree(root, pieces) end
	local done, is_valid = Global("DoneObject"), Global("IsValid")
	for i = #pieces, 1, -1 do
		if type(done) == "function" and (type(is_valid) ~= "function" or is_valid(pieces[i])) then pcall(done, pieces[i]) end
	end
	return #pieces
end

-- Per-level scale (percent) for a total ratio, the fewest levels within the engine's cap.
function OverviewRender.GlobeScales(ratio)
	local levels = 1
	while levels < OverviewRender.GLOBE_LEVELS and 100.0 * ratio ^ (1.0 / levels) > OverviewRender.GLOBE_MAX_SCALE do
		levels = levels + 1
	end
	local per = math.floor(100.0 * ratio ^ (1.0 / levels) + 0.5)
	if per > OverviewRender.GLOBE_MAX_SCALE or per < 1 then return nil end
	local scales = {}
	for i = 1, levels do scales[i] = per end
	return scales
end

-- The two Mars backgrounds (owner 2026-11-06):
--   Rotating Mars -- "the sun should shine only from one side and mars should rotate in the speed that
--     when a day completes, the planet has fully rotated", "maybe the sun can shine from the left side",
--     "at noon the sun should shine directly at the scenario's longitude". The sun stays on the left;
--     Mars turns once per sol with game time (so with the chosen game speed), prograde, and at noon
--     the colony's longitude faces the sun.
--   Static Mars -- "the sun will translate and mars will stay static", "the longitude of mars in the
--     center of the screen should be the longitude of the scenario", "at noon the sun should be
--     shining exactly from my back". Mars stands with the colony's meridian facing the camera; the sun
--     circles Mars's axis once per sol: from behind the camera at noon, from the left (west) at dusk,
--     behind Mars at midnight, from the right (east) at dawn.
-- Engine facts (measured live): rotating +a about +Z turns +X into +Y (an angle around the axis
-- grows by a); on screen, with the overview camera looking along +Y, +X is to the LEFT; the PlanetMars
-- model has its north pole on +Z and a point of longitude L (degrees east) at angle -L around the axis
-- (PlanetObject.fx: atan2(y, x) against -longitude). g_CurrentMapParams.longitude is in degrees east
-- (-120 at 120W) and is saved with the game.

-- Pure: minute of the sol (0..1440): the game clock's hour and minute, plus the fraction of the
-- current minute from game time (the clock's minutes tick every MinuteDuration from DayStart).
-- DayStart alone is not midnight on the first sol: the game sets it at each new sol's 00:00, and
-- sol 1 starts in the morning (measured: 498 minutes after DayStart at 14:18 on sol 1).
function OverviewRender.DayMinute(hour, minute, game_time, day_start, minute_ms)
	if type(hour) ~= "number" then return nil end
	local fraction = 0
	if type(game_time) == "number" and type(day_start) == "number" and type(minute_ms) == "number" and minute_ms > 0 then
		-- + 0.0: the engine's Lua divides integers as integers (the fraction was always 0, so Rotating
		-- Mars turned in steps once per game minute: owner 2026-11-07 "now it is jumping").
		fraction = ((game_time - day_start) % minute_ms + 0.0) / minute_ms
	end
	return (hour * 60 + (minute or 0) + fraction) % 1440
end

-- The globe seen side-on, like the game's own Mars in the Options menu's film (owner 2026-11-07: "the
-- dynamic background of the options menu has everything that I need"; that film is pre-rendered,
-- Movies/GreenPlanet.ivf, so the live globe is posed like it): the pole points up the screen instead
-- of up into the sky above the map. Seen from the map's steep overview camera the pole on world +Z
-- showed the high north -- mostly ice once terraformed.
--   Static Mars: the colony's own point (latitude and longitude) faces the camera, north up.
--   Rotating Mars: the equator across the middle, the colony facing the sun (on the left) at noon and
--   turning once per sol about the pole.
-- Pure: the colony's point and local north on the PlanetMars model (north pole +Z, longitude L at
-- angle -L; the game's latitude counts south as positive: 45S is 45).
function OverviewRender.ModelColonyFrame(latitude, longitude)
	local phi = math.rad(-(type(latitude) == "number" and latitude or 0))
	local az = math.rad(-(type(longitude) == "number" and longitude or 0))
	local c = { math.cos(phi) * math.cos(az), math.cos(phi) * math.sin(az), math.sin(phi) }
	local n = { -math.sin(phi) * math.cos(az), -math.sin(phi) * math.sin(az), math.cos(phi) }
	return c, n
end

-- Pure: the rotation (rows of a 3x3 matrix) taking a to A and b to B (each pair unit, a _|_ b, A _|_ B).
function OverviewRender.RotationFromPairs(a, b, A, B)
	local w, W = Cross(a, b), Cross(A, B)
	local m = {}
	for i = 1, 3 do
		m[i] = {}
		for j = 1, 3 do m[i][j] = A[i] * a[j] + B[i] * b[j] + W[i] * w[j] end
	end
	return m
end

-- Rotating Mars's sun (owner 2026-11-07: "can the sun be on the left but a bit to outside the
-- screen so that the shadow is only in like 15% of the planet at the right"): on the left and in
-- front, at the phase angle that lights this share of the disc seen ((1 + cos a) / 2 = 0.85: about
-- 46 degrees from the line of sight), instead of straight from the left (half the disc dark).
OverviewRender.GLOBE_ROTATING_LIT = 0.85

-- Pure: the direction towards Rotating Mars's sun, for F the unit direction from the globe towards
-- the camera: F turned towards the screen's left (+X without its part along F).
function OverviewRender.RotatingSunToward(F)
	local c = 2 * OverviewRender.GLOBE_ROTATING_LIT - 1
	local left = Unit(Sub({ 1.0, 0.0, 0.0 }, Mul(F, F[1]))) or { 1.0, 0.0, 0.0 }
	return Unit(Add(Mul(F, c), Mul(left, math.sqrt(math.max(0, 1 - c * c))))) or left
end

-- Pure: the globe's orientation (a rotation matrix) for a mode, the colony's latitude and longitude,
-- the eye and the globe's centre (world), the minute of the sol and noon.
function OverviewRender.GlobeOrientation(mode, latitude, longitude, eye, center, minute, noon)
	local F = Unit(Sub(eye, center)) or { 0.0, -1.0, 0.0 } -- towards the camera
	local U = Unit(Sub({ 0.0, 0.0, 1.0 }, Mul(F, F[3]))) or { 0.0, 0.0, 1.0 } -- up the screen
	local c, n = OverviewRender.ModelColonyFrame(latitude, longitude)
	if mode == "rotating" then
		local S = OverviewRender.RotatingSunToward(F) -- towards the sun: front left
		local Sp = Unit(Sub(S, Mul(U, Dot(S, U)))) or S
		local Q = Cross(U, Sp) -- into the screen, a quarter turn on
		local th = 0
		if type(minute) == "number" and type(noon) == "number" then th = -2 * math.pi * (minute - noon) / 1440 end
		-- At noon towards the sun; a quarter sol later a quarter turn on, and so on.
		local H = Add(Mul(Sp, math.cos(th)), Mul(Q, math.sin(th)))
		local phi = math.rad(-(type(latitude) == "number" and latitude or 0))
		local D = Add(Mul(H, math.cos(phi)), Mul(U, math.sin(phi)))
		local N = Add(Mul(H, -math.sin(phi)), Mul(U, math.cos(phi)))
		return OverviewRender.RotationFromPairs(c, n, D, N)
	end
	return OverviewRender.RotationFromPairs(c, n, F, U)
end

-- Pure: a rotation matrix as the engine's axis (unit) and angle (radians), +angle about +Z turning +X
-- into +Y (measured).
function OverviewRender.AxisAngle(m)
	local tr = m[1][1] + m[2][2] + m[3][3]
	local angle = math.acos(math.max(-1.0, math.min(1.0, (tr - 1) / 2)))
	if angle < 1e-7 then return { 0.0, 0.0, 1.0 }, 0.0 end
	if math.pi - angle < 1e-4 then
		local x = math.sqrt(math.max(0, (m[1][1] + 1) / 2))
		local y = math.sqrt(math.max(0, (m[2][2] + 1) / 2))
		local z = math.sqrt(math.max(0, (m[3][3] + 1) / 2))
		if x >= y and x >= z then
			y = (m[1][2] >= 0) and y or -y; z = (m[1][3] >= 0) and z or -z
		elseif y >= z then
			x = (m[1][2] >= 0) and x or -x; z = (m[2][3] >= 0) and z or -z
		else
			x = (m[1][3] >= 0) and x or -x; y = (m[2][3] >= 0) and y or -y
		end
		return Unit({ x, y, z }) or { 0.0, 0.0, 1.0 }, angle
	end
	local s = 2 * math.sin(angle)
	return { (m[3][2] - m[2][3]) / s, (m[1][3] - m[3][1]) / s, (m[2][1] - m[1][2]) / s }, angle
end

-- Pure: the direction the sun's light travels (world axes) for a mode. view is the unit direction
-- from the eye to the globe's centre.
function OverviewRender.GlobeSun(mode, view, minute, noon)
	if type(view) ~= "table" then return { -1.0, 0.0, 0.0 } end
	if mode == "rotating" then return Mul(OverviewRender.RotatingSunToward(Mul(view, -1)), -1) end -- from the front left
	if type(minute) ~= "number" or type(noon) ~= "number" then return { view[1], view[2], view[3] } end
	-- The sun circles in the plane of the view and the screen's horizontal: along the view (from
	-- behind the camera) at noon, towards the screen's right (from the left, the west) at dusk,
	-- against the view (from behind Mars: the face seen goes dark) at midnight, from the right at
	-- dawn. (Turning about Mars's own axis instead kept the steep noon height all sol and lit the
	-- face seen at midnight: measured live at 06:22.) The screen's right is cross(+Z, view), which
	-- is -X for the overview camera looking along +Y.
	local a = math.rad(360.0 * (minute - noon) / 1440)
	local right = Unit(Cross({ 0.0, 0.0, 1.0 }, view)) or { -1.0, 0.0, 0.0 }
	local c, s = math.cos(a), math.sin(a)
	return { view[1] * c + right[1] * s, view[2] * c + right[2] * s, view[3] * c + right[3] * s }
end

local function CreateGlobe(map, center, radius, procedural)
	local place, pt = Global("PlaceObject"), Global("point")
	local const_tbl = Global("const")
	local bsphere = Global("GetEntityBSphere")
	if type(place) ~= "function" or type(pt) ~= "function" or type(const_tbl) ~= "table" then return false end
	local entity_radius = 1000
	if type(bsphere) == "function" then
		local ok, _, r = pcall(bsphere, OverviewRender.GLOBE_ENTITY)
		if ok and type(r) == "number" and r > 0 then entity_radius = r end
	end
	local scales = OverviewRender.GlobeScales(radius / entity_radius)
	if not scales then return false end
	local ef = (const_tbl.efCollision or 0) + (const_tbl.efApplyToGrids or 0) + (const_tbl.efSelectable or 0)
		+ (const_tbl.efSunShadow or 0) + (const_tbl.efLightShadow or 0)
	local objects, parent = {}, false
	for i, scale in ipairs(scales) do
		local o = place("Shapeshifter", nil, map)
		if not o then break end
		objects[#objects + 1] = o
		local leaf = i == #scales
		o:ChangeEntity((leaf and not procedural) and OverviewRender.GLOBE_ENTITY or OverviewRender.GLOBE_LINK_ENTITY)
		o:ClearEnumFlags(ef)
		if const_tbl.gofPermanent then o:ClearGameFlags(const_tbl.gofPermanent) end
		o:SetScale(scale)
		if parent then parent:Attach(o) else
			o:SetPos(pt(math.floor(center[1] + 0.5), math.floor(center[2] + 0.5), math.floor(center[3] + 0.5)))
			o:SetAxis(pt(0, 0, 4096))
		end
		parent = o
	end
	globe_state.objects = objects
	if procedural and parent then
		local shader = SuperBigMap.GlobeShader
		local ok, list, extra = pcall(shader.Build, map, parent)
		if ok and type(list) == "table" and #list > 0 then
			globe_state.renderables = list
			globe_state.extra = type(extra) == "table" and extra or false
		else
			-- No shader globe: the plain entity, lit by the scene.
			for _, r in ipairs(ok and list or {}) do pcall(Global("DoneObject"), r) end
			parent:ChangeEntity(OverviewRender.GLOBE_ENTITY)
			globe_state.procedural_failed = tostring(ok and "no meshes" or list)
		end
	end
	return #objects == #scales
end

local function XYZ(p) return { p:x() + 0.0, p:y() + 0.0, p:z() + 0.0 } end

local function ColonyLongitude()
	local params = Global("g_CurrentMapParams")
	local v = type(params) == "table" and params.longitude or nil
	return type(v) == "number" and v or 0
end

local function DayMinuteNow()
	local tod = Global("GetTimeOfDay")
	if type(tod) ~= "function" then return nil end
	local ok, h, mi = pcall(tod)
	if not ok or type(h) ~= "number" then return nil end
	local game_time, const_tbl = Global("GameTime"), Global("const")
	return OverviewRender.DayMinute(h, mi, type(game_time) == "function" and game_time() or nil, Global("DayStart"),
		type(const_tbl) == "table" and const_tbl.MinuteDuration or nil)
end

local function NoonMinute()
	local hr = Global("hr")
	if type(hr) == "table" and type(hr.TODSunriseTime) == "number" and type(hr.TODSunsetTime) == "number" then
		return (hr.TODSunriseTime + hr.TODSunsetTime) / 2.0
	end
	return 720
end

-- One overview frame of the globe: placed once (again when the view or the mode changes), turned and
-- lit for its mode.
function OverviewRender.StepGlobe(map)
	if not GlobeEnabled() then OverviewRender.HideGlobe() return nil end
	local camera_api, terrain_api = Global("camera"), Global("terrain")
	if type(camera_api) ~= "table" or type(terrain_api) ~= "table" or type(terrain_api.GetMapSize) ~= "function"
		or type(terrain_api.GetHeight) ~= "function" then return nil end
	local pt = Global("point")
	local w, h = terrain_api.GetMapSize(map)
	local eye = camera_api.GetEye()
	if not (eye and type(w) == "number" and type(h) == "number" and type(pt) == "function") then return nil end
	local corners, min_z = {}, math.huge
	for _, c in ipairs({ { 0, 0 }, { w, 0 }, { 0, h }, { w, h } }) do
		local cx, cy = math.min(math.max(c[1], 0), w - 1), math.min(math.max(c[2], 0), h - 1)
		local z = terrain_api.GetHeight(map, pt(cx, cy)) or 0
		corners[#corners + 1] = { cx + 0.0, cy + 0.0, z + 0.0 }
		min_z = math.min(min_z, z)
	end
	local center_z = terrain_api.GetHeight(map, pt(w // 2, h // 2)) or min_z
	min_z = math.min(min_z, center_z) - 200 * Guim() -- below the map's corners and centre, with room
	local eye3 = XYZ(eye)
	local center, radius
	if globe_state.frozen and globe_state.objects and globe_state.center then
		center, radius = globe_state.center, globe_state.radius
	else
		center, radius = OverviewRender.GlobePlacement(eye3, corners, min_z, OverviewRender.GLOBE_MARGIN,
			OverviewRender.GLOBE_GAP_FACTOR)
		if not center then OverviewRender.HideGlobe() return nil end
	end
	local mode = OverviewRender.BackgroundMode()
	local shader = SuperBigMap.GlobeShader
	local procedural = type(shader) == "table" and type(shader.Ensure) == "function" and shader.Ensure() == true
	local moved = not globe_state.center or Len(Sub(center, globe_state.center)) > 100 * Guim()
		or math.abs(radius - globe_state.radius) > 0.002 * radius
	if moved or not globe_state.objects or globe_state.mode ~= mode then
		OverviewRender.HideGlobe()
		CreateGlobe(map, center, radius, procedural)
		globe_state.center, globe_state.radius, globe_state.mode = center, radius, mode
	end
	local objects = globe_state.objects
	local root, leaf = objects and objects[1], objects and objects[#objects]
	local minute, noon = DayMinuteNow(), NoonMinute()
	local params = Global("g_CurrentMapParams")
	local latitude = type(params) == "table" and type(params.latitude) == "number" and params.latitude or 0
	local orientation = OverviewRender.GlobeOrientation(mode, latitude, ColonyLongitude(), eye3, center, minute, noon)
	local axis, rad = OverviewRender.AxisAngle(orientation)
	local key = string.format("%d,%d,%d,%d", math.floor(axis[1] * 4096 + 0.5), math.floor(axis[2] * 4096 + 0.5),
		math.floor(axis[3] * 4096 + 0.5), math.floor(math.deg(rad) * 60 + 0.5))
	if root and key ~= globe_state.angle then
		root:SetAxis(pt(math.floor(axis[1] * 4096 + 0.5), math.floor(axis[2] * 4096 + 0.5), math.floor(axis[3] * 4096 + 0.5)))
		root:SetAngle(math.floor(math.deg(rad) * 60 + 0.5), 0)
		globe_state.angle = key
	end
	local renderables = globe_state.renderables
	if renderables then
		local sun = OverviewRender.GlobeSun(mode, Unit(Sub(center, eye3)), minute, noon)
		local last = globe_state.sun
		if not last or Dot(sun, last) < 0.99999 then
			pcall(shader.SetLight, renderables, sun, center, radius, Guim())
			globe_state.sun = sun
		end
		local now = Global("RealTime")
		now = type(now) == "function" and now() or 0
		if not globe_state.terraform_at or now - globe_state.terraform_at > 5000 or now < globe_state.terraform_at then
			pcall(shader.SetTerraform, renderables, shader.Terraform())
			globe_state.terraform_at = now
		end
	elseif leaf and mode == "static" then
		-- The plain globe (no shader): the scene's light, dark at night.
		local rgb = Global("RGB")
		local shade = OverviewRender.GlobeShade(SunHeightNow())
		if type(rgb) == "function" and shade ~= globe_state.shade then
			leaf:SetColorModifier(rgb(shade, shade, shade))
			globe_state.shade = shade
		end
	end
	return center, radius
end

-- Options -> Mods -> Super Big Map -> Background (sbm_background_option): "classic", "rotating" or
-- "static" (Static Mars without the option module). Read every frame, so a change applies as soon
-- as the options are applied.
function OverviewRender.BackgroundMode()
	local option = SuperBigMap.BackgroundOption
	if type(option) ~= "table" or type(option.Mode) ~= "function" then return "static" end
	local ok, mode = pcall(option.Mode)
	if ok and (mode == "classic" or mode == "rotating" or mode == "static") then return mode end
	return "static"
end

-- How the globe is built right now (diagnostics and the release check): chain objects, shader meshes
-- (planet and clouds), extra objects (the cloud holder), the mode, and why a shader build fell back.
function OverviewRender.GlobeStatus()
	local function n(t) return type(t) == "table" and #t or 0 end
	local c = globe_state.center
	return { objects = n(globe_state.objects), renderables = n(globe_state.renderables), extra = n(globe_state.extra),
		mode = globe_state.mode or false, procedural_failed = globe_state.procedural_failed or false,
		center = c and { c[1], c[2], c[3] } or false, radius = globe_state.radius or false, frozen = globe_state.frozen }
end

-- The colony's terraforming changed (the temporary Complete Terraforming button): read it on the
-- next frame instead of within five seconds.
function OverviewRender.RefreshGlobeTerraform()
	globe_state.terraform_at = false
	return true
end

function OverviewRender.MarsBackground()
	return OverviewRender.BackgroundMode() ~= "classic"
end

-- Classic: the zoom-out rule's planet scale goes back to the lightmodel's (the published overview
-- had no sky change at all).
function OverviewRender.ReleaseZoomSky(map)
	if not sky_state.scaled then return false end
	local set_param = Global("SetSceneParam")
	local base = LightmodelPlanetScale(map) or sky_state.base
	if type(set_param) == "function" and base then pcall(set_param, 1, OverviewRender.SKY_SCALE_PARAM, base, 0) end
	sky_state.scaled = false
	return true
end

-- One overview frame: the sky, re-set whenever a lightmodel blend moved a value back.
function OverviewRender.StepSpaceSky(map)
	local get_param, set_param = Global("GetSceneParam"), Global("SetSceneParam")
	if type(get_param) ~= "function" or type(set_param) ~= "function" then return nil end
	local lm = type(map) == "table" and type(map.CurrentLightmodel) == "table" and map.CurrentLightmodel[1]
	local zoom_scale = nil
	local camera_api = Global("camera")
	local base = NumberProperty(lm, "atmosphere_planet_scale")
	if base and type(camera_api) == "table" and type(camera_api.GetEye) == "function" then
		local ok_eye, eye = pcall(camera_api.GetEye)
		local ok_sea, sea = pcall(get_param, 1, "AtmosphereSeaLevel")
		local eye_z = ok_eye and eye and type(eye.z) == "function" and eye:z() or nil
		zoom_scale = ok_sea and OverviewRender.SkyScaleFor(eye_z, sea, base, OverviewRender.SKY_MAX_EYE_HEIGHT_M * Guim()) or nil
	end
	local params = OverviewRender.SpaceSkyParams(lm, Guim(), zoom_scale)
	if not params then return nil end
	local set = {}
	for _, p in ipairs(params) do
		local ok, live = pcall(get_param, 1, p[1])
		if not ok or not SameValue(live, p[3]) then pcall(set_param, 1, p[1], p[3], 0) end
		set[p[1]] = p[3]
	end
	sky_state.space = set
	return set
end

-- Out of the overview: the globe goes, and each value this module still holds goes back to the
-- lightmodel's own. A value the game has already changed again (another map's lightmodel) is left
-- to the game.
function OverviewRender.RestoreSpaceSky(map)
	OverviewRender.HideGlobe()
	local set = sky_state.space
	sky_state.space = false
	if not set then return false end
	local get_param, set_param = Global("GetSceneParam"), Global("SetSceneParam")
	if type(get_param) ~= "function" or type(set_param) ~= "function" then return false end
	local lm = type(map) == "table" and type(map.CurrentLightmodel) == "table" and map.CurrentLightmodel[1]
	local params = OverviewRender.SpaceSkyParams(lm, Guim())
	if not params then return false end
	for _, p in ipairs(params) do
		local ok, live = pcall(get_param, 1, p[1])
		if set[p[1]] ~= nil and ok and SameValue(live, set[p[1]]) then pcall(set_param, 1, p[1], p[2], 0) end
	end
	return true
end

-- The far map at the expanded zoom-out (owner request 2026-11-06, after the sky fix). Outside the
-- overview hr.FarZ stays at vanilla's 7 km, so at the extended zoom the far part of the map was not
-- drawn (a dark band above the terrain). Beyond vanilla's zoom range (600 m to the look-at point)
-- FarZ ramps up to reach the farthest map corner by 1200 m; within vanilla's range it is vanilla's
-- value. The overview keeps its own FarZ (Apply above). The camera itself is never moved: the owner
-- wants to be free to zoom out past the map's edge and see it (a 1217-1222 pull-in was removed).
OverviewRender.VIEW_VANILLA_MAX_DIST_M = 600
OverviewRender.VIEW_FARZ_RAMP_M = 600
OverviewRender.VIEW_FARZ_STEP = 50000
local VIEW_FARZ_KEY = "SuperBigMapZoomFarZ"

local view_state = { farz = false }

local function ViewEnabled()
	local value = Config.ZOOM_FAR_TERRAIN
	if value == nil then return true end
	return value == true
end

-- Pure: the FarZ for an eye at (ex, ey, ez) that is dist from its look-at point, on a w x h map.
-- vanilla_far within vanilla's zoom range; beyond it a ramp to the farthest map corner.
function OverviewRender.ViewFarZ(ex, ey, ez, dist, w, h, vanilla_far, guim)
	local vanilla_dist = OverviewRender.VIEW_VANILLA_MAX_DIST_M * guim
	local k = (dist - vanilla_dist) / (OverviewRender.VIEW_FARZ_RAMP_M * guim)
	if k <= 0 then return vanilla_far end
	k = math.min(k, 1.0)
	local far = 0
	for _, c in ipairs({ { 0, 0 }, { w, 0 }, { 0, h }, { w, h } }) do
		local dx, dy = c[1] - ex, c[2] - ey
		far = math.max(far, math.sqrt(dx * dx + dy * dy + ez * ez))
	end
	if far <= vanilla_far then return vanilla_far end
	local step = OverviewRender.VIEW_FARZ_STEP
	local value = vanilla_far + k * (far - vanilla_far)
	return math.floor((value + step - 1) / step) * step
end

local function RestoreViewFarZ()
	local hr, table_api = Global("hr"), Global("table")
	if view_state.farz and type(hr) == "table" and table_api and type(table_api.restore) == "function" then
		pcall(table_api.restore, hr, VIEW_FARZ_KEY, true)
	end
	view_state.farz = false
end

-- One frame of the far-plane distance. Returns the FarZ in effect for this module, or nil.
function OverviewRender.StepView(map)
	if not ViewEnabled() then return nil end
	local camera_api, rts = Global("camera"), Global("cameraRTS")
	local is_overview = Global("IsOverviewMode")
	if type(camera_api) ~= "table" or type(rts) ~= "table" or type(rts.GetPosLookAt) ~= "function" then
		return nil
	end
	-- The overview and its camera transitions use the overview's own FarZ.
	if (type(is_overview) == "function" and is_overview()) or Global("CameraTransitionThread") then
		return nil
	end
	local terrain_api = Global("terrain")
	if type(terrain_api) ~= "table" or type(terrain_api.GetMapSize) ~= "function" then return nil end
	local w, h = terrain_api.GetMapSize(map)
	local eye = camera_api.GetEye()
	local _, lookat = rts.GetPosLookAt()
	if not (eye and lookat and type(w) == "number" and type(h) == "number") then return nil end
	local ex, ey, ez = eye:x(), eye:y(), eye:z()
	local dx, dy, dz = ex - lookat:x(), ey - lookat:y(), ez - lookat:z()
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	local const_tbl = Global("const")
	local guim = type(const_tbl) == "table" and type(const_tbl.Scale) == "table" and const_tbl.Scale.m or 100
	local hr, table_api = Global("hr"), Global("table")
	if type(hr) ~= "table" or not table_api or type(table_api.change) ~= "function" then return nil end
	local base = view_state.farz and view_state.farz.base or hr.FarZ
	if type(base) ~= "number" then return nil end
	local farz = OverviewRender.ViewFarZ(ex, ey, ez, dist, w, h, base, guim)
	if farz > base then
		if not view_state.farz or view_state.farz.value ~= farz then
			pcall(table_api.change, hr, VIEW_FARZ_KEY, { FarZ = farz })
			view_state.farz = { base = base, value = farz }
		end
		return farz
	elseif view_state.farz then
		RestoreViewFarZ()
	end
	return nil
end

function OverviewRender.StopView()
	RestoreViewFarZ()
end

function OverviewRender.ViewStatus()
	return { farz = view_state.farz and view_state.farz.value or false }
end

-- One frame of Admire Mars (sbm_admire_mars): its button and, while the map is hidden, the near plane.
local function AdmireStep(available)
	local admire = SuperBigMap.AdmireMars
	if type(admire) == "table" and type(admire.Step) == "function" then pcall(admire.Step, available) end
end

function OverviewRender.StopSky()
	OverviewRender.StopView()
	AdmireStep(false)
	local thread = sky_state.thread
	sky_state.thread, sky_state.map = false, false
	local delete_thread = Global("DeleteThread")
	if thread and type(delete_thread) == "function" and thread ~= Global("CurrentThread") then
		pcall(delete_thread, thread)
	end
	OverviewRender.RestoreSpaceSky(Global("CurrentMap"))
	if sky_state.scaled then
		local set_param = Global("SetSceneParam")
		local base = LightmodelPlanetScale(Global("CurrentMap")) or sky_state.base
		if type(set_param) == "function" and base then
			pcall(set_param, 1, OverviewRender.SKY_SCALE_PARAM, base, 0)
		end
		sky_state.scaled = false
	end
end

-- On for an expanded surface, off (lightmodel value restored) for every other map.
function OverviewRender.ApplySkyForMap(map, environment, is_expanded)
	if not ((SkyEnabled() or ViewEnabled() or SpaceSkyEnabled()) and map and environment == "Surface"
		and is_expanded == true) then
		OverviewRender.StopSky()
		return false
	end
	if sky_state.thread and sky_state.map == map then return true end
	OverviewRender.StopSky()
	pcall(OverviewRender.RemoveSavedGlobes, map)
	local create_thread, wait_frame = Global("CreateRealTimeThread"), Global("WaitNextFrame")
	if type(create_thread) ~= "function" or type(wait_frame) ~= "function" then return false end
	sky_state.map = map
	sky_state.thread = create_thread(function()
		while sky_state.map == map and Global("CurrentMap") == map do
			if not Global("ChangingMap") then
				-- Far plane, then the sky (both follow the camera, neither moves it). In the
				-- overview the sky is space; elsewhere the zoom-out sky.
				OverviewRender.StepView(map)
				if SpaceSkyEnabled() and OverviewRender.InSettledOverview() then
					if OverviewRender.MarsBackground() then
						OverviewRender.StepSpaceSky(map)
						pcall(OverviewRender.StepGlobe, map)
						AdmireStep(globe_state.objects and true or false)
					else
						AdmireStep(false)
						-- Background: Classic -- the overview as published, the game's own sky.
						if sky_state.space or globe_state.objects then OverviewRender.RestoreSpaceSky(map) end
						OverviewRender.ReleaseZoomSky(map)
					end
				else
					AdmireStep(false)
					if sky_state.space or globe_state.objects then OverviewRender.RestoreSpaceSky(map) end
					if SkyEnabled() then OverviewRender.StepSky(map) end
				end
			end
			wait_frame(1)
		end
		if sky_state.map == map then
			sky_state.thread = false
			OverviewRender.StopSky()
		end
	end)
	return true
end

function OverviewRender.SkyStatus()
	return { active = sky_state.thread and true or false, scaled = sky_state.scaled, base = sky_state.base,
		space = sky_state.space and true or false }
end

-- Enabling the mod does not force the extended render distance on; that is driven
-- by entering overview mode. Disabling the mod restores the vanilla render distance.
function OverviewRender.ApplyModBehavior()
end

function OverviewRender.RestoreVanillaBehavior()
	OverviewRender.Apply(false)
	OverviewRender.StopSky()
end

SuperBigMap.OverviewRender = OverviewRender

-- Never save the globe: take it down before the game is saved (DoSaveGame sends SaveGameStart before
-- gathering the map's objects); the next overview frame builds it again.
local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.overview_globe_save_hook ~= true and type(Engine.ChainOnMsg) == "function" then
	State.overview_globe_save_hook = true
	Engine.ChainOnMsg("SaveGameStart", function()
		local live = SuperBigMap.OverviewRender
		if live and type(live.HideGlobe) == "function" then pcall(live.HideGlobe) end
	end)
end
