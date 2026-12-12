-- The game's mod sandbox for host tests: a copy of the rules in CommonLua/Modding/Mod.lua
-- (ModEnvMeta, safe_rawget, LuaModEnv). Returns env (a mod's _G) and game (the game's globals).
--   * reads fall through to the game's table (Lua's own library is reachable through it);
--   * an ordinary assignment writes the game's table, and creating a global the game does not
--     have raises the sandbox's "Attempt to create a new global" (unless opts.loading);
--   * rawset(_G, ...) in mod code writes only the mod's own table, so game code never sees it;
--   * the mod's rawget falls through to the game's table when the mod has no value of its own.
return function(game_globals, opts)
	opts = opts or {}
	local game = setmetatable(game_globals or {}, { __index = _G })
	local env = {}
	local meta = { __name = "ModEnv" }
	meta.__index = function(_, key)
		return game[key]
	end
	meta.__newindex = function(_, key, value)
		if not opts.loading and rawget(game, key) == nil then
			error("Attempt to create a new global '" .. tostring(key) .. "'", 2)
		end
		rawset(game, key, value)
	end
	local function safe_rawget(t, key)
		local value = rawget(t, key)
		if value == nil and getmetatable(t) == meta then
			return game[key]
		end
		return value
	end
	env._G = env
	env.rawget = safe_rawget
	setmetatable(env, meta)
	return env, game
end
