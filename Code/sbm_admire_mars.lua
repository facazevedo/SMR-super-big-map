-- Super Big Map -- Admire Mars: a button in the overview that hides the map so the Mars behind it
-- can be seen on its own, with an animation.
--
-- Owner request 2026-11-07: "a button that will appear in overview mode that will hide the scenario
-- and let the user admire mars, so those stones and everything else should be hidden. this button
-- can be on the top right corner", "when hiding the scenario, create an animation of the scenario
-- shrinking and going back to mars. and the opposite should happen when you show the terrain again".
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
-- * Shown only in the settled overview with a Mars background; leaving the overview (or the map,
--   or the mod) gives every value back at once and stops an animation in flight.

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
Admire.WINDOW_ID = "SBMAdmireMars"
Admire.PULL_BACK = 6 -- the eye's distance to its look-at point at the turn of the animation, times this
Admire.TIME_OUT = 1600 -- ms: the camera pulling back (the map shrinking onto Mars)
Admire.TIME_IN = 1400 -- ms: the camera coming back
Admire.EASING = "Sin in/out"
Admire.NEAR_MARGIN = 1.05 -- the near plane this far past the map's farthest point
Admire.GLOBE_MARGIN = 0.97 -- and at most this share of the way to the globe's nearest point

local st = { hidden = false, animating = false, thread = false, near = false, near_old = false,
	zoom_out = false, farz = false, farz_old = false }

local function Enabled()
	local cfg = SuperBigMap.Config or {}
	return cfg.OVERVIEW_ADMIRE_BUTTON ~= false
end

local function WindowLive(window)
	return type(window) == "table" and window.window_state ~= "destroying" and window.window_state ~= "destroyed"
end

local function Text(key, english)
	local loc = SuperBigMap.Loc
	if type(loc) == "table" and type(loc.Text) == "function" then
		local ok, text = pcall(loc.Text, key)
		if ok and type(text) == "string" then return text end
	end
	return english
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
	local far = Admire.PulledBack(XYZ(eye0), XYZ(look0), Admire.PULL_BACK)
	local far_pt = pt(math.floor(far[1] + 0.5), math.floor(far[2] + 0.5), math.floor(far[3] + 0.5))
	Freeze(true)
	local ok_props, props = pcall(rts.GetProperties, 1)
	local zoom_out = ok_props and type(props) == "table" and tonumber(props.LookatDistZoomOut) or nil
	if zoom_out then
		st.zoom_out = zoom_out
		pcall(rts.SetProperties, 1, { LookatDistZoomOut = zoom_out * Admire.PULL_BACK * 1.25 })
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
	if st.animating or st.hidden then Freeze(false) end
	st.hidden, st.animating = false, false
	return true
end

function Admire.IsHidden() return st.hidden end
function Admire.IsAnimating() return st.animating end

local function Color(r, g, b, a)
	local rgba = Global("RGBA")
	return type(rgba) == "function" and rgba(r, g, b, a) or 0
end

local function Existing()
	local window = State.admire_mars_button_window
	if WindowLive(window) then return window end
	return nil
end

local function Build()
	local desktop = (Global("terminal") or {}).desktop
	local button_class, box = Global("XTextButton"), Global("box")
	if not desktop or type(button_class) ~= "table" or type(box) ~= "function" then return nil end
	local button = button_class:new({
		Id = Admire.WINDOW_ID,
		Text = Text("admire_mars", "Admire Mars"),
		Translate = false,
		TextStyle = "ConsoleLog",
		HAlign = "right",
		VAlign = "top",
		Margins = box(0, 90, 24, 0), -- top right, below the resource bar
		Padding = box(14, 5, 14, 5),
		Background = Color(30, 84, 96, 235),
		RolloverBackground = Color(44, 118, 134, 235),
		PressedBackground = Color(22, 62, 72, 235),
		RolloverTextColor = Color(236, 236, 238, 255),
		DisabledTextColor = Color(236, 236, 238, 255),
		DisabledRolloverTextColor = Color(236, 236, 238, 255),
		ZOrder = 100000,
		OnPress = function() Admire.Toggle() end,
	}, desktop)
	if WindowLive(button) and type(button.SetTextColor) == "function" then button:SetTextColor(Color(236, 236, 238, 255)) end
	if WindowLive(button) and type(button.Open) == "function" then pcall(button.Open, button) end
	State.admire_mars_button_window = button
	return button
end

local function SetButton(show)
	local button = Existing()
	if show and not button then button = Build() end
	if not button then return end
	if show then
		local text = st.hidden and Text("show_map", "Show Map") or Text("admire_mars", "Admire Mars")
		if button.Text ~= text and type(button.SetText) == "function" then SafeCall(button.SetText, button, text) end
	end
	if type(button.GetVisible) ~= "function" or button:GetVisible() ~= show then
		if type(button.SetVisible) == "function" then SafeCall(button.SetVisible, button, show) end
	end
end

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
		if st.hidden or st.animating or st.near or st.zoom_out or st.farz then Admire.Restore() end
		SetButton(false)
		return false
	end
	SetButton(true)
	if st.hidden then
		ApplyNear()
		CloseSectorRollover()
	end
	return true
end

function Admire.ApplyModBehavior() return true end

function Admire.RestoreVanillaBehavior()
	Admire.Restore()
	SetButton(false)
	return true
end

SuperBigMap.AdmireMars = Admire
