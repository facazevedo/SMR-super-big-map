-- The camera at the expanded zoom-out: outside the overview the eye is kept over the map (pulled in
-- along its line of sight; the distance the player chose comes back once it fits), and beyond
-- vanilla's 600 m zoom range hr.FarZ ramps up to reach the farthest map corner (vanilla's value
-- within that range).
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function P(x, y, z)
	return { x = function() return x end, y = function() return y end, z = function() return z end }
end

local W = 819200
local function load_module(opts)
	opts = opts or {}
	local cam = { eye = P(409600, 300000, 30000), lookat = P(409600, 409600, 26442), sets = 0, zoom = 0.1 }
	cam.zoom_of = function(e)
		local l = cam.lookat
		local d = math.sqrt((e:x() - l:x()) ^ 2 + (e:y() - l:y()) ^ 2 + (e:z() - l:z()) ^ 2)
		return (d - 2000) / 538000
	end
	local hr = { FarZ = 700000 }
	local stack = {}
	local globals = {
		hr = hr, const = { Scale = { m = 100 } },
		point = P,
		terrain = { GetMapSize = function() return W, W end },
		camera = { GetEye = function() return cam.eye end, IsLocked = function() return cam.locked == true end },
		cameraRTS = {
			IsActive = function() return true end,
			GetPosLookAt = function() return cam.eye, cam.lookat end,
			-- Like the RTS: SetCamera fixes the zoom fraction from the distance, then the eye is
			-- re-derived from it; measured live: same ground position, raised by cam.rederive_dz
			-- (height above terrain), 0.5-9% farther.
			SetCamera = function(e, l, t)
				if t and t > 0 then cam.timed = (cam.timed or 0) + 1 else cam.sets = cam.sets + 1 end
				cam.lookat = l
				cam.zoom = cam.zoom_of(e)
				cam.eye = P(e:x(), e:y(), e:z() + (cam.rederive_dz or 0))
			end,
			GetZoom = function() return cam.zoom end,
			IsMoving = function() return cam.moving == true end,
		},
		IsOverviewMode = function() return cam.overview == true end,
		RealTime = function() return cam.now or 0 end,
		table = {
			change = function(t, key, values)
				local e = stack[key]
				if not e then e = { old = {} }; stack[key] = e; for k in pairs(values) do e.old[k] = t[k] end end
				for k, v in pairs(values) do t[k] = v end
				cam.changes = (cam.changes or 0) + 1
			end,
			restore = function(t, key)
				local e = stack[key]; if not e then return end
				for k, v in pairs(e.old) do t[k] = v end
				stack[key] = nil
			end,
		},
	}
	cam.globals, cam.hr, cam.stack = globals, hr, stack
	local SuperBigMap = { Engine = { Global = function(name) return globals[name] end },
		Config = { ZOOM_VIEW_BOUNDS = opts.enabled } }
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_overview_render.lua", "t", env))()
	return SuperBigMap.OverviewRender, cam
end

local function dist(a, b)
	local dx, dy, dz = a:x() - b:x(), a:y() - b:y(), a:z() - b:z()
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end
-- Pan: the RTS camera moves the eye with the look-at point.
-- The player zooms: a new eye and the zoom fraction that goes with it.
local function player_eye(cam, e) cam.eye = e; cam.zoom = cam.zoom_of(e) end
local function pan(cam, nx, ny)
	local e, l = cam.eye, cam.lookat
	cam.lookat = P(nx, ny, l:z())
	cam.eye = P(e:x() + nx - l:x(), e:y() + ny - l:y(), e:z())
end

local R, C = load_module()

-- 1. The pure clamp: inside stays, outside is cut back exactly to the edge, corners take the
-- tighter axis, and the floor holds when the look-at point is at the very edge.
check(R.EyeClampFactor(1000, 1000, 500, 500, W, W, 0, 0) == 1.0, "inside: no clamp")
check(math.abs(R.EyeClampFactor(409600, 941396, 409600, 409600, W, W, 0, 0) - (W - 409600) / (941396 - 409600)) < 1e-12, "beyond +y: cut to the edge")
check(math.abs(R.EyeClampFactor(-100000, 409600, 409600, 409600, W, W, 0, 0) - 409600 / 509600) < 1e-12, "beyond -x: cut to the edge")
local t = R.EyeClampFactor(W + 400000, W + 100000, W - 100000, W - 100000, W, W, 0, 0)
check(math.abs(t - 100000 / 500000) < 1e-12, "corner: the tighter axis wins")
check(R.EyeClampFactor(W + 50000, 409600, W, 409600, W, W, 0, 0.004) == 0.004, "look-at on the edge: the zoom-in floor")
check(math.abs(R.EyeClampFactor(W, 409600, 409600, 409600, W, W, 1000, 0) - (W - 1000 - 409600) / (W - 409600)) < 1e-12, "margin is honoured")

-- 2. FarZ: vanilla within vanilla's zoom range, a ramp to the farthest corner by 1200 m.
check(R.ViewFarZ(409600, 350000, 40000, 60000, W, W, 700000, 100) == 700000, "600 m: vanilla FarZ")
check(R.ViewFarZ(10000, 10000, 40000, 20000, W, W, 700000, 100) == 700000, "vanilla zoom in a corner: vanilla FarZ (as vanilla)")
local far = math.sqrt((W - 409600) ^ 2 + (W - 0) ^ 2 + 120000 ^ 2)
local full = R.ViewFarZ(409600, 0, 120000, 120000, W, W, 700000, 100)
check(full >= far and full < far + 50000 and full % 50000 == 0, "1200 m: reaches the farthest corner, rounded up")
local half = R.ViewFarZ(409600, 0, 120000, 90000, W, W, 700000, 100)
check(half > 700000 and half < full, "900 m: half way")
check(R.ViewFarZ(409600, 409600, 120000, 500000, 200000, 200000, 700000, 100) == 700000, "a small map never needs more")

-- 3. The per-frame step. Inside the map at vanilla zoom: nothing changes.
check(R.StepView(C.globals.terrain) == nil and C.sets == 0 and C.hr.FarZ == 700000 and not C.changes, "vanilla view: untouched")
-- Full zoom-out at the centre, pitch 10: the eye would be 5.3 km out, beyond the +y edge.
player_eye(C, P(409600, 941396, 120212))
local set = R.StepView(C.globals.terrain)
check(set and C.sets == 1 and math.abs(C.eye:y() - W) <= 1, "eye pulled back onto the edge")
check(math.abs(C.eye:x() - 409600) <= 1 and C.lookat:y() == 409600, "along its own line of sight, look-at kept")
check(C.hr.FarZ > 700000 and C.hr.FarZ % 50000 == 0, "far map drawn: FarZ raised")
local wanted = R.ViewStatus().wanted
check(math.abs(wanted - dist(P(409600, 941396, 120212), C.lookat)) < 1, "the player's distance is remembered")
check(R.StepView(C.globals.terrain) == nil and C.sets == 1, "an unchanged view sets nothing more")
check(R.ViewHeldByBounds() == true, "held short of the chosen distance: at the far limit")
-- Panning towards the edge pulls it in further; panning back gives the distance back.
pan(C, 409600, 600000)
R.StepView(C.globals.terrain)
check(C.sets == 2 and math.abs(C.eye:y() - W) <= 1, "panning towards the edge keeps the eye on the map")
pan(C, 409600, 100000)
R.StepView(C.globals.terrain)
check(C.sets == 3 and math.abs(dist(C.eye, C.lookat) - wanted) < 2, "panning back restores the chosen distance")
-- The RTS re-derives the eye a few percent off what was set: the memory is kept, and the
-- re-derived eye is not fought every frame.
pan(C, 409600, 600000)
C.rederive_dz = 8000
R.StepView(C.globals.terrain)
local sets_before = C.sets
for _ = 1, 5 do R.StepView(C.globals.terrain) end
check(C.sets == sets_before, "an RTS re-derivation a few percent off is not fought every frame")
check(math.abs(R.ViewStatus().wanted - wanted) < 1 and R.ViewHeldByBounds() == true, "and does not replace the player's distance")
C.rederive_dz = nil
pan(C, 409600, 100000)
R.StepView(C.globals.terrain)
check(math.abs(dist(C.eye, C.lookat) - wanted) < 2, "panning back after it still restores the chosen distance")
-- Code moving the camera to a very different distance with the zoom fraction unchanged (measured:
-- SetCamera + SetZoom leaves GetZoom at 1.0) is the player's choice too.
do
	R.StepView(C.globals.terrain) -- the frame after our own SetCamera is adopted as ours
	local z = C.zoom
	C.eye = P(C.lookat:x(), C.lookat:y() + 300000, 60000) -- far, but over the map
	R.StepView(C.globals.terrain)
	check(C.zoom == z and math.abs(R.ViewStatus().wanted - dist(C.eye, C.lookat)) < 1, "a large code-driven distance change is adopted")
	C.eye = P(C.eye:x(), C.eye:y(), C.eye:z() + 3000) -- terrain following: small drift
	R.StepView(C.globals.terrain)
	check(math.abs(R.ViewStatus().wanted - dist(C.eye, C.lookat)) > 1, "small drift does not replace the player's distance")
	player_eye(C, P(409600, 941396, 120212))
	pan(C, 409600, 409600)
	R.StepView(C.globals.terrain) R.StepView(C.globals.terrain)
	wanted = R.ViewStatus().wanted
end
-- A zoom-in while held at the edge is the player's: never pushed back out.
pan(C, 409600, 600000)
R.StepView(C.globals.terrain)
R.StepView(C.globals.terrain)
local held_dist = dist(C.eye, C.lookat)
player_eye(C, P(409600, 600000 + (C.eye:y() - 600000) // 2, 26442 + (C.eye:z() - 26442) // 2))
R.StepView(C.globals.terrain)
R.StepView(C.globals.terrain)
check(dist(C.eye, C.lookat) < held_dist * 0.6, "zooming in from the edge is left alone")
check(R.ViewHeldByBounds() == false, "and is no longer held")
pan(C, 409600, 100000)
-- The player zooms in: their new distance is the one remembered.
local sets_now = C.sets
player_eye(C, P(409600, 150000, 40000))
check(R.StepView(C.globals.terrain) == nil and C.sets == sets_now, "a zoom-in inside the map is left alone")
check(math.abs(R.ViewStatus().wanted - dist(C.eye, C.lookat)) < 1, "and becomes the remembered distance")
check(R.ViewHeldByBounds() == false, "not held: not at the far limit")
check(C.hr.FarZ == 700000 and not C.stack["SuperBigMapZoomFarZ"], "back within vanilla's range: vanilla FarZ restored")
-- Scripted camera moves (a timed cameraRTS.SetCamera: the game's ViewObjectRTS "go to", scripted
-- pans) are never cancelled; nothing is set until they end (plus a short grace), or while the
-- camera is locked. The player's own pans and zoom animations stay corrected.
do
	R.StepView(C.globals.terrain)
	check(R.InstallScriptedMoveWatch() == true, "the scripted-move watch installs")
	local rts = C.globals.cameraRTS
	check(R.InstallScriptedMoveWatch() == true, "installing twice keeps one wrapper")
	local n = C.sets
	C.now = 1000
	rts.SetCamera(P(409600, 700000 + 500000, 120000), P(409600, 700000, 26442), 2000) -- a scripted 2 s move
	check(C.timed == 1, "the wrapper passes the timed call through")
	C.lookat = P(409600, 700000, 26442); player_eye(C, P(409600, 700000 + 500000, 120000)) -- mid-move, far past the edge
	check(R.StepView(C.globals.terrain) == nil and C.sets == n, "a scripted move is left alone")
	C.now = 2900
	check(R.StepView(C.globals.terrain) == nil and C.sets == n, "every frame of it, including its easing grace")
	C.now = 3200
	check(R.StepView(C.globals.terrain) and C.sets == n + 1 and C.eye:y() <= W, "corrected once it ends")
	-- A player pan or zoom animation (no timed SetCamera) is corrected at once.
	pan(C, 409600, 720000); player_eye(C, P(409600, 720000 + 500000, 120000))
	check(R.StepView(C.globals.terrain) and C.sets == n + 2, "a player move is corrected at once")
	C.locked = true
	player_eye(C, P(409600, 720000 + 500000, 120000))
	R.StepView(C.globals.terrain)
	check(C.sets == n + 2, "a locked camera is left alone")
	C.locked = false
	R.StepView(C.globals.terrain)
	check(C.sets == n + 3 and C.eye:y() <= W, "corrected once unlocked")
	R.RemoveScriptedMoveWatch()
	check(rts.SetCamera ~= nil and R.InstallScriptedMoveWatch() == true, "the watch can be removed and installed again")
	R.RemoveScriptedMoveWatch()
	C.lookat = P(409600, 100000, 26442)
	player_eye(C, P(409600, 150000, 40000))
	R.StepView(C.globals.terrain) R.StepView(C.globals.terrain)
end
-- The overview and camera transitions own the camera.
sets_now = C.sets
C.eye, C.lookat = P(409600, -216156, 1029677), P(409600, 368640, 16780)
C.overview = true
check(R.StepView(C.globals.terrain) == nil and C.sets == sets_now, "overview: never clamped")
C.overview = false
C.globals.CameraTransitionThread = {}
check(R.StepView(C.globals.terrain) == nil and C.sets == sets_now, "camera transition: never clamped")
C.globals.CameraTransitionThread = nil
-- Stopping restores FarZ.
C.lookat = P(409600, 409600, 26442)
player_eye(C, P(409600, 941396, 120212))
R.StepView(C.globals.terrain)
check(C.hr.FarZ > 700000, "raised again")
R.StopView()
check(C.hr.FarZ == 700000 and R.ViewStatus().farz == false, "stop restores vanilla FarZ")
R.RestoreVanillaBehavior()
check(C.hr.FarZ == 700000, "vanilla restore leaves vanilla FarZ")
do
	local R2, C2 = load_module({ enabled = false })
	C2.eye = P(409600, 941396, 120212)
	check(R2.StepView(C2.globals.terrain) == nil and C2.sets == 0 and C2.hr.FarZ == 700000, "configuration off: untouched")
end

-- 4. Wiring: the expanded-surface thread runs the view before the sky, and starts for either feature.
local src = read("Code/sbm_overview_render.lua"):gsub("\r\n", "\n")
check(src:find("OverviewRender.StepView(map)\n\t\t\t\tif SkyEnabled() then OverviewRender.StepSky(map) end", 1, true), "view, then sky, each frame")
check(src:find("if not ((SkyEnabled() or ViewEnabled()) and map and environment == \"Surface\" and is_expanded == true) then", 1, true), "thread gate")
check(src:find("function OverviewRender.StopSky()\n\tOverviewRender.StopView()", 1, true), "stopping the thread restores FarZ")
check(src:find("if ViewEnabled() then OverviewRender.InstallScriptedMoveWatch() end", 1, true), "the thread installs the scripted-move watch")
check(src:find("function OverviewRender.StopView()\n\tRestoreViewFarZ()\n\tOverviewRender.RemoveScriptedMoveWatch()", 1, true), "stopping removes it")
local config = read("Code/sbm_config.lua")
check(config:find("config.ZoomViewBounds = true", 1, true) and config:find("C.ZOOM_VIEW_BOUNDS = as_bool(config.ZoomViewBounds)", 1, true), "config key")

print("zoom view bounds: " .. checks .. " checks passed")
