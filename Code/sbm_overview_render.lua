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

local sky_state = { thread = false, map = false, scaled = false, base = false }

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

function OverviewRender.StopSky()
	local thread = sky_state.thread
	sky_state.thread, sky_state.map = false, false
	local delete_thread = Global("DeleteThread")
	if thread and type(delete_thread) == "function" and thread ~= Global("CurrentThread") then
		pcall(delete_thread, thread)
	end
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
	if not (SkyEnabled() and map and environment == "Surface" and is_expanded == true) then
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
			if not Global("ChangingMap") then OverviewRender.StepSky(map) end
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
	return { active = sky_state.thread and true or false, scaled = sky_state.scaled, base = sky_state.base }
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
