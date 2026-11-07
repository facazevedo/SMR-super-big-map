-- Options -> Mods -> Super Big Map -> Background (owner 2026-11-06): a drop-down above Max Zoom Level
-- with Classic (the overview as published: the game's own sky), Rotating Mars and Static Mars (the
-- default; "the default should be mars", and the first Mars background was a still globe),
-- saved for the account (every game, across restarts), listed only in an expanded session,
-- translated in the nine languages, wired into the lifecycle and the load order.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s:gsub("\r\n", "\n")
end

local function load_module(opts)
	opts = opts or {}
	local world = { language = opts.language or "English" }
	local options_class = { properties = { { id = "SuperBigMapMaxZoom", SortKey = 5000, category = "SuperBigMap" } } }
	local live_obj = { props_cache = { "cached" } }
	-- The mod environment hides AccountStorage (measured live: Global returned nil, so a saved
	-- Classic was read as Mars); the game's GetAccountStorageOptionValue is what mods can call.
	local account = opts.account or { Options = {} }
	world.account = account
	local globals = {
		OptionsObject = options_class,
		OptionsObj = live_obj,
		AccountStorage = nil,
		GetAccountStorageOptionValue = function(id)
			local v = account.Options[id]
			if v ~= nil then return v end
			return rawget(options_class, id)
		end,
		Untranslated = function(s) return "U:" .. s end,
		OnMsg = {},
	}
	world.globals, world.live_obj = globals, live_obj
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
	assert(loadfile("Code/sbm_background_option.lua", "t", env))()
	return SuperBigMap.BackgroundOption, world, SuperBigMap
end

local B, W = load_module()

-- 1. The choice and its default.
check(B.OPTION_ID == "SuperBigMapOverviewBackground", "option id")
check(B.CLASSIC == "classic" and B.ROTATING == "mars_rotating" and B.STATIC == "mars_static", "three choices")
check(B.DEFAULT == "mars_static", "Static Mars by default")
check(B.Get() == "mars_static" and B.IsMars() == true and B.Mode() == "static", "nothing saved: Static Mars")
W.account.Options[B.OPTION_ID] = "mars_rotating"
check(B.Get() == "mars_rotating" and B.IsMars() and B.Mode() == "rotating", "the saved choice: Rotating Mars")
W.account.Options[B.OPTION_ID] = "mars"
check(B.Get() == "mars_static" and B.Mode() == "static", "1230-1232's saved Mars reads as Static Mars")
W.account.Options[B.OPTION_ID] = "classic"
check(B.Get() == "classic" and B.IsMars() == false and B.Mode() == "classic", "the saved choice: Classic")
W.account.Options[B.OPTION_ID] = "space"
check(B.Get() == "mars_static", "an unknown saved value: the default")
W.account.Options[B.OPTION_ID] = nil

local src = read("Code/sbm_background_option.lua")
check(not src:find('Global("AccountStorage")', 1, true), "never reads AccountStorage (hidden from mods)")
check(src:find('Global("GetAccountStorageOptionValue")', 1, true), "reads the account through the game's accessor")

-- 2. The drop-down on the mod's page, above Max Zoom Level, saved for the account.
check(B.AppendOption() == true and B.IsInstalled(), "appended")
local prop
for _, p in ipairs(W.globals.OptionsObject.properties) do if p.id == B.OPTION_ID then prop = p end end
check(prop.editor == "choice" and prop.category == "SuperBigMap", "a drop-down on Options -> Mods -> Super Big Map")
check(prop.storage == "account", "saved for the account: every game, across restarts")
check(prop.SortKey < 5000, "listed above Max Zoom Level (SortKey 5000)")
check(prop.default == "mars_static" and prop.name == "U:Background", "default Static Mars, named Background")
local items = prop.items()
check(#items == 3 and items[1].value == "classic" and items[1].text == "U:Classic"
	and items[2].value == "mars_rotating" and items[2].text == "U:Rotating Mars"
	and items[3].value == "mars_static" and items[3].text == "U:Static Mars", "three entries: Classic, Rotating Mars, Static Mars")
check(prop.help_text():find("Classic", 1, true) and prop.help_text():find("saved for all your games", 1, true), "help text")
check(W.live_obj.props_cache == false and W.live_obj[B.OPTION_ID] == "mars_static", "live options objects re-read the page")
check(rawget(W.globals.OptionsObject, B.OPTION_ID) == "mars_static", "class default for later options objects")
local n = #W.globals.OptionsObject.properties
check(B.AppendOption() == true and #W.globals.OptionsObject.properties == n, "idempotent")

-- 3. Language: the drop-down and its name follow the game's language.
W.language = "French"
B.RefreshLanguage()
check(prop.name == "U:Arrière-plan", "French name")
check(prop.items()[1].text == "U:Classique" and prop.items()[2].text == "U:Mars en rotation" and prop.items()[3].text == "U:Mars fixe", "French entries")
W.globals.OnMsg.TranslationChanged()
W.language = "Brazilian"
W.globals.OnMsg.TranslationChanged()
check(prop.name == "U:Fundo", "a language change renames it")

-- 4. Vanilla restore and the switch.
B.RestoreVanillaBehavior()
check(not B.IsInstalled() and W.live_obj[B.OPTION_ID] == nil, "removed again")
local B2 = load_module({ config = { ENABLE_BACKGROUND_OPTION = false } })
check(B2.AppendOption() == false and not B2.IsInstalled(), "switched off: not listed")

-- 5. The nine languages carry the strings.
local _, _, S = load_module()
for _, language in ipairs(S.Loc.LANGUAGES) do
	local t = S.Loc.Strings[language]
	for _, key in ipairs({ "background", "background_classic", "background_rotating", "background_static", "background_help" }) do
		check(type(t[key]) == "string" and #t[key] > 0, language .. ": " .. key)
	end
end
local loc_src = read("Code/sbm_localization.lua")
check(not loc_src:find('background_help = "[^"]*\n', 1), "help strings use \\n escapes, never raw line breaks")

-- 6. Wiring: lifecycle installs/removes it with Max Zoom Level; load order and mod items list it.
local lifecycle = read("Code/sbm_lifecycle.lua")
check(lifecycle:find('local background_option = SuperBigMap.BackgroundOption\n\tif background_option and type(background_option.ApplyModBehavior) == "function" then SafeCall(background_option.ApplyModBehavior) end', 1, true),
	"an expanded map lists it")
check(lifecycle:find('if background_option and type(background_option.RestoreVanillaBehavior) == "function" then\n\t\tbackground_option.RestoreVanillaBehavior()', 1, true),
	"any other map removes it")
check(lifecycle:find('"ZoomOption",\n\t"BackgroundOption",\n\t"PlanetZoomOption",\n\t"ModsMenu",', 1, true) and lifecycle:find('"ModsMenu",\n\t"PlanetZoomOption",\n\t"BackgroundOption",\n\t"ZoomOption",', 1, true),
	"apply and restore orders")
local metadata = read("metadata.lua")
check(metadata:find('"Code/sbm_zoom_option.lua",\n\t\t"Code/sbm_background_option.lua",', 1, true), "loaded after the zoom option")
check(read("items.lua"):find('"Code/sbm_background_option.lua"', 1, true), "a mod code item")
local render = read("Code/sbm_overview_render.lua")
check(render:find("local option = SuperBigMap.BackgroundOption", 1, true) and render:find("OverviewRender.ReleaseZoomSky(map)", 1, true),
	"the overview reads the choice; Classic hands the sky back")

print("background option: " .. checks .. " checks passed")
