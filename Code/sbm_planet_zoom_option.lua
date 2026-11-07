-- Super Big Map -- "Planet Zoom" option (Options -> Mods -> Super Big Map, after Background).
--
-- Owner request 2026-11-07: "an option called Planet Zoom inside the mods options that can be On or Off
-- that will allow the user do the second planet view or not". On: in the overview with a Mars
-- background, zooming out once more hides the map and shows Mars on its own (sbm_admire_mars); Off:
-- the overview's zoom is the game's. On by default (the feature as first shipped). An account option
-- like Background (storage = "account"), so it is remembered for every game and across restarts, and
-- listed in the main menu's Options too.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local PlanetZoomOption = {}
PlanetZoomOption.OPTION_ID = "SuperBigMapPlanetZoom"
PlanetZoomOption.DEFAULT = true
-- Background is 4900, Max Zoom Level 5000: the page lists by SortKey.
PlanetZoomOption.SORT_KEY = 4950

local OPTION_ID = PlanetZoomOption.OPTION_ID

local function Enabled()
	local cfg = SuperBigMap.Config or {}
	return cfg.OVERVIEW_ADMIRE_BUTTON ~= false
end

local function as_text(s)
	local Untranslated = Global("Untranslated")
	return (type(Untranslated) == "function") and Untranslated(s) or s
end

local function L(key) return SuperBigMap.Loc.Text(key) end

-- The saved choice, or On when unset (read through the game's GetAccountStorageOptionValue: the mod
-- environment cannot see AccountStorage itself, see sbm_background_option).
function PlanetZoomOption.Get()
	local get = Global("GetAccountStorageOptionValue")
	if type(get) == "function" then
		local ok, v = pcall(get, OPTION_ID)
		if ok and v == false then return false end
		if ok and v == true then return true end
	end
	return PlanetZoomOption.DEFAULT
end

function PlanetZoomOption.IsInstalled()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	for _, p in ipairs(opt.properties) do
		if type(p) == "table" and p.id == OPTION_ID then return true end
	end
	return false
end

-- Options objects alive before the option was added cache their property list and values (see
-- sbm_zoom_option SyncLiveOptionObjects, measured live): drop the cache and give them the value.
local function SyncLiveOptionObjects(present)
	local opt = Global("OptionsObject")
	if type(opt) == "table" then rawset(opt, OPTION_ID, present and PlanetZoomOption.DEFAULT or nil) end
	for _, name in ipairs({ "OptionsObj", "OptionsObjOriginal" }) do
		local obj = Global(name)
		if type(obj) == "table" and obj ~= opt then
			rawset(obj, "props_cache", false)
			if present then rawset(obj, OPTION_ID, PlanetZoomOption.Get()) else rawset(obj, OPTION_ID, nil) end
		end
	end
end

function PlanetZoomOption.AppendOption()
	if not Enabled() then return false end
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	if PlanetZoomOption.IsInstalled() then return true end
	local category = SuperBigMap.ZoomOption and SuperBigMap.ZoomOption.CATEGORY_ID or "SuperBigMap"
	opt.properties[#opt.properties + 1] = {
		name = as_text(L("planet_zoom")),
		id = OPTION_ID,
		category = category, -- Options -> Mods -> Super Big Map
		storage = "account", -- remembered for every game, across restarts
		editor = "bool", -- On / Off, as the game's own switches (Invert Mouse Wheel)
		default = PlanetZoomOption.DEFAULT,
		SortKey = PlanetZoomOption.SORT_KEY,
		help_text = function() return as_text(L("planet_zoom_help")) end,
	}
	SyncLiveOptionObjects(true)
	return true
end

function PlanetZoomOption.RefreshLanguage()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	for _, p in ipairs(opt.properties) do
		if type(p) == "table" and p.id == OPTION_ID then p.name = as_text(L("planet_zoom")) return true end
	end
	return false
end

function PlanetZoomOption.ApplyModBehavior()
	return PlanetZoomOption.AppendOption()
end

function PlanetZoomOption.RestoreVanillaBehavior()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return end
	for i = #opt.properties, 1, -1 do
		local p = opt.properties[i]
		if type(p) == "table" and p.id == OPTION_ID then table.remove(opt.properties, i) end
	end
	SyncLiveOptionObjects(false)
end

SuperBigMap.PlanetZoomOption = PlanetZoomOption

local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.planet_zoom_option_messages_registered ~= true then
	State.planet_zoom_option_messages_registered = true
	Engine.ChainOnMsg("TranslationChanged", function()
		local live = SuperBigMap.PlanetZoomOption
		if live and type(live.RefreshLanguage) == "function" then live.RefreshLanguage() end
	end)
end
