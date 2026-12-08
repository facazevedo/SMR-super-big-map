-- Super Big Map's translations: every language table holds every catalog text under its permanent
-- ID with the English text unchanged, a non-empty translation and the same <name> placeholders;
-- metadata.lua and items.lua register the same existing files; and the English fallback output
-- (no T(), or a language without a table) is the text the mod showed before localization.
local need = assert -- the test's own checks use the host assert
-- The game's assert() raises like Lua's but returns nothing; code must not use its result.
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local function read(path)
	local f = need(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local globals = {}
SuperBigMap = { Engine = { Global = function(name) return globals[name] end } }
need(loadfile("Code/sbm_localization.lua"))()
local L = SuperBigMap.Localization

-- IDs are unique, inside the mod's own range, and every English text is distinct.
local ids, english = {}, {}
local count = 0
for key, message in pairs(L.MESSAGES) do
	count = count + 1
	local id = L.Id(key)
	check(not ids[id], "duplicate ID for " .. key)
	ids[id] = key
	check(id > L.BASE_ID and id < L.BASE_ID + 1000, key .. " ID is outside the mod's range")
	check(not english[message[2]], "duplicate English text for " .. key)
	english[message[2]] = key
	check(not message[2]:find("\n"), key .. " must be one line")
end
check(count >= 80, "the catalog holds every player-facing text")

local function placeholders(text)
	local names = {}
	for name in text:gmatch("<([%w_]+)>") do names[#names + 1] = name end
	table.sort(names)
	return table.concat(names, ",")
end

-- A minimal RFC 4180 reader: quoted fields with doubled quotes, no raw newlines in this mod's files.
local function parse_csv(text)
	local rows = {}
	for line in text:gmatch("([^\n]*)\n") do
		local row, i = {}, 1
		while i <= #line + 1 do
			if line:sub(i, i) == '"' then
				local value, j = {}, i + 1
				while true do
					local q = need(line:find('"', j, true), "unterminated quote: " .. line)
					value[#value + 1] = line:sub(j, q - 1)
					if line:sub(q + 1, q + 1) == '"' then
						value[#value + 1] = '"'; j = q + 2
					else
						i = q + 2; break
					end
				end
				row[#row + 1] = table.concat(value)
			else
				local comma = line:find(",", i, true) or (#line + 1)
				row[#row + 1] = line:sub(i, comma - 1)
				i = comma + 1
			end
		end
		rows[#rows + 1] = row
	end
	return rows
end

-- metadata.lua and items.lua register the same table per language, at the mod's mounted path.
local function capture(path)
	local defs = {}
	local env = setmetatable({ PlaceObj = function(class, props)
		local def = { class = class }
		for i = 1, #props, 2 do def[props[i]] = props[i + 1] end
		defs[#defs + 1] = def
		return def
	end }, { __index = _G })
	local result = need(load(read(path), path, "t", env))()
	return defs, result
end
local metadata = capture("metadata.lua")[1]
local items = capture("items.lua")
local from_items = {}
for _, def in ipairs(items) do
	if def.class == "ModItemLocTable" then from_items[def.language] = def.filename end
end
local from_metadata = {}
for _, loctable in ipairs(metadata.loctables or {}) do from_metadata[loctable.language] = loctable.filename end

check(#L.LANGUAGES == 8, "the game's eight non-English languages")
for _, language in ipairs(L.LANGUAGES) do
	local mounted = "Mod/" .. metadata.id .. "/Localization/sbm_" .. language .. ".csv"
	check(from_metadata[language] == mounted, "metadata.lua loctables: " .. language)
	check(from_items[language] == mounted, "items.lua ModItemLocTable: " .. language)
	from_metadata[language], from_items[language] = nil, nil

	local path = "Localization/sbm_" .. language .. ".csv"
	local text = read(path)
	check(text:sub(1, 3) ~= "\239\187\191", path .. " has no byte-order mark")
	check(not text:find("\r"), path .. " uses LF line ends")
	local rows = parse_csv(text)
	check(rows[1][1] == "ID" and rows[1][2] == "Text" and rows[1][3] == "Translation", path .. " header")
	local seen = {}
	for r = 2, #rows do
		local row = rows[r]
		check(#row == 3, path .. " row " .. r .. " has three fields")
		local id = tonumber(row[1])
		local key = ids[id]
		check(key, path .. ": unknown ID " .. tostring(row[1]))
		check(not seen[key], path .. ": duplicate " .. key)
		seen[key] = true
		check(row[2] == L.MESSAGES[key][2], path .. ": English text of " .. key .. " differs from the catalog")
		check(row[3]:find("%S"), path .. ": empty translation for " .. key)
		check(placeholders(row[3]) == placeholders(row[2]), path .. ": placeholders of " .. key)
	end
	for key in pairs(L.MESSAGES) do check(seen[key], path .. " is missing " .. key) end
end
check(next(from_metadata) == nil and next(from_items) == nil, "no table for an unknown language")

-- The tables ship with the mod.
local captured
local env = setmetatable({ PlaceObj = function(_, props) captured = props end }, { __index = _G })
need(load(read("metadata.lua"), "metadata", "t", env))()
for i = 1, #captured, 2 do
	if captured[i] == "ignore_files" then
		for _, pattern in ipairs(captured[i + 1]) do
			check(("Localization/sbm_French.csv"):find("^" .. pattern:gsub("%.", "%%."):gsub("%*", ".*") .. "$") == nil,
				"ignore_files must not drop the language tables (" .. pattern .. ")")
		end
	end
end

-- English fallback (no T()): the exact texts the mod showed before localization.
check(L.Text("expand_map") == "EXPAND MAP", "Colony Site label")
check(L.T("max_zoom") == "Max Zoom Level", "plain string without T()")
check(L.Text("zoom_current", { value = 250 }) == "Current zoom level: 250%", "placeholder filled")
check(L.Text("notice_suppress_hint", { button = "Don't show again" })
	== 'Choose "Don\'t show again" to hide this reminder on this computer.', "quoted button name")
check(L.Phase("Expanding the underground map") == "Expanding the underground map. Please wait.", "phase gains the suffix")
check(L.Phase("Finishing the expanded map...") == "Finishing the expanded map... Please wait.", "punctuated phase")
check(L.Phase("Rebuilding the final surface build grid  ") == "Rebuilding the final surface build grid. Please wait.",
	"trailing spaces are trimmed")
check(L.Phase("Custom step") == "Custom step. Please wait.", "an unknown phase stays as given")
check(L.Phase("Already done. Please wait.") == "Already done. Please wait.", "an explicit wait is kept")
check(L.Phase("") == "Preparing the expanded map. Please wait.", "empty phase")
check(L.Phase(nil) == "Preparing the expanded map. Please wait.", "missing phase")
check(L.Phase("Please wait.") == "Please wait.", "a bare wait")
check(L.KeyForEnglish("Creating underground wonders") == "phase_create_wonders", "phase lookup")
check(L.KeyForEnglish("nothing like this") == nil, "unknown English")
check(not pcall(L.Text, "no_such_key"), "an unknown key is an error")

-- With the engine's T(): a native translatable value under the catalog ID, with string arguments
-- marked untranslated, and the player's translation returned as plain text.
local translated = {}
globals.T = function(id, text)
	if type(id) == "table" then return { kind = "T", id = id[1], text = id[2], args = id } end
	return { kind = "T", id = id, text = text }
end
globals.Untranslated = function(text) return { kind = "U", text = text } end
globals._InternalTranslate = function(value)
	local text = translated[value.id] or value.text
	return (text:gsub("<([%w_]+)>", function(name)
		local arg = value.args and value.args[name]
		if type(arg) == "table" then
			arg = arg.kind == "U" and arg.text or globals._InternalTranslate(arg)
		end
		return arg ~= nil and tostring(arg) or nil
	end))
end
local value = L.T("max_zoom")
check(type(value) == "table" and value.id == L.BASE_ID + 3 and value.text == "Max Zoom Level", "T(id, English)")
local with_args = L.T("zoom_current", { value = "40" })
check(with_args.args.value.kind == "U", "string arguments are untranslated")
check(L.Text("button_cancel") == "Cancel", "English when the table has no entry")
translated[L.Id("button_cancel")] = "Annuler"
check(L.Text("button_cancel") == "Annuler", "the loaded translation")
translated[L.Id("phase_expand_underground")] = "Agrandissement de la carte souterraine"
translated[L.Id("phase_wait")] = "<phase>. Veuillez patienter."
check(L.Phase("Expanding the underground map") == "Agrandissement de la carte souterraine. Veuillez patienter.",
	"a phase in the player's language")
globals._InternalTranslate = function() error("translation failed") end
check(L.Text("button_ok") == "OK", "English when translation fails")

print("localization: " .. checks .. " checks passed")
