-- The overview's sun-shadow range is its own value, not the far plane's. With 12,000,000 (the far
-- plane, which must reach Mars) MarsDebug raised reShadowmapMath.cpp(183) "p.z + edge.z*t - fMinHeight
-- < 0.0015f" when map generation switched maps under the overview camera (2026-11-07: reproduced
-- with a render-state sampler, 6 generations in one process; the assert came as the expanded map
-- returned with the shadow range at 12,000,000 and the camera mid-move, 11 km up). The expanded
-- map's farthest point is about 1,500,000 from the overview camera; measured at dawn, its shadows
-- are unchanged at 2,000,000. Run from the repository root.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"):gsub("\r\n", "\n"); f:close(); return s
end

local function load_module(config, with_table_change)
	local hr = { FarZ = 1500000, ShadowRangeOverride = 1500000, ShadowFadeOutRangePercent = 30 }
	local changes = {}
	local table_api = nil
	if with_table_change then
		table_api = {
			change = function(t, key, values)
				changes[key] = {}
				for k, v in pairs(values) do changes[key][k] = t[k]; t[k] = v end
			end,
			restore = function(t, key)
				for k, v in pairs(changes[key] or {}) do t[k] = v end
				changes[key] = nil
			end,
		}
	end
	local globals = { hr = hr, table = table_api, const = { Scale = { m = 100 } } }
	local SuperBigMap = { Engine = { Global = function(name) return globals[name] end }, Config = config or {} }
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_overview_render.lua", "t", env))()
	return SuperBigMap.OverviewRender, hr
end

-- 1. Defaults: the far plane reaches Mars, the shadows reach the map.
for _, with_change in ipairs({ true, false }) do
	local R, hr = load_module({}, with_change)
	R.Apply(true)
	local how = with_change and " (table.change)" or " (direct)"
	check(hr.FarZ == 12000000, "far plane 12,000,000" .. how)
	check(hr.ShadowRangeOverride == 2000000, "shadow range 2,000,000, not the far plane's" .. how)
	check(hr.ShadowFadeOutRangePercent == 0, "no fade inside the map" .. how)
	R.Apply(true)
	check(hr.ShadowRangeOverride == 2000000, "re-applied: still the map's range" .. how)
	R.Apply(false)
	check(hr.FarZ == 1500000 and hr.ShadowRangeOverride == 1500000 and hr.ShadowFadeOutRangePercent == 30,
		"leaving the overview gives the game's values back" .. how)
end

-- 2. Configurable, apart from the far plane.
local R2, hr2 = load_module({ OVERVIEW_FAR_Z = 9000000, OVERVIEW_SHADOW_RANGE = 1800000 }, true)
R2.Apply(true)
check(hr2.FarZ == 9000000 and hr2.ShadowRangeOverride == 1800000, "both from the config")

-- 3. The config's defaults and the reason stay with them.
local cfg = read("Code/sbm_config.lua")
check(cfg:find("config.OverviewShadowRange = 2000000", 1, true)
	and cfg:find("C.OVERVIEW_SHADOW_RANGE = as_number(config.OverviewShadowRange, 2000000)", 1, true), "config: 2,000,000")
check(cfg:find("config.OverviewFarZ = 12000000", 1, true), "the far plane is unchanged (Mars needs it)")
local src = read("Code/sbm_overview_render.lua")
check(not src:find("ShadowRangeOverride = OVERVIEW_FAR_Z", 1, true), "the shadow range never takes the far plane's value")

print("overview shadow range: " .. checks .. " checks passed")
