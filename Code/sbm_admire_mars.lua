-- Super Big Map -- Admire Mars: a second overview stage, past the overview, where the map is hidden
-- so the Mars behind it can be seen on its own, with an animation.
--
-- Owner requests 2026-11-07: first a button ("hide the scenario and let the user admire mars, so
-- those stones and everything else should be hidden"; 1248), then "instead of having a button ... a
-- second overview mode by using the mouse wheel similarly to the normal overview so that if I use the
-- mouse wheel beyond overview it will shrink and hide the scenario and vice versa ... just two
-- stages, scenario present and scenario absent", with "an animation of the scenario shrinking and
-- going back to mars. and the opposite should happen when you show the terrain again" (kept: "the
-- shrinking and vice versa animation would still play").
-- * Zooming out in the settled overview (the mouse wheel, or the zoom-out keys) hides the map;
--   zooming in while it is hidden brings it back; zooming in with the map shown leaves the overview
--   as the game does. During an animation the wheel does nothing. The overview's own hooks are
--   patched on its class (OverviewModeDialog: CheckAboveZoomLimit, CheckBelowZoomLimit, OnShortcut;
--   InterfaceModeDialog routes the wheel to the first two), and handed back with the mod.
--
-- How (measured live in MarsDebug, 2026-11-07):
-- * Hiding: the camera's near plane (hr.NearZ) is moved past the map's farthest point and short of
--   the globe, so the terrain, every object on it and their effects are not drawn while the globe,
--   the stars and the Milky Way are. (hr.RenderMapObjects = 0 hid the globe too: its meshes hang on a
--   map object.) The plane follows the camera every frame while the map is hidden.
-- * The animation: the camera pulls straight back from its look-at point (PULL_BACK times its
--   distance) while the globe stays put (OverviewRender.SetGlobeFrozen). The map, much nearer than
--   Mars, shrinks faster and ends as a small patch on Mars's face; it is hidden there and the camera
--   comes back, so Mars fills the view again. Showing the map runs it backwards. The overview caps
--   the camera's distance (LookatDistZoomOut 20000: 2,000,000 units, measured), raised for the
--   animation and given back afterwards; the far plane is raised so Mars is not cut off.
-- * Only in the settled overview with a Mars background; leaving the overview (or the map, or the
--   mod) gives every value back at once and stops an animation in flight.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall
local State = SuperBigMap.State or {}
SuperBigMap.State = State

local Admire = {}
Admire.PULL_BACK = 6 -- the eye's distance to its look-at point at the turn of the animation, times this
Admire.TIME_OUT = 1600 -- ms: the camera pulling back (the map shrinking onto Mars)
Admire.TIME_IN = 1400 -- ms: the camera coming back
Admire.EASING = "Sin in/out"
Admire.NEAR_MARGIN = 1.05 -- the near plane this far past the map's farthest point
Admire.GLOBE_MARGIN = 0.97 -- and at most this share of the way to the globe's nearest point

local st = { hidden = false, animating = false, thread = false, near = false, near_old = false,
	zoom_out = false, farz = false, farz_old = false, shadows = false }

-- The player's Planet Zoom option (sbm_planet_zoom_option, On by default) and the config switch.
local function Enabled()
	local cfg = SuperBigMap.Config or {}
	if cfg.OVERVIEW_ADMIRE_BUTTON == false then return false end
	local option = SuperBigMap.PlanetZoomOption
	if type(option) == "table" and type(option.Get) == "function" then
		local ok, on = pcall(option.Get)
		if ok and on == false then return false end
	end
	return true
end

-- Pure: the near plane that hides the map (its farthest point at map_far) but not the globe (its
-- nearest point at globe_near; nil: no globe). nil when no plane fits between them.
function Admire.NearPlane(map_far, globe_near)
	if type(map_far) ~= "number" or map_far <= 0 then return nil end
	local v = map_far * Admire.NEAR_MARGIN
	if type(globe_near) == "number" then
		if globe_near <= map_far then return nil end
		v = math.min(v, globe_near * Admire.GLOBE_MARGIN)
		if v <= map_far then v = (map_far + globe_near) / 2 end
	end
	return math.floor(v + 0.5)
end

-- Pure: the camera's eye pulled back from its look-at point by factor k (x, y, z tables).
function Admire.PulledBack(eye, lookat, k)
	return { lookat[1] + (eye[1] - lookat[1]) * k, lookat[2] + (eye[2] - lookat[2]) * k, lookat[3] + (eye[3] - lookat[3]) * k }
end

-- The engine keeps every object within a "sane" range (geObject.cpp(1702) "pos.z > -g_lvSaneZ & pos.z
-- < g_lvSaneZ"; SetPos refuses 12,000,000 and takes 8,000,000, measured: about 2^23). The game moves
-- an invisible camera object (CameraObj, ActionFX.lua) to the camera on every frame, so a camera
-- pulled back past that range raised the assert (owner report 2026-11-07, versions 1252 and 1254:
-- a camera starting higher than the harness's, 6 times as far, went over). The pull-back is capped
-- so the eye stays within SAFE_COORDINATE on every axis; the map still shrinks onto Mars, a little
-- less when the cap applies.
Admire.SAFE_COORDINATE = 6000000

-- Pure: the pull-back factor (at most k) that keeps the pulled-back eye within +-limit on each axis.
function Admire.SafePullBack(eye, lookat, k, limit)
	local factor = k
	for i = 1, 3 do
		local d = eye[i] - lookat[i]
		if d > 0 then factor = math.min(factor, (limit - lookat[i]) / d)
		elseif d < 0 then factor = math.min(factor, (-limit - lookat[i]) / d) end
	end
	return math.max(1.0, factor)
end

local function XYZ(p) return { p:x() + 0.0, p:y() + 0.0, p:z() + 0.0 } end
local function Dist(a, b) return math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end

local function GlobeNow()
	local render = SuperBigMap.OverviewRender
	local ok, s = pcall(render.GlobeStatus)
	if ok and type(s) == "table" and s.center and type(s.radius) == "number" then return s.center, s.radius end
	return nil
end

-- The map's farthest point from the eye (its four corners and centre).
local function MapFar(eye)
	local terrain_api, pt, map = Global("terrain"), Global("point"), Global("CurrentMap")
	if type(terrain_api) ~= "table" or type(pt) ~= "function" then return nil end
	local w, h = terrain_api.GetMapSize(map)
	if type(w) ~= "number" then return nil end
	local far = 0
	for _, c in ipairs({ { 0, 0 }, { w - 1, 0 }, { 0, h - 1 }, { w - 1, h - 1 }, { w // 2, h // 2 } }) do
		local z = terrain_api.GetHeight(map, pt(c[1], c[2])) or 0
		far = math.max(far, Dist(eye, { c[1] + 0.0, c[2] + 0.0, z + 0.0 }))
	end
	return far
end

local function ApplyNear()
	local camera_api, hr = Global("camera"), Global("hr")
	if type(camera_api) ~= "table" or type(hr) ~= "table" then return nil end
	local eye = XYZ(camera_api.GetEye())
	local center, radius = GlobeNow()
	local v = Admire.NearPlane(MapFar(eye), center and (Dist(eye, center) - radius) or nil)
	if not v then return nil end
	if not st.near then st.near_old = hr.NearZ end
	if hr.NearZ ~= v then hr.NearZ = v end
	st.near = v
	return v
end

local function RestoreNear()
	local hr = Global("hr")
	if st.near and type(hr) == "table" and hr.NearZ == st.near then hr.NearZ = st.near_old end
	st.near, st.near_old = false, false
end

local function RaiseFarZ(eye)
	local hr = Global("hr")
	local center, radius = GlobeNow()
	if type(hr) ~= "table" or not center then return end
	local need = math.floor((Dist(eye, center) + radius) * 1.1)
	if type(hr.FarZ) == "number" and hr.FarZ < need then
		if not st.farz then st.farz_old = hr.FarZ end
		hr.FarZ = need
		st.farz = need
	end
end

local function RestoreFarZ()
	local hr = Global("hr")
	if st.farz and type(hr) == "table" and hr.FarZ == st.farz then hr.FarZ = st.farz_old end
	st.farz, st.farz_old = false, false
end

-- Sun shadows off for the whole stage (the animation and Mars admired). The engine's shadow maths
-- cannot take the stage's view volume -- the camera six times as far, the far plane beyond Mars, the
-- near plane past the map -- and MarsDebug raised reShadowmapMath.cpp(183) "p.z + edge.z*t - fMinHeight
-- < 0.0015f" right as the map started to hide (owner report 2026-11-07, "when I tried the second zoom
-- out"; reproduced: the one assert of a run, logged right after the hide). Nothing on screen needs a
-- shadow then: the map is hidden and the globe draws its own light. The game's own switch
-- (hr.Shadowmap, which its map tools also turn off), given back when the map returns.
local function ShadowsOff()
	local hr = Global("hr")
	if type(hr) ~= "table" or st.shadows then return end
	st.shadows = { old = hr.Shadowmap }
	hr.Shadowmap = 0
end

local function RestoreShadows()
	local hr = Global("hr")
	if st.shadows and type(hr) == "table" and hr.Shadowmap == 0 then hr.Shadowmap = st.shadows.old end
	st.shadows = false
end

local function RestoreZoom(eye, lookat)
	local rts = Global("cameraRTS")
	if st.zoom_out and type(rts) == "table" then
		pcall(rts.SetProperties, 1, { LookatDistZoomOut = st.zoom_out })
		if eye and lookat then pcall(rts.SetCamera, eye, lookat, 0) end -- the game's way to re-apply the zoom
	end
	st.zoom_out = false
end

local function Available()
	local render = SuperBigMap.OverviewRender
	if type(render) ~= "table" then return false end
	local ok1, settled = pcall(render.InSettledOverview)
	local ok2, mars = pcall(render.MarsBackground)
	return ok1 and settled == true and ok2 and mars == true
end

-- Waits ms of real time, frame by frame; false as soon as the overview is being left.
local function Wait(ms)
	local real, wait_frame = Global("RealTime"), Global("WaitNextFrame")
	local t0 = real()
	repeat
		wait_frame(1)
		if not Available() then return false end
	until real() - t0 >= ms
	return true
end

local function Freeze(frozen)
	local render = SuperBigMap.OverviewRender
	if type(render) == "table" and type(render.SetGlobeFrozen) == "function" then pcall(render.SetGlobeFrozen, frozen) end
end

-- The animation: hide (true) or show (false) the map.
function Admire.Run(hide)
	local rts, pt = Global("cameraRTS"), Global("point")
	if type(rts) ~= "table" or type(pt) ~= "function" then return false end
	st.animating = true
	local eye0, look0 = rts.GetEye(), rts.GetLookAt()
	local factor = Admire.SafePullBack(XYZ(eye0), XYZ(look0), Admire.PULL_BACK, Admire.SAFE_COORDINATE)
	local far = Admire.PulledBack(XYZ(eye0), XYZ(look0), factor)
	local far_pt = pt(math.floor(far[1] + 0.5), math.floor(far[2] + 0.5), math.floor(far[3] + 0.5))
	Freeze(true)
	ShadowsOff()
	local ok_props, props = pcall(rts.GetProperties, 1)
	local zoom_out = ok_props and type(props) == "table" and tonumber(props.LookatDistZoomOut) or nil
	if zoom_out then
		st.zoom_out = zoom_out
		-- Only as far as the animation goes (+1%): the camera keeps its zoom fraction (under 1), so the
		-- instant step lands nearer than the capped target, never beyond it.
		local guim = Global("guim")
		guim = type(guim) == "number" and guim > 0 and guim or 100
		local needed = Dist(far, XYZ(look0)) * 1.01 / guim
		pcall(rts.SetProperties, 1, { LookatDistZoomOut = math.max(zoom_out, needed) })
		-- The RTS camera keeps its zoom as a fraction of LookatDistZoomOut, so raising the cap threw
		-- the eye out by the same ratio before the animation began (measured: 7,467,679 high 300 ms in,
		-- over the 6,000,000 bound; higher cameras went past the engine's sane range: geObject.cpp(1702),
		-- owner report 2026-11-07 on Print Screen during the zoom). Pin it where it is first, the
		-- game's own way (OverviewModeDialog: "recalcs camera zoom with the new LookatDistZoomOut").
		pcall(rts.SetCamera, eye0, look0, 0)
	end
	RaiseFarZ(far)
	rts.SetCamera(far_pt, look0, Admire.TIME_OUT, Admire.EASING)
	local ok = Wait(Admire.TIME_OUT)
	if ok then
		-- At the turn: the map, now a small patch on Mars, goes (or comes back).
		if hide then
			st.hidden = true
			ApplyNear()
		else
			st.hidden = false
			RestoreNear()
		end
		rts.SetCamera(eye0, look0, Admire.TIME_IN, Admire.EASING)
		ok = Wait(Admire.TIME_IN)
	end
	if ok then
		RestoreZoom(eye0, look0)
	else
		-- The overview is being left: give everything back, leave the camera to the game.
		RestoreZoom()
		st.hidden = false
		RestoreNear()
	end
	RestoreFarZ()
	Freeze(false)
	if not st.hidden then RestoreShadows() end
	st.animating = false
	st.thread = false
	return ok
end

function Admire.Toggle()
	if st.animating or not Available() then return false end
	local create = Global("CreateRealTimeThread")
	if type(create) ~= "function" then return false end
	local hide = not st.hidden
	st.animating = true
	st.thread = create(function() Admire.Run(hide) end)
	return true
end

-- Back to the map at once: no animation (leaving the overview, the map or the mod).
function Admire.Restore()
	local thread, delete = st.thread, Global("DeleteThread")
	st.thread = false
	if thread and type(delete) == "function" and thread ~= Global("CurrentThread") then pcall(delete, thread) end
	RestoreZoom()
	RestoreNear()
	RestoreFarZ()
	RestoreShadows()
	if st.animating or st.hidden then Freeze(false) end
	st.hidden, st.animating = false, false
	return true
end

function Admire.IsHidden() return st.hidden end
function Admire.IsAnimating() return st.animating end

-- The overview's sector pop-ups would open over the hidden map: closed while Mars is admired.
local function CloseSectorRollover()
	local control, destroy, is_kind = Global("RolloverControl"), Global("XDestroyRolloverWindow"), Global("IsKindOf")
	if control and type(destroy) == "function" and type(is_kind) == "function" and is_kind(control, "OverviewModeDialog") then
		pcall(destroy, true)
	end
end

-- One overview frame (sbm_overview_render's loop): available = the settled overview with a Mars globe.
function Admire.Step(available)
	available = available == true and Enabled() and Available()
	if not available then
		if st.hidden or st.animating or st.near or st.zoom_out or st.farz or st.shadows then Admire.Restore() end
		return false
	end
	if st.hidden then
		ApplyNear()
		CloseSectorRollover()
	end
	return true
end

-- Zooming out in the overview (past it): hide the map. "break" when handled.
function Admire.OnZoomOut()
	if not (Enabled() and Available()) then return nil end
	if st.animating or st.hidden then return "break" end
	Admire.Toggle()
	return "break"
end

-- Zooming in: with the map hidden, bring it back (instead of leaving the overview).
function Admire.OnZoomIn()
	if st.animating then return "break" end
	if st.hidden then
		if Available() then Admire.Toggle() end
		return "break"
	end
	return nil
end

local HOOKS = { "CheckAboveZoomLimit", "CheckBelowZoomLimit", "OnShortcut" }

local function IsZoomOutShortcut(shortcut, source)
	if source == "gamepad" then return false end
	local get = Global("GetShortcuts")
	if type(get) ~= "function" then return false end
	local ok, b = pcall(get, "actionZoomOut")
	return ok and type(b) == "table" and shortcut ~= nil and (shortcut == b[0] or shortcut == b[1] or shortcut == b[2])
end

-- The overview's zoom hooks, patched on its class (the dialog's methods resolve there). Each wrapper
-- calls the live module, so a reload of the mod's code needs no reinstall.
function Admire.Install()
	local cls = Global("OverviewModeDialog")
	if type(cls) ~= "table" then return false end
	local saved = State.admire_overview_hooks
	if saved and rawget(cls, "CheckAboveZoomLimit") == saved.wrappers.CheckAboveZoomLimit then return true end
	saved = { raw = {}, effective = {}, wrappers = {} }
	for _, name in ipairs(HOOKS) do
		saved.raw[name] = rawget(cls, name)
		saved.effective[name] = cls[name]
	end
	local function live() return SuperBigMap.AdmireMars or Admire end
	saved.wrappers.CheckAboveZoomLimit = function(self, ...)
		local r = live().OnZoomOut(self)
		if r then return r end
		local f = saved.effective.CheckAboveZoomLimit
		if type(f) == "function" then return f(self, ...) end
	end
	saved.wrappers.CheckBelowZoomLimit = function(self, ...)
		local r = live().OnZoomIn(self)
		if r then return r end
		local f = saved.effective.CheckBelowZoomLimit
		if type(f) == "function" then return f(self, ...) end
	end
	saved.wrappers.OnShortcut = function(self, shortcut, source, ...)
		if IsZoomOutShortcut(shortcut, source) then
			local r = live().OnZoomOut(self)
			if r then return r end
		end
		local f = saved.effective.OnShortcut
		if type(f) == "function" then return f(self, shortcut, source, ...) end
	end
	for _, name in ipairs(HOOKS) do cls[name] = saved.wrappers[name] end
	State.admire_overview_hooks = saved
	return true
end

function Admire.Uninstall()
	local cls, saved = Global("OverviewModeDialog"), State.admire_overview_hooks
	if type(cls) ~= "table" or not saved then return false end
	for _, name in ipairs(HOOKS) do
		if rawget(cls, name) == saved.wrappers[name] then cls[name] = saved.raw[name] end
	end
	State.admire_overview_hooks = nil
	return true
end

function Admire.ApplyModBehavior()
	-- Installed whatever Planet Zoom says now: the option is read on every zoom, so turning it On
	-- later in the session works at once. Only the config switch keeps the hooks out entirely.
	if (SuperBigMap.Config or {}).OVERVIEW_ADMIRE_BUTTON ~= false then Admire.Install() end
	return true
end

function Admire.RestoreVanillaBehavior()
	Admire.Restore()
	Admire.Uninstall()
	return true
end

-- The 1248 button is gone: a stale one (a code reload in a running game) is removed.
do
	local old = State.admire_mars_button_window
	if type(old) == "table" and old.window_state ~= "destroyed" and type(old.delete) == "function" then pcall(old.delete, old) end
	State.admire_mars_button_window = nil
end

SuperBigMap.AdmireMars = Admire
