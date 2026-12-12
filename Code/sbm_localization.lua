-- Super Big Map -- player-facing text in the game's languages.
--
-- Every string a player can see is a native translation entry: a stable ID (BASE_ID + offset)
-- and its English text. Localization/sbm_<Language>.csv supplies the translation for each of the
-- game's other eight languages; the engine loads the player's table with the mod (metadata.lua
-- loctables, items.lua ModItemLocTable) and falls back to the English text for a missing entry.
-- <name> placeholders are filled from the arguments, so a translation may reorder them.
-- The Map Editor scaling tool and the disabled testing aids stay English, like the editor itself.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Global = SuperBigMap.Engine.Global

local L = {}
SuperBigMap.Localization = L

L.BASE_ID = 735512840000
-- The game's languages other than English, as GetLanguage() names them.
L.LANGUAGES = { "Brazilian", "French", "German", "Polish", "Russian", "Schinese", "Spanish", "Turkish" }

-- key = { offset, English }. Offsets are permanent: never reuse or renumber one.
L.MESSAGES = {
	-- Options / Mods / Super Big Map
	mods = { 1, "Mods" },
	info = { 2, "Info" },
	max_zoom = { 3, "Max Zoom Level" },
	zoom_current = { 4, "Current zoom level: <value>%" },
	zoom_default = { 5, "Default Zoom Level (10x10 grid): <value>%" },
	zoom_recommended = { 6, "Recommended Zoom level for a 20x20 grid: <value>%" },
	zoom_saved = { 7, "Zoom settings are saved separately for each savegame." },
	independent_scaling = { 8, "Independent X, Y, Z scaling of decorations" },
	independent_off = { 9, "Off (default): decorations scale uniformly and keep their shape. Expanded maps load faster." },
	independent_on = { 10, "On: decorations stretch separately along X, Y and Z to follow the expanded terrain. Loading can take several minutes longer on some maps." },
	independent_applies = { 11, "Applies when a new expanded colony starts. Each colony keeps its own choice." },
	independent_unavailable = { 12, "Not available on this platform: decorations always scale uniformly." },
	guide_intro = { 13, "Super Big Map expands a new colony to a 20 x 20 sector grid: 300 more sectors to explore and build on." },
	guide_start_title = { 14, "Starting an expanded colony" },
	guide_start_toggle = { 15, "On the Colony Site screen, toggle EXPAND MAP before pressing START." },
	guide_start_controller = { 16, "With a controller, press the button shown next to EXPAND MAP." },
	guide_start_vanilla = { 17, "Leave EXPAND MAP off for a completely vanilla game." },
	guide_start_saves = { 18, "Existing saves are not expanded." },
	guide_zoom_range = { 19, "Sets how far the camera zooms out on an expanded map. 100% is the vanilla limit; 900% is recommended for a 20 x 20 grid." },
	guide_zoom_saved = { 20, "Each savegame keeps its own value. Outside an expanded colony the slider sets the zoom new expanded colonies start with." },
	guide_compat_title = { 21, "Compatibility" },
	guide_compat_zoom = { 22, "Do not use other zoom mods: Super Big Map includes its own zoom for expanded maps." },
	guide_compat_restart = { 23, "Quit and restart the game after enabling the mod." },
	zoom_new_colonies = { 24, "New expanded colonies start at this zoom level. A savegame always keeps its own." },
	-- Colony Site
	expand_map = { 30, "EXPAND MAP" },
	expand_rollover = { 31, "Generate this new game as a stretch-expanded 20 x 20 Super Big Map." },
	-- Restart notice
	notice_text = { 40, "A fresh restart is recommended to play Super Big Map." },
	notice_quit = { 41, "Quit and start the game again before starting an expanded colony." },
	notice_suppress_hint = { 42, "Choose \"<button>\" to hide this reminder on this computer." },
	button_restart = { 43, "Restart" },
	button_cancel = { 44, "Cancel" },
	button_ok = { 45, "OK" },
	button_suppress = { 46, "Don't show again" },
	-- Loading
	loading_title = { 50, "Loading Super Big Map..." },
	loading_tagline = { 51, "3x more map, no extra fries." },
	loading_default = { 52, "Preparing the expanded map. Please wait." },
	underground_loading_body = { 53, "Building underground map." },
	underground_loading_status = { 54, "Please Wait." },
	please_wait = { 55, "Please wait." },
	phase_wait = { 56, "<phase>. Please wait." },
	phase_wait_punctuated = { 57, "<phase> Please wait." },
	-- Failures (the technical reason that follows stays as the game reports it)
	generation_failed_title = { 60, "Super Big Map: map generation failed" },
	map_invalid = { 61, "This map is not valid. Please start a new game." },
	underground_elevator_blocked = { 62, "The underground could not be prepared safely, so elevator access remains blocked." },
	underground_access_blocked = { 63, "The underground could not be prepared safely, so access remains blocked." },
	underground_bypass_failed = { 64, "The underground first-access route bypassed its preparation gate, and recovery failed." },
	unknown_error = { 65, "Unknown error" },
	-- Loading phases (SetLoadingPhase receives the English text and shows the translation)
	phase_source_terrain = { 100, "Generating the exact vanilla source terrain..." },
	phase_migrating = { 101, "Migrating the vanilla source into the expanded terrain..." },
	phase_finishing = { 102, "Finishing the expanded map..." },
	phase_grid_surface = { 103, "Rebuilding the final surface build grid" },
	phase_grid_underground = { 104, "Rebuilding the final underground build grid" },
	phase_grid_map = { 105, "Rebuilding the final map build grid" },
	phase_surface_rocks = { 106, "Repositioning surface rocks and decorations" },
	phase_restore_resources = { 107, "Restoring the vanilla resources and anomalies" },
	phase_surface_deposits = { 108, "Repositioning surface resource deposits" },
	phase_surface_density = { 109, "Restoring surface decoration density" },
	phase_surface_grid = { 110, "Rebuilding the surface build grid" },
	phase_surface_distribute = { 111, "Distributing surface resources and anomalies" },
	phase_align_entrances = { 112, "Aligning the underground entrances" },
	phase_expand_underground = { 113, "Expanding the underground map" },
	phase_wonder_footprints = { 114, "Preparing native underground wonder footprints" },
	phase_preserve_underground = { 115, "Preserving vanilla underground resources and anomalies" },
	phase_stretch_underground = { 116, "Stretching the underground terrain" },
	phase_underground_rocks = { 117, "Repositioning underground rocks and decorations" },
	phase_reserve_wonders = { 118, "Reserving underground wonder footprints" },
	phase_restore_underground = { 119, "Restoring vanilla underground resources and anomalies" },
	phase_underground_deposits = { 120, "Repositioning underground resource deposits" },
	phase_underground_density = { 121, "Restoring underground decoration density" },
	phase_create_wonders = { 122, "Creating underground wonders" },
	phase_reachable_terrain = { 123, "Finalizing reachable underground terrain" },
	phase_align_passages = { 124, "Aligning surface and underground passage entrances" },
	phase_passage_markers = { 125, "Activating underground passage markers" },
	phase_buried_wonders = { 126, "Restoring buried-wonder positions" },
	phase_settle_grids = { 127, "Settling underground grids before the wonder anomaly spawn" },
	phase_wonder_anomalies = { 128, "Activating underground wonder anomalies" },
	phase_position_anomalies = { 129, "Positioning buried-wonder anomalies on reachable terrain" },
	phase_underground_distribute = { 130, "Distributing underground resources and anomalies" },
	phase_move_enrichments = { 131, "Moving underground enrichments onto reachable terrain" },
	phase_reveal_enrichments = { 132, "Revealing underground enrichments for verification" },
	phase_spawn_effects = { 133, "Completing buried-wonder spawn effects" },
	phase_underground_grids = { 134, "Finalizing underground gameplay grids" },
	phase_first_access = { 135, "Preparing the underground map for first access" },
	phase_open_underground = { 136, "Opening the completed underground map" },
	phase_bypassed_switch = { 137, "Preparing the underground map after a bypassed first-access switch" },
	-- Overview background and Planet Zoom (Options / Mods / Super Big Map)
	background = { 140, "Background" },
	background_classic = { 141, "Classic" },
	background_rotating = { 142, "Rotating Mars" },
	background_static = { 143, "Static Mars" },
	background_what = { 144, "What surrounds the map in overview mode." },
	background_classic_help = { 145, "Classic: the game's own sky." },
	background_rotating_help = { 146, "Rotating Mars: Mars turns once per sol, lit by the sun from the left; at noon your colony faces the sun." },
	background_static_help = { 147, "Static Mars: Mars stands still with your colony's longitude in the middle; the sun circles it and shines from behind you at noon." },
	saved_all_games = { 148, "This choice is saved for all your games." },
	planet_zoom = { 149, "Planet Zoom" },
	planet_zoom_what = { 150, "In overview mode, zoom out once more to hide the map and see Mars on its own; zoom in to bring the map back." },
	planet_zoom_requires = { 151, "Only with the Rotating Mars or Static Mars background." },
	-- Apply Height Patch for Uniform Stretching (sbm_height_patch.lua)
	height_patch = { 152, "Apply Height Patch for Uniform Stretching" },
	height_patch_what = { 153, "On: new expanded colonies stretch the terrain's height in the same proportion as its width and length, so mountains, craters and decorations keep their shape. A small patch to the running game lets the terrain hold the extra height." },
	height_patch_scope = { 154, "The patch is active only on the surface of an expanded colony started with it." },
	height_patch_requires = { 155, "PC only, on the current Steam release (1.2)." },
	height_patch_title = { 156, "Height Patch" },
	height_patch_load_text = { 157, "This colony was saved with the height patch for uniform stretching. Apply the patch so its terrain loads with its full height? Cancel returns to the main menu." },
	height_patch_load_unavailable = { 158, "This colony was saved with the height patch for uniform stretching, which is not available on this platform or game version. Its terrain will look flatter than it should." },
	height_patch_failed = { 159, "The height patch could not be applied: <reason>" },
	height_patch_new_failed = { 160, "The height patch could not be applied to this colony: <reason>. Its terrain uses the standard height stretch." },
	button_apply = { 161, "Apply" },
	height_patch_locked = { 162, "Choose this before starting a new colony: it cannot be changed while a colony is running." },
}

local by_english = {}
for key, message in pairs(L.MESSAGES) do by_english[message[2]] = key end

-- The game's assert() returns nothing, so an unknown key is raised explicitly.
local function lookup(key)
	local message = L.MESSAGES[key]
	if not message then error("unknown Super Big Map text: " .. tostring(key), 3) end
	return message
end

function L.Id(key)
	local message = L.MESSAGES[key]
	return message and L.BASE_ID + message[1]
end

-- The English text with its <name> placeholders filled; game tags such as <em> are kept.
function L.English(key, args)
	local message = lookup(key)
	if not args then return message[2] end
	return (message[2]:gsub("<([%w_]+)>", function(name)
		local value = args[name]
		if value ~= nil then return tostring(value) end
	end))
end

-- A native translatable value (for window texts and option names), or the English string where
-- the engine's T() is unavailable.
function L.T(key, args)
	local message = lookup(key)
	local T = Global("T")
	if type(T) ~= "function" then return L.English(key, args) end
	if not args then return T(L.Id(key), message[2]) end
	local untranslated = Global("Untranslated")
	local value = { L.Id(key), message[2] }
	for name, arg in pairs(args) do
		if type(arg) == "string" and type(untranslated) == "function" then arg = untranslated(arg) end
		value[name] = arg
	end
	return T(value)
end

-- The text in the player's language as a plain string (for message boxes and composed texts).
function L.Text(key, args)
	local value = L.T(key, args)
	if type(value) == "string" then return value end
	local translate = Global("_InternalTranslate") or Global("TTranslate")
	if type(translate) == "function" then
		local ok, text = pcall(translate, value)
		if ok and type(text) == "string" and text ~= "" then return text end
	end
	return L.English(key, args)
end

-- The key of an exact English catalog text, or nil.
function L.KeyForEnglish(text)
	return by_english[text]
end

-- A loading phase in the player's language, ending with "Please wait." as the English does.
function L.Phase(english)
	local text = tostring(english or ""):gsub("%s+$", "")
	if text == "" then return L.Text("loading_default") end
	local key = by_english[text]
	if key == "please_wait" or key == "loading_default" then return L.Text(key) end
	if text:find("[Pp]lease wait%.?$") then return text end
	local phase = key and L.Text(key) or text
	return L.Text(text:find("[%.!%?]$") and "phase_wait_punctuated" or "phase_wait", { phase = phase })
end
