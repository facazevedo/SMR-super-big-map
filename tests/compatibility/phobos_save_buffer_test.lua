local stock, expanded_buffer = 96 * 1024 * 1024, 128 * 1024 * 1024
local expanded, vanilla, moon = {}, {}, {slot = 4}
local cfg = {MemorySavegameSize = stock}
local globals = {config = cfg, MainMap = expanded, ModsLoaded = {{id = "SuperBigMap"}, {id = "Fobos"}}}
local handlers = {}
SuperBigMap = {
	State = {},
	SectorGrid = {IsModMap = function(map) return map == expanded end},
	Engine = {Global = function(k) return globals[k] end, ChainOnMsg = function(k, fn) handlers[k] = fn end},
}
dofile("Code/sbm_mod_compat.lua")

handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == stock, "Phobos is installed but the moon has not been created")
globals.Fobos_Ficha = {map = moon}
globals.Maps = {}
handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == stock, "moon descriptor exists but its map is not loaded")
globals.Maps[4] = moon
SuperBigMap.Config = {ENABLE_MOD = false}
handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == stock, "Super Big Map is disabled")
SuperBigMap.Config.ENABLE_MOD = true
globals.MainMap = vanilla
handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == stock, "vanilla-sized colony")
globals.MainMap = expanded
local phobos = table.remove(globals.ModsLoaded)
handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == stock, "stale moon data after disabling Phobos")
table.insert(globals.ModsLoaded, phobos)

handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == expanded_buffer)
handlers.SaveGameDone("test")
assert(cfg.MemorySavegameSize == stock, "restore the original value after a successful save")

handlers.SaveGameStart()
assert(cfg.MemorySavegameSize == expanded_buffer)
handlers.SaveGameStart()
handlers.SaveGameDone("test", nil, "Block Error")
assert(cfg.MemorySavegameSize == stock, "restore the original value after a failed save")

handlers.SaveGameStart()
handlers.ModUnloadLua("Fobos")
assert(cfg.MemorySavegameSize == expanded_buffer)
handlers.DoneGame()
assert(cfg.MemorySavegameSize == stock, "restore after abandoning a save")

handlers.SaveGameStart()
handlers.ModUnloadLua("SuperBigMap")
assert(cfg.MemorySavegameSize == stock, "restore after unloading Super Big Map")

handlers.SaveGameStart()
cfg.MemorySavegameSize = 2 * expanded_buffer
handlers.SaveGameDone("test")
assert(cfg.MemorySavegameSize == 2 * expanded_buffer, "preserve a setting changed by another mod")
handlers.SaveGameStart()
handlers.SaveGameDone("test")
assert(cfg.MemorySavegameSize == 2 * expanded_buffer, "preserve an already larger buffer")
print("Phobos buffer is scoped to expanded saves with the moon loaded")
