-- The Phobos save-buffer fix must work inside the real mod sandbox of each supported build.
-- Both builds load a mod in its own environment (CommonLua/Modding/Mod.lua CreateLuaModEnv):
-- reads fall through to the engine globals unless blacklisted, writes from a loading mod land in
-- the engine globals, rawget is the sandbox's safe_rawget and OnMsg is a write-only proxy that
-- appends to the engine's static handler list. The NDA sandbox hides more globals (Platform as a
-- read-only view, quit, LocalStorage, ...). This test loads the production sbm_engine.lua and
-- sbm_mod_compat.lua in an emulation of each sandbox and drives the engine's save messages.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local STOCK, EXPANDED = 96 * 1024 * 1024, 128 * 1024 * 1024
local real_rawget, real_rawset = rawget, rawset

local BLACKLISTS = {
	legacy = { _G = true, rawget = true, getmetatable = true, debug = true, io = true, os = true,
		MountFolder = true, Msg = true, OnMsg = true },
	nda = { _G = true, rawget = true, getmetatable = true, debug = true, io = true, os = true,
		MountFolder = true, Msg = true, OnMsg = true, Platform = true, quit = true, LocalStorage = true,
		AccountStorage = true, IsGlobalHiddenFromMods = true },
}

local function new_engine(build)
	local original_G = {
		config = { MemorySavegameSize = STOCK }, Maps = {}, ModsLoaded = {}, Platform = { pc = true, debug = true },
		string = string, table = table, math = math, ipairs = ipairs, pairs = pairs, type = type,
		pcall = pcall, tostring = tostring, tonumber = tonumber, setmetatable = setmetatable,
		print = function() end, max_int = math.maxinteger, min_int = math.mininteger,
		LuaRevision = build == "nda" and 411442 or 405907,
	}
	local static_msgs = {}
	local engine = { G = original_G, loading = true, msgs = static_msgs }
	local raw_OnMsg = setmetatable({}, { __newindex = function(_, name, fn)
		assert(engine.loading, "Trying to register a message handler in run-time!")
		static_msgs[name] = static_msgs[name] or {}
		table.insert(static_msgs[name], fn)
	end })
	original_G.OnMsg = raw_OnMsg
	local blacklist = BLACKLISTS[build]
	local env_meta = {}
	env_meta.__index = function(_, key)
		if blacklist[key] then return end
		local value = real_rawget(original_G, key)
		if value ~= nil then return value end
		error("Attempt to use an undefined global '" .. tostring(key) .. "'", 2)
	end
	env_meta.__newindex = function(_, key, value)
		if blacklist[key] then return end
		assert(engine.loading or real_rawget(original_G, key) ~= nil, "Attempt to create a new global " .. key)
		real_rawset(original_G, key, value)
	end
	local function safe_rawget(t, key)
		local v = real_rawget(t, key)
		if v == nil and getmetatable(t) == env_meta and not blacklist[key] then
			return real_rawget(original_G, key)
		end
		return v
	end
	local safe_OnMsg = setmetatable({}, { __newindex = function(_, name, fn) raw_OnMsg[name] = fn end })
	function engine.mod_env(id)
		local env = { rawget = safe_rawget, OnMsg = safe_OnMsg, CurrentModId = id, rawset = rawset,
			getmetatable = function(t)
				local m = getmetatable(t)
				if m ~= env_meta then return m end
			end }
		env._G = env
		if build == "nda" then
			local platform = original_G.Platform
			env.Platform = setmetatable({}, { __index = platform, __newindex = function() error("read-only") end })
		end
		return setmetatable(env, env_meta)
	end
	function engine.send(name, ...)
		for _, fn in ipairs(static_msgs[name] or {}) do fn(...) end
	end
	return engine
end

local function load_sbm(engine)
	local env = engine.mod_env("SuperBigMap")
	assert(loadfile("Code/sbm_engine.lua", "t", env))()
	local SuperBigMap = real_rawget(env, "SuperBigMap")
	SuperBigMap.Config = { ENABLE_MOD = true }
	SuperBigMap.SectorGrid = { IsModMap = function(map) return map ~= nil and map.expanded == true end }
	assert(loadfile("Code/sbm_mod_compat.lua", "t", env))()
	return SuperBigMap, env
end

-- The Phobos mod (id "Fobos") publishes Fobos_Ficha from its own environment while loading.
local function load_phobos(engine)
	local env = engine.mod_env("Fobos")
	assert(load("Fobos_Ficha = { available = false }", "phobos", "t", env))()
	engine.G.ModsLoaded[#engine.G.ModsLoaded + 1] = { id = "Fobos" }
end

for _, build in ipairs({ "legacy", "nda" }) do
	local engine = new_engine(build)
	engine.G.ModsLoaded[1] = { id = "SuperBigMap" }
	local sbm = load_sbm(engine)
	load_phobos(engine)
	engine.loading = false
	local config = engine.G.config
	check(#(engine.msgs.SaveGameStart or {}) == 1 and #(engine.msgs.SaveGameDone or {}) == 1
		and #(engine.msgs.DoneGame or {}) == 1 and #(engine.msgs.ModUnloadLua or {}) >= 1,
		build .. ": handlers must reach the engine's static message list")

	-- Expanded Mars before the moon exists: stock buffer.
	engine.G.MainMap = { expanded = true }
	engine.send("SaveGameStart", {})
	check(config.MemorySavegameSize == STOCK, build .. ": no moon yet")

	-- Phobos creates and loads its moon map at runtime.
	local moon = { slot = 4 }
	engine.G.Fobos_Ficha.map, engine.G.Fobos_Ficha.available = moon, true
	engine.G.Maps[4] = moon
	engine.send("SaveGameStart", {})
	check(config.MemorySavegameSize == EXPANDED, build .. ": the engine's own config must be enlarged")
	engine.send("SaveGameDone", "save", nil, nil)
	check(config.MemorySavegameSize == STOCK, build .. ": restored after a successful save")

	engine.send("SaveGameStart", {})
	engine.send("SaveGameDone", "save", nil, "Block Error")
	check(config.MemorySavegameSize == STOCK, build .. ": restored after a failed save")

	engine.send("SaveGameStart", {})
	engine.send("ModUnloadLua", "Fobos")
	check(config.MemorySavegameSize == EXPANDED, build .. ": unloading another mod keeps the save buffer")
	engine.send("ModUnloadLua", "SuperBigMap")
	check(config.MemorySavegameSize == STOCK, build .. ": unloading Super Big Map restores the buffer")

	-- Vanilla colony with the moon: untouched.
	engine.G.MainMap = { expanded = false }
	engine.send("SaveGameStart", {})
	check(config.MemorySavegameSize == STOCK, build .. ": vanilla-sized colony keeps the stock buffer")
	engine.G.MainMap = { expanded = true }

	-- Saved moon data without the Phobos mod loaded: untouched.
	table.remove(engine.G.ModsLoaded)
	engine.send("SaveGameStart", {})
	check(config.MemorySavegameSize == STOCK, build .. ": stale moon data without Phobos")
	check(sbm.State.phobos_save_buffer == nil, build .. ": no pending restore")
end
-- Without the Phobos mod the engine has no Fobos_Ficha global at all (reading an undefined global
-- through the mod environment asserts). Super Big Map must load and save exactly as without the
-- compatibility code.
for _, build in ipairs({ "legacy", "nda" }) do
	local engine = new_engine(build)
	engine.G.ModsLoaded[1] = { id = "SuperBigMap" }
	local sbm = load_sbm(engine)
	engine.loading = false
	check(rawget(engine.G, "Fobos_Ficha") == nil, build .. ": no Phobos global exists")
	check(sbm.ModCompat.PhobosDetected() == false, build .. ": Phobos is not detected")
	engine.G.Maps[4] = { slot = 4 }
	for _, expanded in ipairs({ true, false }) do
		engine.G.MainMap = { expanded = expanded }
		local ok, err = pcall(function()
			engine.send("SaveGameStart", {})
			engine.send("SaveGameDone", "save", nil, nil)
			engine.send("DoneGame")
		end)
		check(ok, build .. ": saving without Phobos must not error: " .. tostring(err))
		check(engine.G.config.MemorySavegameSize == STOCK and sbm.State.phobos_save_buffer == nil,
			build .. ": saving without Phobos keeps the stock buffer")
	end
end
print("Phobos save buffer in both sandboxes: " .. checks .. " checks passed")
