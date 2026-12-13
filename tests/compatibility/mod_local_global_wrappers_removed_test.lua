-- Global wrappers that never reached the game are removed (version 1271). In a mod,
-- rawset(_G, name, f) only shadows the name inside the mod's sandbox (CommonLua/Modding/Mod.lua),
-- so the game kept calling its own PlaceConstructionSite, FlattenTerrainInBuildShape,
-- ChangeCurrentMapSlot and CopySupplyFragmentToOverlayGrid. The published build (1213) works
-- that way: the class patches (ElevatorBase:PlaceConstructionSite, ConstructionController:Place),
-- the patched HUD map buttons and Elevator, and the after-switch recovery do the real work.
-- Nothing may shadow those names any more, and the class patches must stay.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local real_rawget = rawget
local make_sandbox = dofile("tests/compatibility/fixtures/mod_sandbox.lua")

-- 1. Rocket rules, run in a copy of the mod sandbox.
local vanilla_place_site = function() return "game PlaceConstructionSite" end
local vanilla_flatten = function() return "game FlattenTerrainInBuildShape" end
local vanilla_elevator_place = function() return "vanilla elevator" end
local vanilla_controller_place = function() return "vanilla place" end
local ElevatorBase = { PlaceConstructionSite = vanilla_elevator_place }
local ElevatorClass = { PlaceConstructionSite = vanilla_elevator_place }
local ConstructionController = { Place = vanilla_controller_place }
local classes = {
	ElevatorBase = ElevatorBase, Elevator = ElevatorClass, ConstructionController = ConstructionController,
}
local env
local SuperBigMap = {
	Engine = {
		Global = function(name) return env[name] end,
		SafeCall = function(fn, ...)
			local r = table.pack(pcall(fn, ...))
			if r[1] then return table.unpack(r, 2, r.n) end
		end,
		ClassTable = function(name) return classes[name] end,
	},
	Config = {
		ENABLE_MOD = true, FIX_ROCKET_LANDING_Z = false,
		PREVENT_LANDING_PAD_FLATTEN = true, PREVENT_ELEVATOR_FLATTEN = true,
	},
	State = {},
	SectorGrid = { IsModMap = function() return true end },
}
local game
env, game = make_sandbox({
	SuperBigMap = SuperBigMap,
	PlaceConstructionSite = vanilla_place_site,
	FlattenTerrainInBuildShape = vanilla_flatten,
	BuildingTemplates = { Elevator = setmetatable({ id = "Elevator" }, { __index = ElevatorClass }) },
})
assert(loadfile("Code/sbm_rocket_rules.lua", "t", env))()
local R = SuperBigMap.RocketRules
R.ApplyModBehavior()
check(game.PlaceConstructionSite == vanilla_place_site and real_rawget(env, "PlaceConstructionSite") == nil,
	"rocket rules must leave PlaceConstructionSite alone (a mod-local shadow never reached the game)")
check(game.FlattenTerrainInBuildShape == vanilla_flatten and real_rawget(env, "FlattenTerrainInBuildShape") == nil,
	"rocket rules must leave FlattenTerrainInBuildShape alone (a mod-local shadow never reached the game)")
check(ElevatorBase.PlaceConstructionSite ~= vanilla_elevator_place
	and ElevatorClass.PlaceConstructionSite == ElevatorBase.PlaceConstructionSite,
	"the Elevator class patch (the no-flatten route that reaches the game) must stay")
check(ConstructionController.Place ~= vanilla_controller_place,
	"the landing ConstructionController:Place patch (the no-flatten route that reaches the game) must stay")
R.ReinstallGlobalHooks()
check(real_rawget(env, "FlattenTerrainInBuildShape") == nil, "reinstalling must not shadow the flatten either")
R.RestoreVanillaBehavior()
check(ElevatorBase.PlaceConstructionSite == vanilla_elevator_place
	and ConstructionController.Place == vanilla_controller_place, "restore brings back the vanilla methods")
check(real_rawget(env, "PlaceConstructionSite") == nil and real_rawget(env, "FlattenTerrainInBuildShape") == nil,
	"restore must not create shadows")
check(SuperBigMap.State.rocket_landing_placement_depth == nil,
	"the landing depth counter only the removed flatten wrapper read is gone")

-- 2. Source wiring of the modules too large to load here.
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("a"); f:close(); return s
end
local rocket = read("Code/sbm_rocket_rules.lua")
local mapgen = read("Code/sbm_map_generation.lua")
local config = read("Code/sbm_config.lua")
local button = read("Code/sbm_place_elevator_button.lua")
for _, name in ipairs({ "PlaceConstructionSite", "FlattenTerrainInBuildShape" }) do
	check(not rocket:find('rawset(_G, "' .. name .. '"', 1, true), "rocket rules still shadows " .. name)
end
for _, name in ipairs({ "ChangeCurrentMapSlot", "CopySupplyFragmentToOverlayGrid" }) do
	check(not mapgen:find('rawset(_G, "' .. name .. '"', 1, true), "map generation still shadows " .. name)
end
check(not mapgen:find("PatchSupplyGridOverlayCopyGuard", 1, true),
	"the CopySupplyFragmentToOverlayGrid guard (no game Lua caller) is removed")
check(mapgen:find("State.change_current_map_slot_wrapper = wrapper", 1, true) ~= nil,
	"the first-access gate is still created for the HUD buttons and the Elevator")
check(not config:find("FlattenSkipWhenUnbuildable", 1, true), "the flatten-skip setting had no reader left")
check(not button:find('local change_map = Global("ChangeCurrentMapSlot")', 1, true)
	and button:find("change_current_map_slot_wrapper", 1, true) ~= nil,
	"the test buttons switch maps through the first-access gate, as the shadowed global did")

print(("mod_local_global_wrappers_removed_test: %d checks passed"):format(checks))
