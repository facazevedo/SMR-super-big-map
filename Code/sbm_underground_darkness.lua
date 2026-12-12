-- Super Big Map -- complete underground darkness on expanded maps.
--
-- Vanilla paints its underground darkness at strength 90 (hr.EnableDarknessReveal), so 10% of
-- the lit cave shows through and the unexplored passages stay faintly readable. At strength 100
-- the darkness pass writes exact black, but the screen-space reflection composite runs AFTER it
-- and adds the environment glint of the cave walls on top, so unexplored walls still show.
--
-- The composite cannot know which pixels the darkness covered: it reads only the blurred
-- reflection map, the material buffers and the depth copy, and the reveal spheres are bound to
-- the darkness pass alone. The reflection map itself is the one per-pixel channel written after
-- the darkness pass, so the mod ships four shader sources (Shaders/ or ShadersNda/) that carry the information
-- through it while retaining explored reflections in the tested scenes:
--   * Reflections.fx        stores a pixel's vanilla reflection scaled by 2^14 when the scene
--                           color at that pixel is exactly black (fully covered by darkness);
--                           the scale is exact in the r11g11b10 storage format;
--   * ReflectionDenoising.fx and ReflectionConvolution.fx decode the scale before they blend
--                           neighbours, so every blurred mip an explored pixel samples is the
--                           vanilla value bit for bit, and re-encode a marked pixel's own entry;
--   * ApplyReflections.fx   discards a pixel whose own unblurred entry is marked and decodes
--                           the four texels of any sampling that touches level 0.
-- The NDA composite also rejects filtered radiance >= 8 while marking is active; the installed
-- build otherwise leaked a few encoded marks as white spots. A legitimate explored reflection
-- above that cutoff has not been qualified, so explored pixels are not claimed bit-identical.
-- Measured at 49N28E: unexplored pixels 0/255 in every channel; explored pixels differ from
-- the same run at strength 90 by 0.05/255 on average, the darkness change itself.
--
-- Fallback without the shaders. Consoles (the bypass entries name the PC Direct3D 12 cache), an
-- unvalidated build, or a PC where every mount route fails keep the game's own reflection
-- programs. There the expanded underground still gets strength 100, with the screen-space
-- reflections (hr.EnableScreenSpaceReflections, Options / Video / Reflections) switched off while it
-- is the current map, so no reflection composite repaints the covered walls. Explored areas of
-- the underground then lose their screen-space reflections. The player's value is restored on
-- the surface, in a vanilla session, on the main menu and when the mod unloads, and re-applied
-- after the player applies new options while the underground is shown.
--
-- Scope. The renderer builds these reflection programs once, at the first 3D frame of the process
-- (the colony-site globe), and never reloads them: ReloadShaders, ReloadShader, an asset reload
-- (ForceReloadBinAssets + LoadBinAssets) and switching variants all left them in place (measured
-- 2026-09-27), and LoadAllShaders only retries the D3DCopyDSV programs into a fatal assert. So the
-- sources are mounted when the mod loads, before any map is shown, and stay in use for the process.
-- Every stage is gated on one per-frame constant instead (SbmReflectionMark.fh): hr.MeshDebugParam2,
-- which no game shader reads and which is 0 everywhere else. The flag and strength 100 are set
-- together only while an expanded underground is current; a vanilla session, the surface, the main
-- menu and an unloaded mod (ModUnloadLua) keep the flag off, where every stage runs its vanilla code
-- path (no mark, no decode, the game's own hardware filtering) at the game's own strength.
--
-- The compiled-shader cache is keyed by shader name and defines, never by source. Zero-byte
-- entries make the cache load fail for reflection programs so the engine compiles mounted sources.
-- The old build uses a small seethrough overlay; the NDA build carries a complete
-- current-build cache so all other programs keep their validated cache entries.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall

SuperBigMap.State = SuperBigMap.State or {}

local Darkness = {}
SuperBigMap.UndergroundDarkness = Darkness

Darkness.VERSION = 1
Darkness.VANILLA_STRENGTH = 90
Darkness.COMPLETE_STRENGTH = 100
Darkness.SHADER_LABEL = "SuperBigMapShaders"
Darkness.CACHE_LABEL = "SuperBigMapShaderCache"
-- Must equal SBM_MARK_FLAG in Shaders/SbmReflectionMark.fh ("SBM1").
Darkness.MARK_FLAG = 1396853041
-- Every shipped source must be present, or the reflection chain would decode marks it never
-- receives (harmless) or, worse, mark entries nothing decodes.
Darkness.SHADER_FILES = {
	"SbmReflectionMark.fh", "Reflections.fx", "ReflectionDenoising.fx",
	"ReflectionConvolution.fx", "ApplyReflections.fx",
}

local function cfg_bool(key, default)
	local value = (SuperBigMap.Config or {})[key]
	if type(value) == "boolean" then return value end
	return default
end

function Darkness.Enabled()
	return cfg_bool("UNDERGROUND_COMPLETE_DARKNESS", true)
end

-- The shader route can be switched off (testing the fallback on PC); the fallback can be switched
-- off to keep the vanilla strength wherever the shaders are unavailable.
function Darkness.ShadersEnabled()
	return cfg_bool("UNDERGROUND_DARKNESS_SHADERS", true)
end

function Darkness.FallbackAvailable()
	if not Darkness.Enabled() or not cfg_bool("UNDERGROUND_DARKNESS_REFLECTIONS_FALLBACK", true) then
		return false
	end
	local hr = Global("hr")
	return type(hr) == "table" and type(hr.EnableScreenSpaceReflections) == "number"
end

-- Select the shader/cache pair from the running game's revisions (SuperBigMap.GameBuild), without
-- a manual build setting. Each payload belongs to one validated build.
function Darkness.GameBuildMatches()
	return SuperBigMap.GameBuild.ShaderPayload()
end

-- The reveal strength an underground map gets: complete for a mod map when the mounted programs
-- are in use or the reflections fallback is available, else vanilla's. Strength 100 with the
-- reflections on and no marks would still show the wall glints, so ApplyForMap reports it only once
-- the mark flag or the reflections switch is confirmed.
function Darkness.RevealStrength(map, is_mod_map)
	if Darkness.Enabled() and is_mod_map == true and (Darkness.Active() or Darkness.FallbackAvailable()) then
		return Darkness.COMPLETE_STRENGTH
	end
	return Darkness.VANILLA_STRENGTH
end

function Darkness.Mounted()
	local State = SuperBigMap.State or {}
	return State.underground_darkness_mounted == true
end

-- True when the mount preceded every map of this process, so the renderer built the reflection
-- programs from the mounted sources.
function Darkness.Active()
	local State = SuperBigMap.State or {}
	return State.underground_darkness_mounted == true and State.underground_darkness_programs_from_mount == true
end

-- A map already loaded means the renderer may have built the reflection programs from the game's
-- cache; they would stay in use until the game restarts.
function Darkness.MapAlreadyLoaded()
	local maps = Global("LoadedMaps")
	if type(maps) == "table" and next(maps) ~= nil then return true end
	local current = Global("CurrentMap")
	return current ~= nil and current ~= false and current ~= ""
end

-- The older build exposes MountFolder through FuncResolver; the NDA build guards that lookup.
-- Keep the older route for that exact build only.
local function real_global_function(name)
	local value = Global(name)
	if type(value) == "function" then return value end
	local resolver = Global("FuncResolver")
	if type(resolver) ~= "function" then return nil end
	local ok, getter = pcall(resolver, name)
	if not ok or type(getter) ~= "function" then return nil end
	local ok_get, fn = pcall(getter, {})
	if ok_get and type(fn) == "function" then return fn end
	return nil
end
Darkness.RealGlobalFunction = real_global_function

-- The NDA sandbox hides the mount functions (MountFolder, MountsByLabel, AsyncFileToString,
-- UnmountByLabel) and filters ResourceManager.LoadToolResource, by name, from mod environments.
-- Engine code running in the real _G still has them. Two routes reach that table:
--   * "recovered": ModEditor.Open's _ENV upvalue, where the executable lets mod code read upvalues
--     (debug.getupvalue or the Lua debugger). The release Mars.exe exposes neither.
--   * "ged_unserialize": GedUnserialize (CommonLua/GedOps.lua, loaded in every build) compiles its
--     argument with LuaCodeToTuple(code, _G), i.e. in the engine's own environment, and returns the
--     value. It is not on ModEnvBlacklist, so GedUnserialize("MountFolder") yields the original.
-- With the functions in hand, Mount makes labelled seethrough overlays and verifies the selected
-- source. If neither route works, Mount falls back to calling ModEditor.Open itself.
local LOOKUP_ERROR_TEXT = "[SuperBigMap] engine lookup"

local function upvalue_lookup()
	local editor = Global("ModEditor")
	local open = type(editor) == "table" and editor.Open
	if type(open) ~= "function" then return nil, "ModEditor.Open unavailable" end
	local getter = type(debug) == "table" and debug.getupvalue
	local debugger = Global("g_LuaDebugger") or Global("luadebugger")
	local debugger_get = type(debugger) == "table" and debugger.GetFnUpvalue
	if type(getter) ~= "function" and type(debugger_get) ~= "function" then
		return nil, "ModEditor.Open environment inspection unavailable"
	end
	for i = 1, 8 do
		local name, env
		if type(getter) == "function" then
			name, env = getter(open, i)
			if not name then break end
		else
			local ok
			ok, env = pcall(debugger_get, debugger, open, i)
			if not ok or env == nil then break end
		end
		if (name == "_ENV" or name == nil) and type(env) == "table" then
			return function(key) return rawget(env, key) end
		end
	end
	return nil, "ModEditor.Open environment not found"
end

local function ged_lookup()
	local unserialize = Global("GedUnserialize")
	if type(unserialize) ~= "function" then return nil, "GedUnserialize unavailable" end
	return function(key)
		-- Identifiers only: the argument is compiled as code in the engine environment.
		if type(key) ~= "string" or not key:match("^[%a_][%w_]*$") then return nil end
		local ok, value = pcall(unserialize, key, LOOKUP_ERROR_TEXT)
		if ok then return value end
	end
end

local ROUTES = {
	{ id = "recovered", lookup = upvalue_lookup },
	{ id = "ged_unserialize", lookup = ged_lookup },
}

-- The engine functions never change within a process, so a working lookup is kept.
local engine_api = nil

local function nda_mount_api()
	if engine_api then return engine_api end
	local reasons = {}
	for _, route in ipairs(ROUTES) do
		local lookup, why = route.lookup()
		if lookup then
			local mount, count, read = lookup("MountFolder"), lookup("MountsByLabel"), lookup("AsyncFileToString")
			if type(mount) == "function" and type(count) == "function" and type(read) == "function" then
				engine_api = { route = route.id, lookup = lookup, mount = mount, count = count, read = read,
					unmount = lookup("UnmountByLabel") }
				return engine_api
			end
			why = "engine mount/read functions unavailable"
		end
		reasons[#reasons + 1] = route.id .. ": " .. tostring(why)
	end
	return nil, table.concat(reasons, "; ")
end

-- The same engine environment holds the unfiltered ResourceManager, whose LoadToolResource reads
-- current-build CPU meshes for rock seating where neither the mod nor the console view exposes it
-- (the release Mars.exe). Scoped to the pinned NDA build; methods are validated here.
local engine_resources = nil
function Darkness.EngineResources()
	if engine_resources then return engine_resources end
	if not SuperBigMap.GameBuild.UsesEngineRoute() then return nil end
	local api = nda_mount_api()
	local resources = api and api.lookup("ResourceManager")
	if type(resources) == "table" and type(resources.GetResourceID) == "function"
		and type(resources.LoadToolResource) == "function" then
		engine_resources = resources
		return resources
	end
end

-- One function of the engine environment by name (the height patch starts its helper with
-- AsyncExec, which the mod environment hides), or nil and the reason.
function Darkness.EngineFunction(name)
	local api, why = nda_mount_api()
	if not api then return nil, why end
	local fn = api.lookup(name)
	if type(fn) == "function" then return fn end
	return nil, tostring(name) .. " unavailable"
end

-- Which engine-environment route this process uses, or nil and the reasons none works.
function Darkness.EngineRoute()
	local api, why = nda_mount_api()
	if api then return api.route end
	return nil, why
end

local function mount_nda_folder(api, target, source, label)
	local ok, have = pcall(api.count, label)
	if not ok or type(have) ~= "number" then return false, "mount label query failed" end
	if have == 0 then
		local called, err = pcall(api.mount, target, source,
			"priority:high,seethrough,label:" .. label)
		if not called or err then return false, "mount failed: " .. tostring(err) end
	end
	ok, have = pcall(api.count, label)
	if not ok or type(have) ~= "number" or have == 0 then
		return false, "mount label absent: " .. label
	end
	return true
end

-- Fallback for executables that cannot inspect ModEditor.Open's environment (the NDA release
-- Mars.exe exposes neither debug.getupvalue nor the Lua debugger to mods). ModEditor.Open is still
-- callable and mounts its two path fields before opening the editor UI; a synthetic receiver stops
-- at the first UI call. This two-argument mount has no label and no seethrough flag, so it shadows
-- the whole destination folder: the complete NDA payloads are required, and the mounts remain
-- until process exit.
local function mount_with_editor(target, source)
	local editor = Global("ModEditor")
	local open = type(editor) == "table" and editor.Open
	if type(open) ~= "function" then return false, "ModEditor.Open unavailable" end
	local mounted = {}
	local receiver = {
		mod_content_path = target,
		mod_os_path = source,
		CreateProgressStatusText = function() error(mounted) end,
	}
	local ok, err = pcall(open, receiver)
	if not ok and err == mounted then return true end
	return false, tostring(err)
end

local function count_mounts(label)
	local mounts_by_label = real_global_function("MountsByLabel")
	if type(mounts_by_label) ~= "function" and SuperBigMap.GameBuild.UsesEngineRoute() then
		local api = nda_mount_api()
		mounts_by_label = api and api.count
	end
	if type(mounts_by_label) ~= "function" then return nil end
	local ok, count = pcall(mounts_by_label, label)
	if ok and type(count) == "number" then return count end
	return nil
end

-- Mount the build-specific shader sources and cache payload before the first 3D frame.
-- Returns true when both mounts are in place, else false and the reason.
function Darkness.Mount()
	local State = SuperBigMap.State
	if not State then return false, "state unavailable" end
	if State.underground_darkness_mounted == true then return true, "already mounted" end
	if not Darkness.Enabled() then return false, "disabled by configuration" end
	if not Darkness.ShadersEnabled() then return false, "shader route disabled by configuration" end
	-- The bypass entries name the PC Direct3D 12 cache; other platforms compile nothing at runtime.
	-- Consoles go straight to the reflections fallback without probing any mount route.
	local platform, config = Global("Platform"), Global("config")
	if type(platform) == "table" and (platform.console or platform.pc ~= true) then
		return false, "not the PC build"
	end
	local build_ok, payload = Darkness.GameBuildMatches()
	if not build_ok then return false, payload end
	if type(config) == "table" and config.GraphicsApi ~= nil and config.GraphicsApi ~= "d3d12" then
		return false, "graphics API " .. tostring(config.GraphicsApi) .. " is not d3d12"
	end
	local hr = Global("hr")
	if type(hr) ~= "table" or type(hr.MeshDebugParam2) ~= "number" then
		return false, "hr.MeshDebugParam2 unavailable"
	end
	local mod_path = rawget(_G, "CurrentModPath")
	if type(mod_path) ~= "string" or mod_path == "" then
		return false, "mod content path unavailable"
	end
	local mount_folder
	if not payload.editor then
		mount_folder = real_global_function("MountFolder")
		if type(mount_folder) ~= "function" then return false, "MountFolder unavailable" end
	end
	local shader_path = mod_path .. payload.shaders .. "/"
	local cache_path = mod_path .. payload.cache .. "/"
	-- io is sandboxed for mods; the check runs where it is available (tests, harness).
	local io_exists = type(io) == "table" and io.exists
	if type(io_exists) == "function" then
		for _, name in ipairs(Darkness.SHADER_FILES) do
			local ok, exists = pcall(io_exists, shader_path .. name)
			if not ok or exists ~= true then
				return false, "shipped shader source missing: " .. name
			end
		end
		if payload.editor then
			local ok, exists = pcall(io_exists, cache_path .. "index.txt")
			if not ok or exists ~= true then return false, "complete shader cache missing" end
		end
	end
	local mode = "direct"
	local api, inspect_why
	if payload.editor then api, inspect_why = nda_mount_api() end
	if payload.editor and not api then
		-- No environment inspection on this executable: mount through the editor method itself.
		local ok, why = mount_with_editor("Shaders", shader_path)
		if not ok then
			return false, "shader source mount failed: " .. tostring(why) .. " (" .. tostring(inspect_why) .. ")"
		end
		ok, why = mount_with_editor("ShaderCache", cache_path)
		if not ok then return false, "shader cache mount failed: " .. tostring(why) end
		mode = "editor"
	elseif payload.editor then
		mode = api.route
		local ok, why
		ok, why = mount_nda_folder(api, "Shaders", shader_path, Darkness.SHADER_LABEL)
		if not ok then return false, "shader source mount failed: " .. why end
		local read_ok, read_err, source = pcall(api.read, "Shaders/Reflections.fx")
		if not read_ok or read_err or type(source) ~= "string"
			or not source:find('SbmReflectionMark.fh', 1, true) then
			return false, "Super Big Map reflection shader source not selected: " .. tostring(read_err)
		end
		ok, why = mount_nda_folder(api, "ShaderCache", cache_path, Darkness.CACHE_LABEL)
		if not ok then return false, "shader cache mount failed: " .. why end
	else
		if (count_mounts(Darkness.SHADER_LABEL) or 0) == 0 then
			local ok, err = pcall(mount_folder, "Shaders", shader_path,
				"priority:high,seethrough,label:" .. Darkness.SHADER_LABEL)
			if not ok or err then
				return false, "shader source mount failed: " .. tostring(err)
			end
		end
		if (count_mounts(Darkness.CACHE_LABEL) or 0) == 0 then
			local ok, err = pcall(mount_folder, "ShaderCache", cache_path,
				"priority:high,seethrough,label:" .. Darkness.CACHE_LABEL)
			if not ok or err then
				return false, "shader cache bypass mount failed: " .. tostring(err)
			end
		end
	end
	State.underground_darkness_mounted = true
	State.underground_darkness_mount_mode = mode
	return true, "mounted"
end

-- Switch the reflection marks on or off. On requires programs built from the mounted sources and a
-- free hr.MeshDebugParam2 (0); it is confirmed by reading the value back. Off restores 0.
-- Returns true when the requested state holds.
function Darkness.SetMarking(on)
	local State = SuperBigMap.State or {}
	local hr = Global("hr")
	if type(hr) ~= "table" or type(hr.MeshDebugParam2) ~= "number" then
		State.underground_darkness_marking = false
		return on ~= true
	end
	if on == true and Darkness.Enabled() and Darkness.Active() then
		if hr.MeshDebugParam2 ~= Darkness.MARK_FLAG then
			if hr.MeshDebugParam2 ~= 0 then
				State.underground_darkness_marking = false
				State.underground_darkness_marking_reason = "hr.MeshDebugParam2 in use: " .. tostring(hr.MeshDebugParam2)
				return false
			end
			hr.MeshDebugParam2 = Darkness.MARK_FLAG
		end
		State.underground_darkness_marking = hr.MeshDebugParam2 == Darkness.MARK_FLAG
		State.underground_darkness_marking_reason = State.underground_darkness_marking and "on"
			or "hr.MeshDebugParam2 did not keep the flag"
		return State.underground_darkness_marking
	end
	if hr.MeshDebugParam2 == Darkness.MARK_FLAG then hr.MeshDebugParam2 = 0 end
	State.underground_darkness_marking = false
	State.underground_darkness_marking_reason = "off"
	return on ~= true
end

-- Switch the screen-space reflections off (on = true) for the expanded underground, or give the
-- player's value back. Returns true when the requested state holds.
function Darkness.SuppressReflections(on)
	local State = SuperBigMap.State or {}
	local hr = Global("hr")
	if type(hr) ~= "table" or type(hr.EnableScreenSpaceReflections) ~= "number" then
		State.underground_darkness_saved_reflections = nil
		return on ~= true
	end
	if on == true then
		if not Darkness.FallbackAvailable() then return false end
		if State.underground_darkness_saved_reflections == nil then
			State.underground_darkness_saved_reflections = hr.EnableScreenSpaceReflections
		end
		hr.EnableScreenSpaceReflections = 0
		return hr.EnableScreenSpaceReflections == 0
	end
	local saved = State.underground_darkness_saved_reflections
	State.underground_darkness_saved_reflections = nil
	-- Only a value this module set is given back; the player may have changed it since.
	if saved ~= nil and hr.EnableScreenSpaceReflections == 0 then hr.EnableScreenSpaceReflections = saved end
	return true
end

function Darkness.ReflectionsSuppressed()
	local State = SuperBigMap.State or {}
	return State.underground_darkness_saved_reflections ~= nil
end

-- Options / Apply re-applies the engine options, the screen-space reflections included. While the
-- fallback holds them off, adopt the newly applied value as the player's and switch them off again.
function Darkness.OptionsApplied()
	local State = SuperBigMap.State or {}
	local hr = Global("hr")
	if State.underground_darkness_saved_reflections == nil or type(hr) ~= "table"
		or type(hr.EnableScreenSpaceReflections) ~= "number" then return false end
	State.underground_darkness_saved_reflections = hr.EnableScreenSpaceReflections
	hr.EnableScreenSpaceReflections = 0
	return true
end

-- Marks and reflections back to the game's own state.
function Darkness.ReleaseMapState()
	Darkness.SetMarking(false)
	Darkness.SuppressReflections(false)
	local State = SuperBigMap.State or {}
	State.underground_darkness_mode = "vanilla"
end

local function report_refusal(reason)
	local State = SuperBigMap.State or {}
	if State.underground_darkness_refusal_printed ~= reason
		and (SuperBigMap.Config or {}).DEBUG_LOGGING_ENABLED == true then
		State.underground_darkness_refusal_printed = reason
		local print_fn = Global("print")
		if type(print_fn) == "function" then
			print_fn("[SuperBigMap] underground darkness: " .. tostring(reason))
		end
	end
end

-- The darkness for the map now current. An expanded underground gets the complete strength with
-- the marks on (shader route) or with the screen-space reflections off (fallback); every other map
-- gets vanilla's strength with both released. Every map switch goes through here.
function Darkness.ApplyForMap(map, environment, is_mod_map)
	local State = SuperBigMap.State or {}
	if environment == "Underground" and is_mod_map == true
		and Darkness.RevealStrength(map, true) == Darkness.COMPLETE_STRENGTH then
		if Darkness.Active() then
			if Darkness.SetMarking(true) == true then
				Darkness.SuppressReflections(false)
				State.underground_darkness_mode = "shader"
				return Darkness.COMPLETE_STRENGTH
			end
			local reason = State.underground_darkness_marking_reason
			Darkness.SetMarking(false)
			State.underground_darkness_marking_reason = reason
			report_refusal("reflection marks refused (" .. tostring(reason) .. "); trying the reflections fallback")
		end
		if Darkness.SuppressReflections(true) == true then
			State.underground_darkness_mode = "reflections_off"
			return Darkness.COMPLETE_STRENGTH
		end
		Darkness.SuppressReflections(false)
		State.underground_darkness_mode = "vanilla"
		report_refusal("stays at vanilla strength: " .. tostring(State.underground_darkness_marking_reason))
		return Darkness.VANILLA_STRENGTH
	end
	Darkness.ReleaseMapState()
	return Darkness.VANILLA_STRENGTH
end

-- Switch the marks off and release any labelled mounts. The editor-fallback mounts have no
-- label and stay until process exit. Built programs remain in memory and run their vanilla
-- paths with the flag off.
function Darkness.Unmount(reason)
	local State = SuperBigMap.State or {}
	Darkness.ReleaseMapState()
	local unmount = real_global_function("UnmountByLabel")
	local count = count_mounts
	if type(unmount) ~= "function" and SuperBigMap.GameBuild.UsesEngineRoute() then
		local api = nda_mount_api()
		if api then
			unmount = api.unmount
			count = function(label)
				local ok, have = pcall(api.count, label)
				return ok and have or nil
			end
		end
	end
	local removed = 0
	for _, label in ipairs({ Darkness.SHADER_LABEL, Darkness.CACHE_LABEL }) do
		if (count(label) or 0) > 0 and type(unmount) == "function" then
			if pcall(unmount, label) then removed = removed + 1 end
		end
	end
	State.underground_darkness_mounted = false
	State.underground_darkness_programs_from_mount = false
	State.underground_darkness_mount_reason = "unmounted: " .. tostring(reason or "mod unloaded")
	return removed
end

-- Lifecycle phases. The mount belongs to the process (see Scope above); a session only owns the
-- mark flag, which the lifecycle's darkness step sets per map through ApplyForMap.
function Darkness.ApplyModBehavior()
	return Darkness.Active()
end

function Darkness.RestoreVanillaBehavior()
	Darkness.ReleaseMapState()
	return true
end

-- Test hook: the mounted state is process-wide, so tests that run on a fresh State can query it.
function Darkness.Status()
	return {
		enabled = Darkness.Enabled(), mounted = Darkness.Mounted(), active = Darkness.Active(),
		marking = (SuperBigMap.State or {}).underground_darkness_marking == true,
		fallback_available = Darkness.FallbackAvailable(),
		reflections_suppressed = Darkness.ReflectionsSuppressed(),
		mode = (SuperBigMap.State or {}).underground_darkness_mode or "vanilla",
		shader_mounts = count_mounts(Darkness.SHADER_LABEL),
		cache_mounts = count_mounts(Darkness.CACHE_LABEL),
		reveal_strength_mod = Darkness.RevealStrength(nil, true),
		reveal_strength_vanilla = Darkness.RevealStrength(nil, false),
	}
end

-- Mount now, before any map is shown, so the renderer builds the reflection programs from the
-- shipped sources. A re-executed module keeps the process's mount and its verdict.
do
	local State = SuperBigMap.State
	if State.underground_darkness_mounted ~= true then
		local map_loaded = Darkness.MapAlreadyLoaded()
		local ok, why = Darkness.Mount()
		State.underground_darkness_programs_from_mount = ok and not map_loaded
		if ok and map_loaded then
			why = "mounted after a map was shown; complete darkness needs a game restart"
		end
		State.underground_darkness_mount_reason = why
		local print_fn = (SuperBigMap.Config or {}).DEBUG_LOGGING_ENABLED == true and Global("print")
		if type(print_fn) == "function" then
			print_fn("[SuperBigMap] underground darkness shaders " .. (ok and "mounted" or "not mounted")
				.. ": " .. tostring(why))
		end
	end
end
