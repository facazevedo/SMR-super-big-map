-- The far map at the expanded zoom-out: beyond vanilla's 600 m zoom range hr.FarZ ramps up to
-- reach the farthest map corner (vanilla's value within that range). The camera is never moved:
-- the owner wants to zoom out past the map's edge and see it (2026-11-06; the 1217-1222 pull-in
-- that kept the eye over the map was removed).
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
		hr = hr, const = { Scale = { m = 100 } }, point = P,
		terrain = { GetMapSize = function() return W, W end },
		camera = { GetEye = function() return cam.eye end },
		cameraRTS = {
			GetPosLookAt = function() return cam.eye, cam.lookat end,
			SetCamera = function() cam.sets = cam.sets + 1 end,
			SetZoom = function() cam.sets = cam.sets + 1 end,
		},
		IsOverviewMode = function() return cam.overview == true end,
		table = {
			change = function(t, key, values)
				local e = stack[key]
				if not e then e = { old = {} }; stack[key] = e; for k in pairs(values) do e.old[k] = t[k] end end
				for k, v in pairs(values) do t[k] = v end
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
		Config = { ZOOM_FAR_TERRAIN = opts.enabled } }
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_overview_render.lua", "t", env))()
	return SuperBigMap.OverviewRender, cam
end

local R, C = load_module()

-- 1. The ramp: vanilla within vanilla's zoom range, the farthest corner by 1200 m.
check(R.ViewFarZ(409600, 350000, 40000, 60000, W, W, 700000, 100) == 700000, "600 m: vanilla FarZ")
check(R.ViewFarZ(10000, 10000, 40000, 20000, W, W, 700000, 100) == 700000, "vanilla zoom in a corner: vanilla FarZ (as vanilla)")
local far = math.sqrt((W - 409600) ^ 2 + (W - 0) ^ 2 + 120000 ^ 2)
local full = R.ViewFarZ(409600, 0, 120000, 120000, W, W, 700000, 100)
check(full >= far and full < far + 50000 and full % 50000 == 0, "1200 m: reaches the farthest corner, rounded up")
local half = R.ViewFarZ(409600, 0, 120000, 90000, W, W, 700000, 100)
check(half > 700000 and half < full, "900 m: half way")
check(R.ViewFarZ(409600, 409600, 120000, 500000, 200000, 200000, 700000, 100) == 700000, "a small map never needs more")
-- An eye far past the map's edge still gets the whole map drawn.
local outside = R.ViewFarZ(409600, 941396, 120212, 540000, W, W, 700000, 100)
check(outside >= math.sqrt(409600 ^ 2 + 941396 ^ 2 + 120212 ^ 2), "an eye past the edge reaches the far corners")

-- 2. The per-frame step never moves the camera, and sets FarZ through table.change.
check(R.StepView(C.globals.terrain) == nil and C.hr.FarZ == 700000, "vanilla view: vanilla FarZ")
C.eye = P(409600, 941396, 120212) -- full zoom-out at the centre: the eye is 1.2 km past the +y edge
local farz = R.StepView(C.globals.terrain)
check(farz and C.hr.FarZ == farz and farz > 700000, "far map drawn: FarZ raised")
check(C.sets == 0 and C.eye:y() == 941396, "the eye is left past the map's edge (never pulled in)")
check(C.stack.SuperBigMapZoomFarZ and C.stack.SuperBigMapZoomFarZ.old.FarZ == 700000, "through table.change with vanilla's value kept")
C.eye = P(409600, 380000, 30000)
R.StepView(C.globals.terrain)
check(C.hr.FarZ == 700000 and not C.stack.SuperBigMapZoomFarZ, "back within vanilla's range: vanilla FarZ restored")
-- The overview and its transitions keep the overview's FarZ.
C.eye = P(409600, 941396, 120212)
C.overview = true
check(R.StepView(C.globals.terrain) == nil and C.hr.FarZ == 700000, "overview: untouched")
C.overview = false
C.globals.CameraTransitionThread = {}
check(R.StepView(C.globals.terrain) == nil, "camera transition: untouched")
C.globals.CameraTransitionThread = nil
R.StepView(C.globals.terrain)
check(C.hr.FarZ > 700000, "raised again")
R.StopView()
check(C.hr.FarZ == 700000 and R.ViewStatus().farz == false, "stop restores vanilla FarZ")
R.RestoreVanillaBehavior()
check(C.hr.FarZ == 700000 and C.sets == 0, "vanilla restore leaves vanilla FarZ; the camera was never set")
do
	local R2, C2 = load_module({ enabled = false })
	C2.eye = P(409600, 941396, 120212)
	check(R2.StepView(C2.globals.terrain) == nil and C2.hr.FarZ == 700000, "configuration off: untouched")
end

-- 3. The removed pull-in stays removed.
local src = read("Code/sbm_overview_render.lua"):gsub("\r\n", "\n")
for _, gone in ipairs({ "EyeClampFactor", "ViewHeldByBounds", "InstallScriptedMoveWatch", "rts.SetCamera" }) do
	check(not src:find(gone, 1, true), "the camera pull-in is gone: " .. gone)
end
check(src:find("OverviewRender.StepView(map)\n\t\t\t\tif SpaceSkyEnabled() and OverviewRender.InSettledOverview() then", 1, true)
	and src:find("if SkyEnabled() then OverviewRender.StepSky(map) end", 1, true), "far plane, then sky, each frame")
check(src:find("function OverviewRender.StopSky()\n\tOverviewRender.StopView()", 1, true), "stopping the thread restores FarZ")
for _, path in ipairs({ "Code/ZoomPlus.lua", "Code/sbm_zoomplus_integration.lua" }) do
	check(not read(path):find("AT_FAR_LIMIT", 1, true), path .. ": the pull-in's zoom-limit hook is gone")
end
local config = read("Code/sbm_config.lua")
check(config:find("config.ZoomFarTerrain = true", 1, true) and config:find("C.ZOOM_FAR_TERRAIN = as_bool(config.ZoomFarTerrain)", 1, true), "config key")
check(not config:find("ZoomViewBounds", 1, true), "the old switch is gone")

print("zoom far terrain: " .. checks .. " checks passed")
