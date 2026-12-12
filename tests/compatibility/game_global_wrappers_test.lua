-- Engine wrappers must reach the game's own callers under the mod sandbox. In a mod,
-- rawset(_G, name, f) only shadows the name inside the mod (CommonLua/Modding/Mod.lua; found live
-- with the height patch, version 1269), so the lifecycle guards, the heat clamps and the welcome
-- voice hook install through Engine.SetGameGlobal, which writes the game's table.
-- Run from the repository root: lua tests/compatibility/game_global_wrappers_test.lua
local new_sandbox = dofile("tests/compatibility/fixtures/mod_sandbox.lua")
local checks = 0
local function check(ok, message)
	if not ok then error(message, 2) end
	checks = checks + 1
end

-- The real sbm_engine.lua in the mod's environment (all mod files share one environment).
local function load_engine(env)
	assert(loadfile("Code/sbm_engine.lua", "t", env))()
	return rawget(env, "SuperBigMap")
end

local function no_shadow(env, names, label)
	for _, name in ipairs(names) do
		check(rawget(env, name) == nil, label .. ": the mod keeps a private " .. name)
	end
end

-- 1. Engine.SetGameGlobal and the sandbox rule it works around.
do
	local original = function() return "game" end
	local env, game = new_sandbox({ Probe = original, Other = original })
	local sbm = load_engine(env)
	local Engine = sbm.Engine
	check(type(Engine.SetGameGlobal) == "function", "Engine.SetGameGlobal is missing")
	local wrapper = function() return "mod" end
	rawset(env, "Other", wrapper) -- the old install: the game keeps its own function
	check(game.Other == original and env.Other == wrapper, "the fixture must shadow on rawset like the game")
	rawset(env, "Probe", function() return "stale shadow" end)
	Engine.SetGameGlobal("Probe", wrapper)
	check(rawget(game, "Probe") == wrapper, "SetGameGlobal must write the game's table")
	check(rawget(env, "Probe") == nil and env.Probe == wrapper, "SetGameGlobal must clear the mod's shadow")
	check(Engine.Global("Probe") == wrapper, "Engine.Global must read the game's value")
	Engine.SetGameGlobal("Probe", original)
	check(game.Probe == original, "SetGameGlobal must restore the game's original")
	Engine.SetGameGlobal("NotAGameGlobal", nil) -- removing an absent global: no sandbox error
	check(rawget(game, "NotAGameGlobal") == nil, "removing an absent global must not create one")
	-- Outside the sandbox (an environment without __newindex) it writes the same table.
	local plain = setmetatable({}, { __index = _G })
	plain._G = plain
	local plain_engine = load_engine(plain).Engine
	plain_engine.SetGameGlobal("Probe", wrapper)
	check(rawget(plain, "Probe") == wrapper, "SetGameGlobal must work outside the sandbox")
	plain_engine.SetGameGlobal("Probe", nil)
	check(rawget(plain, "Probe") == nil, "SetGameGlobal(nil) must remove outside the sandbox")
end

-- 2. Lifecycle: the main-menu, game-entry and load guards wrap the game's calls.
do
	local f = assert(io.open("Code/sbm_lifecycle.lua", "r"))
	local source = f:read("*a")
	f:close()
	local function chunk(pattern, name)
		local body = source:match(pattern)
		assert(body, "production chunk not found: " .. name)
		return body
	end
	local function local_function(name)
		return chunk("(local function " .. name .. "%(.-\nend)\n", name)
	end
	local function assigned(name)
		return chunk("(\n" .. name .. " = function%(.-\nend)\n", name)
	end
	local version = assert(source:match("local MAIN_MENU_GUARD_VERSION = (%d+)"))
	local program = table.concat({
		"local SuperBigMap = rawget(_G, 'SuperBigMap')",
		"local Engine = SuperBigMap.Engine",
		"local Global, SafeCall = Engine.Global, Engine.SafeCall",
		"local MAIN_MENU_GUARD_VERSION = " .. version,
		"local InstallRestoreInGameInterfaceGuard, UninstallRestoreInGameInterfaceGuard",
		"local function ForceVanillaMainMenuState(reason) SuperBigMap.forced[#SuperBigMap.forced + 1] = reason end",
		local_function("InstallResetGameSessionGuard"),
		local_function("InstallPreGameMainMenuResetGuard"),
		local_function("ActivateArmedExpansion"),
		local_function("InstallGameEntryGuard"),
		local_function("InstallMainMenuTransitionGuards"),
		assigned("InstallRestoreInGameInterfaceGuard"),
		assigned("UninstallRestoreInGameInterfaceGuard"),
		"return InstallMainMenuTransitionGuards",
	}, "\n")

	local log = {}
	local function original(name, also)
		return function(...)
			log[#log + 1] = "original " .. name
			if also then also(...) end
			return name
		end
	end
	local game_values = {
		InGameInterface_OverviewState = false,
		RestoreInGameInterfaceOnLoadGame = original("RestoreInGameInterfaceOnLoadGame"),
		ResetGameSession = original("ResetGameSession"),
		OpenPreGameMainMenu = original("OpenPreGameMainMenu"),
		NewGame = original("NewGame"),
		LoadGameFromMem = original("LoadGameFromMem"),
		GenerateRandomMap = original("GenerateRandomMap"),
		GenerateCurrentRandomMap = original("GenerateCurrentRandomMap"),
	}
	local originals = {}
	for name, value in pairs(game_values) do originals[name] = value end
	local env, game = new_sandbox(game_values)
	local restore_during_load
	game.LoadGame = original("LoadGame", function()
		-- What the game's load sees while it runs.
		restore_during_load = game.RestoreInGameInterfaceOnLoadGame
	end)
	originals.LoadGame = game.LoadGame
	local sbm = load_engine(env)
	sbm.State, sbm.forced = {}, {}
	local armed = false
	sbm.Lifecycle = {
		ReturnToMainMenuVanilla = function(reason) log[#log + 1] = "vanilla menu " .. reason end,
		BeginExpandedSession = function(reason) log[#log + 1] = "expand " .. reason; return true end,
		IsActive = function() return false end,
	}
	sbm.PregameToggle = { ShouldExpandNewMap = function() return armed end }
	sbm.MapGeneration = {
		RestorePreparedMapDataForVanillaSession = function(reason) log[#log + 1] = "restore mapdata " .. reason end,
	}
	local install = assert(load(program, "sbm_lifecycle guards", "t", env))()
	install()
	local wrapped = { "ResetGameSession", "OpenPreGameMainMenu", "NewGame", "LoadGame", "LoadGameFromMem",
		"GenerateRandomMap", "GenerateCurrentRandomMap" }
	local first = {}
	for _, name in ipairs(wrapped) do
		check(rawget(game, name) ~= originals[name], "the game still calls its own " .. name)
		first[name] = rawget(game, name)
	end
	no_shadow(env, wrapped, "lifecycle")
	install() -- reinstall (ClassesBuilt, lifecycle Enable): no second layer
	for _, name in ipairs(wrapped) do
		check(rawget(game, name) == first[name], name .. " was wrapped twice")
	end

	-- The game's own calls, as vanilla code makes them (through the game's globals).
	local function run(name, ...)
		log = {}
		local result = game[name](...)
		return table.concat(log, "; "), result
	end
	local text, result = run("OpenPreGameMainMenu")
	check(text == "vanilla menu OpenPreGameMainMenu; original OpenPreGameMainMenu" and result == "OpenPreGameMainMenu",
		"OpenPreGameMainMenu from the game must reset to vanilla first: " .. text)
	text = run("ResetGameSession")
	check(text == "vanilla menu ResetGameSession; original ResetGameSession",
		"ResetGameSession from the game must reset to vanilla first: " .. text)
	text = run("NewGame")
	check(text == "original NewGame", "an unarmed NewGame must not expand: " .. text)
	armed = true
	text = run("NewGame")
	check(text == "expand NewGame; original NewGame", "an armed NewGame must begin the expansion: " .. text)
	text = run("GenerateCurrentRandomMap")
	check(text == "restore mapdata GenerateCurrentRandomMap preflight; expand GenerateCurrentRandomMap; original GenerateCurrentRandomMap",
		"GenerateCurrentRandomMap must restore the prepared mapdata first: " .. text)
	armed = false
	text, result = run("LoadGame")
	check(text == "original LoadGame" and result == "LoadGame", "LoadGame must run the original: " .. text)
	check(restore_during_load ~= originals.RestoreInGameInterfaceOnLoadGame,
		"the game's load must call the RestoreInGameInterfaceOnLoadGame guard")
	check(rawget(game, "RestoreInGameInterfaceOnLoadGame") == originals.RestoreInGameInterfaceOnLoadGame,
		"the load guard must be removed from the game after an inactive load")
	no_shadow(env, { "RestoreInGameInterfaceOnLoadGame" }, "load guard")
end

-- 3. Heat: the clamps run for the game's GetHeatAt/GetHeatAtXY calls and are removed again.
do
	local expanded = { expanded = true }
	local xy = function(_, x, y) return x, y end
	local obj_heat = function(_, obj) return obj end
	local class = { GetHeatAtXY = xy, GetHeatAt = obj_heat }
	local grid = setmetatable({ map = expanded, map_width = 100, map_height = 80 }, { __index = class })
	expanded.heat_grid = grid
	local global_xy = function(x, y) return x, y end
	local global_obj = function(obj) return obj end
	local env, game = new_sandbox({
		CurrentMap = expanded, const = { HeatGridBorder = 10 }, HeatGrid = class,
		GetHeatAtXY = global_xy, GetHeatAt = global_obj,
		IsPoint = function(o) return type(o) == "table" and o.xy ~= nil end,
	})
	local sbm = load_engine(env)
	sbm.Config = { CLAMP_HEAT_QUERIES = true }
	sbm.SectorGrid = { IsModMap = function(m) return m.expanded == true end }
	assert(loadfile("Code/sbm_heat_safety.lua", "t", env))()
	sbm.HeatSafety.ApplyModBehavior()
	check(game.GetHeatAt ~= global_obj and game.GetHeatAtXY ~= global_xy, "the game still calls the unclamped heat lookups")
	no_shadow(env, { "GetHeatAt", "GetHeatAtXY" }, "heat")
	local unit = { GetMap = function() return expanded end, GetPosXYZ = function() return -20, 110 end }
	local x, y = game.GetHeatAt(unit)
	check(x == 10 and y == 69, "the game's GetHeatAt must clamp on an expanded map")
	x, y = game.GetHeatAtXY({ xy = function() return 100, 0 end })
	check(x == 89 and y == 10, "the game's GetHeatAtXY must clamp on an expanded map")
	sbm.HeatSafety.RestoreVanillaBehavior()
	check(game.GetHeatAt == global_obj and game.GetHeatAtXY == global_xy, "the game must get its heat lookups back")
	no_shadow(env, { "GetHeatAt", "GetHeatAtXY" }, "heat restore")
end

-- 4. Loading UI: the welcome narration is held back for the game's popup and replayed later.
do
	local played = {}
	local game
	local function vanilla_set_text(dialog, context)
		-- Vanilla starts the narration through the game's global PlayVoicedText.
		if context and context.voiced_text then game.PlayVoicedText(context.voiced_text) end
		return "text set"
	end
	local play = function(text) played[#played + 1] = text end
	local env
	env, game = new_sandbox({
		SetPopupNotificationText = vanilla_set_text, PlayVoicedText = play,
		PopupNotificationPresets = {}, Untranslated = function(s) return s end,
	})
	local sbm = load_engine(env)
	sbm.State, sbm.Diagnostics, sbm.Config = {}, {}, {}
	assert(loadfile("Code/sbm_localization.lua", "t", env))() -- loads before the loading UI in metadata.lua
	assert(loadfile("Code/sbm_loading_ui.lua", "t", env))()
	sbm.LoadingUI.ApplyModBehavior()
	check(game.SetPopupNotificationText ~= vanilla_set_text, "the game still calls its own SetPopupNotificationText")
	no_shadow(env, { "SetPopupNotificationText", "PlayVoicedText" }, "loading UI")
	sbm.ExpansionLoadingBegin("surface")
	local welcome = { id = "WelcomeGameInfo", voiced_text = "Welcome to Mars!" }
	check(game.SetPopupNotificationText({}, welcome) == "text set", "the popup text must still be set")
	check(#played == 0, "the welcome narration must wait while the expansion loads")
	check(game.PlayVoicedText == play, "the game must get PlayVoicedText back right after the popup")
	no_shadow(env, { "PlayVoicedText" }, "welcome voice")
	check(sbm.State.deferred_welcome_voice_pending == true, "the held-back narration must be kept for replay")
	game.SetPopupNotificationText({}, { id = "Other", voiced_text = "Other line" })
	check(#played == 1 and played[1] == "Other line", "other popups must narrate as usual")
	sbm.ExpansionLoadingEnd(true)
	sbm.LoadingUI.RestoreVanillaBehavior()
	check(game.SetPopupNotificationText == vanilla_set_text, "the game must get SetPopupNotificationText back")
	no_shadow(env, { "SetPopupNotificationText" }, "loading UI restore")
end

print(("game global wrappers: %d checks passed"):format(checks))
