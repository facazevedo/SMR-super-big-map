-- One package runs on Steam's public 1.2 release, the Steam nda_server build and the 1.1.1.405907 build (the standalone
-- C:\Games install). The running build is detected from the engine revisions, and each build gets
-- its own shader payload, shader mount route and CPU mesh route, with no player setting.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local NDA = { lua = 411442, assets = 35150 }
-- Steam's public 1.2 release (build 26812332, 2026-12-09): the same shader packs as nda_server.
local STEAM_12 = { lua = 411514, assets = 35171 }
local LEGACY = { lua = 405907, assets = 33225 }
-- Steam's "1.1.1" branch: a later 1.1.x Lua revision on the same assets (the player's save, 2026-12-10).
local STEAM_111 = { lua = 406343, assets = 33225 }

-- The NDA sandbox hands mods Platform as a read-only proxy, not the engine table.
local function read_only(t)
	return setmetatable({}, { __index = t, __newindex = function() error("read-only") end })
end

-- A mod-environment stand-in: Global reads only what the build exposes to mods.
local function new_env(build, opts)
	opts = opts or {}
	local globals = {
		LuaRevision = build.lua, AssetsRevision = build.assets,
		Platform = opts.platform == nil and { pc = true, asserts = true } or opts.platform,
		config = { GraphicsApi = "d3d12" }, hr = { MeshDebugParam2 = 0 },
		print = function() end, GetRenderMeshProperties = function() return {} end,
	}
	for k, v in pairs(opts.globals or {}) do globals[k] = v end
	local mounts = {}
	local SuperBigMap = {
		Engine = {
			Global = function(name) return globals[name] end,
			SafeCall = function(fn, ...) return pcall(fn, ...) end,
		},
		Config = { UNDERGROUND_COMPLETE_DARKNESS = true },
		State = {},
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap, CurrentModPath = "Mod/SuperBigMap/",
		io = { exists = function() return true end } }, { __index = _G })
	env._G = env
	-- The NDA release executable exposes neither debug.getupvalue nor the Lua debugger to mods.
	if opts.no_debug then env.debug = false end
	local function load(path) assert(loadfile(path, "t", env))() end
	return SuperBigMap, globals, mounts, load
end

local function detect(build, opts)
	local sbm, _, _, load = new_env(build, opts)
	load("Code/sbm_game_build.lua")
	return sbm.GameBuild
end

-- 1. Each validated build is recognised from its exact revision pair.
do
	local b = detect(NDA).Detect()
	check(b.id == "nda_server" and b.known, "NDA revisions must select the nda_server profile")
	check(b.shaders == "ShadersNda" and b.cache == "ShaderCacheNda" and b.shader_mount == "mod_editor",
		"NDA must use the complete payload through the editor mount")
	local l = detect(LEGACY).Detect()
	check(l.id == "legacy_1_1" and l.known, "405907 revisions must select the legacy profile")
	check(l.shaders == "Shaders" and l.cache == "ShaderCache" and l.shader_mount == "func_resolver",
		"the legacy build must use its seethrough overlay")
	local ok, payload = detect(NDA).ShaderPayload()
	check(ok and payload.editor == true and payload.shaders == "ShadersNda" and payload.build == "nda_server",
		"NDA shader payload")
	ok, payload = detect(LEGACY).ShaderPayload()
	check(ok and payload.editor == false and payload.shaders == "Shaders" and payload.build == "legacy_1_1",
		"legacy shader payload")
	local p12 = detect(STEAM_12).Detect()
	check(p12.id == "steam_1_2" and p12.known and p12.label:find("1.2", 1, true), "1.2 revisions select the steam_1_2 profile")
	ok, payload = detect(STEAM_12).ShaderPayload()
	check(ok and payload.editor == true and payload.shaders == "ShadersNda" and payload.cache == "ShaderCacheNda"
		and payload.build == "steam_1_2", "1.2 runs the NDA payload (byte-identical shader packs)")
	check(detect(STEAM_12).UsesEngineRoute() and detect(NDA).UsesEngineRoute()
		and not detect(LEGACY).UsesEngineRoute() and not detect({ lua = 420000, assets = 36000 }).UsesEngineRoute(),
		"the engine-table route on the Steam builds only")
	check(detect(STEAM_12).GlobeSource() == "payload" and detect(NDA).GlobeSource() == "payload"
		and detect(LEGACY).GlobeSource() == "own" and detect(STEAM_111).GlobeSource() == "own",
		"each validated build has its own globe shader")
	local globe_ok, globe_why = detect({ lua = 420000, assets = 36000 }).GlobeSource()
	check(globe_ok == false and globe_why:find("no globe shader", 1, true), "an unvalidated build gets no globe shader")
end

-- 2. A mixed or unknown pair never borrows another build's compiled cache.
for _, pair in ipairs({
	{ lua = 411442, assets = 33225 }, { lua = 405907, assets = 35150 },
	{ lua = 411443, assets = 35150 }, { lua = nil, assets = nil },
}) do
	local gb = detect(pair)
	local b = gb.Detect()
	check(b.id == "unknown" and not b.known and b.shaders == nil, "unvalidated pair must be unknown: "
		.. tostring(pair.lua) .. "/" .. tostring(pair.assets))
	local ok, why = gb.ShaderPayload()
	check(ok == false and why:find("no shader payload", 1, true), "unknown builds get no shader payload")
	check(b.label:find(tostring(pair.lua), 1, true), "the unknown label names the revision")
end

-- 3. Debugging-mode and release executables are told apart, including through the NDA proxy.
check(detect(NDA, { platform = read_only({ pc = true, asserts = true }) }).Detect().debug_executable == true,
	"NDA MarsDebug.exe through the read-only Platform view")
check(detect(NDA, { platform = read_only({ pc = true }) }).Detect().debug_executable == false,
	"NDA Mars.exe")
check(detect(LEGACY, { platform = { pc = true, cmdline = true } }).Detect().debug_executable == true,
	"a command-line build counts as debugging mode")
check(detect(LEGACY, { platform = false }).Detect().debug_executable == false, "missing Platform")

-- 4. Mesh access: the legacy sandbox exposes LoadToolResource directly; the NDA sandbox filters
-- it, and only its debugging-mode console environment reaches the original table.
local function resources(with_loader)
	local r = { GetResourceID = function(path) return path end }
	if with_loader then r.LoadToolResource = function() end end
	return r
end
local function geometry(build, globals)
	local sbm, _, _, load = new_env(build, { globals = globals })
	load("Code/sbm_game_build.lua")
	load("Code/sbm_decoration_geometry.lua")
	return sbm
end
do
	local legacy = geometry(LEGACY, { ResourceManager = resources(true) })
	check(legacy.DecorationGeometry.ToolResourcesRoute() == "direct", "legacy reads meshes directly")
	check(legacy.DecorationGeometry.CanReadSupportMeshes(), "legacy can seat rocks")
	local nda_debug = geometry(NDA, { ResourceManager = resources(false),
		g_ConsoleFENV = { ResourceManager = resources(true) } })
	check(nda_debug.DecorationGeometry.ToolResourcesRoute() == "console", "NDA MarsDebug uses the console view")
	check(nda_debug.DecorationGeometry.CanReadSupportMeshes(), "NDA MarsDebug can seat rocks")
	local nda_release = geometry(NDA, { ResourceManager = resources(false),
		g_ConsoleFENV = { ResourceManager = resources(false) } })
	check(nda_release.DecorationGeometry.ToolResourcesRoute() == nil, "NDA Mars.exe has no mesh route")
	check(not nda_release.DecorationGeometry.CanReadSupportMeshes(), "NDA Mars.exe must refuse expansion early")
	check(nda_release.GameBuild.Status().mesh_route == "unavailable", "status names the missing route")
	-- At mod load the engine has not created the console environment yet (Autorun comes later).
	local nda_at_load = geometry(NDA, { ResourceManager = resources(false), g_ConsoleFENV = false })
	check(nda_at_load.GameBuild.Status().mesh_route == "pending", "before Autorun the NDA route is pending")
	local legacy_at_load = geometry(LEGACY, { ResourceManager = resources(true), g_ConsoleFENV = false })
	check(legacy_at_load.GameBuild.Status().mesh_route == "direct", "legacy needs no console environment")
end

-- 5. End to end: the same files mount the right payload by the right route on each build.
-- retail: the release Mars.exe whose environment inspection is reachable (a hypothesis, not yet
-- seen live); release: the release Mars.exe as measured on 2026-12-06, with no inspection and a
-- console environment whose ResourceManager is filtered like the mod's.
local function full(build, retail, release, ged)
	local mounts, labels = {}, {}
	local hidden = {
		MountFolder = function(target, source, flags)
			mounts[#mounts + 1] = { target = target, source = source, flags = flags }
			local label = flags and flags:match("label:([%w_]+)")
			if label then labels[label] = (labels[label] or 0) + 1 end
		end,
		MountsByLabel = function(label) return labels[label] or 0 end,
	}
	local on_111 = build.assets == LEGACY.assets
	local globals = { ResourceManager = resources(on_111),
		g_ConsoleFENV = { ResourceManager = resources(true) } }
	if retail then globals.g_ConsoleFENV = false end
	if release then globals.g_ConsoleFENV = { ResourceManager = resources(false) } end
	if on_111 then
		-- 1.1.x resolves sandbox-hidden engine functions through FuncResolver.
		globals.FuncResolver = function(name) return function() return hidden[name] end end
	else
		-- The NDA FuncResolver refuses hidden globals; recover the engine environment
		-- captured by ModEditor.Open and verify the selected source.
		globals.FuncResolver = function() return function() return nil end end
		local engine_env = {
			MountFolder = hidden.MountFolder,
			MountsByLabel = hidden.MountsByLabel,
			ResourceManager = resources(true),
			AsyncFileToString = function(path)
				if path == "Shaders/Reflections.fx" and labels.SuperBigMapShaders then
					return nil, '#include "SbmReflectionMark.fh"'
				end
				return "file unavailable"
			end,
		}
		-- Shaped like ModEditor.generated.lua: mount the two path fields, then open the UI.
		engine_env.GedApp = { Open = function(self) return self:CreateProgressStatusText() end }
		globals.ModEditor = { Open = assert(load(
			"return function(self, ...) MountFolder(self.mod_content_path, self.mod_os_path) return GedApp.Open(self, ...) end",
			"editor", "t", engine_env))() }
		if ged then
			-- As CommonLua/GedOps.lua ships it: LuaCodeToTuple(code, _G) in the engine's own _G.
			engine_env.UnmountByLabel = function() end
			globals.GedUnserialize = function(code)
				local func = load("return " .. code, nil, nil, engine_env)
				local ok, value = pcall(func)
				if ok then return value end
			end
		end
	end
	local sbm, _, _, load = new_env(build, { globals = globals, no_debug = release,
		platform = (retail or release) and { pc = true } or nil })
	load("Code/sbm_game_build.lua")
	load("Code/sbm_decoration_geometry.lua")
	load("Code/sbm_underground_darkness.lua")
	return sbm, mounts
end
do
	local retail_sbm = full(NDA, true)
	check(retail_sbm.GameBuild.Status().mesh_route == "recovered",
		"NDA retail reads CPU meshes from the recovered engine environment")
	local release_sbm, release_mounts = full(NDA, false, true)
	local r = release_sbm.GameBuild.Status()
	check(r.shader_route == "editor" and r.darkness_active and r.debug_executable == false,
		"NDA release mounts shaders through ModEditor.Open: " .. tostring(r.shader_route) .. " " .. tostring(r.shader_reason))
	check(#release_mounts == 2 and release_mounts[1].source == "Mod/SuperBigMap/ShadersNda/"
		and release_mounts[2].source == "Mod/SuperBigMap/ShaderCacheNda/" and release_mounts[1].flags == nil,
		"NDA release mounts the complete NDA payload through the editor")
	check(r.mesh_route == "unavailable", "NDA release still has no mesh route")
	-- Release Mars.exe with GedUnserialize (shipped in every build): labelled shader overlays and the
	-- unfiltered mesh loader, so the expanded start can seat rocks and the underground goes dark.
	local ged_sbm, ged_mounts = full(NDA, false, true, true)
	local g = ged_sbm.GameBuild.Status()
	check(g.shader_route == "ged_unserialize" and g.darkness_active and g.debug_executable == false,
		"NDA release status: " .. tostring(g.shader_route) .. " " .. tostring(g.shader_reason))
	check(g.mesh_route == "recovered" and ged_sbm.DecorationGeometry.CanReadSupportMeshes(),
		"NDA release reads CPU meshes through GedUnserialize")
	check(#ged_mounts == 2 and ged_mounts[1].flags and ged_mounts[1].flags:find("seethrough", 1, true),
		"NDA release mounts labelled seethrough overlays")
	check(ged_sbm.GameBuild.Describe():find("shader route ged_unserialize", 1, true), "description names the route")
	local sbm, mounts = full(NDA)
	local s = sbm.GameBuild.Status()
	check(s.id == "nda_server" and s.mesh_route == "console" and s.shader_route == "recovered" and s.darkness_active,
		"NDA status: " .. tostring(s.shader_route) .. " " .. tostring(s.shader_reason))
	check(#mounts == 2 and mounts[1].source == "Mod/SuperBigMap/ShadersNda/"
		and mounts[2].source == "Mod/SuperBigMap/ShaderCacheNda/"
		and mounts[1].flags:find("seethrough", 1, true),
		"NDA mounts the NDA payload through recovered engine functions")
	local text = sbm.GameBuild.Describe()
	check(text:find("Steam nda_server", 1, true) and text:find("debugging-mode", 1, true)
		and text:find("mesh route console", 1, true) and text:find("shader route recovered", 1, true),
		"description names the build and its routes: " .. text)

	-- Steam 1.2: the routes measured on nda_server, on the release and debugging executables.
	local r12_sbm, r12_mounts = full(STEAM_12, false, true, true)
	local r12 = r12_sbm.GameBuild.Status()
	check(r12.id == "steam_1_2" and r12.shader_route == "ged_unserialize" and r12.darkness_active
		and r12.mesh_route == "recovered" and r12_sbm.DecorationGeometry.CanReadSupportMeshes(),
		"1.2 release: " .. tostring(r12.shader_route) .. " " .. tostring(r12.shader_reason))
	check(#r12_mounts == 2 and r12_mounts[1].source == "Mod/SuperBigMap/ShadersNda/"
		and r12_mounts[2].source == "Mod/SuperBigMap/ShaderCacheNda/", "1.2 release mounts the NDA payload")
	local d12_sbm, d12_mounts = full(STEAM_12)
	local d12 = d12_sbm.GameBuild.Status()
	check(d12.id == "steam_1_2" and d12.shader_route == "recovered" and d12.mesh_route == "console" and d12.darkness_active
		and #d12_mounts == 2, "1.2 MarsDebug: " .. tostring(d12.shader_route) .. " " .. tostring(d12.shader_reason))
	local e12_sbm = full(STEAM_12, false, true)
	check(e12_sbm.GameBuild.Status().shader_route == "editor", "1.2 release without GedUnserialize: the editor mount")

	sbm, mounts = full(LEGACY)
	s = sbm.GameBuild.Status()
	check(s.id == "legacy_1_1" and s.mesh_route == "direct" and s.shader_route == "direct" and s.darkness_active,
		"legacy status: " .. tostring(s.shader_route) .. " " .. tostring(s.shader_reason))
	check(#mounts == 2 and mounts[1].source == "Mod/SuperBigMap/Shaders/"
		and mounts[2].source == "Mod/SuperBigMap/ShaderCache/"
		and mounts[1].flags:find("seethrough", 1, true), "legacy mounts its overlay with MountFolder")

	-- 1.1.1.406343 (Steam's "1.1.1" branch) takes the same 1.1.1 route and payload, never the v1.2 one.
	sbm, mounts = full(STEAM_111)
	s = sbm.GameBuild.Status()
	check(s.id == "legacy_1_1" and s.known and s.lua == 406343 and s.shader_route == "direct" and s.darkness_active,
		"406343 status: " .. tostring(s.id) .. " " .. tostring(s.shader_route) .. " " .. tostring(s.shader_reason))
	check(#mounts == 2 and mounts[1].source == "Mod/SuperBigMap/Shaders/"
		and mounts[2].source == "Mod/SuperBigMap/ShaderCache/"
		and mounts[1].flags:find("seethrough", 1, true), "406343 mounts the 1.1.1 overlay with MountFolder")
	check(tostring(s.label):find("Lua 406343", 1, true), "406343 is labelled with its own revision: " .. tostring(s.label))

	sbm, mounts = full({ lua = 420000, assets = 36000 })
	s = sbm.GameBuild.Status()
	check(s.id == "unknown" and #mounts == 0 and not s.darkness_active
		and tostring(s.shader_reason):find("no shader payload", 1, true),
		"an unknown build keeps vanilla darkness and mounts nothing")
end

-- 5a. The 1.1.1 payload follows its assets: never on the current game, never on other assets.
do
	for _, case in ipairs({
		{ lua = 406343, assets = 33225, id = "legacy_1_1" }, { lua = 411441, assets = 33225, id = "legacy_1_1" },
		{ lua = 406343, assets = 33226, id = "unknown" }, { lua = 405906, assets = 33225, id = "unknown" },
		{ lua = 411442, assets = 33225, id = "unknown" }, { lua = 411514, assets = 35171, id = "steam_1_2" },
		{ lua = 411514, assets = 35150, id = "unknown" }, { lua = 411515, assets = 35171, id = "unknown" },
		{ lua = 411442, assets = 35150, id = "nda_server" },
	}) do
		local sbm, _, _, load = new_env(case)
		load("Code/sbm_game_build.lua")
		local b = sbm.GameBuild.Detect()
		check(b.id == case.id, ("Lua %d assets %d -> %s (got %s)"):format(case.lua, case.assets, case.id, tostring(b.id)))
		local ok, payload = sbm.GameBuild.ShaderPayload()
		if case.id == "legacy_1_1" then
			check(ok and payload.shaders == "Shaders" and payload.cache == "ShaderCache" and not payload.editor,
				"1.1.x on assets 33225 gets the 1.1.1 payload, not the v1.2 one")
		end
	end
end

-- 5b. The 1.1.x family (Steam's "1.1.1" branch: 405907, 406343) versus the current game.
do
	for _, case in ipairs({
		{ lua = 405907, assets = 33225, legacy = true }, { lua = 406343, assets = 33225, legacy = true },
		{ lua = 411442, assets = 35150, legacy = false }, { lua = 411514, assets = 35171, legacy = false },
	}) do
		local sbm, _, _, load = new_env(case)
		load("Code/sbm_game_build.lua")
		check(sbm.GameBuild.IsLegacyFamily() == case.legacy,
			"Lua " .. case.lua .. (case.legacy and " is" or " is not") .. " the 1.1.x family")
	end
	local sbm, globals, _, load = new_env(LEGACY)
	load("Code/sbm_game_build.lua")
	globals.LuaRevision = nil
	check(sbm.GameBuild.IsLegacyFamily() == false, "an unreadable revision is not treated as 1.1.x")
end

-- 6. Registration: the detector loads after the engine helpers and before every consumer.
local f = assert(io.open("metadata.lua", "rb")); local metadata = f:read("*a"); f:close()
local function pos(name) return assert(metadata:find(name, 1, true), name .. " missing from metadata") end
check(pos("Code/sbm_engine.lua") < pos("Code/sbm_game_build.lua"), "engine before build detection")
check(pos("Code/sbm_game_build.lua") < pos("Code/sbm_underground_darkness.lua"), "build detection before darkness")
check(pos("Code/sbm_game_build.lua") < pos("Code/sbm_decoration_geometry.lua"), "build detection before geometry")
print("game build detection: " .. checks .. " checks passed")
