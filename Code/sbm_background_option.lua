-- Super Big Map -- "Background" option (Options -> Mods -> Super Big Map, above Max Zoom Level).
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
-- The choice is an account option (storage = "account", AccountStorage.Options, written by the
-- options dialog's Apply), so it is remembered for every game and across restarts. Installed and
-- removed with Max Zoom Level: only an expanded session lists it.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local BackgroundOption = {}
BackgroundOption.OPTION_ID = "SuperBigMapOverviewBackground"
BackgroundOption.CLASSIC = "classic"
BackgroundOption.ROTATING = "mars_rotating"
BackgroundOption.STATIC = "mars_static"
BackgroundOption.LEGACY_MARS = "mars"
BackgroundOption.DEFAULT = BackgroundOption.STATIC
-- Max Zoom Level's SortKey is 5000: the page lists by SortKey, so this one comes first.
BackgroundOption.SORT_KEY = 4900

local OPTION_ID = BackgroundOption.OPTION_ID

local function Enabled()
	local cfg = SuperBigMap.Config or {}
	return cfg.ENABLE_BACKGROUND_OPTION ~= false
end

local function as_text(s)
	local Untranslated = Global("Untranslated")
	return (type(Untranslated) == "function") and Untranslated(s) or s
end

local function L(key) return SuperBigMap.Loc.Text(key) end

local function Valid(value)
	return value == BackgroundOption.CLASSIC or value == BackgroundOption.ROTATING or value == BackgroundOption.STATIC
end

-- The saved choice (the account's options), or the default when unset or unknown. Mod code cannot
-- see AccountStorage itself (the mod environment hides it: measured live, Global returned nil and
-- Classic was ignored), so it is read through the game's GetAccountStorageOptionValue
-- (CommonLua/OptionsObject.lua), which mods can call.
function BackgroundOption.Get()
	local get = Global("GetAccountStorageOptionValue")
	local value = nil
	if type(get) == "function" then
		local ok, v = pcall(get, OPTION_ID)
		if ok then value = v end
	end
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

-- The drop-down's entries, in the current language (a function: re-read on every page build).
function BackgroundOption.Items()
	return {
		{ value = BackgroundOption.CLASSIC, text = as_text(L("background_classic")) },
		{ value = BackgroundOption.ROTATING, text = as_text(L("background_rotating")) },
		{ value = BackgroundOption.STATIC, text = as_text(L("background_static")) },
	}
end

function BackgroundOption.IsInstalled()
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
	if type(opt) == "table" then rawset(opt, OPTION_ID, present and BackgroundOption.DEFAULT or nil) end
	for _, name in ipairs({ "OptionsObj", "OptionsObjOriginal" }) do
		local obj = Global(name)
		if type(obj) == "table" and obj ~= opt then
			rawset(obj, "props_cache", false)
			rawset(obj, OPTION_ID, present and BackgroundOption.Get() or nil)
		end
	end
end

function BackgroundOption.AppendOption()
	if not Enabled() then return false end
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	if BackgroundOption.IsInstalled() then return true end
	local category = SuperBigMap.ZoomOption and SuperBigMap.ZoomOption.CATEGORY_ID or "SuperBigMap"
	opt.properties[#opt.properties + 1] = {
		name = as_text(L("background")),
		id = OPTION_ID,
		category = category, -- Options -> Mods -> Super Big Map
		storage = "account", -- remembered for every game, across restarts
		editor = "choice",
		items = function() return BackgroundOption.Items() end,
		default = BackgroundOption.DEFAULT,
		SortKey = BackgroundOption.SORT_KEY,
		help_text = function() return as_text(L("background_help")) end,
	}
	SyncLiveOptionObjects(true)
	return true
end

function BackgroundOption.RefreshLanguage()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	for _, p in ipairs(opt.properties) do
		if type(p) == "table" and p.id == OPTION_ID then p.name = as_text(L("background")) return true end
	end
	return false
end

function BackgroundOption.ApplyModBehavior()
	return BackgroundOption.AppendOption()
end

function BackgroundOption.RestoreVanillaBehavior()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return end
	for i = #opt.properties, 1, -1 do
		local p = opt.properties[i]
		if type(p) == "table" and p.id == OPTION_ID then table.remove(opt.properties, i) end
	end
	SyncLiveOptionObjects(false)
end

SuperBigMap.BackgroundOption = BackgroundOption

local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.background_option_messages_registered ~= true then
	State.background_option_messages_registered = true
	Engine.ChainOnMsg("TranslationChanged", function()
		local live = SuperBigMap.BackgroundOption
		if live and type(live.RefreshLanguage) == "function" then live.RefreshLanguage() end
	end)
end
