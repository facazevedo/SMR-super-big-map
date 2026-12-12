-- Super Big Map -- the "Background" choice (Options -> Mods -> Super Big Map).
--
-- Owner request 2026-11-06: "an option above Max Zoom Level that will allow to choose which
-- background? Classic or Mars ... in a drop down list", "remember to save the option that the
-- player chooses", then "I want 3 options for background: classic, rotating mars, static mars".
-- What surrounds the map in the overview of an expanded surface:
--   Classic       -- the overview as published (origin's 1213, before any overview sky work): the
--                    lightmodel's own sky, untouched by this mod.
--   Rotating Mars -- the map in front of a Mars globe that turns once per sol, lit from the left.
--   Static Mars   -- a still Mars globe with the colony's longitude in the middle, the sun circling
--                    it (sbm_overview_render), the default ("the default should be mars": the Mars
--                    background as first built was a still globe).
-- A choice saved by 1230-1232 as "mars" reads as Static Mars.
--
-- The row itself is one of the page's settings in sbm_mod_options.lua (account storage, listed in
-- every session like the page's other options); this module only reads the stored choice and lists
-- the drop-down's entries.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Global = SuperBigMap.Engine.Global

local BackgroundOption = {}
BackgroundOption.OPTION_ID = "SuperBigMapOverviewBackground"
BackgroundOption.CLASSIC = "classic"
BackgroundOption.ROTATING = "mars_rotating"
BackgroundOption.STATIC = "mars_static"
BackgroundOption.LEGACY_MARS = "mars"
BackgroundOption.DEFAULT = BackgroundOption.STATIC

local function Valid(value)
	return value == BackgroundOption.CLASSIC or value == BackgroundOption.ROTATING or value == BackgroundOption.STATIC
end

-- The account's stored value. Mod code cannot see AccountStorage (the game's ModEnvBlacklist hides
-- it), so it is read through the game's own accessor (ModOptions.AccountValue).
local function Stored()
	local options = SuperBigMap.ModOptions
	if type(options) == "table" and type(options.AccountValue) == "function" then
		return options.AccountValue(BackgroundOption.OPTION_ID)
	end
	local get = Global("GetAccountStorageOptionValue")
	if type(get) == "function" then
		local ok, value = pcall(get, BackgroundOption.OPTION_ID)
		if ok then return value end
	end
end

-- The saved choice, or the default when unset or unknown.
function BackgroundOption.Get()
	local value = Stored()
	if value == BackgroundOption.LEGACY_MARS then return BackgroundOption.STATIC end
	if Valid(value) then return value end
	return BackgroundOption.DEFAULT
end

-- "classic", "rotating" or "static", for the overview.
function BackgroundOption.Mode()
	local value = BackgroundOption.Get()
	if value == BackgroundOption.ROTATING then return "rotating" end
	if value == BackgroundOption.STATIC then return "static" end
	return "classic"
end

function BackgroundOption.IsMars()
	return BackgroundOption.Get() ~= BackgroundOption.CLASSIC
end

-- The drop-down's entries as translatable texts (sbm_localization), re-read on every page build.
function BackgroundOption.Items()
	local L = SuperBigMap.Localization
	local function text(key, english)
		if type(L) == "table" and type(L.T) == "function" then return L.T(key) end
		local untranslated = Global("Untranslated")
		return type(untranslated) == "function" and untranslated(english) or english
	end
	return {
		{ value = BackgroundOption.CLASSIC, text = text("background_classic", "Classic") },
		{ value = BackgroundOption.ROTATING, text = text("background_rotating", "Rotating Mars") },
		{ value = BackgroundOption.STATIC, text = text("background_static", "Static Mars") },
	}
end

SuperBigMap.BackgroundOption = BackgroundOption
