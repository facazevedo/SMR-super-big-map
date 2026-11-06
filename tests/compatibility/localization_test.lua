-- Mod-owned text in the nine languages the game ships (Local/*.fpk of build 405907): every
-- language has every string with the same format placeholders, every loading phase the pipeline
-- reports has a translation, lookups fall back to English, and the modules no longer hard-code
-- the English text.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local function load_loc(language)
	local globals = { GetLanguage = function() return language end, Untranslated = function(s) return { untranslated = s } end }
	local SuperBigMap = { Engine = { Global = function(name) return globals[name] end }, Config = {} }
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_localization.lua", "t", env))()
	return SuperBigMap.Loc, globals
end

local Loc, G = load_loc("English")
local expected = { "English", "Brazilian", "French", "German", "Polish", "Russian", "Schinese", "Spanish", "Turkish" }
check(#Loc.LANGUAGES == #expected, "nine languages")
for i, name in ipairs(expected) do check(Loc.LANGUAGES[i] == name, "language " .. name) end

-- 1. Every language has exactly the English keys, non-empty, with the same format placeholders.
local function placeholders(s)
	local list = {}
	for spec in s:gsub("%%%%", ""):gmatch("%%[%-%d%.]*[ds]") do list[#list + 1] = spec:sub(-1) end
	return table.concat(list)
end
local english = Loc.Strings.English
for _, language in ipairs(Loc.LANGUAGES) do
	local strings = Loc.Strings[language]
	check(type(strings) == "table", language .. " strings")
	for key, text in pairs(english) do
		check(type(strings[key]) == "string", language .. " lacks " .. key)
		check(key == "sentence_gap" or strings[key] ~= "", language .. " empty " .. key)
		check(placeholders(strings[key]) == placeholders(text), language .. " placeholders differ in " .. key)
		local ok = pcall(string.format, strings[key], 1, 2, 3)
		check(ok, language .. " " .. key .. " is not a valid format string")
	end
	for key in pairs(strings) do check(english[key] ~= nil, language .. " has unknown key " .. key) end
	if language ~= "English" then
		check(strings.expand_map ~= english.expand_map and strings.max_zoom ~= english.max_zoom, language .. " is translated")
	end
end
check(Loc.Strings.Turkish.zoom_help:find("%%%%%%d") and string.format(Loc.Strings.Turkish.zoom_help, 900, 100, 900):find("%%900"),
	"Turkish puts the percent sign before the number")

-- 2. Every phase in every language, and every phase the pipeline reports is known.
check(#Loc.PHASES == 38, "38 loading phases")
for _, language in ipairs(Loc.LANGUAGES) do
	if language ~= "English" then
		local phases = Loc.PhaseText[language]
		check(type(phases) == "table" and #phases == #Loc.PHASES, language .. " phase count")
		for i = 1, #Loc.PHASES do check(type(phases[i]) == "string" and phases[i] ~= "", language .. " phase " .. i) end
	end
end
local known = {}
for _, p in ipairs(Loc.PHASES) do known[p] = true end
local reported = 0
for _, path in ipairs({ "Code/sbm_map_generation.lua", "Code/sbm_terrain_copy.lua", "Code/sbm_deposits.lua",
		"Code/sbm_decor_topup.lua", "Code/sbm_loading_ui.lua", "Code/sbm_lifecycle.lua" }) do
	local src = read(path)
	for phrase in src:gmatch('SetLoadingPhase%("([^"]+)"%)') do
		reported = reported + 1
		check(known[phrase], "untranslated loading phase in " .. path .. ": " .. phrase)
	end
	for prefix, suffix in src:gmatch('SetLoadingPhase%("([^"]+)" %.%. label %.%. "([^"]+)"%)') do
		for _, label in ipairs({ "surface", "underground", "map" }) do
			reported = reported + 1
			check(known[prefix .. label .. suffix], "untranslated composed phase: " .. prefix .. label .. suffix)
		end
	end
end
check(reported >= 30, "the source scan found the pipeline's phases (" .. reported .. ")")

-- 3. Lookups: current language, English fallback for an unknown language or key, formatting.
check(Loc.Text("expand_map") == "EXPAND MAP", "English text")
check(Loc.Text("zoom_help", 900, 100, 900):find("Current zoom level: 900%%"), "formatting")
G.GetLanguage = function() return "German" end
check(Loc.Text("expand_map") == "KARTE ERWEITERN", "follows the UI language")
G.GetLanguage = function() return "Klingon" end
check(Loc.Text("expand_map") == "EXPAND MAP", "an unknown language falls back to English")
G.GetLanguage = function() return "French" end
Loc.Strings.French.expand_map, Loc.Strings.French.__saved = nil, Loc.Strings.French.expand_map
check(Loc.Text("expand_map") == "EXPAND MAP", "a missing key falls back to English")
Loc.Strings.French.expand_map, Loc.Strings.French.__saved = Loc.Strings.French.__saved, nil
check(Loc.Text("no_such_key") == "no_such_key", "an unknown key shows the key")

-- 4. The loading status line.
G.GetLanguage = function() return "English" end
check(Loc.Status("Creating underground wonders") == "Creating underground wonders. Please wait.", "English status")
check(Loc.Status("") == "Preparing the expanded map. Please wait.", "default status")
check(Loc.Status("Done.") == "Done. Please wait.", "no doubled stop")
check(Loc.Status("Something new") == "Something new. Please wait.", "an unknown phase is shown as given")
G.GetLanguage = function() return "Schinese" end
check(Loc.Status("Creating underground wonders") == "正在创建地下奇观。请稍候。", "Chinese punctuation, no space")
G.GetLanguage = function() return "Russian" end
check(Loc.Status("Creating underground wonders") == "Создание подземных чудес. Пожалуйста, подождите.", "Russian status")
check(Loc.Status(Loc.Status("Creating underground wonders")) == Loc.Status("Creating underground wonders"), "a finished status is not doubled")
check(Loc.UI("x").untranslated == "x", "UI wraps with Untranslated")
G.GetLanguage = function() return "German" end
check(Loc.Status("Please wait.") == "Bitte warten.", "a bare English marker (BeginSurfaceExpansionLoading) is translated")
check(Loc.Status("Creating underground wonders. Please wait.") == "Untergrundwunder werden erstellt. Bitte warten.", "the English marker is never shown twice")
check(read("Code/sbm_map_generation.lua"):find('BeginSurfaceExpansionLoading%(map,%s*"Please wait%."%)'),
	"the bare marker call site is the one covered here")

-- 5. The modules use the table: the English UI literals are gone from them.
for path, literals in pairs({
	["Code/sbm_pregame_toggle.lua"] = { '"EXPAND MAP"', "Generate this new game as" },
	["Code/sbm_zoom_option.lua"] = { 'label("Max Zoom Level")', "Current zoom level:", 'category = "Display"' },
	["Code/sbm_loading_ui.lua"] = { '"Loading Super Big Map..."', '"3x more map', 'A fresh restart is recommended', '"Restart", "Cancel"', '" Please wait."' },
	["Code/sbm_map_generation.lua"] = { '"The underground could not be prepared safely', '"The underground first-access route' },
	["Code/sbm_deposits.lua"] = { '"Super Big Map: map generation failed"' },
	["Code/sbm_terrain_copy.lua"] = { '"Super Big Map: map generation failed"' },
	["Code/sbm_decor_topup.lua"] = { '"Super Big Map: map generation failed"' },
}) do
	local src = read(path)
	for _, literal in ipairs(literals) do check(not src:find(literal, 1, true), path .. " still hard-codes " .. literal) end
end
local metadata = read("metadata.lua")
local loc_at, engine_at = metadata:find("Code/sbm_localization.lua", 1, true), metadata:find("Code/sbm_engine.lua", 1, true)
local toggle_at = metadata:find("Code/sbm_pregame_toggle.lua", 1, true)
check(loc_at and engine_at < loc_at and loc_at < toggle_at, "localization loads after the engine and before its users")

print("localization: " .. checks .. " checks passed")
