-- Repeated zoom-out enters the overview at the far zoom limit (ZoomPlus wrapper of
-- SelectionModeDialog.CheckAboveZoomLimit). When the map edge holds the camera short of that limit
-- (sbm_overview_render keeps the eye over the map), the zoom fraction stays below 1, so the host's
-- AT_FAR_LIMIT callback must count as the limit, or the overview could never be reached by zooming.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function load_zoomplus()
	local clock = 0
	local cam = { zoom = 0.77, props = { LookatDistZoomOut = 600, LookatDistZoomIn = 20 } }
	local modes = {}
	local selection = {}
	selection.CheckAboveZoomLimit = function() modes.original_calls = (modes.original_calls or 0) + 1 end
	local env
	env = setmetatable({
		SelectionModeDialog = selection,
		OverviewModeDialog = { CheckBelowZoomLimit = function() end },
		CurrentMap = { mapdata = { IsAllowedToEnterOverview = true } },
		now = function() return clock end,
		const = { DefaultCameraRTS = { LookatDistZoomOut = 600, LookatDistZoomIn = 20 } },
		GetInGameInterfaceMode = function() return "selection" end,
		cameraRTS = {
			IsActive = function() return true end,
			GetZoom = function() return cam.zoom end,
			GetZoomLimits = function() return 0, 1000 end,
			GetProperties = function() return cam.props end,
			SetProperties = function(_, p) for k, v in pairs(p) do cam.props[k] = v end end,
			GetPosLookAt = function() return {}, {} end,
			GetEye = function() return {} end,
			GetLookAt = function() return {} end,
			SetCamera = function() end,
		},
		camera = { GetEye = function() return {} end },
	}, { __index = _G })
	env._G = env
	assert(loadfile("Code/ZoomPlus.lua", "t", env))()
	local ZP = env.SuperBigMapZoomPlus
	return ZP, selection, cam, modes, function(dt) clock = clock + dt end
end

local ZP, selection, cam, modes, advance = load_zoomplus()
ZP.Enable(true)
check(selection.CheckAboveZoomLimit == ZP.selection_check_above_zoom_limit_wrapper, "the wrapper is installed")
local dlg = { parent = { SetMode = function(_, mode) modes.entered = mode end }, AllowExitToOverview = function() return true end }

-- Held by the map edge (zoom 0.77 < 1): without the callback, wheel-outs never reach the overview.
for _ = 1, 8 do advance(100); selection.CheckAboveZoomLimit(dlg) end
check(modes.entered == nil, "below the limit and not held: no overview")
ZP.Config.AT_FAR_LIMIT = function() return true end
local result
for _ = 1, 8 do advance(100); result = selection.CheckAboveZoomLimit(dlg); if result == "break" then break end end
check(modes.entered == "overview" and result == "break", "held by the edge: repeated zoom-out enters the overview")
-- Slow zoom-outs (more than 500 ms apart) do not, exactly as at the real limit.
modes.entered = nil
for _ = 1, 8 do advance(700); selection.CheckAboveZoomLimit(dlg) end
check(modes.entered == nil, "slow zoom-outs never enter the overview")
-- The real limit still works without the callback.
ZP.Config.AT_FAR_LIMIT = nil
cam.zoom = 1.0
for _ = 1, 8 do advance(100); result = selection.CheckAboveZoomLimit(dlg); if result == "break" then break end end
check(modes.entered == "overview", "zoom 1.0 still enters the overview")

-- Wiring: the integration supplies the callback from the view module.
local integration = read("Code/sbm_zoomplus_integration.lua"):gsub("\r\n", "\n")
check(integration:find("zoom_plus.Config.AT_FAR_LIMIT = function()", 1, true)
	and integration:find("render.ViewHeldByBounds() == true", 1, true), "integration callback")
local render = read("Code/sbm_overview_render.lua"):gsub("\r\n", "\n")
check(render:find("function OverviewRender.ViewHeldByBounds()", 1, true), "view module reports being held")
print("zoom far limit overview: " .. checks .. " checks passed")
