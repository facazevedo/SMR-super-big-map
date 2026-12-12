-- Background and Planet Zoom on the published Options / Mods / Super Big Map page (sbm_mod_options).
--
-- The overview's Mars globe (sbm_overview_render, sbm_admire_mars) was built with its own Mods page
-- (sbm_mods_menu, versions 1223-1257); the published line (1213-1219) has its own page, a port of
-- Copy & Paste's. The upgrade keeps the published page (owner 2026-12-12) and lists the two settings
-- on it:
--   * Background: a drop-down Classic / Rotating Mars / Static Mars, Static Mars by default (owner
--     2026-11-06), saved with the account; "mars" saved by 1230-1232 reads as Static Mars;
--   * Planet Zoom: On / Off, On by default (owner 2026-11-07), saved with the account;
--   * both above Max Zoom Level, listed in every session (main menu included), named and explained
--     through the native translation catalog (sbm_localization + Localization/*.csv), and in Info;
--   * sbm_mods_menu and its per-map option append/remove are gone from the load order and lifecycle.
local need = assert
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = need(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local function text_of(t)
	if type(t) == "table" then
		if t.kind == "U" then return t.text end
		if t.kind == "T" then
			if t.id == "<uppercase(text)>" then return string.upper(text_of(t.args.text)) end
			return t.text
		end
	end
	return tostring(t)
end

local globals, account
local function load(opts)
	opts = opts or {}
	account = opts.account or {}
	globals = {
		OptionsCategories = { { id = "ModOptions", display_name = "Mod Options" } },
		OptionsObject = { properties = { { id = "Brightness" } } },
		HasModsWithOptions = function() return false end,
		-- The game hides AccountStorage from mods; its own accessor reads it.
		GetAccountStorageOptionValue = function(id)
			if opts.accessor_fails then error("no account") end
			if account[id] ~= nil then return account[id] end
			return rawget(globals.OptionsObject, id)
		end,
		T = function(id, text)
			if type(id) == "table" then return { kind = "T", id = id[1], text = id[2], args = id } end
			return { kind = "T", id = id, text = text }
		end,
		Untranslated = function(s) return { kind = "U", text = s } end,
		_InternalTranslate = function(t) return text_of(t) end,
	}
	SuperBigMap = {
		Engine = { Global = function(name) return globals[name] end, ChainOnMsg = function() end },
		State = {},
	}
	need(loadfile("Code/sbm_localization.lua"))()
	need(loadfile("Code/sbm_background_option.lua"))()
	need(loadfile("Code/sbm_planet_zoom_option.lua"))()
	if not opts.no_page then need(loadfile("Code/sbm_mod_options.lua"))() end
	return SuperBigMap
end

local function find_prop(id)
	for _, p in ipairs(globals.OptionsObject.properties) do if p.id == id then return p end end
end

-- 1. The stored choices, read through the game's accessor.
local S = load()
local B, P, M = S.BackgroundOption, S.PlanetZoomOption, S.ModOptions
check(B.OPTION_ID == "SuperBigMapOverviewBackground" and P.OPTION_ID == "SuperBigMapPlanetZoom", "the 1230-1257 option ids")
check(M.BACKGROUND_OPTION == B.OPTION_ID and M.PLANET_ZOOM_OPTION == P.OPTION_ID, "the page uses the same ids")
check(B.Get() == "mars_static" and B.Mode() == "static" and B.IsMars(), "nothing stored: Static Mars")
for stored, mode in pairs({ classic = "classic", mars_rotating = "rotating", mars_static = "static", mars = "static" }) do
	account[B.OPTION_ID] = stored
	check(B.Mode() == mode, "stored " .. stored .. " reads as " .. mode)
end
account[B.OPTION_ID] = "something else"
check(B.Get() == "mars_static", "an unknown value reads as the default")
check(B.IsMars() == true and P.Get() == true, "Planet Zoom On when nothing is stored")
account[P.OPTION_ID] = false
check(P.Get() == false, "Planet Zoom Off when stored Off")
load({ accessor_fails = true })
check(SuperBigMap.BackgroundOption.Mode() == "static" and SuperBigMap.PlanetZoomOption.Get() == true,
	"a failing accessor reads as the defaults")
load({ no_page = true, account = { SuperBigMapOverviewBackground = "classic", SuperBigMapPlanetZoom = false } })
check(SuperBigMap.BackgroundOption.Mode() == "classic" and SuperBigMap.PlanetZoomOption.Get() == false,
	"read through the game's accessor without the page module")

-- 2. The rows on the published page.
S = load()
B, M = S.BackgroundOption, S.ModOptions
local bg, pz, zoom = find_prop(B.OPTION_ID), find_prop(S.PlanetZoomOption.OPTION_ID), find_prop(M.ZOOM_OPTION)
check(bg and pz and zoom and find_prop(M.SCALING_OPTION), "Background, Planet Zoom, Max Zoom Level and scaling on the page")
check(bg.category == M.PAGE_ID and pz.category == M.PAGE_ID, "on Options / Mods / Super Big Map")
check(bg.storage == "account" and pz.storage == "account", "saved for all games")
check(bg.editor == "choice" and bg.default == "mars_static", "a drop-down, Static Mars by default")
check(pz.editor == "bool" and pz.default == true, "an On / Off switch, On by default")
check(bg.SortKey < pz.SortKey and pz.SortKey < zoom.SortKey, "Background, then Planet Zoom, then Max Zoom Level")
check(bg.no_edit == nil and pz.no_edit == nil, "listed in every session, the main menu included")
check(text_of(bg.name) == "Background" and text_of(pz.name) == "Planet Zoom", "named from the catalog")
local items = bg.items()
check(#items == 3 and items[1].value == "classic" and items[2].value == "mars_rotating" and items[3].value == "mars_static",
	"the three choices in order")
check(text_of(items[1].text) == "Classic" and text_of(items[2].text) == "Rotating Mars" and text_of(items[3].text) == "Static Mars",
	"the choices' names from the catalog")
local L = S.Localization
check(items[2].text.id == L.Id("background_rotating"), "a translatable choice name")
local help = text_of(bg.help_text())
check(help == table.concat({ "What surrounds the map in overview mode.", "",
	"Classic: the game's own sky.",
	"Rotating Mars: Mars turns once per sol, lit by the sun from the left; at noon your colony faces the sun.",
	"Static Mars: Mars stands still with your colony's longitude in the middle; the sun circles it and shines from behind you at noon.",
	"", "This choice is saved for all your games." }, "\n"), "Background's help, as 1230-1257 showed it")
check(text_of(pz.help_text()) == "In overview mode, zoom out once more to hide the map and see Mars on its own; zoom in to bring the map back."
	.. "\n\nOnly with the Rotating Mars or Static Mars background.\nThis choice is saved for all your games.", "Planet Zoom's help")
local sections = {}
for _, section in ipairs(M.GUIDE.sections) do sections[section[1]] = section end
check(sections.background and sections.planet_zoom, "Info explains both")
for _, section in ipairs(M.GUIDE.sections) do
	for _, key in ipairs(section) do check(L.MESSAGES[key], "a catalog key: " .. key) end
end
M.Uninstall()
check(find_prop(B.OPTION_ID) == nil and find_prop(S.PlanetZoomOption.OPTION_ID) == nil, "removed with the page")

-- 3. Every language has the new texts (the engine falls back to English for a missing entry).
for _, key in ipairs({ "background", "background_classic", "background_rotating", "background_static",
	"background_what", "background_classic_help", "background_rotating_help", "background_static_help",
	"saved_all_games", "planet_zoom", "planet_zoom_what", "planet_zoom_requires" }) do
	local id = tostring(L.Id(key))
	for _, language in ipairs(L.LANGUAGES) do
		local csv = read("Localization/sbm_" .. language .. ".csv")
		local line = csv:match("\n" .. id .. ",[^\n]*")
		check(line and not line:find(',""$'), language .. " translates " .. key)
	end
end

-- 4. The Mods menu of 1223-1257 is gone; the option modules no longer install rows themselves.
local meta, item_list, lifecycle = read("metadata.lua"), read("items.lua"), read("Code/sbm_lifecycle.lua")
check(not meta:find("sbm_mods_menu", 1, true) and not item_list:find("sbm_mods_menu", 1, true), "no second Mods page")
check(not io.open("Code/sbm_mods_menu.lua", "rb"), "its module is removed")
check(not lifecycle:find("ModsMenu", 1, true) and not lifecycle:find("BackgroundOption", 1, true)
	and not lifecycle:find("PlanetZoomOption", 1, true), "the lifecycle installs neither row")
check(not read("Code/sbm_config.lua"):find("EnableModsMenu", 1, true), "its switch is gone")
check(not read("Code/sbm_background_option.lua"):find("AppendOption", 1, true)
	and not read("Code/sbm_planet_zoom_option.lua"):find("AppendOption", 1, true), "the page owns the rows")
local function position(list, name) return list:find('"Code/' .. name .. '.lua"', 1, true) end
for _, list in ipairs({ meta, item_list }) do
	check(position(list, "sbm_localization") < position(list, "sbm_background_option")
		and position(list, "sbm_background_option") < position(list, "sbm_mod_options")
		and position(list, "sbm_planet_zoom_option") < position(list, "sbm_mod_options"),
		"loaded after the catalog and before the page")
end

print("overview background options: " .. checks .. " checks passed")
