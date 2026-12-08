-- Super Big Map -- compatibility with companion mods.
--
-- ProductionOverUnder (sSK4LjU) replaces InfobarObj.GetResourceText and returns
-- T{"<resource_text> <arrow>", arrow = "<color 255 0 0>v</color>"}: the arrow is a plain Lua
-- string inside a translated text. Debug and developer builds (MarsDebug.exe) assert on that
-- ("Attempt to use plain text or numbers '<color 100 0 0>v</color>' as a localized string",
-- CommonLua/Core/localization.lua) every time the infobar refreshes; release builds skip the check
-- and show the same text. Owner 2026-10-04: make SBM compatible without modifying the other mod.
-- In those builds only, the texts InfobarObj:GetResourceText returns pass plain-string parameters
-- as Untranslated(), which renders exactly the same.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine or {}
local Global = Engine.Global or function(name) return rawget(_G, name) end
local State = SuperBigMap.State or {}
SuperBigMap.State = State

local ModCompat = {}

-- Phobos - Mining Colony (mod id "Fobos") compatibility. Nothing below acts unless that mod is
-- loaded: without it Super Big Map saves with the engine's stock buffer and never reads or writes
-- any Phobos state. The save handlers are registered at load because the engine refuses OnMsg
-- registration at runtime and Phobos loads after Super Big Map; each one checks first.
local PHOBOS_MOD_ID = "Fobos"
local PHOBOS_SAVE_BUFFER_BYTES = 128 * 1024 * 1024

function ModCompat.PhobosDetected()
	for _, mod in ipairs(Global("ModsLoaded") or {}) do
		if type(mod) == "table" and mod.id == PHOBOS_MOD_ID then return true end
	end
	return false
end

-- An expanded colony whose Phobos moon map is currently loaded.
local function HasExpandedColonyWithPhobosMoon()
	local config = SuperBigMap.Config
	if config and config.ENABLE_MOD == false then return false end
	local sectors = SuperBigMap.SectorGrid
	local phobos = Global("Fobos_Ficha")
	local moon = type(phobos) == "table" and phobos.map
	local maps = Global("Maps")
	return type(moon) == "table" and type(maps) == "table" and maps[moon.slot] == moon
		and type(sectors) == "table" and type(sectors.IsModMap) == "function"
		and sectors.IsModMap(Global("MainMap")) == true
end

local function ReservePhobosSaveBuffer()
	if not ModCompat.PhobosDetected() then return end
	local config = Global("config")
	local original = config and config.MemorySavegameSize
	if State.phobos_save_buffer or type(original) ~= "number"
		or original >= PHOBOS_SAVE_BUFFER_BYTES or not HasExpandedColonyWithPhobosMoon() then
		return
	end
	-- The native writer creates its in-memory archive after SaveGameStart.
	-- Make room for the additional generated terrain using the stock save format.
	config.MemorySavegameSize = PHOBOS_SAVE_BUFFER_BYTES
	State.phobos_save_buffer = {config = config, original = original}
end

-- Undo only what ReservePhobosSaveBuffer changed, even if Phobos was unloaded in between.
local function RestorePhobosSaveBuffer()
	local saved = State.phobos_save_buffer
	if not saved then return end
	if saved.config.MemorySavegameSize == PHOBOS_SAVE_BUFFER_BYTES then
		saved.config.MemorySavegameSize = saved.original
	end
	State.phobos_save_buffer = nil
end

local function DevBuild()
	local platform = Global("Platform")
	return type(platform) == "table" and (platform.debug or platform.developer) and true or false
end

-- Returns value unchanged unless it is a T table with plain-string parameters; then a copy with
-- those parameters wrapped in Untranslated().
function ModCompat.UntranslatedParams(value)
	local t_meta, untranslated = Global("TMeta"), Global("Untranslated")
	if type(value) ~= "table" or getmetatable(value) ~= t_meta or type(untranslated) ~= "function" then
		return value
	end
	-- Named parameters only; underscore keys (such as _language) are the string's own data.
	local function is_plain(key, param)
		return type(key) == "string" and key:sub(1, 1) ~= "_" and type(param) == "string"
	end
	local plain = false
	for key, param in pairs(value) do
		if is_plain(key, param) then plain = true break end
	end
	if not plain then return value end
	-- Localized strings may not be modified (TMeta.__newindex asserts): build the copy, then tag it.
	local copy = {}
	for key, param in pairs(value) do
		copy[key] = is_plain(key, param) and untranslated(param) or param
	end
	return setmetatable(copy, t_meta)
end

-- The infobar re-translates its resource texts on every refresh through
-- InfobarObj:GetResourceText(res), so the parameters are fixed where that text is produced. Other
-- mods replace the method in their own OnMsg.ClassesBuilt (ProductionOverUnder rawsets it), and
-- message order between mods is not fixed: wrap whatever method is current, again after all
-- ClassesBuilt handlers and on every game start, and re-wrap if another mod replaced the wrapper.
function ModCompat.ApplyModBehavior()
	if not DevBuild() then return false end
	local infobar = Global("InfobarObj")
	if type(infobar) ~= "table" or type(infobar.GetResourceText) ~= "function" then return false end
	local saved = State.mod_compat_resource_text
	local current = infobar.GetResourceText
	if saved and current == saved.wrapper then return true end
	local wrapper = function(self, ...)
		return ModCompat.UntranslatedParams(current(self, ...))
	end
	rawset(infobar, "GetResourceText", wrapper)
	State.mod_compat_resource_text = { wrapped = current, wrapper = wrapper }
	return true
end

function ModCompat.RestoreVanillaBehavior()
	local saved = State.mod_compat_resource_text
	local infobar = Global("InfobarObj")
	if saved and type(infobar) == "table" and infobar.GetResourceText == saved.wrapper then
		rawset(infobar, "GetResourceText", saved.wrapped)
	end
	State.mod_compat_resource_text = nil
end

SuperBigMap.ModCompat = ModCompat

if Engine.ChainOnMsg then
	Engine.ChainOnMsg("SaveGameStart", ReservePhobosSaveBuffer)
	Engine.ChainOnMsg("SaveGameDone", RestorePhobosSaveBuffer)
	Engine.ChainOnMsg("DoneGame", RestorePhobosSaveBuffer)
	Engine.ChainOnMsg("ModUnloadLua", function(mod_id)
		if mod_id == (rawget(_G, "CurrentModId") or "SuperBigMap") then RestorePhobosSaveBuffer() end
	end)
	Engine.ChainOnMsg("ClassesBuilt", function()
		ModCompat.ApplyModBehavior()
		-- Run once more after the remaining ClassesBuilt handlers (other mods) have finished.
		local thread = Global("CreateRealTimeThread")
		if type(thread) == "function" then thread(function() ModCompat.ApplyModBehavior() end) end
	end)
	for _, msg in ipairs({ "LoadGame", "NewMapLoaded" }) do
		Engine.ChainOnMsg(msg, function() ModCompat.ApplyModBehavior() end)
	end
end
ModCompat.ApplyModBehavior()
