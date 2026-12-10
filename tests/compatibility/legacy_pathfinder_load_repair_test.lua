-- Isolated fixture; no game or external tools needed.
-- A save expanded before the legacy-pathfinder flag existed restores the flag as false for its 8192
-- terrain. A load builds its maps natively, and the native allocator leaves such a terrain without
-- connectivity. On the 1.1.x family the PersistPostLoad repair flags such maps by the allocator's
-- size rule, so vanilla's OnMsg.LoadGame ConnectivityResume skips them instead of failing. The
-- current game is left untouched.
local legacy_family = true
local post_load
SuperBigMap = {
	State = {},
	GameBuild = { IsLegacyFamily = function() return legacy_family end },
	Engine = { ChainOnMsg = function(name, fn) if name == "PersistPostLoad" then post_load = fn end end },
}
const = { ConnectivitySupported = true }
MapVarValues = {}
function MapVar(name, default) MapVarValues[name] = default end
function IsPoint() return false end
function IsValid(o) return type(o) == "table" and o.valid == true end
function ResolveMap(v) return type(v) == "table" and (v.mapdata and v or v.map) or Maps[v] end

local resumed = {}
function ConnectivityResume(map) resumed[#resumed + 1] = map end
function ConnectivitySuspend() end
terrain_sizes = {}
terrain = { HeightMapSize = function(map) local s = terrain_sizes[map] return s, s end }
function EngineChangeMap() return "changed" end
function LoadGame(...) return ... end
function LoadGameFromMem(...) return ... end
g_CObjectFuncs = {}
g_Classes = { Map = {}, Unit = {} }

assert(loadfile("Code/sbm_legacy_pathfinder.lua"))()
local legacy = SuperBigMap.LegacyPathfinder
assert(type(post_load) == "function", "PersistPostLoad repair registered")

-- The maps a load restores: this colony never stored the flag (false).
local function load_save()
	local function map(slot, size, logic)
		return { slot = slot, SuperBigMapLegacyPathfinder = false,
			mapdata = { GameLogic = logic, Width = size, Height = size } }
	end
	-- The surface's mapdata still holds the preset's 6144 at PersistPostLoad; its terrain is 8192.
	local surface, underground = map(1, 6144, true), map(2, 8192, true)
	local big, menu = map(3, 6144, true), map(4, 8192, false)
	terrain_sizes = { [surface] = 8192, [underground] = 8192, [big] = 6144, [menu] = 8192 }
	LoadedMaps = { surface, underground, big, menu }
	return surface, underground, big, menu
end

-- 1.1.x family: both 8192 game maps use the legacy pathfinder; LoadGame's resume skips them.
local surface, underground, big, menu = load_save()
post_load()
assert(surface.SuperBigMapLegacyPathfinder == true and underground.SuperBigMapLegacyPathfinder == true,
	"1.1.x: expanded game maps use the legacy pathfinder")
assert(big.SuperBigMapLegacyPathfinder == false, "1.1.x: a vanilla Big map (6144) keeps native connectivity")
assert(menu.SuperBigMapLegacyPathfinder == false, "1.1.x: a map without game logic is never flagged")
assert(legacy.IsMap(surface) and legacy.IsMap(underground) and not legacy.IsMap(big))
resumed = {}
for _, m in ipairs(LoadedMaps) do ConnectivityResume(m) end
assert(#resumed == 2 and resumed[1] == big and resumed[2] == menu,
	"only maps with native connectivity reach the native ConnectivityResume")
assert(legacy.RepairLoadedFlags() == 0, "the repair is idempotent")

-- A save that already stored the flag is unchanged.
surface = load_save()
surface.SuperBigMapLegacyPathfinder = true
assert(legacy.RepairLoadedFlags() == 1 and surface.SuperBigMapLegacyPathfinder == true)

-- Current game: nothing is changed.
legacy_family = false
surface, underground = load_save()
post_load()
assert(surface.SuperBigMapLegacyPathfinder == false and underground.SuperBigMapLegacyPathfinder == false,
	"current game: the load-time repair never runs")
assert(legacy.RepairLoadedFlags() == 0)

print("PASS: 1.1.x flags 8192 game maps whose save lacks the flag, vanilla Big and non-game maps and the current game are untouched, idempotent")
