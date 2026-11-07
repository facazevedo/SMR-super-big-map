-- Options -> Mods -> Super Big Map -> Planet Zoom (owner 2026-11-07: "an option called Planet Zoom
-- inside the mods options that can be On or Off that will allow the user do the second planet view or
-- not"): On (default) lets the overview's zoom-out hide the map and show Mars on its own
-- (sbm_admire_mars); Off leaves the overview's zoom to the game. An account option like Background,
-- listed after it, in the nine languages, wired into the lifecycle, the main menu and the load order.
-- Run from the repository root.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local function load_module(opts)
	opts = opts or {}
	local world = { language = opts.language or "English" }
	local options_class = { properties = {
		{ id = "SuperBigMapOverviewBackground", SortKey = 4900, category = "SuperBigMap" },
		{ id = "SuperBigMapMaxZoom", SortKey = 5000, category = "SuperBigMap" } } }
	local live_obj = { props_cache = { "cached" } }
	local account = opts.account or { Options = {} }
	world.account = account
	local globals = {
		OptionsObject = options_class,
		OptionsObj = live_obj,
		GetAccountStorageOptionValue = function(id)
			local v = account.Options[id]
			if v ~= nil then return v end
			return rawget(options_class, id)
		end,
		Untranslated = function(s) return "U:" .. s end,
		OnMsg = {},
	}
	world.globals, world.live_obj, world.options_class = globals, live_obj, options_class
	local SuperBigMap = { Config = opts.config or {}, ZoomOption = { CATEGORY_ID = "SuperBigMap" } }
	SuperBigMap.Engine = {
		Global = function(name) return globals[name] end,
		ChainOnMsg = function(name, fn) local prev = globals.OnMsg[name]; globals.OnMsg[name] = function(...) if prev then prev(...) end fn(...) end end,
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	env.GetLanguage = function() return world.language end
	assert(loadfile("Code/sbm_localization.lua", "t", env))()
	SuperBigMap.Loc.Language = function() return world.language end
	assert(loadfile("Code/sbm_planet_zoom_option.lua", "t", env))()
	return SuperBigMap.PlanetZoomOption, world, SuperBigMap
end

local function find(props, id)
	for i, p in ipairs(props) do if p.id == id then return p, i end end
end

-- 1. The value: On unless the player turned it Off.
local P, W = load_module()
check(P.OPTION_ID == "SuperBigMapPlanetZoom" and P.DEFAULT == true, "On by default")
check(P.Get() == true, "unset: On")
W.account.Options.SuperBigMapPlanetZoom = false
check(P.Get() == false, "turned Off: Off")
W.account.Options.SuperBigMapPlanetZoom = true
check(P.Get() == true, "turned On: On")
W.account.Options.SuperBigMapPlanetZoom = "garbage"
check(P.Get() == true, "anything else: the default")

-- 2. The option row.
W.account.Options.SuperBigMapPlanetZoom = nil
check(P.AppendOption() == true and P.IsInstalled(), "added")
local row = find(W.options_class.properties, "SuperBigMapPlanetZoom")
check(row.editor == "bool" and row.storage == "account" and row.default == true, "On/Off, saved for the account, On by default")
check(row.category == "SuperBigMap" and row.SortKey == 4950, "Options -> Mods -> Super Big Map, after Background (4900), before Max Zoom Level (5000)")
check(row.name == "U:Planet Zoom" and row.help_text():find("zoom out once more to hide the map", 1, true), "named and explained")
check(W.live_obj.props_cache == false and W.live_obj.SuperBigMapPlanetZoom == true, "live options objects re-read their properties")
check(P.AppendOption() == true and #W.options_class.properties == 3, "added once")
W.language = "German"
W.globals.OnMsg.TranslationChanged()
check(row.name == "U:Planetenzoom", "renamed with the language")
P.RestoreVanillaBehavior()
check(not P.IsInstalled() and #W.options_class.properties == 2 and W.live_obj.SuperBigMapPlanetZoom == nil, "removed with the mod")
local P2, W2 = load_module({ config = { OVERVIEW_ADMIRE_BUTTON = false } })
check(P2.AppendOption() == false and not P2.IsInstalled(), "the config switch off: no option")

-- 3. Admire Mars obeys it: Off leaves the zoom to the game, On to the planet view.
do
	local zoom_out_calls = 0
	local cls = { CheckBelowZoomLimit = function() return "exit" end, OnShortcut = function() return "base" end }
	setmetatable(cls, { __index = { CheckAboveZoomLimit = function() zoom_out_calls = zoom_out_calls + 1 end } })
	local option_on = true
	local threads, hr = {}, { NearZ = 1000, FarZ = 12000000, Shadowmap = 1 }
	local function P3(x, y, z) return { X = x, Y = y, Z = z, x = function(s) return s.X end, y = function(s) return s.Y end, z = function(s) return s.Z end } end
	local eye, look = P3(409600, -216156, 1037749), P3(409600, 368640, 24852)
	local overview = true
	local globals = {
		hr = hr, point = P3, OverviewModeDialog = cls, CurrentMap = "surface",
		RealTime = (function() local t = 0 return function() t = t + 50; return t end end)(), WaitNextFrame = function() coroutine.yield() end,
		CreateRealTimeThread = function(fn) local co = coroutine.create(fn); threads[#threads + 1] = co; return co end,
		DeleteThread = function() end,
		camera = { GetEye = function() return eye end },
		cameraRTS = { GetEye = function() return eye end, GetLookAt = function() return look end,
			GetProperties = function() return { LookatDistZoomOut = 20000 } end, SetProperties = function() end,
			SetCamera = function(p) eye = p end },
		terrain = { GetMapSize = function() return 819200, 819200 end, GetHeight = function() return 25000 end },
	}
	local SBM = {
		Config = {},
		PlanetZoomOption = { Get = function() return option_on end },
		OverviewRender = { InSettledOverview = function() return overview end, MarsBackground = function() return true end,
			GlobeStatus = function() return { center = { 409600, 2042024, -3668533 }, radius = 2400000 } end,
			SetGlobeFrozen = function() end },
		Engine = { Global = function(n) return globals[n] end, SafeCall = function(f, ...) return pcall(f, ...) end },
	}
	local env = setmetatable({ SuperBigMap = SBM }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_admire_mars.lua", "t", env))()
	local A = SBM.AdmireMars
	option_on = false
	check(A.ApplyModBehavior() == true and rawget(cls, "CheckAboveZoomLimit") ~= nil,
		"the zoom hooks are installed even with Planet Zoom Off (turning it On later works at once)")
	local dlg = setmetatable({}, { __index = cls })
	check(dlg:CheckAboveZoomLimit() == nil and zoom_out_calls == 1 and not A.IsAnimating(), "Off: zooming out is the game's (nothing hides)")
	option_on = true
	check(dlg:CheckAboveZoomLimit() == "break" and A.IsAnimating(), "On: zooming out starts the planet view")
	local co = threads[#threads]
	for _ = 1, 400 do if coroutine.status(co) == "dead" then break end assert(coroutine.resume(co)) end
	check(A.IsHidden() == true and hr.NearZ > 1000, "Mars on its own")
	option_on = false
	A.Step(true)
	check(A.IsHidden() == false and hr.NearZ == 1000 and hr.Shadowmap == 1, "turned Off while Mars is shown: the map comes back at once")
	check(dlg:CheckBelowZoomLimit() == "exit", "and zooming in is the game's again")
end

-- 4. Wiring.
local meta, items = read("metadata.lua"), read("items.lua")
check(meta:find('"Code/sbm_planet_zoom_option.lua"', 1, true) and items:find('"Code/sbm_planet_zoom_option.lua"', 1, true), "loaded with the mod")
check(meta:find("Planet Zoom turns this on or off.", 1, true), "the mod's description names the option")
local lifecycle = read("Code/sbm_lifecycle.lua")
check(lifecycle:find('"BackgroundOption",\n\t"PlanetZoomOption",\n\t"ModsMenu",', 1, true)
	and lifecycle:find('"ModsMenu",\n\t"PlanetZoomOption",\n\t"BackgroundOption",', 1, true), "installed and removed with Background")
check(lifecycle:find("planet_zoom_option.RestoreVanillaBehavior()", 1, true)
	and lifecycle:find("SafeCall(planet_zoom_option.ApplyModBehavior)", 1, true), "removed on a vanilla map, put back on an expanded one")
local menu = read("Code/sbm_mods_menu.lua")
check(menu:find("local planet_zoom = SuperBigMap.PlanetZoomOption", 1, true) and menu:find("SafeCall(planet_zoom.AppendOption)", 1, true),
	"listed in the main menu's Options too")
local loc = read("Code/sbm_localization.lua")
local _, names = loc:gsub("\t\tplanet_zoom = ", "")
local _, helps = loc:gsub("\t\tplanet_zoom_help = ", "")
check(names == 9 and helps == 9, "named and explained in the nine languages")

print("planet zoom option: " .. checks .. " checks passed")
