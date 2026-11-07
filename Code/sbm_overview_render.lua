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
			hr.ShadowRangeOverride = OVERVIEW_FAR_Z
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
				ShadowRangeOverride = OVERVIEW_FAR_Z,
				ShadowFadeOutRangePercent = 0,
			})
		end

		if not changed then
			hr.FarZ = OVERVIEW_FAR_Z
			hr.ShadowRangeOverride = OVERVIEW_FAR_Z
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

-- Stars and the Milky Way around the map in the overview (owner request 2026-11-06: "I want the
-- sky to show stars and the galaxies when in overview mode", like the Invisible Terrain mod's
-- asteroid belt). The overview camera looks steeply down, so past the map's edge it sees the sky
-- below the horizon: the simulated planet and the near-black ground under the haze. The asteroid
-- lightmodel shows space there because its camera is far above a small planet (planet scale 10,
-- radius 100 km). While the expanded surface is in the overview (camera settled), the same two
-- values put the simulated camera in space, and stars / Milky Way are at least vanilla's night
-- strength (TheMartian/ColdWave nights: 3 and 7), day or night. Only the sky changes; the
-- lightmodel itself (terrain light, colors, time of day) stays. Measured at noon, 45S120W: a dark
-- surround (rgb 21,30,37) became a star field. Leaving the overview hands every value back.
OverviewRender.SPACE_SKY_PLANET_SCALE = 10
OverviewRender.SPACE_SKY_PLANET_RADIUS_M = 100000
OverviewRender.SPACE_SKY_MIN_STARS = 3.0
OverviewRender.SPACE_SKY_MIN_MILKY_WAY = 7.0

local function SpaceSkyEnabled()
	local value = Config.OVERVIEW_STAR_SKY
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

-- Pure: { {param, lightmodel value, overview value}, ... } for a lightmodel, or nil.
function OverviewRender.SpaceSkyParams(lm, guim)
	local scale = NumberProperty(lm, "atmosphere_planet_scale")
	local radius = NumberProperty(lm, "atmosphere_planet_radius")
	if not scale or not radius then return nil end
	local stars = NumberProperty(lm, "stars_intensity") or 0.0
	local milky_way = NumberProperty(lm, "mw_intensity") or 0.0
	return {
		{ "AtmospherePlanetScale", scale, OverviewRender.SPACE_SKY_PLANET_SCALE },
		-- The lightmodel stores the radius in game units; the scene parameter is in metres.
		{ "AtmospherePlanetRadius", math.floor(radius / guim + 0.5), OverviewRender.SPACE_SKY_PLANET_RADIUS_M },
		{ "StarsIntensity", stars, math.max(stars, OverviewRender.SPACE_SKY_MIN_STARS) },
		{ "MilkyWayIntensity", milky_way, math.max(milky_way, OverviewRender.SPACE_SKY_MIN_MILKY_WAY) },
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

-- One overview frame: the space sky, re-set whenever a lightmodel blend moved a value back.
function OverviewRender.StepSpaceSky(map)
	local get_param, set_param = Global("GetSceneParam"), Global("SetSceneParam")
	if type(get_param) ~= "function" or type(set_param) ~= "function" then return nil end
	local lm = type(map) == "table" and type(map.CurrentLightmodel) == "table" and map.CurrentLightmodel[1]
	local params = OverviewRender.SpaceSkyParams(lm, Guim())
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

-- Out of the overview: each value this module still holds goes back to the lightmodel's own. A
-- value the game has already changed again (another map's lightmodel) is left to the game.
function OverviewRender.RestoreSpaceSky(map)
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

function OverviewRender.StopSky()
	OverviewRender.StopView()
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
					OverviewRender.StepSpaceSky(map)
				else
					if sky_state.space then OverviewRender.RestoreSpaceSky(map) end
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
