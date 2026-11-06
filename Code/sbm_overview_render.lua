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

-- The camera at the expanded zoom-out (owner request 2026-11-06, after the sky fix).
-- 1. Vanilla keeps its camera over the terrain by geometry: the look-at point stays inside the play
--    area and the camera is never more than 600 m from it, well inside the map's border ring. The
--    mod's 5400 m zoom-out (and its full-map play area) let the eye leave the map, which shows the
--    terrain's edge from outside as vertical streaks. The engine clamps only the look-at point
--    (cameraRTS bounding box; measured), so while the view is not the overview the camera is pulled
--    in along its own line of sight until the eye is back over the map, like a collision. The
--    distance the player chose is remembered and given back as soon as the eye fits again.
-- 2. Outside the overview hr.FarZ stays at vanilla's 7 km, so at the extended zoom the far part of
--    the map was not drawn (a dark band above the terrain). Beyond vanilla's zoom range (600 m to
--    the look-at point) FarZ ramps up to reach the farthest map corner by 1200 m; within vanilla's
--    range it is vanilla's value. The overview keeps its own FarZ (Apply above).
OverviewRender.VIEW_VANILLA_MAX_DIST_M = 600
OverviewRender.VIEW_FARZ_RAMP_M = 600
OverviewRender.VIEW_FARZ_STEP = 50000
OverviewRender.VIEW_EYE_MARGIN = 0
-- A zoom-fraction change above this is the player's (our own SetCamera is adopted a frame later).
OverviewRender.VIEW_ZOOM_EPSILON = 1e-4
-- A distance change above this share, not made by us, is the player's (or other code's) choice.
OverviewRender.VIEW_PLAYER_JUMP = 0.10
-- A scripted move counts as running this long past its duration (the last frames of its easing).
OverviewRender.VIEW_SCRIPTED_GRACE_MS = 100
-- Eye past the edge / room to give back below this share of the distance is left alone.
OverviewRender.VIEW_DIST_TOLERANCE = 0.02
local VIEW_FARZ_KEY = "SuperBigMapZoomFarZ"

local view_state = { wanted = false, set_dist = false, farz = false, zoom = nil, pending = false, scripted_until = false }

local function ViewEnabled()
	local value = Config.ZOOM_VIEW_BOUNDS
	if value == nil then return true end
	return value == true
end

-- Pure: the largest fraction t (min_t <= t <= 1) of the look-at -> eye segment that keeps the
-- eye's ground position inside [margin, w - margin] x [margin, h - margin].
function OverviewRender.EyeClampFactor(ex, ey, lx, ly, w, h, margin, min_t)
	local t = 1.0
	local function axis(e, l, lo, hi)
		if e > hi and e ~= l then t = math.min(t, (hi - l) / (e - l)) end
		if e < lo and e ~= l then t = math.min(t, (lo - l) / (e - l)) end
	end
	axis(ex + 0.0, lx + 0.0, margin, w - margin)
	axis(ey + 0.0, ly + 0.0, margin, h - margin)
	return math.max(t, min_t or 0.0)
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

-- Notes every timed cameraRTS.SetCamera (the engine's scripted camera moves) so the step can stay
-- out of its way; transparent otherwise. Installed while the expanded-surface thread runs.
local set_camera_original = false
local set_camera_wrapper = false
function OverviewRender.InstallScriptedMoveWatch()
	local rts = Global("cameraRTS")
	if type(rts) ~= "table" or type(rts.SetCamera) ~= "function" then return false end
	if set_camera_wrapper and rts.SetCamera == set_camera_wrapper then return true end
	set_camera_original = rts.SetCamera
	local original = set_camera_original
	set_camera_wrapper = function(pos, lookat, time, ...)
		if type(time) == "number" and time > 0 then
			local real_time = Global("RealTime")
			local now = type(real_time) == "function" and real_time() or nil
			if now then
				local ends = now + time + OverviewRender.VIEW_SCRIPTED_GRACE_MS
				view_state.scripted_until = math.max(view_state.scripted_until or 0, ends)
			end
		end
		return original(pos, lookat, time, ...)
	end
	rts.SetCamera = set_camera_wrapper
	return true
end

function OverviewRender.RemoveScriptedMoveWatch()
	local rts = Global("cameraRTS")
	if type(rts) == "table" and set_camera_wrapper and rts.SetCamera == set_camera_wrapper and set_camera_original then
		rts.SetCamera = set_camera_original
	end
	set_camera_original, set_camera_wrapper = false, false
	view_state.scripted_until = false
end

-- One frame of the camera bounds and the far-plane distance. Returns the distance set, or nil.
function OverviewRender.StepView(map)
	if not ViewEnabled() then return nil end
	local camera_api, rts = Global("camera"), Global("cameraRTS")
	local is_overview = Global("IsOverviewMode")
	if type(camera_api) ~= "table" or type(rts) ~= "table" or type(rts.GetPosLookAt) ~= "function"
		or type(rts.SetCamera) ~= "function" then
		return nil
	end
	-- The overview and camera transitions own the camera (and the overview its FarZ).
	if (type(is_overview) == "function" and is_overview()) or Global("CameraTransitionThread")
		or (type(rts.IsActive) == "function" and not rts.IsActive()) then
		view_state.wanted, view_state.set_dist, view_state.zoom, view_state.pending = false, false, nil, false
		return nil
	end
	local terrain_api = Global("terrain")
	if type(terrain_api) ~= "table" or type(terrain_api.GetMapSize) ~= "function" then return nil end
	local w, h = terrain_api.GetMapSize(map)
	local eye = camera_api.GetEye()
	local _, lookat = rts.GetPosLookAt()
	if not (eye and lookat and type(w) == "number" and type(h) == "number") then return nil end
	local ex, ey, ez = eye:x(), eye:y(), eye:z()
	local lx, ly, lz = lookat:x(), lookat:y(), lookat:z()
	-- Scripted camera moves (the game's ViewObjectRTS "go to" from notifications and selection,
	-- other SetCamera calls with a duration) are animations a SetCamera now would cancel (measured:
	-- a 3 km pan stopped after 100 m, a go-to 2.8 km short). Leave them alone while they run, or
	-- while the camera is locked, and correct once they end. The player's own zoom and pans are not
	-- scripted moves and stay corrected every frame, so zooming out never shows the edge.
	local locked = type(camera_api.IsLocked) == "function" and camera_api.IsLocked()
	local real_time = Global("RealTime")
	local now = type(real_time) == "function" and real_time() or nil
	if locked or (now and view_state.scripted_until and now < view_state.scripted_until) then
		view_state.pending = false
		return nil
	end
	local dx, dy, dz = ex - lx, ey - ly, ez - lz
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	local const_tbl = Global("const")
	local guim = type(const_tbl) == "table" and type(const_tbl.Scale) == "table" and const_tbl.Scale.m or 100
	local set = nil
	if dist > 0 then
		-- The player's distance: after our own SetCamera the RTS re-derives the eye from its zoom and
		-- pitch and lands 0.5-9% off the distance set (raised above the terrain; measured), so the
		-- frame after it is adopted as ours. Otherwise a change of the RTS zoom fraction (wheel,
		-- zoom animation) or a distance jump of more than VIEW_PLAYER_JUMP (code moving the camera,
		-- whose fraction can stay put; measured) is the player's; smaller drift (terrain following
		-- while panning) is not.
		local zoom = type(rts.GetZoom) == "function" and rts.GetZoom() or nil
		if view_state.pending then
			view_state.pending = false
		elseif not view_state.wanted or not view_state.set_dist
			or (zoom ~= nil and view_state.zoom ~= nil and math.abs(zoom - view_state.zoom) > OverviewRender.VIEW_ZOOM_EPSILON)
			or math.abs(dist - view_state.set_dist) > view_state.set_dist * OverviewRender.VIEW_PLAYER_JUMP then
			view_state.wanted = dist
		end
		view_state.zoom = zoom
		local wanted = view_state.wanted
		local min_t = math.min(1.0, 20 * guim / math.max(dist, 1)) -- never closer than vanilla's zoom-in
		-- Pull in only when the eye is meaningfully off the map, so an RTS adjustment of a few
		-- metres past the edge is not fought every frame; give distance back only when there is
		-- clearly room for more.
		local tol = math.max(guim, dist * OverviewRender.VIEW_DIST_TOLERANCE)
		local target
		local t_now = OverviewRender.EyeClampFactor(ex, ey, lx, ly, w, h, -tol, 0)
		if t_now < 1.0 then
			target = dist * OverviewRender.EyeClampFactor(ex, ey, lx, ly, w, h,
				OverviewRender.VIEW_EYE_MARGIN, min_t)
		elseif wanted > dist + tol then
			local s = wanted / dist
			local room = wanted * OverviewRender.EyeClampFactor(lx + dx * s, ly + dy * s, lx, ly, w, h,
				OverviewRender.VIEW_EYE_MARGIN, 0)
			if room > dist + tol then target = room end
		end
		if target and math.abs(target - dist) > 1 then
			local f = target / dist
			local point_fn = Global("point")
			ex, ey, ez = math.floor(lx + dx * f + 0.5), math.floor(ly + dy * f + 0.5), math.floor(lz + dz * f + 0.5)
			if type(point_fn) == "function" then rts.SetCamera(point_fn(ex, ey, ez), lookat, 0) end
			dist = target
			set = target
			view_state.pending = true
		end
		view_state.set_dist = dist
	end
	local hr, table_api = Global("hr"), Global("table")
	if type(hr) == "table" and table_api and type(table_api.change) == "function" then
		local base = view_state.farz and view_state.farz.base or hr.FarZ
		if type(base) == "number" then
			local farz = OverviewRender.ViewFarZ(ex, ey, ez, dist, w, h, base, guim)
			if farz > base then
				if not view_state.farz or view_state.farz.value ~= farz then
					pcall(table_api.change, hr, VIEW_FARZ_KEY, { FarZ = farz })
					view_state.farz = { base = base, value = farz }
				end
			elseif view_state.farz then
				RestoreViewFarZ()
			end
		end
	end
	return set
end

function OverviewRender.StopView()
	RestoreViewFarZ()
	OverviewRender.RemoveScriptedMoveWatch()
	view_state.wanted, view_state.set_dist, view_state.zoom, view_state.pending = false, false, nil, false
end

-- True while the camera is held short of the player's distance by the map edge: zooming out
-- further is then "at the limit", so repeated zoom-out still enters the overview (ZoomPlus).
function OverviewRender.ViewHeldByBounds()
	return view_state.wanted and view_state.set_dist and view_state.wanted - view_state.set_dist > 1 or false
end

function OverviewRender.ViewStatus()
	return { wanted = view_state.wanted, set_dist = view_state.set_dist,
		farz = view_state.farz and view_state.farz.value or false }
end

function OverviewRender.StopSky()
	OverviewRender.StopView()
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
	if not ((SkyEnabled() or ViewEnabled()) and map and environment == "Surface" and is_expanded == true) then
		OverviewRender.StopSky()
		return false
	end
	if sky_state.thread and sky_state.map == map then return true end
	OverviewRender.StopSky()
	local create_thread, wait_frame = Global("CreateRealTimeThread"), Global("WaitNextFrame")
	if type(create_thread) ~= "function" or type(wait_frame) ~= "function" then return false end
	sky_state.map = map
	if ViewEnabled() then OverviewRender.InstallScriptedMoveWatch() end
	sky_state.thread = create_thread(function()
		while sky_state.map == map and Global("CurrentMap") == map do
			if not Global("ChangingMap") then
				-- Camera first: the sky follows the eye where the view step leaves it.
				OverviewRender.StepView(map)
				if SkyEnabled() then OverviewRender.StepSky(map) end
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
