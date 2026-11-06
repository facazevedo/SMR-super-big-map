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
	local cam = { eye = P(409600, 300000, 30000), lookat = P(409600, 409600, 26442), sets = 0 }
	local hr = { FarZ = 700000 }
	local stack = {}
	local globals = {
		hr = hr, const = { Scale = { m = 100 } },
		point = P,
		terrain = { GetMapSize = function() return W, W end },
		camera = { GetEye = function() return cam.eye end },
		cameraRTS = {
			IsActive = function() return true end,
			GetPosLookAt = function() return cam.eye, cam.lookat end,
			SetCamera = function(e, l, t) assert(t == 0); cam.eye, cam.lookat = e, l; cam.sets = cam.sets + 1 end,
		},
		IsOverviewMode = function() return cam.overview == true end,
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
C.eye = P(409600, 941396, 120212)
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
-- The player zooms in: their new distance is the one remembered.
C.eye = P(409600, 150000, 40000)
check(R.StepView(C.globals.terrain) == nil and C.sets == 3, "a zoom-in inside the map is left alone")
check(math.abs(R.ViewStatus().wanted - dist(C.eye, C.lookat)) < 1, "and becomes the remembered distance")
check(R.ViewHeldByBounds() == false, "not held: not at the far limit")
check(C.hr.FarZ == 700000 and not C.stack["SuperBigMapZoomFarZ"], "back within vanilla's range: vanilla FarZ restored")
-- The overview and camera transitions own the camera.
C.eye, C.lookat = P(409600, -216156, 1029677), P(409600, 368640, 16780)
C.overview = true
check(R.StepView(C.globals.terrain) == nil and C.sets == 3, "overview: never clamped")
C.overview = false
C.globals.CameraTransitionThread = {}
check(R.StepView(C.globals.terrain) == nil and C.sets == 3, "camera transition: never clamped")
C.globals.CameraTransitionThread = nil
-- Stopping restores FarZ.
C.eye, C.lookat = P(409600, 941396, 120212), P(409600, 409600, 26442)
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
local config = read("Code/sbm_config.lua")
check(config:find("config.ZoomViewBounds = true", 1, true) and config:find("C.ZOOM_VIEW_BOUNDS = as_bool(config.ZoomViewBounds)", 1, true), "config key")

print("zoom view bounds: " .. checks .. " checks passed")
