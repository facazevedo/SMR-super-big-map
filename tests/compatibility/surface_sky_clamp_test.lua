-- Surface sky clamp: on an expanded surface the mod's Max Zoom Level lifts the camera above the
-- simulated atmosphere and vanilla's sky turns black. The shipped atmosphere shaders draw the sky
-- for a camera no higher than 500 m above the atmosphere base while hr.MeshDebugParam2 holds SBM2;
-- the module sets SBM2 only for an expanded surface and shares the constant with the underground
-- darkness marks (SBM1), never touching a foreign value.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = io.open(path, "rb"); if not f then return nil end
	local s = f:read("*a"); f:close(); return s
end

local function load_module(opts)
	local labels = {}
	local hidden = {
		MountFolder = function(_, _, flags)
			local label = flags:match("label:([%w_]+)"); labels[label] = (labels[label] or 0) + 1; return false
		end,
		UnmountByLabel = function(label) labels[label] = 0 end,
		MountsByLabel = function(label) return labels[label] or 0 end,
	}
	local hr = opts.hr or { MeshDebugParam2 = 0 }
	local globals = {
		FuncResolver = function(name) return function() return hidden[name] end end,
		CurrentMap = opts.current_map, print = function() end,
		LuaRevision = 405907, AssetsRevision = 33225, Platform = { pc = true },
		config = { GraphicsApi = "d3d12" }, hr = hr,
	}
	local SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end,
			SafeCall = function(fn, ...) return pcall(fn, ...) end },
		Config = { UNDERGROUND_COMPLETE_DARKNESS = true, SURFACE_SKY_CLAMP = opts.sky,
			UNDERGROUND_COMPLETE_DARKNESS_LUA_REVISION = 405907,
			UNDERGROUND_COMPLETE_DARKNESS_ASSETS_REVISION = 33225 },
		State = {},
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap, CurrentModPath = "M/",
		io = { exists = function() return true end } }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_underground_darkness.lua", "t", env))()
	return SuperBigMap, hr
end

local MARK, SKY = 1396853041, 1396853042

-- 1. Flag values and the per-map decision.
local sbm, hr = load_module({})
local D = sbm.UndergroundDarkness
check(D.SKY_FLAG == SKY and D.MARK_FLAG == MARK, "flags must be SBM2 / SBM1")
check(D.SkyClampEnabled(), "the clamp defaults on")
check(D.ApplySkyForMap(nil, "Surface", true) == true and hr.MeshDebugParam2 == SKY, "expanded surface: SBM2")
check(sbm.State.surface_sky_clamp == true, "state must report the clamp")
check(D.ApplySkyForMap(nil, "Surface", false) == true and hr.MeshDebugParam2 == 0, "vanilla surface: off")
check(D.ApplySkyForMap(nil, "Underground", true) == true and hr.MeshDebugParam2 == 0, "expanded underground: never the sky flag")
check(D.ApplySkyForMap(nil, nil, true) == true and hr.MeshDebugParam2 == 0, "no map: off")

-- 2. The underground keeps its complete darkness: the lifecycle clears the sky flag first, and
-- even without that the mark flag replaces the mod's own sky flag (and vice versa).
D.ApplySkyForMap(nil, "Surface", true)
D.ApplySkyForMap(nil, "Underground", true)
check(D.ApplyForMap(nil, "Underground", true) == 100 and hr.MeshDebugParam2 == MARK, "lifecycle order: underground gets SBM1")
D.ApplySkyForMap(nil, "Surface", true)
check(hr.MeshDebugParam2 == SKY and sbm.State.underground_darkness_marking == false, "back on the surface: SBM2, marks off")
check(D.ApplyForMap(nil, "Underground", true) == 100 and hr.MeshDebugParam2 == MARK, "SBM1 replaces the mod's own SBM2")
check(sbm.State.surface_sky_clamp == false, "replacing SBM2 must clear the clamp state")
check(D.SetSkyClamp(true) == true and hr.MeshDebugParam2 == SKY, "SBM2 replaces the mod's own SBM1")
D.SetMarking(false)
check(hr.MeshDebugParam2 == SKY, "clearing the marks must not clear the sky flag")
D.ApplyForMap(nil, "Surface", true)
check(hr.MeshDebugParam2 == SKY, "the darkness step on a surface must leave the sky flag")

-- 3. A foreign value is never clobbered, and switching off never clears it.
hr.MeshDebugParam2 = 7
check(D.SetSkyClamp(true) == false and hr.MeshDebugParam2 == 7, "foreign value: clamp refused, value kept")
check(tostring(sbm.State.surface_sky_clamp_reason):find("in use", 1, true), "refusal must say why")
D.SetSkyClamp(false)
check(hr.MeshDebugParam2 == 7, "off must not clear a foreign value")
hr.MeshDebugParam2 = 0

-- 4. Vanilla restore, unmount (mod unloaded) and configuration all leave the sky vanilla.
D.SetSkyClamp(true)
check(D.RestoreVanillaBehavior() == true and hr.MeshDebugParam2 == 0, "vanilla restore clears SBM2")
D.SetSkyClamp(true)
D.Unmount("mod unloaded")
check(hr.MeshDebugParam2 == 0 and D.SetSkyClamp(true) == false and hr.MeshDebugParam2 == 0, "after unmount the clamp stays off")
do
	local s, h = load_module({ sky = false })
	check(s.UndergroundDarkness.SetSkyClamp(true) == false and h.MeshDebugParam2 == 0, "configuration off: never on")
	check(s.UndergroundDarkness.ApplyForMap(nil, "Underground", true) == 100, "configuration off keeps the darkness")
	local late, h2 = load_module({ current_map = { name = "PreGame" } })
	check(late.UndergroundDarkness.SetSkyClamp(true) == false and h2.MeshDebugParam2 == 0,
		"programs not built from the mount (late mount): never on")
end

-- 5. Wiring: the lifecycle applies the sky before the darkness step, with the session gate.
local lifecycle = read("Code/sbm_lifecycle.lua")
local fn = lifecycle:match("local function ApplyUndergroundDarknessState%(map%)(.-)\nend\n")
check(fn, "ApplyUndergroundDarknessState not found")
local sky_at = fn:find("SafeCall(darkness.ApplySkyForMap, map, environment,\n\t\t\tState.expansion_session_active == true and IsModMap(map))", 1, true)
local dark_at = fn:find("SafeCall(darkness.ApplyForMap, map, environment, IsModMap(map))", 1, true)
check(sky_at and dark_at and sky_at < dark_at, "the sky must be applied, session-gated, before the darkness step")
local module = read("Code/sbm_underground_darkness.lua")
check(module:find("Darkness.SetSkyClamp(false)\n\tDarkness.SetMarking(false)", 1, true), "unmount and restore clear both flags")
for _, name in ipairs({ "SbmSkyClamp.fh", "AtmosphereSimulation.fx", "AtmosphereComposition.fx" }) do
	check(module:find('"' .. name .. '"', 1, true), "mount must require " .. name)
end
local config = read("Code/sbm_config.lua")
check(config:find("config.SurfaceSkyClamp = true", 1, true) and config:find("C.SURFACE_SKY_CLAMP = as_bool(config.SurfaceSkyClamp)", 1, true), "config key")

-- 6. Shipped shaders: the flag, the height, and the exact stages that use them.
local helper = read("Shaders/SbmSkyClamp.fh")
check(helper and helper:find("#define SBM_SKY_FLAG " .. SKY, 1, true), "shader flag must match the module")
check(helper:find("#define SBM_SKY_MAX_EYE_HEIGHT 500.0f", 1, true), "clamp height 500 m")
check(helper:find("return MeshDebugParam2 == SBM_SKY_FLAG;", 1, true), "gate on the per-frame constant")
check(helper:find("return SbmSkyClampOn() ? min(viewHeight, SbmSkyMaxViewHeight()) : viewHeight;", 1, true), "height identity with flag off")
check(helper:find("if (!SbmSkyClampOn())\n\t\treturn eyePosPlanet;", 1, true), "eye identity with flag off")
-- The table's horizon angle uses exactly the lookup's formula (AtmosphereCommon.fh).
check(helper:find("sqrt(max(0.0f, clampedHeight * clampedHeight - PlanetRadius * PlanetRadius))", 1, true)
	and helper:find("return PI - acos(Vhorizon / clampedHeight);", 1, true), "horizon formula")
check(helper:find("if (clampedHeight >= viewHeight)\n\t\treturn vanillaAngle;", 1, true), "unclamped heights keep the engine's angle")
local sim = read("Shaders/AtmosphereSimulation.fx")
local comp = read("Shaders/AtmosphereComposition.fx")
for name, s in pairs({ AtmosphereSimulation = sim, AtmosphereComposition = comp, SbmSkyClamp = helper }) do
	check(s and not s:find("\r", 1, true), name .. " must use LF line endings")
	if name ~= "SbmSkyClamp" then
		check(s:find('#include "AtmosphereScatteringModel.fh"\n#include "SbmSkyClamp.fh"\n', 1, true), name .. " includes the helper")
	end
end
local lut = sim:match("#elif defined%(BUILD_SKY_VIEW_LUT%)(.-)#elif defined%(BUILD_SCATTERING_LUT%)")
check(lut, "sky-view table pass not found")
check(lut:find("const float sbmViewHeight = SbmSkyViewHeight(ViewHeight);", 1, true)
	and lut:find("float3 worldPos = float3(0.0f, 0.0f, sbmViewHeight);", 1, true), "table built at the clamped height")
check(lut:find("UvToSkyViewLutParams(viewZenithCosAngle, lightViewAzimuth, INTERP(uv), sbmZenithHorizonAngle);", 1, true), "table uses the clamped horizon")
-- The raw horizon uniform appears only in its declaration and as the clamp's argument.
local raw = lut:gsub("[Ss]bm%w*ZenithHorizonAngle", "")
check(select(2, raw:gsub("ZenithHorizonAngle", "")) == 2, "the raw horizon uniform is read only through the clamp")
local outside = sim:gsub("#elif defined%(BUILD_SKY_VIEW_LUT%).-#elif defined%(BUILD_SCATTERING_LUT%)", "")
check(select(2, outside:gsub("Sbm", "")) == 1, "other passes are untouched (only the include)")
local sky = comp:match("#if defined%(SKY_ONLY%)(.-)#endif // defined%(MOTION_DATA%)\nEND_FRAG_SHADER")
check(sky and sky:find("const float3 worldPos = SbmSkyEyePos(EyePosPlanet);", 1, true), "sky pass looks up at the clamped eye")
check(select(2, comp:gsub("//[^\n]*", ""):gsub("SbmSky", "")) == 2, "composition uses the clamp only in the sky pass (include + eye)")

-- 7. The 4 cache bypass entries of exactly those variants, zero bytes (keys found 2026-11-06 in
-- ShaderCached3d12.fpk of build 405907/33225 with tests/tools/fpk_pack.py: ZenithHorizonAngle
-- with/without MultipleScatteringLUT, the SkyViewLUT texture with/without EyePosWorldMotion).
for _, key in ipairs({ "7003116654577829687", "7716526984114252879", "17836508755300661608", "355326932090614594" }) do
	local s = read("ShaderCache/" .. key)
	check(s ~= nil and #s == 0, "zero-byte bypass entry missing: " .. key)
end

-- 8. The clamp arithmetic as written in the shader, in Lua: identity at or below the height,
-- capped above it, and the table/lookup horizon angles agree for the clamped height.
do
	local R, rcp, H = 3389.5, 1 / 120, 500.0 -- planet units are arbitrary; any consistent scale works
	local maxh = R + H * rcp
	local function height(h) return math.min(h, maxh) end
	local function horizon(h) return math.pi - math.acos(math.sqrt(math.max(0, h * h - R * R)) / h) end
	for _, world in ipairs({ 0, 100, 499.9, 500, 500.1, 1200, 5400 }) do
		local h = R + world * rcp
		local c = height(h)
		if world <= 500 then check(c == h, "identity below the clamp at " .. world)
		else check(math.abs(c - maxh) < 1e-9, "capped above the clamp at " .. world) end
		check(horizon(c) <= horizon(h) + 1e-12, "a lower camera never sees a lower horizon")
	end
end

print("surface sky clamp: " .. checks .. " checks passed")
