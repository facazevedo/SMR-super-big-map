-- Super Big Map -- "Apply Height Patch for Uniform Stretching" (Options -> Mods -> Super Big Map).
--
-- Owner request 2026-12-12: stretch an expanded surface's heights in the same proportion as its
-- width and length, so terrain and decorations keep their shape. The game stores a height as an
-- unsigned 16-bit value (at most 65535 world units), which a uniform stretch can exceed. The patch
-- lets the expanded surface hold 4/3 of that: its stored value is the world height times 3/4, and
-- every reader of the surface's heights (samplers, area queries, the renderer) gets the stored
-- value times 4/3. Every other map keeps reading its stored values unchanged.
--
-- Rulings (owner 2026-12-12):
--   * Steam 1.2 only (build 26812332: MarsDebug.exe and Mars.exe), PC only. The row is hidden
--     everywhere else.
--   * Local: the patch is bound to one terrain, the expanded surface's, and released when that
--     colony closes.
--   * A save made with the patch asks on load whether to apply it: Apply binds it, Cancel returns
--     to the main menu without playing the colony (owner 2026-12-12).
--   * The option is chosen before a new colony starts: while a colony runs the row is greyed out
--     and cannot change (owner 2026-12-12), and option changes never touch a running colony.
--
-- The native side is HeightPatch/sbm_height_patch.exe, a helper started through the engine's
-- AsyncExec (the game is its parent process). It checks the executable's SHA-256 against its
-- profiles (HeightPatch/sbm_height_patch_<sha16>.txt), installs the detours and binds them to
-- the rendered map's terrain after checking its size and a few of its stored heights, so an
-- expanded underground of the same size is never patched. Sources and generators live in
-- tools/height_patch/.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local HeightPatch = {}
HeightPatch.OPTION_ID = "SuperBigMapUniformHeightPatch"
HeightPatch.DEFAULT = false
-- The surface stores world * 3/4 and reads stored * 4/3.
HeightPatch.WORLD_MUL, HeightPatch.WORLD_DIV = 4, 3
HeightPatch.STORED_MAX = 65535
HeightPatch.HELPER = "HeightPatch/sbm_height_patch.exe"
HeightPatch.BUILD_ID = "steam_1_2"
-- Persisted per map (MapVar): the surface's heights are stored scaled.
HeightPatch.MAP_FLAG = "SuperBigMapHeightPatch"
HeightPatch.PAUSE_REASON = "SuperBigMapHeightPatch"

local State = SuperBigMap.State or {}
SuperBigMap.State = State
State.height_patch = State.height_patch or {}
local state = State.height_patch
-- state.bound: the map the native patch is bound to (nil when unbound).
-- state.declined: maps whose patch the player cancelled this session (weak keys).
state.declined = state.declined or setmetatable({}, { __mode = "k" })

do
	local register = Global("MapVar")
	local registry = Global("MapVarValues")
	if type(register) == "function" and (type(registry) ~= "table" or registry[HeightPatch.MAP_FLAG] == nil) then
		register(HeightPatch.MAP_FLAG, false)
	end
end

local function loc_text(key, args)
	local L = SuperBigMap.Localization
	if type(L) == "table" and type(L.Text) == "function" then return L.Text(key, args) end
	return key
end

local function log(text)
	local print_fn = Global("print")
	if type(print_fn) == "function" then print_fn("[SuperBigMap] height patch: " .. tostring(text)) end
end

-- PC only: consoles never show or use the patch.
function HeightPatch.PlatformSupported()
	local platform = Global("Platform")
	if type(platform) ~= "table" then return false end
	if platform.console or platform.xbox or platform.playstation or platform.ps4 or platform.ps5
		or platform.xbox_one or platform.xbox_series or platform.switch then
		return false
	end
	return platform.pc == true
end

function HeightPatch.BuildSupported()
	local build = SuperBigMap.GameBuild
	return type(build) == "table" and type(build.Id) == "function" and build.Id() == HeightPatch.BUILD_ID
end

-- Whether the option row is shown: PC and Steam 1.2.
function HeightPatch.Visible()
	return HeightPatch.PlatformSupported() and HeightPatch.BuildSupported()
end

-- An engine function the mod environment hides (AsyncExec), reached the way the darkness
-- module reaches the mount functions.
local function engine_function(name)
	local value = Global(name)
	if type(value) == "function" then return value end
	local darkness = SuperBigMap.UndergroundDarkness
	if type(darkness) == "table" and type(darkness.EngineFunction) == "function" then
		return darkness.EngineFunction(name)
	end
	return nil, "engine functions unavailable"
end
HeightPatch.EngineFunction = engine_function

function HeightPatch.HelperPath()
	local mod_path = rawget(_G, "CurrentModPath")
	if type(mod_path) ~= "string" or mod_path == "" then return nil, "mod path unavailable" end
	local path = mod_path .. HeightPatch.HELPER
	local convert = engine_function("ConvertToOSPath")
	if type(convert) ~= "function" then return nil, "ConvertToOSPath unavailable" end
	local ok, os_path = pcall(convert, path)
	if not ok or type(os_path) ~= "string" or os_path == "" then return nil, "helper path unavailable" end
	return os_path
end

-- Whether the patch can be used in this process, or false and the reason.
function HeightPatch.Supported()
	if not HeightPatch.PlatformSupported() then return false, "PC only" end
	if not HeightPatch.BuildSupported() then return false, "Steam 1.2 only" end
	if type(engine_function("AsyncExec")) ~= "function" then return false, "AsyncExec unavailable" end
	local path, why = HeightPatch.HelperPath()
	if not path then return false, why end
	return true
end

-- The account's choice (default off). Mod code cannot read AccountStorage; ModOptions asks the
-- game's own accessor.
function HeightPatch.OptionOn()
	local options = SuperBigMap.ModOptions
	local value
	if type(options) == "table" and type(options.AccountValue) == "function" then
		value = options.AccountValue(HeightPatch.OPTION_ID)
	else
		local get = Global("GetAccountStorageOptionValue")
		if type(get) == "function" then
			local ok, v = pcall(get, HeightPatch.OPTION_ID)
			if ok then value = v end
		end
	end
	if value == true or value == false then return value end
	return HeightPatch.DEFAULT
end

-- Unit conversions for a patched surface. World heights above 87380 cannot be stored.
function HeightPatch.ToStored(world)
	local stored = (3 * world + 2) // 4
	if stored < 0 then return 0 end
	if stored > HeightPatch.STORED_MAX then return HeightPatch.STORED_MAX end
	return stored
end

function HeightPatch.ToWorld(stored)
	return stored * HeightPatch.WORLD_MUL // HeightPatch.WORLD_DIV
end

-- The world-height ceiling of a patched surface.
function HeightPatch.WorldCap(stored_cap)
	return (stored_cap or HeightPatch.STORED_MAX) * HeightPatch.WORLD_MUL // HeightPatch.WORLD_DIV
end

local function is_map(map)
	local t = type(map)
	return t == "table" or t == "userdata"
end

function HeightPatch.IsPatchedMap(map)
	return is_map(map) and map[HeightPatch.MAP_FLAG] == true
end

function HeightPatch.Bound(map)
	return state.bound ~= nil and (map == nil or state.bound == map)
end

-- World units per stored unit for a height grid read from this map: 4/3 for a patched surface,
-- else 1.
function HeightPatch.UnitScale(map)
	-- A float: this game's Lua divides two integers as integers.
	if HeightPatch.IsPatchedMap(map) then return (HeightPatch.WORLD_MUL + 0.0) / HeightPatch.WORLD_DIV end
	return 1
end

-- A colony is running (the engine's own test, GameState.gameplay: set when a map with game
-- logic becomes current, CommonLua/Game.lua). Its surface was generated with or without the
-- patch, so the option is locked until the player is back at the main menu.
function HeightPatch.Locked()
	local game_state = Global("GameState")
	return type(game_state) == "table" and game_state.gameplay and true or false
end

-- Whether a new expanded surface should be generated for the patch: the option is on, the patch
-- is usable here, and the surface can be bound right after its heights are written (it is the
-- current map and the caller may wait for the helper).
function HeightPatch.ForNewSurface(map)
	if not HeightPatch.OptionOn() then return false, "option off" end
	local ok, why = HeightPatch.Supported()
	if not ok then return false, why end
	if Global("CurrentMap") ~= map then return false, "the surface is not the current map" end
	local can_yield = Global("CanYield")
	if type(can_yield) == "function" and not can_yield() then return false, "not in a thread" end
	return true
end

-- In place: world heights -> stored values ((3v + 2) / 4, i.e. rounded), clamped to 16 bits.
function HeightPatch.GridToStored(grid)
	local muldivadd, clamp = Global("GridMulDivAdd"), Global("GridClamp")
	muldivadd(grid, 3, 1, 2)
	muldivadd(grid, 1, 4, 0)
	if type(clamp) == "function" then clamp(grid, 0, HeightPatch.STORED_MAX) end
	return grid
end

-- In place: stored values -> world heights (floor(4v / 3)). The grid must hold values up to
-- 87380 (a 32-bit compute grid).
function HeightPatch.GridToWorld(grid)
	Global("GridMulDivAdd")(grid, HeightPatch.WORLD_MUL, HeightPatch.WORLD_DIV, 0)
	return grid
end

-- ---- the helper -------------------------------------------------------------------------------

-- Runs the helper; returns true and its status line, or false and the reason. Waits (AsyncExec
-- yields), so it must run in a thread.
function HeightPatch.RunHelper(args)
	local exec = engine_function("AsyncExec")
	if type(exec) ~= "function" then return false, "AsyncExec unavailable" end
	local path, why = HeightPatch.HelperPath()
	if not path then return false, why end
	local cmd = string.format('"%s" %s --', path, args)
	local ok, err, exit_code, out = pcall(exec, cmd, "", true, true)
	if not ok then return false, tostring(err) end
	out = type(out) == "string" and out:gsub("%s+$", "") or ""
	if err then return false, tostring(err) .. (out ~= "" and (": " .. out) or "") end
	if exit_code ~= 0 or out:sub(1, 3) ~= "ok " then
		return false, out ~= "" and out:gsub("^error ", "") or ("helper exit code " .. tostring(exit_code))
	end
	state.last_status = out
	return true, out
end

-- key=value pairs of a status line.
function HeightPatch.ParseStatus(line)
	local fields = {}
	for key, value in tostring(line or ""):gmatch("([%w_]+)=(%S+)") do fields[key] = value end
	return fields
end

-- Vertex probes that tell this terrain from any other of the same size: stored heights at four
-- interior vertices, read through the game while the patch is not bound to it.
function HeightPatch.Probes(map, w, h)
	local terrain_api = Global("terrain")
	local const_tbl = Global("const")
	local tile = type(const_tbl) == "table" and tonumber(const_tbl.HeightTileSize) or nil
	if type(terrain_api) ~= "table" or type(terrain_api.GetHeight) ~= "function" or not tile then
		return nil, "terrain height unavailable"
	end
	local probes = {}
	for _, f in ipairs({ { 1, 4, 1, 4 }, { 1, 2, 1, 3 }, { 3, 4, 2, 3 }, { 1, 3, 3, 4 } }) do
		local x, y = w * f[1] // f[2], h * f[3] // f[4]
		local ok, z = pcall(terrain_api.GetHeight, map, x * tile, y * tile)
		if not ok or type(z) ~= "number" then return nil, "terrain height unavailable" end
		probes[#probes + 1] = string.format("--probe %d,%d,%d", x, y, z)
	end
	return table.concat(probes, " ")
end

local function terrain_vertices(map)
	local mapdata = map and map.mapdata
	local w = tonumber(map.SuperBigMapDesiredWidthTiles)
		or (type(mapdata) == "table" and tonumber(mapdata.Width)) or nil
	local h = tonumber(map.SuperBigMapDesiredHeightTiles)
		or (type(mapdata) == "table" and tonumber(mapdata.Height)) or nil
	return w, h
end

-- Binds the patch to map's terrain (installing it when needed). map must be the current map.
-- Returns true, or false and the reason. Waits for the helper.
function HeightPatch.Enable(map, reason)
	if state.bound == map then return true end
	local ok, why = HeightPatch.Supported()
	if not ok then return false, why end
	if Global("CurrentMap") ~= map then return false, "the surface is not the current map" end
	local w, h = terrain_vertices(map)
	if not w or not h then return false, "map size unavailable" end
	-- A bound patch from an earlier map is released first, so the probes read stored values.
	if state.bound ~= nil then
		local released, release_why = HeightPatch.Disable("rebind")
		if not released then return false, release_why end
	end
	local probes, probe_why = HeightPatch.Probes(map, w, h)
	if not probes then return false, probe_why end
	local done, out = HeightPatch.RunHelper(string.format("enable %d %d %s", w, h, probes))
	if not done then
		log("enable failed (" .. tostring(reason) .. "): " .. tostring(out))
		return false, out
	end
	state.bound = map
	state.last_error = nil
	HeightPatch.InstallBuildableUnits()
	log("bound (" .. tostring(reason) .. "): " .. tostring(out))
	local msg = Global("Msg")
	if type(msg) == "function" then msg("SuperBigMapHeightPatchChanged", map, true) end
	return true
end

-- Unbinds and uninstalls the patch. Waits for the helper.
function HeightPatch.Disable(reason)
	local was = state.bound
	state.bound = nil
	local ok, out = HeightPatch.RunHelper("disable")
	if not ok then
		log("disable failed (" .. tostring(reason) .. "): " .. tostring(out))
		state.last_error = out
		return false, out
	end
	log("uninstalled (" .. tostring(reason) .. ")")
	local msg = Global("Msg")
	if was and type(msg) == "function" then msg("SuperBigMapHeightPatchChanged", was, false) end
	return true
end

-- After the patch is bound or released on a running colony: the buildable grid and passability
-- are derived from the heights and must be rebuilt (RebuildGrids does not cover them).
function HeightPatch.RebuildDerivedGrids(map)
	local terrain_api = Global("terrain")
	if type(terrain_api) == "table" then
		if type(terrain_api.InvalidateHeight) == "function" then pcall(terrain_api.InvalidateHeight, map) end
		if type(terrain_api.RebuildPassability) == "function" then pcall(terrain_api.RebuildPassability, map) end
	end
	local rebuild_buildable = Global("RebuildBuildableGrid")
	if type(rebuild_buildable) == "function" and map and map.buildable then pcall(rebuild_buildable, map) end
end

-- Runs fn in a real-time thread (or directly when already in one that can wait).
local function in_thread(fn)
	local can_yield = Global("CanYield")
	if type(can_yield) == "function" and can_yield() then return fn() end
	local create = Global("CreateRealTimeThread")
	if type(create) == "function" then return create(fn) end
end

local function notify_failure(why)
	local wait_message = Global("WaitMessage")
	local desktop = Global("terminal") and Global("terminal").desktop
	if type(wait_message) == "function" then
		pcall(wait_message, desktop, loc_text("height_patch_title"),
			loc_text("height_patch_failed", { reason = tostring(why) }), loc_text("button_ok"))
	end
end

-- The option is on but a new expanded surface could not be bound: it is generated with the
-- standard height stretch, and the player is told once the loading screen is gone.
function HeightPatch.ReportGenerationFailure(why, map)
	state.last_error = tostring(why)
	log("new colony without the patch: " .. tostring(why))
	local create = Global("CreateRealTimeThread")
	if type(create) ~= "function" then return end
	create(function()
		local wait_close = Global("WaitLoadingScreenClose")
		if type(wait_close) == "function" then pcall(wait_close) end
		local wait_message = Global("WaitMessage")
		local desktop = Global("terminal") and Global("terminal").desktop
		if type(wait_message) == "function" then
			pcall(wait_message, desktop, loc_text("height_patch_title"),
				loc_text("height_patch_new_failed", { reason = tostring(why) }), loc_text("button_ok"))
		end
	end)
end

-- The patched surface of the running colony, if any.
function HeightPatch.PatchedSurface()
	local main = Global("MainMap")
	if HeightPatch.IsPatchedMap(main) then return main end
	local maps = Global("LoadedMaps")
	if type(maps) == "table" then
		for _, map in ipairs(maps) do
			if HeightPatch.IsPatchedMap(map) then return map end
		end
	end
end

-- Binds the patch to map, moving the view to it first when the player is elsewhere (the patch
-- binds to the rendered terrain). Must run in a thread.
function HeightPatch.Apply(map, reason)
	if state.bound == map then return true end
	if Global("CurrentMap") ~= map then
		local change = Global("ChangeCurrentMapSlot")
		if type(change) ~= "function" or not map.slot then return false, "cannot show the surface" end
		local ok, err = pcall(change, map.slot)
		if not ok then return false, tostring(err) end
		if Global("CurrentMap") ~= map then return false, "the surface is not the current map" end
	end
	local ok, why = HeightPatch.Enable(map, reason)
	if not ok then return false, why end
	HeightPatch.RebuildDerivedGrids(map)
	return true
end

-- Loading a colony saved with the patch: ask Apply / Cancel (the game stays paused meanwhile).
-- Cancel leaves the colony for the main menu, the way the game's own exits do; where the patch
-- cannot run at all the player is told the terrain will look flatter and the colony loads.
function HeightPatch.PromptOnLoad()
	local map = HeightPatch.PatchedSurface()
	if not map or state.bound == map then return end
	local pause, resume = Global("Pause"), Global("Resume")
	if type(pause) == "function" then pcall(pause, HeightPatch.PAUSE_REASON) end
	local create = Global("CreateRealTimeThread")
	if type(create) ~= "function" then return end
	state.prompt_thread = create(function()
		local wait_close = Global("WaitLoadingScreenClose")
		if type(wait_close) == "function" then pcall(wait_close) end
		local desktop = Global("terminal") and Global("terminal").desktop
		local supported, why = HeightPatch.Supported()
		if not supported then
			local wait_message = Global("WaitMessage")
			if type(wait_message) == "function" then
				pcall(wait_message, desktop, loc_text("height_patch_title"),
					loc_text("height_patch_load_unavailable"), loc_text("button_ok"))
			end
			log("saved with the patch; unavailable here: " .. tostring(why))
		else
			local wait_question = Global("WaitQuestion")
			local answer = "ok"
			if type(wait_question) == "function" then
				local ok, result = pcall(wait_question, desktop, loc_text("height_patch_title"),
					loc_text("height_patch_load_text"), loc_text("button_apply"), loc_text("button_cancel"))
				answer = ok and result or "cancel"
			end
			if answer == "ok" then
				state.declined[map] = nil
				local applied, apply_why = HeightPatch.Apply(map, "load")
				if not applied then notify_failure(apply_why) end
			else
				state.declined[map] = true
				local open_menu = Global("OpenPreGameMainMenu")
				if type(open_menu) == "function" then
					log("cancelled on load: back to the main menu")
					state.prompt_thread = nil
					if type(resume) == "function" then pcall(resume, HeightPatch.PAUSE_REASON) end
					local ok, err = pcall(open_menu)
					if not ok then log("main menu after cancel failed: " .. tostring(err)) end
					return
				end
				log("cancelled on load; no main menu here, the colony stays without the patch")
			end
		end
		state.prompt_thread = nil
		if type(resume) == "function" then pcall(resume, HeightPatch.PAUSE_REASON) end
	end)
end

-- The option changed (OptionsApply) outside a colony: off uninstalls a patch still bound; on
-- binds it to a patched colony the player had cancelled. During a colony the option is locked
-- and its value never changes the colony (a reset to defaults cannot reach it either).
function HeightPatch.OnOptionsApplied()
	if HeightPatch.Locked() then return end
	local on = HeightPatch.OptionOn()
	if state.option_seen == on then return end
	state.option_seen = on
	if not on then
		if state.bound ~= nil then
			local map = state.bound
			in_thread(function()
				local ok, why = HeightPatch.Disable("option off")
				if ok then HeightPatch.RebuildDerivedGrids(map) else notify_failure(why) end
			end)
		end
		return
	end
	local map = HeightPatch.PatchedSurface()
	if map and state.bound ~= map and not state.prompt_thread then
		state.declined[map] = nil
		in_thread(function()
			local ok, why = HeightPatch.Apply(map, "option on")
			if not ok then notify_failure(why) end
		end)
	end
end

-- The bound surface is being destroyed (new game, load, main menu): release the patch before its
-- memory can be reused by another terrain.
function HeightPatch.OnDoneMap(map)
	if state.bound == nil or state.bound ~= map then return end
	state.bound = nil
	in_thread(function() HeightPatch.Disable("map done") end)
end

-- ---- buildable grid units --------------------------------------------------------------------
-- The buildable z grid is 16-bit, so a world height above 655.35 m cannot be stored in it. While
-- the patch is bound to a surface, the native side keeps that surface's buildable z values in
-- STORED units (world * 3/4, at most 65533; 65535 is UnbuildableZ and 65534 a marker of
-- InitBuildableGrid): the hex evaluator stores its result that way, and FlattenTerrainInShape and
-- Landscape_FixBuildable turn the z values they compare with world heights back into world units.
-- Lua sees world heights through BuildableGrid.GetZ. Two Lua-side pieces remain:
--   * ProcessBuildableGrid compares z differences with world thresholds: scale them by 3/4.
--   * TryResolveStaleUnbuildableHexesInFootprint writes a GetZ value back into the grid: it runs
--     with GetZ answering stored values.
-- When the patch is released the surface reads stored values as its world heights, so the same
-- grid stays consistent until RebuildDerivedGrids replaces it.
HeightPatch.UNBUILDABLE_Z = 65535
local patched_hex_grids = setmetatable({}, { __mode = "k" })

local function to_stored_delta(delta)
	if type(delta) ~= "number" then return delta end
	return (3 * delta + 2) // 4
end
HeightPatch.ToStoredDelta = to_stored_delta

-- Whether buildable's z values are stored units right now (the patch is bound to its map).
function HeightPatch.StoredBuildable(buildable)
	local bound = state.bound
	return bound ~= nil and buildable ~= nil and not state.raw_get_z and bound.buildable == buildable
end

local function buildable_class()
	local classes = Global("g_Classes")
	local class = type(classes) == "table" and classes.BuildableGrid or nil
	if type(class) ~= "table" then class = Global("BuildableGrid") end
	if type(class) == "table" then return class end
end

local function wrap_global(name, make)
	local current = Global(name)
	if type(current) ~= "function" then return false end
	state.originals = state.originals or {}
	local original = state.originals[name]
	if original == nil then
		original = current
		state.originals[name] = original
	end
	-- A plain assignment: in the mod sandbox (LuaModEnv) _G is this mod's environment, whose
	-- __newindex writes the game's global table. rawset(_G) would only shadow the name inside the
	-- mod, unseen by the game's own callers (live: BuildableGrid:Build kept calling the C
	-- InitBuildableGrid), so any such shadow is cleared first.
	rawset(_G, name, nil)
	_G[name] = make(original)
	return true
end

-- Wraps BuildableGrid.GetZ, ProcessBuildableGrid, InitBuildableGrid and the stale-hex resolver.
-- Runs at load and again whenever the patch binds a surface: the class rebuild after code mods load
-- (ClassesBuilt) puts the game's own GetZ back on the class, which left Lua reading stored z
-- values on a patched surface (live, 1.2). A class method that is not one of the mod's wrappers is
-- the game's current one and becomes the original; a wrapper is never wrapped again.
function HeightPatch.InstallBuildableUnits()
	local class = buildable_class()
	state.get_z_wrappers = state.get_z_wrappers or setmetatable({}, { __mode = "k" })
	local wrappers = state.get_z_wrappers
	if class and type(class.GetZ) == "function" and not wrappers[class.GetZ] then
		state.original_get_z = class.GetZ
		local original_get_z = state.original_get_z
		do
			local unbuildable = HeightPatch.UNBUILDABLE_Z
			local wrapper
			wrapper = function(self, q, r)
				local z = original_get_z(self, q, r)
				local bound = state.bound
				if bound ~= nil and type(z) == "number" and z < unbuildable - 1 and not state.raw_get_z
					and bound.buildable == self then
					return z * 4 // 3
				end
				return z
			end
			wrappers[wrapper] = true
			class.GetZ = wrapper
		end
	end
	-- BuildableGrid:Build passes map_max_height = UnbuildableZ (65535 world units) when the map has
	-- no visible_height_range, so the hex evaluator rejected every vertex above 655.35 m on the
	-- patched surface (live, 15S67E). There the default ceiling is the patched one; a real range is
	-- kept as it is.
	local world_ceiling = HeightPatch.STORED_MAX * HeightPatch.WORLD_MUL // HeightPatch.WORLD_DIV
	HeightPatch.WORLD_CEILING = world_ceiling
	wrap_global("InitBuildableGrid", function(original)
		return function(map, params, ...)
			local bound = state.bound
			if bound ~= nil and map == bound and type(params) == "table" and params.buildable_grid ~= nil then
				patched_hex_grids[params.buildable_grid] = true
				local max_height = params.map_max_height
				if max_height == nil or max_height == HeightPatch.UNBUILDABLE_Z then
					local raised = {}
					for k, v in pairs(params) do raised[k] = v end
					raised.map_max_height = world_ceiling
					return original(map, raised, ...)
				end
			end
			return original(map, params, ...)
		end
	end)
	wrap_global("ProcessBuildableGrid", function(original)
		return function(params, ...)
			if type(params) == "table" and params.buildable_grid ~= nil and patched_hex_grids[params.buildable_grid] then
				local scaled = {}
				for k, v in pairs(params) do scaled[k] = v end
				scaled.mindelta = to_stored_delta(params.mindelta)
				scaled.maxdelta = to_stored_delta(params.maxdelta)
				return original(scaled, ...)
			end
			return original(params, ...)
		end
	end)
	local function finish_raw(ok, ...)
		state.raw_get_z = nil
		if not ok then error((...), 0) end
		return ...
	end
	wrap_global("TryResolveStaleUnbuildableHexesInFootprint", function(original)
		return function(map, ...)
			if state.bound == nil or map ~= state.bound or state.raw_get_z then return original(map, ...) end
			state.raw_get_z = true
			return finish_raw(pcall(original, map, ...))
		end
	end)
end

function HeightPatch.Status()
	return {
		visible = HeightPatch.Visible(), option = HeightPatch.OptionOn(), bound = state.bound ~= nil,
		last_status = state.last_status, last_error = state.last_error,
	}
end

SuperBigMap.HeightPatch = HeightPatch
HeightPatch.InstallBuildableUnits()

if State.height_patch_messages_registered ~= true then
	State.height_patch_messages_registered = true
	Engine.ChainOnMsg("DoneMap", function(map)
		local live = SuperBigMap.HeightPatch
		if live and type(live.OnDoneMap) == "function" then live.OnDoneMap(map) end
	end)
	Engine.ChainOnMsg("LoadGame", function()
		local live = SuperBigMap.HeightPatch
		if live and type(live.PromptOnLoad) == "function" then live.PromptOnLoad() end
	end)
	Engine.ChainOnMsg("OptionsApply", function()
		local live = SuperBigMap.HeightPatch
		if live and type(live.OnOptionsApplied) == "function" then live.OnOptionsApplied() end
	end)
end
