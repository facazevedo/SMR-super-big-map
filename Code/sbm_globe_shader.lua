-- Super Big Map -- the overview globe's own shader (Background: Rotating Mars / Static Mars).
--
-- Owner request 2026-11-06: Rotating Mars lit by a sun on one side, Static Mars lit by a sun that
-- circles it, while the map keeps the game's own light. The game's planet shader (PlanetObject.fx,
-- the colony-site screen's globe) lights from the scene's key light, so the mod ships a copy,
-- GlobeShaders/SbmPlanet.fx (generated from the game's source by tests/tools/make_sbm_planet.py),
-- whose sun is a uniform. The owner chose this over moving the scene's sun ("Own planet shader").
--
-- How (each step verified live in MarsDebug 2026-11-06): the folder is mounted over "Shaders"
-- (seethrough, own label) through the engine's FuncResolver, since the mod sandbox blacklists
-- MountFolder (owner ruling 2026-09-27, as sbm_underground_darkness); the shader is registered as a
-- procedural mesh shader (InsertProceduralMeshShaders, once per process: a second registration
-- asserts) with depth testing, so the map in front covers it (the game's own planet entries draw
-- with depth test "always"); the globe is the PlanetMars entity's sub-meshes as ProcRenderables, as
-- PlanetScene.lua CreatePlanetSubMesh builds them, with the colony's terraforming values. The engine
-- compiles a new shader file on first use (a compiled program is cached per file name for the rest
-- of the process). Release Mars.exe is untested (owner present needed).

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local GlobeShader = {}
GlobeShader.FOLDER = "GlobeShaders/"
GlobeShader.SHADER_FILE = "SbmPlanet.fx"
GlobeShader.SHADER_NAME = "sbm_globe"
GlobeShader.MOUNT_LABEL = "SuperBigMapGlobeShaders"
GlobeShader.ENTITY = "PlanetMars"
-- The look, tuned live at noon (45S120W): the shader's atmosphere glow at half strength, and a
-- quarter of the scene's ambient light, so the night side is dark but not a hole.
GlobeShader.GLOW = 0.5
GlobeShader.AMBIENT = 0.25

-- The mod's folder, known only while the mod's code loads.
local MOD_PATH = rawget(_G, "CurrentModPath")
local state = { ready = nil, why = false }

local function Enabled()
	local cfg = SuperBigMap.Config or {}
	return cfg.OVERVIEW_GLOBE_SHADER ~= false
end

-- The real global function by name (the mod sandbox hides some; see sbm_underground_darkness).
local function RealGlobalFunction(name)
	local value = Global(name)
	if type(value) == "function" then return value end
	local resolver = Global("FuncResolver")
	if type(resolver) ~= "function" then return nil end
	local ok, getter = pcall(resolver, name)
	if not ok or type(getter) ~= "function" then return nil end
	local ok_get, fn = pcall(getter, {})
	if ok_get and type(fn) == "function" then return fn end
	return nil
end

-- Mount and register once. Returns true, or false and why; the globe then falls back to the plain
-- PlanetMars entity lit by the scene.
function GlobeShader.Ensure()
	if state.ready ~= nil then return state.ready, state.why end
	local function fail(why) state.ready, state.why = false, why return false, why end
	if not Enabled() then return fail("disabled by configuration") end
	local platform = Global("Platform")
	if type(platform) == "table" and platform.pc ~= true then return fail("not the PC build") end
	if type(MOD_PATH) ~= "string" or MOD_PATH == "" then return fail("mod content path unavailable") end
	local insert, registry = Global("InsertProceduralMeshShaders"), Global("ProceduralMeshShaders")
	local const_tbl = Global("const")
	for _, name in ipairs({ "InsertProceduralMeshShaders", "ProcRenderable", "ProcMaterial", "GetStateLODMeshData",
		"ResourceManager", "vec4f" }) do
		if Global(name) == nil then return fail(name .. " unavailable") end
	end
	if type(registry) ~= "table" or type(const_tbl) ~= "table" then return fail("procedural shader registry unavailable") end
	if not registry[GlobeShader.SHADER_NAME] then
		local mounts_by_label = RealGlobalFunction("MountsByLabel")
		local mounted = 0
		if type(mounts_by_label) == "function" then
			local ok, n = pcall(mounts_by_label, GlobeShader.MOUNT_LABEL)
			mounted = ok and type(n) == "number" and n or 0
		end
		if mounted == 0 then
			local mount_folder = RealGlobalFunction("MountFolder")
			if type(mount_folder) ~= "function" then return fail("MountFolder unavailable") end
			local ok, err = pcall(mount_folder, "Shaders", MOD_PATH .. GlobeShader.FOLDER,
				"priority:high,seethrough,label:" .. GlobeShader.MOUNT_LABEL)
			if not ok or err then return fail("shader mount failed: " .. tostring(err)) end
		end
		local ok, err = pcall(insert, {
			{ shaderid = GlobeShader.SHADER_FILE, defines = { "TERRAFORM" }, name = GlobeShader.SHADER_NAME,
				topology = const_tbl.ptTriangleList, cull_mode = const_tbl.cullModeBack, blend_mode = const_tbl.blendNone,
				depth_test = "runtime", pass_type = const_tbl.PassForward },
		})
		if not ok or not registry[GlobeShader.SHADER_NAME] then return fail("shader registration failed: " .. tostring(err)) end
	end
	state.ready, state.why = true, false
	return true
end

function GlobeShader.Status() return { ready = state.ready, why = state.why } end

-- The colony's terraforming, as the colony screen feeds its globe (PlanetScene.lua PlacePlanet).
function GlobeShader.Terraform()
	local pct = Global("GetTerraformParamPct")
	local function p(k)
		if type(pct) ~= "function" then return 0 end
		local ok, v = pcall(pct, k)
		return ok and type(v) == "number" and v or 0
	end
	local max_water = Global("PlanetMaxWaterLevel")
	max_water = type(max_water) == "number" and max_water or 0
	return {
		water = (max_water * p("Water") / 1000) / 100.0,
		vegetation = p("Vegetation") / 100.0,
		temperature = p("Temperature") / 100.0,
		atmosphere = p("Atmosphere") / 100.0,
	}
end

function GlobeShader.SetTerraform(renderables, t)
	for _, r in ipairs(renderables or {}) do
		local m = r.Material
		m:SetUniform("PlanetWater", t.water + 0.0)
		m:SetUniform("PlanetVegetation", t.vegetation + 0.0)
		m:SetUniform("PlanetTemperature", t.temperature + 0.0)
		m:SetUniform("PlanetAtmosphere", t.atmosphere + 0.0)
	end
end

-- The sun (the direction its light travels, world axes) and the globe's centre and radius, in
-- metres as the shader works (game units / guim).
function GlobeShader.SetLight(renderables, sun, center, radius, guim)
	local vec4f = Global("vec4f")
	for _, r in ipairs(renderables or {}) do
		local m = r.Material
		m:SetUniform("SbmSun", vec4f(sun[1] + 0.0, sun[2] + 0.0, sun[3] + 0.0, 1.0))
		m:SetUniform("SbmGlobe", vec4f(center[1] / guim, center[2] / guim, center[3] / guim, radius / guim))
		m:SetUniform("SbmLook", vec4f(GlobeShader.GLOW, GlobeShader.AMBIENT, 0.0, 0.0))
		r:UpdateRenderData()
	end
end

-- The globe's meshes, attached to parent (the last object of the scaled chain). Returns the list.
function GlobeShader.Build(map, parent)
	local get_meshes, rm = Global("GetStateLODMeshData"), Global("ResourceManager")
	local proc_renderable, proc_material = Global("ProcRenderable"), Global("ProcMaterial")
	local const_tbl, states = Global("const"), Global("EntityStates")
	local data = get_meshes(GlobeShader.ENTITY, states and states.idle or 0, 0)
	local list = {}
	for _, sub in ipairs(data or {}) do
		local mesh_resource = rm.GetResource(rm.GetResourceID(sub.mesh), true)
		local mat = rm.GetResource(rm.GetResourceID(sub.material), true)
		local maps = {
			BaseColorMap = mat:GetMap(const_tbl.mapBaseColor), NormalMap = mat:GetMap(const_tbl.mapNormal),
			RMMap = mat:GetMap(const_tbl.mapRM), SIMap = mat:GetMap(const_tbl.mapSI), HeightMap = mat:GetMap(const_tbl.mapSpecial),
		}
		mat:ReleaseRef()
		local r = proc_renderable:new({
			Material = proc_material:new(nil, GlobeShader.SHADER_NAME, true),
			Mesh = mesh_resource,
		}, map, nil)
		for name, value in pairs(maps) do r.Material:SetUniform(name, value) end
		parent:Attach(r)
		list[#list + 1] = r
	end
	return list
end

SuperBigMap.GlobeShader = GlobeShader
