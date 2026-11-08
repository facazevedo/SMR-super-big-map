-- Admire Mars (Code/sbm_admire_mars.lua): zooming out past the overview hides the map, with the camera
-- animation that shrinks it back into Mars; zooming in brings it out again. Run from the repository root.
local checks = 0
local function check(cond, what)
	checks = checks + 1
	assert(cond, what)
end
local function read(path)
	local f = assert(io.open(path, "rb"))
	local s = f:read("*a"):gsub("\r\n", "\n")
	f:close()
	return s
end

local function P(x, y, z)
	return { X = x, Y = y, Z = z or 0, x = function(self) return self.X end, y = function(self) return self.Y end,
		z = function(self) return self.Z end }
end

local function load_module(opts)
	opts = opts or {}
	local world = { real = 0, threads = {}, camera_calls = {}, props = { LookatDistZoomOut = 20000.0 }, overview = true, mars = true,
		frozen = {}, destroyed = 0, eye = P(409600, -216156, 1037749), lookat = P(409600, 368640, 24852) }
	world.hr = { NearZ = 1000, FarZ = 12000000, Shadowmap = 1 }
	-- The game's overview dialog class (its wheel and keys reach these methods).
	world.exits, world.shortcuts = 0, 0
	local overview_class = {
		CheckBelowZoomLimit = function(self) world.exits = world.exits + 1; return "break" end,
		OnShortcut = function(self, shortcut, source) world.shortcuts = world.shortcuts + 1; return "base:" .. tostring(shortcut) end,
	}
	setmetatable(overview_class, { __index = { CheckAboveZoomLimit = function() world.above_base = (world.above_base or 0) + 1 end } })
	world.overview_class = overview_class
	local render = {
		InSettledOverview = function() return world.overview end,
		MarsBackground = function() return world.mars end,
		GlobeStatus = function() return { center = { 409600, 2042024, -3668533 }, radius = 2400000 } end,
		SetGlobeFrozen = function(f) world.frozen[#world.frozen + 1] = f; return f end,
	}
	local globals = {
		hr = world.hr,
		point = P,
		box = function(...) return { ... } end,
		RGBA = function() return 0 end,
		OverviewModeDialog = overview_class,
		GetShortcuts = function(action)
			if action == "actionZoomOut" then return { [0] = "-", [1] = "MouseWheelBack", [2] = "Numpad -" } end
			return { [0] = "+", [1] = "MouseWheelForward" }
		end,
		RealTime = function() return world.real end,
		WaitNextFrame = function() coroutine.yield() end,
		CreateRealTimeThread = function(fn)
			local co = coroutine.create(fn)
			world.threads[#world.threads + 1] = co
			return co
		end,
		DeleteThread = function(co) world.deleted = co end,
		camera = { GetEye = function() return world.eye end },
		cameraRTS = {
			GetEye = function() return world.eye end,
			GetLookAt = function() return world.lookat end,
			GetProperties = function(view) assert(view == 1) return { LookatDistZoomOut = world.props.LookatDistZoomOut } end,
			-- As the engine does (measured): the RTS camera keeps its zoom as a fraction of
			-- LookatDistZoomOut, so changing the cap moves the eye by the same ratio at once.
			SetProperties = function(view, p)
				assert(view == 1)
				local old = world.props.LookatDistZoomOut
				for k, v in pairs(p) do world.props[k] = v end
				local new = world.props.LookatDistZoomOut
				if old and new and new ~= old then
					local r, e, l = new / old, world.eye, world.lookat
					world.eye = P(l.X + (e.X - l.X) * r, l.Y + (e.Y - l.Y) * r, l.Z + (e.Z - l.Z) * r)
					world.max_z = math.max(world.max_z or 0, world.eye.Z)
				end
			end,
			SetCamera = function(pos, lookat, time, easing)
				world.camera_calls[#world.camera_calls + 1] = { pos = pos, lookat = lookat, time = time, easing = easing }
				world.max_z = math.max(world.max_z or 0, pos.Z)
				world.eye = pos
			end,
		},
		terrain = {
			GetMapSize = function(map) assert(map == "surface") return 819200, 819200 end,
			GetHeight = function(map) assert(map == "surface") return 25000 end,
		},
		CurrentMap = "surface",
		RolloverControl = false,
		IsKindOf = function(o, class) return type(o) == "table" and o.class == class end,
		XDestroyRolloverWindow = function() world.destroyed = world.destroyed + 1 end,
	}
	world.globals = globals
	local SuperBigMap = { Config = opts.config or {}, OverviewRender = render, State = opts.state,
		Engine = { Global = function(name) return globals[name] end, SafeCall = function(f, ...) return pcall(f, ...) end } }
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_admire_mars.lua", "t", env))()
	return SuperBigMap.AdmireMars, world, SuperBigMap
end

local function dist(a, b) return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) end
local function run(world, ms)
	local co = world.threads[#world.threads]
	local t_end = world.real + ms
	while coroutine.status(co) ~= "dead" and world.real < t_end do
		assert(coroutine.resume(co))
		world.real = world.real + 50
	end
	return coroutine.status(co)
end

-- 1. Pure rules.
local A = load_module()
check(A.NearPlane(1500000, 3000000) == 1575000, "the near plane 5% past the map's farthest point")
check(A.NearPlane(1500000, 1600000) == math.floor(1600000 * 0.97 + 0.5), "never closer than 97% of the way to the globe")
check(A.NearPlane(1500000, 1500001) and A.NearPlane(1500000, 1500001) > 1500000, "squeezed: between the two")
check(A.NearPlane(1500000, 1400000) == nil, "the globe nearer than the map: no plane")
check(A.NearPlane(1500000, nil) == 1575000 and A.NearPlane(nil, 1) == nil, "no globe: 5% past the map; no map: nothing")
local pb = A.PulledBack({ 10, 20, 30 }, { 0, 0, 0 }, 6)
check(pb[1] == 60 and pb[2] == 120 and pb[3] == 180, "the eye pulled back along its line to the look-at point")
check(A.PULL_BACK == 6 and A.TIME_OUT == 1600 and A.TIME_IN == 1400 and A.EASING == "Sin in/out", "the animation's shape")
-- geObject.cpp(1702) "pos.z > -g_lvSaneZ & pos.z < g_lvSaneZ": the game's camera object follows the
-- camera, so the pulled-back eye must stay in the engine's sane range (owner report 2026-11-07;
-- SetPos measured: 8,000,000 taken, 12,000,000 refused).
check(A.SAFE_COORDINATE == 6000000, "a safe bound below the engine's (about 8.4 million)")
check(A.SafePullBack({ 0, 0, 500000 }, { 0, 0, 0 }, 6, 6000000) == 6, "a low camera: the full 6x")
check(math.abs(A.SafePullBack({ 0, 0, 1400000 }, { 0, 0, 25000 }, 6, 6000000) - (5975000 / 1375000)) < 1e-9,
	"a higher camera (as in the owner's game): capped so the eye stays at 6,000,000")
check(math.abs(A.SafePullBack({ 0, -2000000, 100 }, { 0, 1000000, 0 }, 6, 6000000) - (7000000 / 3000000)) < 1e-9,
	"every axis is capped (here y, going negative)")
check(A.SafePullBack({ 0, 0, 7000000 }, { 0, 0, 0 }, 6, 6000000) == 1.0, "never closer than the camera already is")

-- 2. The overview's zoom: past the overview hides the map; zooming in brings it back.
local A2, W2, S2 = load_module()
local cls = W2.overview_class
check(A2.ApplyModBehavior() == true and cls.CheckAboveZoomLimit ~= nil and rawget(cls, "CheckAboveZoomLimit") ~= nil, "installed on the overview's class")
local dlg = setmetatable({}, { __index = cls })
check(dlg:CheckAboveZoomLimit() == "break" and A2.IsAnimating(), "zooming out in the overview: the map starts shrinking into Mars")
check(dlg:CheckAboveZoomLimit() == "break" and #W2.threads == 1, "more wheel during the animation: nothing")
check(dlg:CheckBelowZoomLimit() == "break" and W2.exits == 0, "zooming in during the animation: the overview is not left")
run(W2, 4000)
check(A2.IsHidden() == true, "two stages: the map is gone")
check(dlg:CheckAboveZoomLimit() == "break" and #W2.threads == 1, "zooming out again: nothing more (no third stage)")
check(dlg:CheckBelowZoomLimit() == "break" and W2.exits == 0 and A2.IsAnimating(), "zooming in: the map comes back, the overview stays")
run(W2, 4000)
check(A2.IsHidden() == false and not A2.IsAnimating(), "the map is back")
check(dlg:CheckBelowZoomLimit() == "break" and W2.exits == 1, "zooming in with the map shown: the game leaves the overview")
check(dlg:OnShortcut("Numpad -", "keyboard") == "break" and A2.IsAnimating(), "the zoom-out keys too")
run(W2, 4000)
check(A2.IsHidden() == true and dlg:OnShortcut("Enter", "keyboard") == "base:Enter" and W2.shortcuts == 1, "other keys: the game's")
check(dlg:OnShortcut("-", "gamepad") == "base:-", "the gamepad: the game's")
dlg:CheckBelowZoomLimit()
run(W2, 4000)
W2.mars = false
check(dlg:CheckAboveZoomLimit() == nil and W2.above_base == 1 and not A2.IsAnimating(), "Classic: the game's zoom (nothing happens)")
W2.mars, W2.overview = true, false
check(dlg:CheckAboveZoomLimit() == nil and W2.above_base == 2, "outside the settled overview: the game's")
W2.overview = true
-- Installing again (a code reload, a new session) keeps one set of hooks.
local wrapped = rawget(cls, "CheckAboveZoomLimit")
check(A2.Install() == true and rawget(cls, "CheckAboveZoomLimit") == wrapped
	and S2.State.admire_overview_hooks.effective.CheckBelowZoomLimit ~= wrapped, "installed once, never wrapping itself")
check(A2.RestoreVanillaBehavior() == true and rawget(cls, "CheckAboveZoomLimit") == nil and cls.CheckAboveZoomLimit ~= nil
	and rawget(cls, "CheckBelowZoomLimit") and dlg:CheckBelowZoomLimit() == "break" and W2.exits == 2, "mod off: the game's own methods again")
local A3, W3 = load_module({ config = { OVERVIEW_ADMIRE_BUTTON = false } })
check(A3.ApplyModBehavior() == true and rawget(W3.overview_class, "CheckAboveZoomLimit") == nil, "switched off in the config: never installed")
check(A3.OnZoomOut() == nil, "and zooming out does nothing of the mod's")

-- 3. Hiding: the camera pulls back, the map goes at the turn, the camera comes back.
local A4, W4 = load_module()
local eye0, look0 = W4.eye, W4.lookat
check(A4.Toggle() == true and A4.IsAnimating() and A4.Toggle() == false, "started; a second press during the animation does nothing")
run(W4, 100)
local function call_with(world, time)
	for _, c in ipairs(world.camera_calls) do if c.time == time then return c end end
end
-- Raising the cap must not throw the camera out first (geObject.cpp(1702), owner report 2026-11-07:
-- 7,467,679 high 300 ms in, measured): the eye is pinned where it is right after, the game's own way.
local pin = W4.camera_calls[1]
check(pin and pin.time == 0 and pin.pos == eye0 and pin.lookat == look0, "the camera pinned in place after the cap is raised")
local out = call_with(W4, 1600)
-- This camera (the harness's: 1,037,749 high) would reach 6.1 million at 6x: capped at 6,000,000.
local factor = (6000000 - 24852) / (1037749 - 24852)
check(out and out.time == 1600 and out.easing == "Sin in/out" and math.abs(dist(out.pos, look0) - factor * dist(eye0, look0)) < 2,
	"the camera pulls back as far as the engine's sane range allows (5.9x here, at most 6x)")
check(out.pos.Z <= 6000000 and out.pos.Z >= 5999998, "the eye stops at the safe height")
check(out.lookat == look0, "still looking at the same point")
check(W4.frozen[1] == true, "the globe frozen for the animation")
-- Raised only as far as the animation goes (+1%, game units / 100), not by its whole ratio: the
-- camera keeps its zoom fraction, so the instant step must land short of the capped target.
check(math.abs(W4.props.LookatDistZoomOut - factor * dist(eye0, look0) * 1.01 / 100) < 1e-3,
	"the overview's distance cap raised just enough for the animation")
check(W4.hr.FarZ > 12000000, "the far plane raised so Mars is not cut off")
-- reShadowmapMath.cpp(183) "p.z + edge.z*t - fMinHeight < 0.0015f" fired as the map started to hide
-- (owner report 2026-11-07, "when I tried the second zoom out"; reproduced live, gone with this).
check(W4.hr.Shadowmap == 0, "sun shadows off from the start of the stage (the engine's shadow maths cannot take its view volume)")
check(A4.IsHidden() == false and W4.hr.NearZ == 1000, "the map still shown while it shrinks")
run(W4, 1600)
check(A4.IsHidden() == true and W4.hr.NearZ > 1000, "at the turn: the map hidden (the near plane past it)")
local back = call_with(W4, 1400)
check(back and back.pos == eye0 and back.time == 1400, "the camera comes back")
check(run(W4, 3000) == "dead", "the animation ends")
check(W4.max_z <= 6000000, "the eye never left the safe range during the whole animation (no jump when the cap changed)")
local last = W4.camera_calls[#W4.camera_calls]
check(W4.props.LookatDistZoomOut == 20000 and last.pos == eye0 and last.time == 0, "the cap given back (and the zoom re-applied)")
check(W4.hr.FarZ == 12000000 and W4.frozen[#W4.frozen] == false and not A4.IsAnimating(), "far plane back, globe free")
check(W4.hr.Shadowmap == 0, "shadows stay off while Mars is admired")
A4.Step(true)
local near_here = W4.hr.NearZ
local far_map = 0
for _, c in ipairs({ { 0, 0 }, { 819199, 0 }, { 0, 819199 }, { 819199, 819199 } }) do
	far_map = math.max(far_map, dist(W4.eye, P(c[1], c[2], 25000)))
end
check(near_here > far_map and near_here < dist(W4.eye, P(409600, 2042024, -3668533)) - 2400000, "the plane: past the map, short of Mars")
W4.globals.RolloverControl = { class = "OverviewModeDialog" }
A4.Step(true)
check(W4.destroyed == 1, "a sector pop-up over the hidden map is closed")
W4.globals.RolloverControl = { class = "XTextButton" }
A4.Step(true)
check(W4.destroyed == 1, "other pop-ups (the HUD's) are left alone")

-- 4. Showing: the reverse; the map comes back at the turn.
check(A4.Toggle() == true, "show started")
run(W4, 1500)
check(A4.IsHidden() == true and W4.hr.NearZ > 1000, "still hidden while the camera pulls back")
run(W4, 300)
check(A4.IsHidden() == false and W4.hr.NearZ == 1000, "at the turn: the map back (the game's near plane)")
check(run(W4, 3000) == "dead" and W4.props.LookatDistZoomOut == 20000, "ends with everything given back")
check(W4.hr.Shadowmap == 1, "shadows back with the map")

-- 5. Leaving the overview mid-animation or while admiring: everything back at once.
local A5, W5 = load_module()
A5.Step(true)
A5.Toggle()
run(W5, 400)
W5.overview = false
check(run(W5, 200) == "dead", "the animation stops as the overview is left")
check(A5.IsHidden() == false and W5.hr.NearZ == 1000 and W5.hr.FarZ == 12000000 and W5.props.LookatDistZoomOut == 20000
	and W5.hr.Shadowmap == 1, "near plane, far plane, shadows and the cap given back")
local calls = #W5.camera_calls
check(W5.camera_calls[calls].time == 1600, "the camera left to the game (not moved again)")
check(W5.frozen[#W5.frozen] == false, "the globe free")
local A6, W6 = load_module()
A6.Step(true)
A6.Toggle()
run(W6, 4000)
check(A6.IsHidden() == true, "admiring")
W6.overview = false
A6.Step(true)
check(A6.IsHidden() == false and W6.hr.NearZ == 1000 and W6.hr.Shadowmap == 1, "left the overview while admiring: the near plane and shadows back")
local A7, W7 = load_module()
A7.Step(true)
A7.Toggle()
run(W7, 4000)
W7.hr.NearZ = 100 -- the game set its own near plane meanwhile (leaving the overview)
W7.hr.Shadowmap = 2 -- and its own shadow setting
A7.Restore()
check(W7.hr.NearZ == 100 and W7.hr.Shadowmap == 2, "values the game set again are left to the game")
check(A7.RestoreVanillaBehavior() == true and not A7.IsHidden(), "mod off: the map back")

-- 6. Wiring.
local meta, items = read("metadata.lua"), read("items.lua")
check(meta:find('"Code/sbm_admire_mars.lua"', 1, true) and items:find('"Code/sbm_admire_mars.lua"', 1, true), "loaded with the mod")
check(meta:find("zoom out once more to hide the map and admire Mars on its own; zoom in to bring the map back", 1, true),
	"the mod's description tells players about it")
check(not meta:find("Admire Mars button", 1, true), "no button any more")
local lifecycle = read("Code/sbm_lifecycle.lua")
local apply = lifecycle:match("local APPLY_ORDER = (%b{})")
local restore = lifecycle:match("local RESTORE_ORDER = (%b{})")
check(apply:find('"AdmireMars"', 1, true) and restore:find('"AdmireMars"', 1, true), "installed and removed with the mod")
check(restore:find('"AdmireMars",\n\t"OverviewRender"', 1, true), "given back before the overview's rendering")
local cfg = read("Code/sbm_config.lua")
check(cfg:find("config.OverviewAdmireButton = true", 1, true) and cfg:find("C.OVERVIEW_ADMIRE_BUTTON = as_bool(config.OverviewAdmireButton)", 1, true),
	"a config switch, on")
local render = read("Code/sbm_overview_render.lua")
check(render:find("pcall(OverviewRender.StepGlobe, map)\n\t\t\t\t\t\tAdmireStep(globe_state.objects and true or false)", 1, true),
	"the overview's frame loop steps it after the globe")
local _, steps = render:gsub("AdmireStep%(false%)", "")
check(steps == 3, "every other branch (Classic, outside the overview, the map stopping) hides it")
check(render:find("if globe_state.frozen and globe_state.objects and globe_state.center then", 1, true), "the globe's freeze")
local loc = read("Code/sbm_localization.lua")
local _, n_admire = loc:gsub("admire_mars = ", "")
local _, n_show = loc:gsub("show_map = ", "")
check(n_admire == 0 and n_show == 0, "the 1248 button's text is gone")

print("admire mars: " .. checks .. " checks passed")
