-- Complete underground darkness: the shipped shader sources and cache-bypass entries are mounted
-- when the mod loads, before any map is shown (the renderer builds the reflection programs once per
-- process and never reloads them). Every shader stage is gated on hr.MeshDebugParam2, which the
-- module sets to its flag together with strength 100 only for an expanded underground; everywhere
-- else the flag is 0 and the strength is vanilla's.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

-- Load the module against a stub engine environment.
local function load_module(opts)
	local calls = { mounts = {}, unmounts = {}, reload = 0 }
	local labels = {}
	-- The sandbox hides MountFolder, UnmountByLabel and ReloadShaders from direct lookup; the
	-- module must reach them through the engine's FuncResolver helper, so the stub exposes them
	-- only there.
	local hidden = {}
	local globals = {
		FuncResolver = function(name)
			return function(self) return hidden[name] end
		end,
	}
	hidden.MountFolder = function(target, source, flags)
		calls.mounts[#calls.mounts + 1] = { target = target, source = source, flags = flags }
		if opts.mount_error then return opts.mount_error end
		local label = flags and flags:match("label:([%w_]+)")
		if label then labels[label] = (labels[label] or 0) + 1 end
		return false
	end
	hidden.UnmountByLabel = function(label)
		calls.unmounts[#calls.unmounts + 1] = label
		labels[label] = 0
	end
	hidden.ReloadShaders = function() calls.reload = calls.reload + 1 end
	hidden.MountsByLabel = function(label) return labels[label] or 0 end
	local hr = opts.hr or { MeshDebugParam2 = 0 }
	for k, v in pairs({
		CurrentMap = opts.current_map,
		LoadedMaps = opts.loaded_maps,
		print = function() end,
		LuaRevision = opts.lua_revision or 405907,
		AssetsRevision = opts.assets_revision or 33225,
		Platform = opts.platform or { pc = true },
		config = opts.config or { GraphicsApi = "d3d12" },
		hr = hr,
	}) do globals[k] = v end
	local engine_env
	if opts.lua_revision == 411442 and opts.assets_revision == 35150 then
		-- The engine's own _G: it holds the functions the mod environment hides by name.
		engine_env = {
			MountFolder = hidden.MountFolder,
			MountsByLabel = hidden.MountsByLabel,
			UnmountByLabel = hidden.UnmountByLabel,
			AsyncFileToString = function(path)
				if labels.SuperBigMapShaders and path == "Shaders/Reflections.fx" then
					return nil, opts.wrong_source and "stock source" or '#include "SbmReflectionMark.fh"'
				end
				return "file unavailable"
			end,
			ResourceManager = { GetResourceID = function(path) return path end, LoadToolResource = function() end },
		}
		-- Shaped like ModEditor.generated.lua: mount the two path fields, then open the UI.
		engine_env.GedApp = { Open = function(self) return self:CreateProgressStatusText() end }
		if not opts.no_editor then
			globals.ModEditor = { Open = assert(load(
				"return function(self, ...) MountFolder(self.mod_content_path, self.mod_os_path) return GedApp.Open(self, ...) end",
				"editor", "t", engine_env))() }
		end
		if opts.ged then
			-- As CommonLua/GedOps.lua and Core/ToLuaCode.lua ship it: LuaCodeToTuple(code, _G).
			globals.GedUnserialize = function(code, error_text)
				calls.ged = (calls.ged or 0) + 1
				local func, err = load("return " .. (code or ""), nil, nil, engine_env)
				if not func then return end
				local ok, value = pcall(func)
				if ok then return value end
			end
		end
	end
	if opts.no_resolver then globals.FuncResolver = nil end
	local SuperBigMap = {
		Engine = {
			Global = function(name) return globals[name] end,
			SafeCall = function(fn, ...) return pcall(fn, ...) end,
		},
		Config = { UNDERGROUND_COMPLETE_DARKNESS = opts.enabled },
		State = opts.state or {},
	}
	for key, value in pairs(opts.settings or {}) do SuperBigMap.Config[key] = value end
	local env = setmetatable({
		SuperBigMap = SuperBigMap,
		CurrentModPath = opts.mod_path,
		io = { exists = function(path) return opts.exists(path) end },
	}, { __index = _G })
	env._G = env
	-- The release executable exposes neither debug.getupvalue nor the Lua debugger to mods.
	if opts.no_inspection then env.debug = false end
	assert(loadfile("Code/sbm_game_build.lua", "t", env))()
	local chunk = assert(loadfile("Code/sbm_underground_darkness.lua", "t", env))
	chunk()
	return SuperBigMap, calls, hr, engine_env, globals
end

local all_present = function() return true end
local FLAG = 1396853041

-- 1. Loading the module (no map shown yet) mounts both folders, seethrough with priority, and
-- compiles or reloads nothing itself. The mark flag stays off.
local sbm, calls, hr = load_module({ enabled = true, mod_path = "AppData/Mods/super-big-map/", exists = all_present })
local D = sbm.UndergroundDarkness
check(D.MARK_FLAG == FLAG, "module flag must be SBM1")
check(D.Mounted() and D.Active(), "loading before any map must mount and be active: " .. tostring(sbm.State.underground_darkness_mount_reason))
check(#calls.mounts == 2, "expected two mounts, got " .. #calls.mounts)
check(calls.mounts[1].target == "Shaders" and calls.mounts[1].source == "AppData/Mods/super-big-map/Shaders/", "shader source mount wrong")
check(calls.mounts[2].target == "ShaderCache" and calls.mounts[2].source == "AppData/Mods/super-big-map/ShaderCache/", "cache bypass mount wrong")
for _, m in ipairs(calls.mounts) do
	check(m.flags:find("seethrough", 1, true) and m.flags:find("priority:high", 1, true), "mount must be seethrough with priority: " .. m.flags)
end
check(calls.reload == 0, "the module must never call ReloadShaders (it cannot swap built programs)")
check(hr.MeshDebugParam2 == 0, "loading must leave the mark flag off")

-- 2. The per-map decision: only an expanded underground gets strength 100 with the flag on.
check(D.ApplyForMap(nil, "Underground", true) == 100 and hr.MeshDebugParam2 == FLAG, "expanded underground: strength 100 and flag on")
check(D.ApplyForMap(nil, "Surface", true) == 90 and hr.MeshDebugParam2 == 0, "expanded surface: flag off")
check(D.ApplyForMap(nil, "Underground", true) == 100 and hr.MeshDebugParam2 == FLAG, "back underground: flag on again")
check(D.ApplyForMap(nil, "Underground", false) == 90 and hr.MeshDebugParam2 == 0, "vanilla underground: strength 90, flag off")
check(D.RevealStrength(nil, false) == 90, "a vanilla map must keep strength 90")
D.ApplyForMap(nil, "Underground", true)
check(D.RestoreVanillaBehavior() == true and hr.MeshDebugParam2 == 0, "a vanilla session must clear the flag")
check(D.ApplyModBehavior() == true and hr.MeshDebugParam2 == 0, "starting an expanded session sets nothing until a map needs it")
local ok, why = D.Mount()
check(ok and why == "already mounted" and #calls.mounts == 2, "a second mount must be a no-op")

-- 3. A value someone else put in hr.MeshDebugParam2 is never clobbered; no flag, no strength 100.
hr.MeshDebugParam2 = 7
check(D.ApplyForMap(nil, "Underground", true) == 90 and hr.MeshDebugParam2 == 7, "a foreign value must be kept and complete darkness refused")
D.SetMarking(false)
check(hr.MeshDebugParam2 == 7, "switching off must not clear a foreign value")
hr.MeshDebugParam2 = 0

-- 4. An hr that does not keep the flag (engine without the variable) refuses strength 100.
do
	local sink = setmetatable({}, { __index = function(_, k) if k == "MeshDebugParam2" then return 0 end end,
		__newindex = function() end })
	local s = load_module({ enabled = true, mod_path = "M/", exists = all_present, hr = sink })
	check(s.UndergroundDarkness.Active(), "mounting only needs the variable to read as a number")
	check(s.UndergroundDarkness.ApplyForMap(nil, "Underground", true) == 90, "a flag that does not read back must refuse strength 100")
	check(s.State.underground_darkness_marking_reason == "hr.MeshDebugParam2 did not keep the flag", "reason must say the flag did not hold")
end

-- 5. Mod unloaded: flag off, both folders unmounted, vanilla strength from then on.
D.ApplyForMap(nil, "Underground", true)
check(D.Unmount("mod unloaded") == 2 and hr.MeshDebugParam2 == 0, "unmount must remove both mounts and clear the flag")
check(not D.Mounted() and not D.Active() and D.ApplyForMap(nil, "Underground", true) == 90, "after unmount everything is vanilla")
check(calls.reload == 0, "unmounting must not call ReloadShaders either")

-- The running build is detected without a manual revision setting. The NDA sandbox closes
-- FuncResolver but leaves ModEditor.Open callable. Where its environment can be inspected, the
-- recovered engine functions mount labelled seethrough overlays.
do
	local s, c = load_module({ mod_path = "N/", exists = all_present,
		lua_revision = 411442, assets_revision = 35150, no_resolver = true })
	check(s.UndergroundDarkness.Enabled(), "NDA route must be enabled by default")
	check(s.UndergroundDarkness.Active(), "NDA recovered route must be active at mod load")
	check(s.State.underground_darkness_mount_mode == "recovered", "NDA mount mode must be recovered")
	check(c.mounts[1].flags and c.mounts[1].flags:find("seethrough", 1, true), "recovered mounts are seethrough")
	check(#c.mounts == 2, "NDA route must mount both folders")
	check(c.mounts[1].target == "Shaders" and c.mounts[1].source == "N/ShadersNda/", "NDA shader source path")
	check(c.mounts[2].target == "ShaderCache" and c.mounts[2].source == "N/ShaderCacheNda/", "NDA cache path")
	check(s.UndergroundDarkness.Unmount("test") == 2, "NDA mounts are released by label")
	check(not s.UndergroundDarkness.Active(), "NDA unload must disable marking")
end

-- The NDA release executable cannot inspect ModEditor.Open's environment. The mod falls back to
-- calling ModEditor.Open with a synthetic receiver: the editor mounts both complete payloads
-- (unlabelled, whole-folder) and stops at its first UI call without opening a window.
do
	local s, c = load_module({ mod_path = "N/", exists = all_present,
		lua_revision = 411442, assets_revision = 35150, no_resolver = true, no_inspection = true })
	local D2 = s.UndergroundDarkness
	check(D2.Active(), "NDA release fallback must be active at mod load: "
		.. tostring(s.State.underground_darkness_mount_reason))
	check(s.State.underground_darkness_mount_mode == "editor", "NDA release mount mode must be editor")
	check(#c.mounts == 2, "NDA editor fallback must mount both folders")
	check(c.mounts[1].target == "Shaders" and c.mounts[1].source == "N/ShadersNda/"
		and c.mounts[1].flags == nil, "editor fallback mounts the complete shader payload unlabelled")
	check(c.mounts[2].target == "ShaderCache" and c.mounts[2].source == "N/ShaderCacheNda/"
		and c.mounts[2].flags == nil, "editor fallback mounts the complete cache payload unlabelled")
	check(D2.EngineResources() == nil, "no inspection means no recovered mesh resources")
	check(D2.ApplyForMap(nil, "Underground", true) == 100, "editor fallback gives complete darkness")
	check(D2.Unmount("test") == 0, "unlabelled editor mounts cannot be released")
	check(not D2.Active(), "NDA release unload must disable marking")
end

-- The NDA release executable (goldmaster: no debug library, no Lua debugger) still loads
-- GedUnserialize, which compiles its argument in the engine's own _G. Through it the mod reaches the
-- real mount functions: labelled seethrough overlays, the marked source verified, and the
-- unfiltered ResourceManager for rock seating. The mod environment itself still sees no MountFolder.
do
	local s, c, _, engine, globals = load_module({ mod_path = "N/", exists = all_present,
		lua_revision = 411442, assets_revision = 35150, no_resolver = true, no_inspection = true, ged = true })
	local D2 = s.UndergroundDarkness
	check(D2.Active(), "GedUnserialize route must be active at mod load: "
		.. tostring(s.State.underground_darkness_mount_reason))
	check(s.State.underground_darkness_mount_mode == "ged_unserialize", "mount mode names the GedUnserialize route")
	check(D2.EngineRoute() == "ged_unserialize", "engine route is GedUnserialize")
	check(#c.mounts == 2 and c.mounts[1].source == "N/ShadersNda/" and c.mounts[2].source == "N/ShaderCacheNda/",
		"GedUnserialize route mounts both NDA folders")
	for _, m in ipairs(c.mounts) do
		check(m.flags and m.flags:find("priority:high", 1, true) and m.flags:find("seethrough", 1, true)
			and m.flags:find("label:", 1, true), "GedUnserialize mounts are labelled high-priority seethrough")
	end
	check(globals.MountFolder == nil, "the mod environment still cannot see MountFolder")
	check(D2.EngineResources() == engine.ResourceManager, "GedUnserialize reaches the unfiltered ResourceManager")
	local ged_calls = c.ged
	D2.EngineResources(); D2.EngineRoute()
	check(c.ged == ged_calls, "the engine lookup is cached, not recompiled per call")
	check(D2.ApplyForMap(nil, "Underground", true) == 100, "GedUnserialize route gives complete darkness")
	check(D2.Unmount("test") == 2, "GedUnserialize mounts are released by label")
	check(not D2.Active() and D2.ApplyForMap(nil, "Underground", true) == 90, "after unload darkness is vanilla")
end

-- A wrong source behind the GedUnserialize mount is refused rather than marked active.
do
	local s = load_module({ mod_path = "N/", exists = all_present, lua_revision = 411442,
		assets_revision = 35150, no_resolver = true, no_inspection = true, ged = true, wrong_source = true })
	check(not s.UndergroundDarkness.Active(), "unverified GedUnserialize source must not activate")
	check(tostring(s.State.underground_darkness_mount_reason):find("source not selected", 1, true),
		"refusal names the unselected source")
end

-- The upvalue route is tried first where it works, so MarsDebug evidence keeps its route identity.
do
	local s = load_module({ mod_path = "N/", exists = all_present, lua_revision = 411442,
		assets_revision = 35150, no_resolver = true, ged = true })
	check(s.State.underground_darkness_mount_mode == "recovered", "upvalue route wins where available")
end

-- GedUnserialize without the editor still mounts; neither route nor editor leaves vanilla darkness.
do
	local s = load_module({ mod_path = "N/", exists = all_present, lua_revision = 411442,
		assets_revision = 35150, no_resolver = true, no_inspection = true, ged = true, no_editor = true })
	check(s.UndergroundDarkness.Active() and s.State.underground_darkness_mount_mode == "ged_unserialize",
		"GedUnserialize needs no ModEditor")
end

-- The fallback still needs the complete cache, because the editor mount shadows the whole folder.
do
	local s, c = load_module({ mod_path = "N/", lua_revision = 411442, assets_revision = 35150,
		no_resolver = true, no_inspection = true,
		exists = function(path) return not path:find("index.txt", 1, true) end })
	check(not s.UndergroundDarkness.Active() and #c.mounts == 0, "fallback without the complete cache must not mount")
	check(tostring(s.State.underground_darkness_mount_reason):find("complete shader cache missing", 1, true),
		"fallback refusal names the missing cache")
end

-- Neither inspection nor a callable ModEditor.Open: vanilla darkness, with both reasons recorded.
do
	local s, c = load_module({ mod_path = "N/", exists = all_present, lua_revision = 411442,
		assets_revision = 35150, no_resolver = true, no_inspection = true, no_editor = true })
	local reason = tostring(s.State.underground_darkness_mount_reason)
	check(not s.UndergroundDarkness.Active() and #c.mounts == 0, "no editor means no NDA mount")
	check(reason:find("ModEditor.Open unavailable", 1, true), "refusal names the missing editor: " .. reason)
end

-- 6. A map already shown when the mod loads: the renderer may hold the game's programs, so the
-- module mounts but never reports strength 100 (a restart is needed).
for _, case in ipairs({ { current_map = { name = "PreGame" } }, { loaded_maps = { { name = "PreGame" } } } }) do
	local s = load_module({ enabled = true, mod_path = "M/", exists = all_present,
		current_map = case.current_map, loaded_maps = case.loaded_maps })
	check(s.UndergroundDarkness.Mounted() and not s.UndergroundDarkness.Active(), "a late mount must not be active")
	check(tostring(s.State.underground_darkness_mount_reason):find("restart", 1, true), "late mount reason must ask for a restart")
	check(s.UndergroundDarkness.ApplyForMap(nil, "Underground", true) == 90, "a late mount must keep strength 90")
end

-- 7. A re-executed module keeps the process's mount and verdict.
do
	local state = { underground_darkness_mounted = true, underground_darkness_programs_from_mount = true }
	local s, c = load_module({ enabled = true, mod_path = "M/", exists = all_present, state = state,
		current_map = { name = "Surface" } })
	check(#c.mounts == 0 and s.UndergroundDarkness.Active(), "re-execution must not remount or lose the verdict")
end

-- 8. Every refusal to mount falls back to vanilla strength and says why.
local function refused(opts, needle, message)
	opts.enabled = opts.enabled ~= false
	opts.mod_path = opts.mod_path or "M/"
	opts.exists = opts.exists or all_present
	local s, c = load_module(opts)
	check(not s.UndergroundDarkness.Mounted(), message .. ": must not mount")
	check(tostring(s.State.underground_darkness_mount_reason):find(needle, 1, true),
		message .. ": reason " .. tostring(s.State.underground_darkness_mount_reason))
	check(s.UndergroundDarkness.ApplyForMap(nil, "Underground", true) == 90, message .. ": strength 90")
	return c
end
refused({ exists = function(p) return not p:find("ApplyReflections", 1, true) end }, "ApplyReflections.fx", "missing source")
refused({ no_resolver = true }, "MountFolder unavailable", "no resolver")
refused({ lua_revision = 405906 }, "no shader payload for game build", "Lua before 1.1.1")
refused({ lua_revision = 411442 }, "no shader payload for game build", "current-game Lua on the 1.1.1 assets")
do
	-- A later 1.1.x revision on the same assets (Steam's "1.1.1" branch, 406343) mounts the 1.1.1 payload.
	local s, c = load_module({ enabled = true, mod_path = "M/", exists = all_present, lua_revision = 406343 })
	check(s.UndergroundDarkness.Mounted() and #c.mounts == 2, "1.1.1.406343 mounts the 1.1.1 payload")
end
refused({ assets_revision = 1 }, "no shader payload for game build", "other assets build")
refused({ lua_revision = 411443, assets_revision = 35150 }, "no shader payload for game build", "unknown update")
refused({ platform = { pc = false, xbox = true } }, "not the PC build", "console")
refused({ config = { GraphicsApi = "vulkan" } }, "is not d3d12", "other graphics API")
refused({ hr = {} }, "hr.MeshDebugParam2 unavailable", "no flag variable")
refused({ mount_error = "no such folder" }, "mount failed", "mount error")
refused({ lua_revision = 411442, assets_revision = 35150, wrong_source = true },
	"reflection shader source not selected", "NDA wrong shader source")
local c = refused({ enabled = false }, "disabled by configuration", "disabled")
check(#c.mounts == 0, "disabled configuration must not mount")

-- 9. Wiring: lifecycle phases, the mod-unload hook, the per-map decision at both darkness sites,
-- and the shader flag.
local lifecycle = read("Code/sbm_lifecycle.lua")
local apply = lifecycle:match("local APPLY_ORDER = (%b{})")
local restore = lifecycle:match("local RESTORE_ORDER = (%b{})")
check(apply and apply:find('"UndergroundDarkness"', 1, true), "the expanded-session apply phase must include the module")
check(restore and restore:find('"UndergroundDarkness"', 1, true), "the vanilla restore phase must clear the flag")
check(restore:find('"UndergroundDarkness"', 1, true) < restore:find('"HeatSafety"', 1, true), "restore must run in reverse order")
check(lifecycle:find('RegisterOnce("ModUnloadLua"', 1, true) and lifecycle:find('darkness.Unmount, "mod unloaded"', 1, true),
	"unloading the mod must unmount")
check(lifecycle:find("SafeCall(darkness.ApplyForMap, map, environment, IsModMap(map))", 1, true), "lifecycle darkness state must use ApplyForMap")
check(lifecycle:find("SafeCall(darkness.ReleaseMapState)", 1, true), "lifecycle must release the flag and the reflections whenever the map is not a complete-darkness underground")
check(lifecycle:find('RegisterOnce("OptionsApply"', 1, true) and lifecycle:find("SafeCall(darkness.OptionsApplied)", 1, true),
	"applying options must re-apply the reflections fallback")
local generation = read("Code/sbm_map_generation.lua")
check(generation:find("pcall(darkness.ApplyForMap, map, environment, is_mod_map)", 1, true), "EnsureVanillaDarknessReady must use ApplyForMap")
check(not generation:find('local expected = environment == "Underground" and 90 or 0', 1, true), "hard-coded strength 90 must be gone")
for _, path in ipairs({ "Code/sbm_lifecycle.lua", "Code/sbm_map_generation.lua", "Code/sbm_underground_darkness.lua" }) do
	local src = read(path)
	check(not src:find("EnsureShadersActive", 1, true), path .. " must not keep the ReloadShaders switch")
	check(not src:find('real_global_function("ReloadShaders")', 1, true), path .. " must not call ReloadShaders")
end
local module = read("Code/sbm_underground_darkness.lua")
check(module:find("\ndo\n\tlocal State = SuperBigMap.State\n\tif State.underground_darkness_mounted ~= true then", 1, true), "the module must mount at load")
local header = read("Shaders/SbmReflectionMark.fh")
check(header:find("#define SBM_MARK_FLAG " .. FLAG, 1, true), "shader flag must match the module flag")
local config = read("Code/sbm_config.lua")
check(config:find("config.UndergroundCompleteDarkness = true", 1, true), "complete darkness must default on")
check(config:find("C.UNDERGROUND_COMPLETE_DARKNESS = as_bool(config.UndergroundCompleteDarkness)", 1, true), "config key missing")
check(not config:find("UndergroundCompleteDarknessLuaRevision", 1, true), "build choice must not require a manual Lua revision")
check(not config:find("UndergroundCompleteDarknessAssetsRevision", 1, true), "build choice must not require a manual asset revision")
check(config:find("config.UndergroundDarknessShaders = true", 1, true), "the shader route must default on")
check(config:find("config.UndergroundDarknessReflectionsFallback = true", 1, true), "the reflections fallback must default on")
local metadata = read("metadata.lua")
local pos_dark = metadata:find("Code/sbm_underground_darkness.lua", 1, true)
local pos_life = metadata:find("Code/sbm_lifecycle.lua", 1, true)
check(pos_dark and pos_life and pos_dark < pos_life, "darkness module must load before the lifecycle")

-- Fallback without the shaders: strength 100 with the screen-space reflections off while an
-- expanded underground is current, the player's value restored everywhere else.
local function fallback_case(opts)
	opts.mod_path = opts.mod_path or "AppData/Mods/super-big-map/"
	opts.exists = opts.exists or all_present
	opts.hr = opts.hr or { MeshDebugParam2 = 0, EnableScreenSpaceReflections = 1 }
	local s, c, h = load_module(opts)
	return s, s.UndergroundDarkness, c, h
end

-- Consoles: no mount route is probed at all.
for _, platform in ipairs({ { console = true, playstation = true }, { console = true, xbox = true },
	{ console = true, pc = true } }) do
	local s, d, c, h = fallback_case({ enabled = true, platform = platform, lua_revision = 411442,
		assets_revision = 35150, ged = true })
	check(#c.mounts == 0 and (c.ged or 0) == 0, "a console must not probe any mount route")
	check(not d.Mounted() and s.State.underground_darkness_mount_reason == "not the PC build", "console mount reason")
	check(d.FallbackAvailable() and d.RevealStrength(nil, true) == 100, "a console keeps complete darkness through the fallback")
	check(d.ApplyForMap(nil, "Underground", true) == 100 and h.EnableScreenSpaceReflections == 0 and h.MeshDebugParam2 == 0,
		"console expanded underground: strength 100, reflections off, no marks")
	check(d.Status().mode == "reflections_off" and d.Status().reflections_suppressed == true, "status reports the fallback")
	check(d.ApplyForMap(nil, "Underground", true) == 100 and s.State.underground_darkness_saved_reflections == 1,
		"re-applying keeps the player's original value")
	check(d.ApplyForMap(nil, "Surface", true) == 90 and h.EnableScreenSpaceReflections == 1, "the surface gets the reflections back")
	check(d.ApplyForMap(nil, "Underground", false) == 90 and h.EnableScreenSpaceReflections == 1, "a vanilla underground keeps them")
	-- Options / Apply while underground: the engine writes the player's value back.
	d.ApplyForMap(nil, "Underground", true)
	h.EnableScreenSpaceReflections = 1
	check(d.OptionsApplied() == true and h.EnableScreenSpaceReflections == 0, "applying options keeps them off underground")
	-- The player chose Reflections: Off in the same dialog; leaving must keep it off.
	h.EnableScreenSpaceReflections = 0
	d.OptionsApplied()
	check(d.ApplyForMap(nil, "Surface", true) == 90 and h.EnableScreenSpaceReflections == 0, "the player's new Off value is kept")
	check(d.OptionsApplied() == false, "applying options on the surface changes nothing")
	h.EnableScreenSpaceReflections = 2
	d.ApplyForMap(nil, "Underground", true)
	check(d.RestoreVanillaBehavior() == true and h.EnableScreenSpaceReflections == 2 and d.Status().mode == "vanilla",
		"a vanilla session restores the reflections")
	d.ApplyForMap(nil, "Underground", true)
	d.Unmount("test")
	check(h.EnableScreenSpaceReflections == 2 and not d.ReflectionsSuppressed(), "unloading the mod restores the reflections")
	-- A value changed by someone else while suppressed is not overwritten on release.
	d.ApplyForMap(nil, "Underground", true)
	h.EnableScreenSpaceReflections = 3
	d.ReleaseMapState()
	check(h.EnableScreenSpaceReflections == 3, "a foreign value is kept on release")
end

-- PC with the shader route active: the reflections are untouched.
do
	local s, d, c, h = fallback_case({ enabled = true })
	check(d.Active() and #c.mounts == 2, "PC shader route mounts")
	check(d.ApplyForMap(nil, "Underground", true) == 100 and h.MeshDebugParam2 == FLAG and h.EnableScreenSpaceReflections == 1,
		"shader route keeps the reflections on")
	check(d.Status().mode == "shader", "status reports the shader route")
	-- The marks refused (foreign value): the fallback still gives complete darkness.
	d.ApplyForMap(nil, "Surface", true)
	h.MeshDebugParam2 = 7
	check(d.ApplyForMap(nil, "Underground", true) == 100 and h.MeshDebugParam2 == 7 and h.EnableScreenSpaceReflections == 0,
		"refused marks fall back to the reflections switch")
	d.ApplyForMap(nil, "Surface", true)
	check(h.EnableScreenSpaceReflections == 1 and h.MeshDebugParam2 == 7, "surface after the fallback")
end

-- PC with the shader route switched off by configuration (how the fallback is tested on PC).
do
	local s, d, c, h = fallback_case({ enabled = true, settings = { UNDERGROUND_DARKNESS_SHADERS = false } })
	check(#c.mounts == 0 and not d.Active(), "shaders off: nothing mounted")
	check(s.State.underground_darkness_mount_reason == "shader route disabled by configuration", "shaders off reason")
	check(d.ApplyForMap(nil, "Underground", true) == 100 and h.EnableScreenSpaceReflections == 0, "shaders off: fallback")
end

-- An unvalidated PC build and a failed mount also fall back.
do
	local _, d, c, h = fallback_case({ enabled = true, lua_revision = 1, assets_revision = 2 })
	check(#c.mounts == 0 and d.ApplyForMap(nil, "Underground", true) == 100 and h.EnableScreenSpaceReflections == 0,
		"unvalidated build: fallback")
	_, d, c, h = fallback_case({ enabled = true, mount_error = "denied" })
	check(not d.Active() and d.ApplyForMap(nil, "Underground", true) == 100 and h.EnableScreenSpaceReflections == 0,
		"failed mount: fallback")
end

-- Fallback switched off, darkness switched off, or no reflections setting: vanilla strength, untouched.
do
	local _, d, _, h = fallback_case({ enabled = true, platform = { console = true },
		settings = { UNDERGROUND_DARKNESS_REFLECTIONS_FALLBACK = false } })
	check(d.ApplyForMap(nil, "Underground", true) == 90 and h.EnableScreenSpaceReflections == 1, "fallback off: vanilla")
	_, d, _, h = fallback_case({ enabled = false, platform = { console = true } })
	check(not d.FallbackAvailable() and d.ApplyForMap(nil, "Underground", true) == 90 and h.EnableScreenSpaceReflections == 1,
		"darkness off: vanilla")
	_, d, _, h = fallback_case({ enabled = true, platform = { console = true }, hr = { MeshDebugParam2 = 0 } })
	check(d.ApplyForMap(nil, "Underground", true) == 90 and h.EnableScreenSpaceReflections == nil, "no reflections setting: vanilla")
end
print("underground darkness module: " .. checks .. " checks passed")
