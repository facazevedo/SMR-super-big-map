-- Super Big Map -- identify the running game build and select its routes.
--
-- One mod package runs on three validated builds:
--   * steam_1_2   Steam app 3215050, the public 1.2 release, build 26812332 (Lua 411514, assets
--                 35171), since 2026-12-09. Its shader sources (Packs/Shaders.fpk) and compiled
--                 cache (Packs/ShaderCached3d12.fpk) are byte-identical to nda_server's (checked
--                 2026-12-12: 274 sources, 2986 cache entries), so it runs nda_server's payload
--                 and routes.
--   * nda_server  Steam app 3215050 branch nda_server, build 26787813 (Lua 411442, assets 35150).
--                 Its mod sandbox hides MountFolder and ResourceManager.LoadToolResource.
--   * legacy_1_1  Surviving Mars Relaunched 1.1.1 (assets 33225): 1.1.1.405907, such as the
--                 standalone install under C:\Games, and later 1.1.x revisions with the same assets,
--                 such as 1.1.1.406343 on Steam's "1.1.1" branch.
-- The running build is identified by the engine's LuaRevision and AssetsRevision, never by a
-- player setting. A build-specific asset (the shader sources and compiled-shader cache) is used
-- only on the assets it was produced for: the 1.1.1 payload overlays the game's own 33225 shader
-- sources and its cache entries are keyed by shader name and defines, so it holds for every 1.1.x
-- Lua revision on those assets (lua_min..lua_max), never for the current game. Everything else is
-- decided by what the running sandbox actually exposes, so an unknown build gets whatever its
-- capabilities support and keeps vanilla darkness.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

local Global = SuperBigMap.Engine.Global

local GameBuild = {}
SuperBigMap.GameBuild = GameBuild

-- shader_mount: "mod_editor" mounts complete folders through ModEditor.Open (the NDA sandbox hides
-- MountFolder); "func_resolver" mounts seethrough overlays with MountFolder via FuncResolver.
-- engine_route: the sandbox hides the engine's mount and mesh functions, which are reached through
-- the engine's own table (sbm_underground_darkness).
-- globe: where the overview globe's PlanetObject.fx and its cache bypass come from (sbm_globe_shader):
-- "payload" inside this build's complete shader payload (mounted with the darkness shaders), "own"
-- the 1.1.1 GlobeShaders/ and GlobeShaderCache/ overlays. Each copy is made from that build's own
-- PlanetObject.fx (1.2's is bindless), so neither is mounted on the other's assets.
GameBuild.PROFILES = {
	{
		id = "steam_1_2", lua = 411514, assets = 35171,
		label = "Steam 1.2 public release (Lua 411514, assets 35171)",
		shaders = "ShadersNda", cache = "ShaderCacheNda", shader_mount = "mod_editor",
		engine_route = true, globe = "payload",
	},
	{
		id = "nda_server", lua = 411442, assets = 35150,
		label = "Steam nda_server (Lua 411442, assets 35150)",
		shaders = "ShadersNda", cache = "ShaderCacheNda", shader_mount = "mod_editor",
		engine_route = true, globe = "payload",
	},
	{
		id = "legacy_1_1", lua = 405907, assets = 33225, lua_min = 405907, lua_max = 411441,
		label = "1.1.1.405907 (Lua 405907, assets 33225)",
		shaders = "Shaders", cache = "ShaderCache", shader_mount = "func_resolver",
		globe = "own",
	},
}

-- The engine's debugging-mode executable (MarsDebug.exe) sets Platform.asserts; the console
-- environment then reads the original globals. The release executable does not.
local function DebugExecutable()
	local platform = Global("Platform")
	if type(platform) ~= "table" then return false end
	return (platform.asserts or platform.cmdline) and true or false
end

-- A fresh description of the running build. Revisions are read every call: they never change
-- within a process, and reading them keeps tests and reloads free of stale state.
function GameBuild.Detect()
	local lua, assets = Global("LuaRevision"), Global("AssetsRevision")
	local result = {
		id = "unknown", known = false, lua = lua, assets = assets,
		debug_executable = DebugExecutable(),
	}
	for _, profile in ipairs(GameBuild.PROFILES) do
		local lua_matches = profile.lua == lua
			or type(lua) == "number" and type(profile.lua_min) == "number" and type(profile.lua_max) == "number"
				and lua >= profile.lua_min and lua <= profile.lua_max
		if lua_matches and profile.assets == assets then
			for key, value in pairs(profile) do result[key] = value end
			if profile.lua ~= lua then
				result.label = "1.1.x (Lua " .. tostring(lua) .. ", assets " .. tostring(assets) .. ")"
			end
			result.lua = lua
			result.known = true
			break
		end
	end
	if not result.known then
		result.label = "unvalidated build (Lua " .. tostring(lua) .. ", assets " .. tostring(assets) .. ")"
	end
	return result
end

function GameBuild.Id()
	return GameBuild.Detect().id
end

-- The 1.1.x family that players keep on Steam's "1.1.1" branch (1.1.1.405907 and later 1.1.1
-- revisions such as 406343), as opposed to the current game (Lua 411442 and later). Load-time
-- repairs for saves of that family run only here, so the current game keeps its own behavior.
GameBuild.CURRENT_GAME_FIRST_LUA = 411442

function GameBuild.IsLegacyFamily()
	local lua = Global("LuaRevision")
	return type(lua) == "number" and lua < GameBuild.CURRENT_GAME_FIRST_LUA
end

-- Whether the running build hides the engine's mount and mesh functions from mods, so they are
-- reached through the engine's own table (Steam nda_server and 1.2).
function GameBuild.UsesEngineRoute()
	return GameBuild.Detect().engine_route == true
end

-- Where the overview globe's shader comes from on the running build: "payload" or "own" (see
-- PROFILES), or false and the reason (an unvalidated build draws the plain globe).
function GameBuild.GlobeSource()
	local build = GameBuild.Detect()
	if not build.known or not build.globe then
		return false, "no globe shader for game build " .. tostring(build.lua) .. "/" .. tostring(build.assets)
	end
	return build.globe
end

-- The shader/cache payload for the running build, or false and the reason.
function GameBuild.ShaderPayload()
	local build = GameBuild.Detect()
	if not build.known then
		return false, "no shader payload for game build " .. tostring(build.lua) .. "/" .. tostring(build.assets)
	end
	return true, {
		build = build.id, shaders = build.shaders, cache = build.cache,
		editor = build.shader_mount == "mod_editor",
	}
end

-- One record for logs and live checks: the build plus the routes this process actually uses.
function GameBuild.Status()
	local build = GameBuild.Detect()
	local status = {
		id = build.id, known = build.known, label = build.label, lua = build.lua, assets = build.assets,
		debug_executable = build.debug_executable,
	}
	local geometry = SuperBigMap.DecorationGeometry
	if type(geometry) == "table" and type(geometry.ToolResourcesRoute) == "function" then
		local route = geometry.ToolResourcesRoute()
		-- The engine creates g_ConsoleFENV on Autorun, after mods load; until then a build that
		-- needs the console route cannot be judged yet.
		if not route and Global("g_ConsoleFENV") == false then route = "pending" end
		status.mesh_route = route or "unavailable"
		-- "mesh" or "bbox" (bounding-box fallback without the mesh loader); nil refuses expansion.
		if route ~= "pending" and type(geometry.SeatingRoute) == "function" then
			status.seating_route = geometry.SeatingRoute() or "unavailable"
		end
	end
	local darkness = SuperBigMap.UndergroundDarkness
	local state = SuperBigMap.State or {}
	if type(darkness) == "table" then
		status.shader_route = state.underground_darkness_mount_mode or "not mounted"
		status.shader_reason = state.underground_darkness_mount_reason
		status.darkness_active = type(darkness.Active) == "function" and darkness.Active() or false
		-- "shader", "reflections_off" (fallback without the shaders) or "vanilla" for the current map.
		status.darkness_mode = state.underground_darkness_mode or "vanilla"
		status.darkness_fallback = type(darkness.FallbackAvailable) == "function" and darkness.FallbackAvailable() or false
	end
	return status
end

function GameBuild.Describe()
	local s = GameBuild.Status()
	return string.format("%s; %s executable; mesh route %s; seating %s; shader route %s; darkness fallback %s",
		tostring(s.label), s.debug_executable and "debugging-mode" or "release",
		tostring(s.mesh_route or "pending"), tostring(s.seating_route or "pending"),
		tostring(s.shader_route or "pending"), s.darkness_fallback and "available" or "unavailable")
end
