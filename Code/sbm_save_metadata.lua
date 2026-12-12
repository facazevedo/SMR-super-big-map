-- Super Big Map -- saves of games that are not expanded do not require the mod.
--
-- Owner request 2026-11-06: "if the map of the save is not expanded and the user uninstalls super
-- big map, the map should work perfectly and not say that super big map is missing".
--
-- The game writes every loaded mod into a save's metadata.active_mods (CommonLua/SavegameMetadata.lua
-- GetLoadedModsSavegameData, no gameplay filter), and on load GetMissingMods lists each one that is
-- not loaded in the "The following mods are missing or outdated" warning (T 1000850). The list is
-- rebuilt from the loaded save's own list, so an entry, once written, stays in every later save.
-- Msg("GatherGameMetadata", metadata) runs right before the metadata is written (and mods may hook
-- it), so for a game that is not expanded this removes the mod's entry on every save. A game that is
-- not expanded holds nothing else of the mod: no GameVars, no mod classes, no saved objects or
-- threads (audited 2026-11-06; the only game-time threads run while an expanded map is generated,
-- and the test button's one-shot check ends at once).
--
-- An expanded game keeps the entry: without the mod its map cannot be played. Its maps decide (see
-- IsExpandedGame); the expanded-session flag only when no map can be inspected.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local SaveMetadata = {}
SaveMetadata.MOD_ID = "SuperBigMap"

local function IsModMap(map)
	local grid = SuperBigMap.SectorGrid
	if type(grid) ~= "table" or type(grid.IsModMap) ~= "function" then return false end
	local ok, result = pcall(grid.IsModMap, map)
	return ok and result == true
end

-- Is the game being saved an expanded one? The game's maps decide ("if the map of the save is not
-- expanded"): any expanded map, yes; only maps that are not, no. The session flag is the fallback
-- when no map can be inspected: it can be left over from an earlier expanded game in the same
-- process (measured: a new game started without the pregame START button kept it set, while its
-- maps were vanilla-sized).
function SaveMetadata.IsExpandedGame()
	local grid = SuperBigMap.SectorGrid
	local inspected = false
	if type(grid) == "table" and type(grid.IsModMap) == "function" then
		local function check(map)
			if type(map) ~= "table" then return false end
			inspected = true
			return IsModMap(map)
		end
		for _, name in ipairs({ "MainMap", "CurrentMap" }) do
			if check(Global(name)) then return true end
		end
		local maps = Global("Maps")
		if type(maps) == "table" then
			for _, map in pairs(maps) do
				if check(map) then return true end
			end
		end
	end
	if inspected then return false end
	local lifecycle = SuperBigMap.Lifecycle
	if type(lifecycle) == "table" and type(lifecycle.IsActive) == "function" then
		local ok, active = pcall(lifecycle.IsActive)
		if ok and active == true then return true end
	end
	return false
end

-- Pure: remove every entry for mod_id from metadata.active_mods. Returns how many were removed.
function SaveMetadata.StripMod(metadata, mod_id)
	local list = type(metadata) == "table" and metadata.active_mods or nil
	if type(list) ~= "table" then return 0 end
	local removed = 0
	for i = #list, 1, -1 do
		local entry = list[i]
		if type(entry) == "table" and entry.id == mod_id then
			table.remove(list, i)
			removed = removed + 1
		end
	end
	return removed
end

function SaveMetadata.OnGatherGameMetadata(metadata)
	if SaveMetadata.IsExpandedGame() then return 0 end
	return SaveMetadata.StripMod(metadata, SaveMetadata.MOD_ID)
end

SuperBigMap.SaveMetadata = SaveMetadata

local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.save_metadata_messages_registered ~= true then
	State.save_metadata_messages_registered = true
	Engine.ChainOnMsg("GatherGameMetadata", function(metadata)
		local live = SuperBigMap.SaveMetadata
		if live and type(live.OnGatherGameMetadata) == "function" then pcall(live.OnGatherGameMetadata, metadata) end
	end)
end
