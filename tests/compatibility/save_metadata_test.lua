-- Saves of games that are not expanded do not require Super Big Map (owner 2026-11-06: "if the map
-- of the save is not expanded and the user uninstalls super big map, the map should work perfectly
-- and not say that super big map is missing"). The game lists every loaded mod in a save's
-- metadata.active_mods (CommonLua/SavegameMetadata.lua GetLoadedModsSavegameData) and warns about
-- each one missing on load (GetMissingMods, T 1000850); Msg("GatherGameMetadata") runs right before
-- the metadata is written. An expanded game keeps the entry.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s:gsub("\r\n", "\n")
end

local function load_module(opts)
	opts = opts or {}
	local world = { active = opts.active, mod_maps = {} }
	local globals = { OnMsg = {}, Maps = opts.maps or {}, MainMap = opts.main, CurrentMap = opts.current }
	local SuperBigMap = {
		Lifecycle = { IsActive = function() return world.active == true end },
		SectorGrid = { IsModMap = function(map) return type(map) == "table" and map.expanded == true end },
	}
	SuperBigMap.Engine = {
		Global = function(name) return globals[name] end,
		ChainOnMsg = function(name, fn) local prev = globals.OnMsg[name]; globals.OnMsg[name] = function(...) if prev then prev(...) end fn(...) end end,
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_save_metadata.lua", "t", env))()
	return SuperBigMap.SaveMetadata, world, globals, SuperBigMap
end

local function meta()
	return { active_mods = { { id = "TCLoff7" }, { id = "SuperBigMap", version = 1230 }, { id = "MultiTerrain" } } }
end
local function ids(m) local t = {} for _, e in ipairs(m.active_mods) do t[#t + 1] = e.id end return table.concat(t, ",") end

-- 1. The pure strip.
local S, W, G = load_module()
local m = meta()
check(S.StripMod(m, "SuperBigMap") == 1 and ids(m) == "TCLoff7,MultiTerrain", "only the mod's own entry goes")
check(S.StripMod(m, "SuperBigMap") == 0, "again: nothing")
local dup = { active_mods = { { id = "SuperBigMap" }, { id = "A" }, { id = "SuperBigMap" } } }
check(S.StripMod(dup, "SuperBigMap") == 2 and ids(dup) == "A", "every entry for the mod")
check(S.StripMod({}, "SuperBigMap") == 0 and S.StripMod(nil, "SuperBigMap") == 0, "no list: nothing")
check(S.MOD_ID == "SuperBigMap", "the mod's id")
local mid = read("metadata.lua")
check(mid:find("'id', \"SuperBigMap\"", 1, true), "the id matches metadata.lua")

-- 2. A game that is not expanded: the save does not list the mod, on every save.
local m2 = meta()
G.OnMsg.GatherGameMetadata(m2)
check(ids(m2) == "TCLoff7,MultiTerrain", "vanilla game: not listed in the save")
local m3 = meta()
G.OnMsg.GatherGameMetadata(m3)
check(ids(m3) == "TCLoff7,MultiTerrain", "the next save too (the game re-adds loaded mods each time)")

-- 3. An expanded game keeps it: through the live session, or any expanded map.
local cases = {
	{ "live expanded session", { active = true } },
	{ "expanded main map", { main = { expanded = true } } },
	{ "expanded current map", { current = { expanded = true } } },
	{ "an expanded map in Maps (underground current)", { maps = { { expanded = false }, { expanded = true } }, current = { expanded = false } } },
}
for _, case in ipairs(cases) do
	local _, _, G2 = load_module(case[2])
	local mm = meta()
	G2.OnMsg.GatherGameMetadata(mm)
	check(ids(mm) == "TCLoff7,SuperBigMap,MultiTerrain", case[1] .. ": the save keeps requiring the mod")
end
local S4 = load_module({ maps = { { expanded = false } }, main = { expanded = false } })
check(S4.IsExpandedGame() == false, "only vanilla maps: not expanded")
-- The maps decide: an expanded-session flag left over from an earlier expanded game in the same
-- process (measured live: a new game started without the pregame START button kept it) does not
-- keep the mod in a vanilla game's save.
local _, _, G7 = load_module({ active = true, main = { expanded = false }, current = { expanded = false },
	maps = { { expanded = false }, { expanded = false } } })
local m7 = meta()
G7.OnMsg.GatherGameMetadata(m7)
check(ids(m7) == "TCLoff7,MultiTerrain", "stale session flag, vanilla maps: not listed")
local S8, _, _, SBM8 = load_module({ active = true, main = { expanded = false } })
SBM8.SectorGrid = nil
check(S8.IsExpandedGame() == true, "no way to inspect the maps: the session flag decides (keeps the mod)")

-- 4. A failure inside never breaks the save.
local S5, _, G5, SBM5 = load_module()
SBM5.SectorGrid.IsModMap = function() error("boom") end
SBM5.Lifecycle.IsActive = function() error("boom") end
local m5 = meta()
G5.OnMsg.GatherGameMetadata(m5)
check(ids(m5) == "TCLoff7,MultiTerrain", "errors read as not expanded, the save goes on")
local S6, _, G6 = load_module()
S6.OnGatherGameMetadata = function() error("boom") end
local ok = pcall(G6.OnMsg.GatherGameMetadata, meta())
check(ok, "the handler is protected")

-- 5. Wiring: loaded with the mod, after the modules it reads.
local bg_at, sm_at = mid:find('"Code/sbm_background_option.lua"', 1, true), mid:find('"Code/sbm_save_metadata.lua"', 1, true)
check(bg_at and sm_at and bg_at < sm_at, "in the load order")
check(read("items.lua"):find('"Code/sbm_save_metadata.lua"', 1, true), "a mod code item")
local src = read("Code/sbm_save_metadata.lua")
check(src:find('Engine.ChainOnMsg("GatherGameMetadata"', 1, true), "hooks the save's metadata message")
for _, mod_file in ipairs({ "Code/sbm_sector_grid.lua", "Code/sbm_lifecycle.lua", "Code/sbm_zoom_option.lua", "Code/sbm_background_option.lua" }) do
	check(not ("\n" .. read(mod_file)):find("\n[ \t]*GameVar%("), mod_file .. ": no GameVar a vanilla save would carry")
end

print("save metadata: " .. checks .. " checks passed")
