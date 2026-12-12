-- "Apply Height Patch for Uniform Stretching" (Code/sbm_height_patch.lua, owner 2026-12-12):
--   * the row and its guide section exist only on PC with Steam 1.2 (hidden on consoles and other
--     builds), off by default, saved with the account;
--   * the patch is local: bound to the expanded surface's terrain (the current map, identified by
--     its size and probed stored heights), released when that map is destroyed and uninstalled
--     when the option is turned off;
--   * a save made with the patch pauses on load and asks Apply / Cancel; Apply binds the patch
--     (moving the view to the surface first) and rebuilds the derived grids, Cancel leaves it off;
--   * a new expanded surface binds the patch before its heights are written and runs the uniform
--     Z transform in stored units (world * 3/4) while stamping the world transform;
--   * world-unit thresholds of the post-transform terrain passes follow the stored units.
local need = assert
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = need(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local globals, account, calls, heights
local function load(opts)
	opts = opts or {}
	account = opts.account or {}
	calls = { exec = {}, msgs = {}, pause = {}, resume = {}, rebuild = {}, questions = {}, messages = {} }
	heights = opts.heights or {}
	globals = {
		Platform = opts.platform or { pc = true },
		LuaRevision = opts.lua or 411514, AssetsRevision = opts.assets or 35171,
		CanYield = function() return opts.can_yield ~= false end,
		ConvertToOSPath = function(p) return "C:\\Mods\\" .. p:gsub("/", "\\") end,
		AsyncExec = function(cmd, dir, hidden, capture)
			calls.exec[#calls.exec + 1] = cmd
			if opts.exec then return opts.exec(cmd) end
			if cmd:find(" enable ") then return nil, 0, "ok installed=1 terrain=1F\r\n" end
			return nil, 0, "ok installed=0\r\n"
		end,
		GetAccountStorageOptionValue = function(id) return account[id] end,
		const = { HeightTileSize = 100 },
		terrain = {
			GetHeight = function(map, x, y) return heights[x .. "," .. y] or (x + y) % 65536 end,
			InvalidateHeight = function(map) calls.rebuild[#calls.rebuild + 1] = "invalidate" end,
			RebuildPassability = function(map) calls.rebuild[#calls.rebuild + 1] = "passability" end,
		},
		RebuildBuildableGrid = function(map) calls.rebuild[#calls.rebuild + 1] = "buildable" end,
		Msg = function(name, ...) calls.msgs[#calls.msgs + 1] = { name, ... } end,
		print = function() end,
		Pause = function(reason) calls.pause[#calls.pause + 1] = reason end,
		Resume = function(reason) calls.resume[#calls.resume + 1] = reason end,
		CreateRealTimeThread = function(fn) fn(); return "thread" end,
		WaitLoadingScreenClose = function() end,
		WaitQuestion = function(parent, caption, text, ok_text, cancel_text)
			calls.questions[#calls.questions + 1] = { caption = caption, text = text, ok = ok_text, cancel = cancel_text }
			return opts.answer or "ok"
		end,
		WaitMessage = function(parent, caption, text)
			calls.messages[#calls.messages + 1] = { caption = caption, text = text }
		end,
		ChangeCurrentMapSlot = function(slot)
			calls.changed_slot = slot
			globals.CurrentMap = globals.Maps[slot]
		end,
		terminal = { desktop = {} },
		g_Classes = { BuildableGrid = { GetZ = function(self, q, r) return self.z_grid:get(q, r) end } },
		InitBuildableGrid = function(map, params) calls.init = params end,
		ProcessBuildableGrid = function(params) calls.process = params end,
		TryResolveStaleUnbuildableHexesInFootprint = function(map, ...)
			calls.resolve_z = globals.g_Classes.BuildableGrid.GetZ(map.buildable, 1, 1)
			if opts.resolve_error then error(opts.resolve_error) end
			return true, ...
		end,
		OpenPreGameMainMenu = not opts.no_menu and function() calls.menu = (calls.menu or 0) + 1 end or nil,
		MapVar = function(name, default) globals.MapVarValues = globals.MapVarValues or {}; globals.MapVarValues[name] = default end,
		Maps = {},
	}
	CurrentModPath = "Mods/super-big-map/"
	SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end, ChainOnMsg = function() end },
		State = {},
	}
	need(loadfile("Code/sbm_localization.lua"))()
	need(loadfile("Code/sbm_game_build.lua"))()
	need(loadfile("Code/sbm_height_patch.lua"))()
	if opts.page then need(loadfile("Code/sbm_mod_options.lua"))() end
	return SuperBigMap.HeightPatch
end

local function surface(slot)
	local map = { slot = slot or 1, SuperBigMapDesiredWidthTiles = 8192, SuperBigMapDesiredHeightTiles = 8192,
		mapdata = { Width = 8192, Height = 8192 }, buildable = {} }
	globals.Maps[map.slot] = map
	return map
end

-- 1. Where the patch exists: PC with Steam 1.2 only.
local HP = load()
check(HP.Visible() == true and HP.Supported() == true, "PC Steam 1.2 supports the patch")
HP = load({ platform = { pc = true, console = true } })
check(HP.Visible() == false and HP.Supported() == false, "a console never shows or uses the patch")
HP = load({ platform = { xbox = true } })
check(HP.Visible() == false, "an Xbox never shows the patch")
HP = load({ lua = 405907, assets = 33225 })
check(HP.Visible() == false and select(2, HP.Supported()) == "Steam 1.2 only", "1.1.1 hides the patch")
HP = load()
check(globals.MapVarValues[HP.MAP_FLAG] == false, "the colony flag is a persisted MapVar")

-- 1b. The mod sandbox (CommonLua/Modding/Mod.lua, LuaModEnv): a mod's _G is its own environment; an
-- assignment goes through __newindex into the game's global table, while rawset(_G) only shadows the
-- name inside the mod. The global wrappers must reach the game's table (live: BuildableGrid:Build
-- still called the C InitBuildableGrid, so the patched height ceiling never applied).
do
	load()
	local game = {}
	local env = setmetatable({}, { __index = _G, __newindex = function(_, k, v) rawset(game, k, v) end })
	rawset(env, "_G", env)
	rawset(env, "rawget", function(t, k) -- the sandbox's safe_rawget: the environment falls through to globals
		local v = rawget(t, k)
		if v == nil and t == env then return rawget(_G, k) end
		return v
	end)
	need(loadfile("Code/sbm_height_patch.lua", "t", env))()
	for _, name in ipairs({ "InitBuildableGrid", "ProcessBuildableGrid", "TryResolveStaleUnbuildableHexesInFootprint" }) do
		check(type(rawget(game, name)) == "function" and rawget(game, name) ~= globals[name] and rawget(env, name) == nil,
			"the sandboxed mod wraps the game's own " .. name)
	end
end

-- 2. Units: the surface stores world * 3/4 and reads stored * 4/3.
check(HP.WorldCap() == 87380, "the patched ceiling is 4/3 of 65535")
for _, v in ipairs({ 0, 1, 2, 3, 999, 33333, 65535 }) do
	check(HP.ToStored(HP.ToWorld(v)) == v, "stored -> world -> stored is exact for " .. v)
end
check(HP.ToStored(87380) == 65535 and HP.ToStored(100000) == 65535, "stored values clamp to 16 bits")
check(math.abs(HP.UnitScale({ [HP.MAP_FLAG] = true }) - 4 / 3) < 1e-9 and HP.UnitScale({}) == 1,
	"only a patched surface reads in 4/3 units")

-- 3. The option: off by default, from the account.
check(HP.OptionOn() == false, "the option is off by default")

-- 4. Enable binds the current surface with its size and probed stored heights.
HP = load({ account = { SuperBigMapUniformHeightPatch = true } })
local map = surface()
globals.CurrentMap = map
check(HP.OptionOn() == true, "the account turns the option on")
local ok = HP.Enable(map, "test")
check(ok == true and HP.Bound(map), "the current surface binds")
local cmd = calls.exec[1]
check(cmd:find('^"C:\\Mods\\Mods\\super%-big%-map\\HeightPatch\\sbm_height_patch%.exe" enable 8192 8192 ') ~= nil,
	"the helper runs from the mod folder with the surface size: " .. cmd)
check(cmd:find("%-%-probe 2048,2048,%d+") and select(2, cmd:gsub("%-%-probe", "")) == 4 and cmd:sub(-3) == " --",
	"four probes of stored heights end with --")
check(cmd:find("%-%-probe 2048,2048," .. tostring((2048 * 100 + 2048 * 100) % 65536)) ~= nil,
	"a probe is the stored height read at the vertex position")
check(calls.msgs[1][1] == "SuperBigMapHeightPatchChanged" and calls.msgs[1][3] == true, "binding is announced")
check(HP.Enable(map, "again") == true and #calls.exec == 1, "a bound surface is not bound twice")

HP = load()
map = surface()
globals.CurrentMap = { slot = 2 }
local why
ok, why = HP.Enable(map, "test")
check(ok == false and why:find("not the current map") and #calls.exec == 0,
	"the patch binds only to the rendered surface (an underground of the same size never)")

HP = load({ exec = function() return nil, 1, "error the rendered map is not the requested one (height 1 at 2,3, expected 4)\n" end })
map = surface()
globals.CurrentMap = map
ok, why = HP.Enable(map, "test")
check(ok == false and why:find("^the rendered map is not the requested one") and not HP.Bound(),
	"a helper refusal leaves the patch unbound with its reason")

-- 5. Local: destroying the bound map releases the patch; turning the option off uninstalls it.
HP = load({ account = { SuperBigMapUniformHeightPatch = true } })
map = surface()
globals.CurrentMap = map
HP.Enable(map, "test")
HP.OnDoneMap({})
check(HP.Bound(map) and #calls.exec == 1, "another map's teardown leaves the patch")
HP.OnDoneMap(map)
check(not HP.Bound() and calls.exec[2]:find(" disable %-%-$"), "the bound map's teardown uninstalls the patch")

HP = load({ account = { SuperBigMapUniformHeightPatch = true } })
map = surface()
globals.CurrentMap = map
HP.OnOptionsApplied()
HP.Enable(map, "test")
account.SuperBigMapUniformHeightPatch = false
calls.rebuild = {}
HP.OnOptionsApplied()
check(not HP.Bound() and calls.exec[#calls.exec]:find(" disable "), "turning the option off uninstalls the patch")
check(table.concat(calls.rebuild, ",") == "invalidate,passability,buildable", "the derived grids follow the heights")

-- 6. A patched save asks Apply / Cancel on load, paused.
HP = load()
map = surface(1)
map[HP.MAP_FLAG] = true
globals.MainMap = map
local underground = { slot = 2 }
globals.Maps[2] = underground
globals.CurrentMap = underground
HP.PromptOnLoad()
check(calls.pause[1] == HP.PAUSE_REASON and calls.resume[1] == HP.PAUSE_REASON, "the game is paused while asking")
check(#calls.questions == 1 and calls.questions[1].ok == "Apply" and calls.questions[1].cancel == "Cancel"
	and calls.questions[1].text:find("saved with the height patch"), "the load question offers Apply and Cancel")
check(calls.changed_slot == 1 and HP.Bound(map), "Apply shows the surface and binds the patch to it")
check(table.concat(calls.rebuild, ",") == "invalidate,passability,buildable", "Apply rebuilds the derived grids")

HP = load({ answer = "cancel" })
map = surface(1)
map[HP.MAP_FLAG] = true
globals.MainMap = map
globals.CurrentMap = map
HP.PromptOnLoad()
check(#calls.questions == 1 and not HP.Bound() and #calls.exec == 0 and calls.resume[1] == HP.PAUSE_REASON,
	"Cancel leaves the patch off and resumes")
check(calls.menu == 1, "Cancel returns to the main menu instead of playing the colony unpatched (owner 2026-12-12)")
check(calls.questions[1].text:find("Cancel returns to the main menu", 1, true) ~= nil, "the question says what Cancel does")

HP = load({ answer = "ok" })
map = surface(1)
map[HP.MAP_FLAG] = true
globals.MainMap = map
globals.CurrentMap = map
HP.PromptOnLoad()
check(calls.menu == nil and HP.Bound(map), "Apply stays in the colony")

HP = load({ answer = "cancel", no_menu = true })
map = surface(1)
map[HP.MAP_FLAG] = true
globals.MainMap = map
globals.CurrentMap = map
HP.PromptOnLoad()
check(not HP.Bound() and calls.resume[1] == HP.PAUSE_REASON, "without a main menu to return to, Cancel still resumes")

HP = load()
map = surface(1)
globals.MainMap = map
globals.CurrentMap = map
HP.PromptOnLoad()
check(#calls.questions == 0 and #calls.pause == 0, "a save without the patch is not asked")

HP = load({ platform = { pc = true, console = true } })
map = surface(1)
map[HP.MAP_FLAG] = true
globals.MainMap = map
globals.CurrentMap = map
HP.PromptOnLoad()
check(#calls.questions == 0 and #calls.messages == 1 and calls.messages[1].text:find("not available"),
	"where the patch is unavailable the player is told the terrain will look flatter")

-- 7. New expanded surfaces: bound before the heights are written.
HP = load({ account = { SuperBigMapUniformHeightPatch = true } })
map = surface()
globals.CurrentMap = map
check(HP.ForNewSurface(map) == true, "a new surface wants the patch with the option on")
check(select(2, HP.ForNewSurface({})) == "the surface is not the current map", "only the current map")
HP = load({ account = { SuperBigMapUniformHeightPatch = true }, can_yield = false })
map = surface()
globals.CurrentMap = map
check(select(2, HP.ForNewSurface(map)) == "not in a thread", "the helper needs a thread")
HP = load()
check(select(2, HP.ForNewSurface(map)) == "option off", "the option off keeps the standard stretch")

-- 8. Options page: the row and guide section exist only where the patch can run.
local function find_prop(id)
	for _, p in ipairs(globals.OptionsObject.properties) do if p.id == id then return p end end
end
local function page(opts)
	opts.page = true
	load(opts)
	globals.OptionsCategories = { { id = "ModOptions", display_name = "Mod Options" } }
	globals.OptionsObject = { properties = {} }
	globals.HasModsWithOptions = function() return false end
	globals.T = function(id, text)
		if type(id) == "table" then return { kind = "T", id = id[1], text = id[2], args = id } end
		return { kind = "T", id = id, text = text }
	end
	globals.Untranslated = function(s) return { kind = "U", text = s } end
	globals.GameState = opts.game_state
	globals.GameDisabledOptions = opts.disabled
	need(loadfile("Code/sbm_mod_options.lua"))()
	SuperBigMap.ModOptions.Install()
	return find_prop("SuperBigMapUniformHeightPatch")
end
local prop = page({})
check(prop and prop.storage == "account" and prop.default == false and prop.editor == "bool",
	"the row is an account checkbox, off by default")
check(prop.name.text == "Apply Height Patch for Uniform Stretching", "the row's name")
check(prop.no_edit() == false, "PC Steam 1.2 shows the row")
prop = page({ platform = { pc = true, console = true } })
check(prop.no_edit() == true, "a console hides the row")
local guide
for _, section in ipairs(SuperBigMap.ModOptions.GUIDE.sections) do
	if section[1] == "height_patch" then guide = section end
end
check(guide and guide.visible() == false, "a console hides the guide section")

-- 8b. Chosen before a new colony (owner 2026-12-12): while a colony runs the row is greyed out
-- and a reset to defaults cannot change it; at the main menu it is editable again.
local disabled = {}
prop = page({ game_state = { gameplay = true }, disabled = disabled })
check(SuperBigMap.HeightPatch.Locked() == true and prop.read_only == true, "a running colony greys the row out")
check(disabled.SuperBigMapUniformHeightPatch == true, "a reset to defaults skips the row during a colony")
check(prop.no_edit() == false, "the locked row stays visible")
local help = prop.help_text().text
check(help:find("cannot be changed while a colony is running", 1, true) ~= nil, "the help says why it is locked")
check(not help:find("removed when you turn this off", 1, true), "the help no longer offers turning it off in a colony")
globals.GameState.gameplay = false
SuperBigMap.ModOptions.Install()
check(prop.read_only == false and disabled.SuperBigMapUniformHeightPatch == nil,
	"back at the main menu the row is editable and resettable")
globals.GameState.gameplay = true
SuperBigMap.ModOptions.Install()
SuperBigMap.ModOptions.Uninstall()
check(disabled.SuperBigMapUniformHeightPatch == nil, "uninstalling the page removes its reset exemption")
prop = page({ disabled = {} })
check(SuperBigMap.HeightPatch.Locked() == false and prop.read_only == false, "the main menu (no GameState) is editable")
local guide_locked
for _, section in ipairs(SuperBigMap.ModOptions.GUIDE.sections) do
	if section[1] == "height_patch" then
		for _, key in ipairs(section) do if key == "height_patch_locked" then guide_locked = true end end
	end
end
check(guide_locked, "the guide section explains the lock")

-- A colony keeps its patch whatever the option says while it runs.
HP = load({ account = { SuperBigMapUniformHeightPatch = true } })
map = surface()
globals.CurrentMap = map
HP.OnOptionsApplied()
HP.Enable(map, "test")
globals.GameState = { gameplay = true }
account.SuperBigMapUniformHeightPatch = false
HP.OnOptionsApplied()
check(HP.Bound(map) and #calls.exec == 1, "an option change during a colony leaves its patch alone")
globals.GameState = nil
HP.OnDoneMap(map)
check(not HP.Bound(), "the colony's teardown still releases the patch")

-- 9. Wiring.
local meta = read("metadata.lua")
local hp_at, options_at, build_at = meta:find('"Code/sbm_height_patch.lua"'), meta:find('"Code/sbm_mod_options.lua"'),
	meta:find('"Code/sbm_game_build.lua"')
check(hp_at and build_at < hp_at and hp_at < options_at, "the module loads after GameBuild and before the page")
check(not meta:find('"HeightPatch/%*"') and not meta:find('"HeightPatch'), "the helper folder ships with the mod")
for _, f in ipairs({ "sbm_height_patch.exe", "sbm_height_patch_F496671F1E2FEE48.txt", "sbm_height_patch_EBDD551DD22BECC3.txt" }) do
	local h = io.open("HeightPatch/" .. f, "rb")
	check(h ~= nil, "HeightPatch/" .. f .. " is packaged")
	if h then h:close() end
end
local dark = read("Code/sbm_underground_darkness.lua")
check(dark:find("function Darkness.EngineFunction%(name%)") ~= nil, "AsyncExec is reached through the engine lookup")

local copy = read("Code/sbm_terrain_copy.lua")
local bind_at = copy:find("height_patch.ForNewSurface(map)", 1, true)
local enable_at = copy:find('height_patch.Enable(map, "new expanded surface")', 1, true)
local transform_at = copy:find("pcall(grid_muldivadd, stretched, zmul, zdiv, zadd)", 1, true)
local setter_at = copy:find("local ok_set = pcall(set_fn, map, stretched)", 1, true)
check(bind_at and enable_at and bind_at < enable_at and enable_at < transform_at and transform_at < setter_at,
	"the patch is bound before the transform and before the heights are written")
check(copy:find("zmul, zdiv = full_tw * height_patch.WORLD_DIV // g, sw_tiles * height_patch.WORLD_MUL // g", 1, true),
	"a patched surface stretches in stored units (world * 3/4)")
check(copy:find("map.SuperBigMapZScaleMul = zmul * height_patch.WORLD_MUL", 1, true)
	and copy:find("map.SuperBigMapZScaleDiv = zdiv * height_patch.WORLD_DIV", 1, true),
	"the stamps keep the world transform")
check(copy:find("local floor_z = height_patch.ToStored(Z_FLOOR_WU)", 1, true), "the floor is in stored units")
check(copy:find("height_patch.ReportGenerationFailure(why, map)", 1, true), "a failed bind is reported")
check(copy:find("center, gx, gy = sample(cx, cy), gx / unit_scale, gy / unit_scale", 1, true)
	and copy:find("local center = sample_world(cx, cy)", 1, true),
	"apron candidates are judged in world units and planned in stored units")
check(copy:find("mountain_rise, surface_grade_cap = mountain_rise / unit_scale, surface_grade_cap / unit_scale", 1, true),
	"outer resource thresholds follow the stored units")
check(copy:find("math.abs(old - shape_target) * unit_scale)", 1, true),
	"pad transitions are sized from the world-unit core delta (stored deltas made them 4/3 steeper)")

-- 10. Buildable grid units: hexes above 655 m stay buildable on the bound surface. Its 16-bit z
-- grid holds stored units (the native evaluator stores world * 3/4; FlattenTerrainInShape and
-- Landscape_FixBuildable read them back as world); Lua reads world heights through GetZ.
HP = load()
local function z_grid(values) return { get = function(self, x, y) return values[x .. "," .. y] end } end
local Buildable = globals.g_Classes.BuildableGrid
map = surface()
map.buildable = setmetatable({ z_grid = z_grid({ ["1,1"] = 52586, ["2,2"] = 65535, ["3,3"] = 65534, ["4,4"] = 65533 }) },
	{ __index = Buildable })
local other = setmetatable({ z_grid = z_grid({ ["1,1"] = 52586 }) }, { __index = Buildable })
check(map.buildable:GetZ(1, 1) == 52586, "unbound, z values are the surface's own heights")
-- The class rebuild after code mods load (ClassesBuilt) puts the game's own GetZ back on the class
-- after the mod installed its wrapper (live, 1.2): binding installs it again.
Buildable.GetZ = function(self, q, r) return self.z_grid:get(q, r) end
globals.CurrentMap = map
HP.Enable(map, "test")
check(map.buildable:GetZ(1, 1) == 70114, "bound, GetZ answers the world height of a stored z (the 701 m pad)")
check(Buildable.GetZ(map.buildable, 1, 1) == 70114, "the class method converts too (Landscaping calls it directly)")
check(map.buildable:GetZ(4, 4) == 87377, "the highest stored z is 87377 world")
check(map.buildable:GetZ(2, 2) == 65535 and map.buildable:GetZ(3, 3) == 65534,
	"UnbuildableZ and InitBuildableGrid's marker are never converted")
check(other:GetZ(1, 1) == 52586, "another map's grid (an underground) is never converted")
HP.InstallBuildableUnits()
check(map.buildable:GetZ(1, 1) == 70114, "installing again never wraps the wrapper (no double conversion)")
check(HP.Disable("test") and HP.Enable(map, "test") and map.buildable:GetZ(1, 1) == 70114,
	"binding again keeps a single conversion")
check(read("Code/sbm_height_patch.lua"):find("state.last_error = nil\n\tHeightPatch.InstallBuildableUnits()", 1, true)
	or read("Code/sbm_height_patch.lua"):find("state.last_error = nil\r\n\tHeightPatch.InstallBuildableUnits()", 1, true),
	"binding a surface installs the buildable units")
check(HP.StoredBuildable(map.buildable) and not HP.StoredBuildable(other), "only the bound surface's grid is stored units")

local hex_grid = {}
rawget(_G, "InitBuildableGrid")(map, { buildable_grid = hex_grid })
rawget(_G, "ProcessBuildableGrid")({ buildable_grid = hex_grid, buildable_z = {}, mindelta = 150, maxdelta = 500, minsize = 5 })
check(calls.process.mindelta == 113 and calls.process.maxdelta == 375 and calls.process.minsize == 5,
	"area height deltas of the bound surface's grid are compared in stored units")
-- Without a visible_height_range, BuildableGrid:Build passes map_max_height = UnbuildableZ (65535
-- world): on the bound surface the ceiling is the patched one, so ground above 655.35 m is buildable
-- (live, 15S67E: a 720 m plateau had no buildable hex, a 600 m one 87).
local default_params = { buildable_grid = {}, map_max_height = 65535, map_min_height = 0, flat_threshold = 200 }
rawget(_G, "InitBuildableGrid")(map, default_params)
check(calls.init.map_max_height == 87380 and calls.init.flat_threshold == 200 and calls.init.map_min_height == 0
	and default_params.map_max_height == 65535, "the bound surface's default height ceiling is the patched one (87380)")
rawget(_G, "InitBuildableGrid")(map, { buildable_grid = {}, map_max_height = 70000 })
check(calls.init.map_max_height == 70000, "a real visible_height_range is kept")
rawget(_G, "InitBuildableGrid")({}, { buildable_grid = {}, map_max_height = 65535 })
check(calls.init.map_max_height == 65535, "another map keeps the vanilla ceiling")
local plain = {}
rawget(_G, "InitBuildableGrid")({}, { buildable_grid = plain })
local params = { buildable_grid = plain, mindelta = 150, maxdelta = 500 }
rawget(_G, "ProcessBuildableGrid")(params)
check(calls.process == params and params.mindelta == 150, "another map's grid keeps the vanilla deltas")

local resolved = { rawget(_G, "TryResolveStaleUnbuildableHexesInFootprint")(map, "x") }
check(calls.resolve_z == 52586 and resolved[1] == true and resolved[2] == "x",
	"resolving stale hexes writes the stored z it reads back into the grid")
check(map.buildable:GetZ(1, 1) == 70114, "GetZ answers world heights again afterwards")
HP = load({ resolve_error = "boom" })
map = surface()
map.buildable = setmetatable({ z_grid = z_grid({ ["1,1"] = 52586 }) }, { __index = globals.g_Classes.BuildableGrid })
globals.CurrentMap = map
HP.Enable(map, "test")
check(not pcall(rawget(_G, "TryResolveStaleUnbuildableHexesInFootprint"), map) and map.buildable:GetZ(1, 1) == 70114,
	"an error in the resolver still restores world GetZ")
HP.Disable("test")
check(map.buildable:GetZ(1, 1) == 52586, "released, the stored z is the surface's own height again")

-- The native side of the units: both profiles carry the evaluator, flatten and landscape windows.
local gen = read("tools/height_patch/gen_caves.py")
check(gen:find("ZGRID_MAX = 65533", 1, true) and gen:find('"terrain_regs": snippet_terrain_regs', 1, true),
	"the generator caps stored z below UnbuildableZ and InitBuildableGrid's marker")
local function profile_sites(path)
	local sites = {}
	for rva in read(path):gmatch("\nsite window (%x+) ") do sites[rva] = true end
	return sites
end
local dbg_sites = profile_sites("HeightPatch/sbm_height_patch_F496671F1E2FEE48.txt")
for _, rva in ipairs({ "C2257B", "C24059", "C2475B", "C2854B", "C2860F", "C286E3", "C287A7", "C2887B", "C2893B" }) do
	check(dbg_sites[rva], "MarsDebug.exe profile converts buildable z at " .. rva)
end
local rel_sites = profile_sites("HeightPatch/sbm_height_patch_EBDD551DD22BECC3.txt")
for _, rva in ipairs({ "AF4AE8", "AF66CE", "AF6D2B", "AFAA8E", "AFAB37", "AFABD9", "AFAC7B", "AFAD1D", "AFADBD" }) do
	check(rel_sites[rva], "Mars.exe profile converts buildable z at " .. rva)
end

-- Whole-map GetAreaHeight / GetBoxAreaHeight: the 16-bit min/max/sum loop stays raw (saturated loads
-- there capped the reading at 655.35 m) and the min, max and average are converted once after the
-- division, when the map's terrain is the registered one.
check(gen:find('op == "height"', 1, true) and gen:find('"terrain_off"', 1, true),
	"the generator converts raw heights in registers behind a map's terrain pointer")
for _, rva in ipairs({ "6342CD", "63457D" }) do
	check(dbg_sites[rva], "MarsDebug.exe profile converts the whole-map area height at " .. rva)
end
for _, rva in ipairs({ "634271", "634290", "634521", "634540" }) do
	check(not dbg_sites[rva], "MarsDebug.exe profile keeps the whole-map area loop raw at " .. rva)
end
for _, rva in ipairs({ "5CB6AD", "5CBA4D" }) do
	check(rel_sites[rva], "Mars.exe profile converts the whole-map area height at " .. rva)
end
for _, rva in ipairs({ "5CB651", "5CB670", "5CB9F1", "5CBA10" }) do
	check(not rel_sites[rva], "Mars.exe profile keeps the whole-map area loop raw at " .. rva)
end

-- FlattenTerrainInShape writes world heights above 65535 (the flatten target is the hex's own z,
-- up to the patched ceiling): a 16-bit pass of the value wrapped (a pit under buildings above
-- 655 m). Mars.exe inlines the stores, converted from the full 32-bit register; MarsDebug.exe
-- passes the 32-bit value and a marker in the setter's 8-byte argument slot, and the setter takes
-- the full value only when marked (clearing the marker); its other callers are unchanged.
check(gen:find('"unscale_stores32"', 1, true) and gen:find('"replace": snippet_replace', 1, true),
	"the generator stores world heights from 32-bit registers")
for _, rva in ipairs({ "2D2CB3", "2D2CC4", "C247ED", "C2482A", "C249A3", "C249FF", "C24A38" }) do
	check(dbg_sites[rva], "MarsDebug.exe profile passes the full flatten height at " .. rva)
end
for _, rva in ipairs({ "AF6DD5", "AF6E7D", "AF6F97", "AF6FEA", "AF7028" }) do
	check(rel_sites[rva], "Mars.exe profile stores the full flatten height at " .. rva)
end
local function profile_code(path)
	local parts = {}
	for hex in read(path):gmatch("\ncode (%x+)") do parts[#parts + 1] = hex:lower() end
	return table.concat(parts)
end
local dbg_code = profile_code("HeightPatch/sbm_height_patch_F496671F1E2FEE48.txt")
local function count(s, pat) local n = 0 for _ in s:gmatch(pat) do n = n + 1 end return n end
check(count(dbg_code, "c744242453424d5a") == 7, "the five flatten and two circle setter calls mark their 32-bit height")
check(count(dbg_code, "817d5453424d5a") == 2, "both setter stores read the marked 32-bit height")

-- SetHeightCircle / SmoothHeightCircle / ChangeHeightCircle core: its blend, raise/lower compares and
-- target are 16-bit, so it works in stored units on the registered terrain: the 32-bit target is
-- converted once (world -> stored, clamped), the loads and compares stay raw, and the values reach
-- the setter exactly (debug: floor(stored * 4/3) marked, which the setter converts back to the
-- same stored value; release: the inlined stores write them unconverted).
for _, rva in ipairs({ "2CF49F", "2CF721", "2CF83E" }) do
	check(dbg_sites[rva], "MarsDebug.exe profile runs the height circle in stored units at " .. rva)
end
for _, rva in ipairs({ "2CF677", "2CF6C7", "2CF78D", "2CF7D9", "2CF793", "2CF79F" }) do
	check(not dbg_sites[rva], "MarsDebug.exe profile no longer saturates the height circle at " .. rva)
end
check(rel_sites["27BE8F"], "Mars.exe profile converts the height circle's 32-bit target")
for _, rva in ipairs({ "27C066", "27C0B8", "27C17C", "27C1CC", "27C183", "27C190", "27C136", "27C26A" }) do
	check(not rel_sites[rva], "Mars.exe profile keeps the height circle raw at " .. rva)
end
-- terrain.SetHeightCircle refused heights above 0xFFFF before calling the core: on the registered
-- terrain the limit is the patched ceiling (87380), elsewhere it stays 0xFFFF.
check(dbg_sites["6357B6"] and rel_sites["5CCC54"], "SetHeightCircle accepts heights up to the patched ceiling")
check(count(dbg_code, "81fb54550100") == 1 and count(profile_code("HeightPatch/sbm_height_patch_EBDD551DD22BECC3.txt"),
	"81fa54550100") == 1, "the ceiling compare is 87380 in both executables")
for s = 0, 65535, 97 do
	local w = (s * 699052) >> 19
	check((3 * w + 2) >> 2 == s, "a stored height survives the setter's round trip: " .. s)
end
-- HexMaxHeight (surface deposits' z): its first compare is 16-bit, so the first two loads stay raw
-- and the larger is converted after it; the later compares are 32-bit on world values.
check(dbg_sites["53D0DC"] and not dbg_sites["53D04D"] and not dbg_sites["53D0CF"],
	"MarsDebug.exe profile converts HexMaxHeight's first pair after its 16-bit compare")
check(rel_sites["4D7B6C"] and not rel_sites["4D7ADD"] and not rel_sites["4D7B5F"],
	"Mars.exe profile converts HexMaxHeight's first pair after its 16-bit compare")

-- The stored transform of a standard expansion (8192 from 6144 tiles) is the identity: the stored
-- values are the source's, and the world transform is the XY ratio.
local function gcd(a, b) while b ~= 0 do a, b = b, a % b end return a end
local g = gcd(8192 * 3, 6144 * 4)
check(8192 * 3 // g == 1 and 6144 * 4 // g == 1, "8192 from 6144 stores the source heights unchanged")

print("height_patch_test: " .. checks .. " checks passed")
