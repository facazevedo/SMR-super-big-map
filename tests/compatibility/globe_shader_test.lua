-- The overview globe's own shader (owner 2026-11-06 "Own planet shader", 2026-11-07 "shader everywhere
-- but no assert dialog"). Measured live in MarsDebug, 2026-11-07:
-- * a procedural shader from a file of the mod's own (1233-1238: SbmPlanet.fx) tripped the assert
--   reShaderCache.cpp(488) "TShaderDef::s_map.find(key.name) ... ^ key.sdef == TShaderDef()" on its
--   first compile, defines or not, however early mounted (the engine lists shader files before mods
--   load); the game's own file name, PlanetObject.fx, passes;
-- * for that known file the uniforms are the game's start-up list, so the globe's values ride in the
--   game's PlanetCoords0/PlanetCoords1, and the edits run only when PlanetCoords1.w > 1000 (the globe
--   radius in metres; the colony screen puts an angle there);
-- * the game's six precompiled PlanetObject.fx programs, the globe's variants among them, must be
--   hidden (GlobeShaderCache, zero-byte entries) or they draw the globe instead of the mod's copy;
-- * both folders are mounted while the mod's code loads, through FuncResolver (MountFolder is
--   blacklisted for mods).
-- Verified: no assert, both variants compiled from the copy, the colony screen's globe unchanged.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local function load_module(opts)
	opts = opts or {}
	local world = { mounts = {}, inserts = 0 }
	local registry = {}
	local function material()
		local m = { uniforms = {} }
		function m:SetUniform(name, value) self.uniforms[name] = value end
		return m
	end
	local globals = {
		Platform = { pc = opts.pc ~= false },
		const = { ptTriangleList = 1, cullModeBack = 2, blendNone = 0, blendNormal = 5, PassForward = 3, mapBaseColor = 10, mapNormal = 11,
			mapRM = 12, mapSI = 13, mapSpecial = 14, efCollision = 1, efApplyToGrids = 2, efSelectable = 4, efSunShadow = 8,
			efLightShadow = 16, gofPermanent = 32 },
		PlaceObject = function(class, _, map)
			local o = { class = class, map = map, attached = {}, ef = 63, gof = 63 }
			function o:ChangeEntity(e) self.entity = e end
			function o:ClearEnumFlags(f) self.ef = self.ef & ~f end
			function o:ClearGameFlags(f) self.gof = self.gof & ~f end
			function o:SetScale(s) self.scale = s end
			function o:Attach(c) self.attached[#self.attached + 1] = c end
			return o
		end,
		IsValidEntity = function(e) return e == "PlanetMars" or (e == "PlanetClouds" and not opts.no_clouds) end,
		EntityStates = { idle = 7 },
		ProceduralMeshShaders = registry,
		InsertProceduralMeshShaders = function(list)
			world.inserts = world.inserts + 1
			for _, e in ipairs(list) do
				assert(not registry[e.name], "Shader with that name already registered.")
				registry[e.name] = e
			end
		end,
		FuncResolver = function(name)
			return function()
				if name == "MountFolder" then
					if opts.no_mount then return nil end
					return function(path, folder, flags)
						world.mounts[#world.mounts + 1] = { path = path, folder = folder, flags = flags }
						if opts.mount_error and path == opts.mount_error then return "denied" end
						return nil
					end
				elseif name == "MountsByLabel" then
					return function(label)
						local n = 0
						for _, mm in ipairs(world.mounts) do if mm.flags:find("label:" .. label, 1, true) then n = n + 1 end end
						return n
					end
				end
			end
		end,
		ProcMaterial = { new = function(_, _, shader, depth) local m = material(); m.shader, m.depth = shader, depth; return m end },
		ProcRenderable = { new = function(_, props, map)
			local r = { Material = props.Material, Mesh = props.Mesh, map = map, updates = 0, gof = 63 }
			function r:UpdateRenderData() self.updates = self.updates + 1 end
			function r:ClearGameFlags(f) self.gof = self.gof & ~f end
			return r
		end },
		GetStateLODMeshData = function(entity, state, lod)
			assert((entity == "PlanetMars" or entity == "PlanetClouds") and state == 7 and lod == 0)
			if entity == "PlanetClouds" then return { { mesh = "cloudmesh", material = "cloudmat" } } end
			return { { mesh = "mesh1", material = "mat1" }, { mesh = "mesh2", material = "mat2" } }
		end,
		ResourceManager = {
			GetResourceID = function(x) return "id:" .. x end,
			GetResource = function(id)
				return { id = id, GetMap = function(_, kind) return "map" .. kind .. "@" .. id end, ReleaseRef = function(self) self.released = true end }
			end,
		},
		vec4f = function(x, y, z, w) return { x, y, z, w } end,
		GetTerraformParamPct = function(k) return ({ Water = 40, Vegetation = 20, Temperature = 60, Atmosphere = 80 })[k] end,
		PlanetMaxWaterLevel = 735,
	}
	world.globals, world.registry = globals, registry
	local SuperBigMap = { Config = opts.config or {}, Engine = { Global = function(name) return globals[name] end },
		GameBuild = opts.build, State = opts.state }
	local env = setmetatable({ SuperBigMap = SuperBigMap, CurrentModPath = opts.path == nil and "AppData/Mods/super-big-map/" or opts.path or nil },
		{ __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_globe_shader.lua", "t", env))()
	return SuperBigMap.GlobeShader, world
end

-- 1. Mounted while the mod loads: the copy over Shaders, the cache entries over ShaderCache.
local G, W = load_module()
check(G.MOUNTED_EARLY == true and #W.mounts == 2, "both folders mounted at load")
check(W.mounts[1].path == "Shaders" and W.mounts[1].folder == "AppData/Mods/super-big-map/GlobeShaders/"
	and W.mounts[1].flags == "priority:high,seethrough,label:SuperBigMapGlobeShaders", "GlobeShaders over Shaders, seethrough")
check(W.mounts[2].path == "ShaderCache" and W.mounts[2].folder == "AppData/Mods/super-big-map/GlobeShaderCache/"
	and W.mounts[2].flags == "priority:high,seethrough,label:SuperBigMapGlobeShaderCache", "GlobeShaderCache over ShaderCache, seethrough")
check(G.MountEarly() == true and #W.mounts == 2, "a reload of the mod does not mount again")

-- 2. Registered on the game's own file, once.
check(G.Ensure() == true, "ready")
local e, c = W.registry.sbm_globe, W.registry.sbm_globe_clouds
check(G.SHADER_FILE == "PlanetObject.fx" and e.shaderid == "PlanetObject.fx" and c.shaderid == "PlanetObject.fx",
	"the game's PlanetObject.fx (a file of the mod's own name asserts in MarsDebug)")
check(#e.defines == 1 and e.defines[1] == "TERRAFORM" and #c.defines == 0, "planet: TERRAFORM (planet_terraform); clouds: none (planet_clouds)")
check(e.depth_test == "runtime" and c.depth_test == "runtime" and e.blend_mode == 0 and c.blend_mode == 5 and e.pass_type == 3,
	"depth-tested (the game's planet entries draw with 'always', over the map), the clouds blended")
check(G.Ensure() == true and W.inserts == 1, "once: a second registration would assert")
do
	local G2, W2 = load_module()
	W2.registry.sbm_globe = { name = "sbm_globe" }
	W2.registry.sbm_globe_clouds = { name = "sbm_globe_clouds" }
	check(G2.Ensure() == true and W2.inserts == 0, "already registered in this process: nothing to do")
	local G3, W3 = load_module()
	W3.registry.sbm_globe = { name = "sbm_globe" }
	check(G3.Ensure() == true and W3.inserts == 1 and W3.registry.sbm_globe_clouds, "only the missing entry is registered")
end

-- 3. Failure paths: the plain globe instead (and the reason kept).
for _, case in ipairs({
	{ { config = { OVERVIEW_GLOBE_SHADER = false } }, "disabled by configuration" },
	{ { pc = false }, "not the PC build" },
	{ { path = false }, "mod content path unavailable" },
	{ { no_mount = true }, "MountFolder unavailable" },
	{ { mount_error = "Shaders" }, "Shaders mount failed: denied" },
	{ { mount_error = "ShaderCache" }, "ShaderCache mount failed: denied" },
}) do
	local Gx = load_module(case[1])
	check(Gx.MOUNTED_EARLY ~= true and Gx.MOUNT_EARLY_WHY == case[2], "mount fails: " .. case[2])
	local okx, why = Gx.Ensure()
	check(okx == false and why:find(case[2], 1, true), "then no shader globe: " .. case[2])
end

-- 4. The globe's meshes, as the colony screen builds them, plus the cloud layer.
local parent = { attached = {} }
function parent:Attach(o) self.attached[#self.attached + 1] = o end
local list, extra = G.Build("surface", parent)
check(#list == 3 and #extra == 1 and parent.attached[3] == extra[1], "two planet sub-meshes, the cloud holder on the chain's end")
local holder = extra[1]
check(holder.entity == "InvisibleObject" and holder.scale == 101 and holder.ef & 31 == 0 and holder.gof & 32 == 0,
	"the holder: invisible, 101% (as the colony screen), never saved, no collision, selection or shadows")
check(#holder.attached == 1 and holder.attached[1] == list[3], "the clouds hang on the holder")
local m = list[1].Material
check(m.shader == "sbm_globe" and m.depth == true and list[1].map == "surface", "the planet: the mod's entry, depth-tested, on the map")
check(m.uniforms.BaseColorMap == "map10@id:mat1" and m.uniforms.HeightMap == "map14@id:mat1", "the entity's own textures")
check(list[3].Material.shader == "sbm_globe_clouds" and list[3].sbm_clouds == true and list[3].sbm_opacity == 0.0, "the clouds: unseen until the terraforming says")
for i, r in ipairs(list) do
	check(r.gof & 32 == 0, "shader mesh " .. i .. " is never saved (a 1235 autosave held 8 of them)")
end
local Gn = load_module({ no_clouds = true })
Gn.Ensure()
local pn = { attached = {} }
function pn:Attach(o) self.attached[#self.attached + 1] = o end
local ln, en = Gn.Build("surface", pn)
check(#ln == 2 and #en == 0, "no cloud entity: the planet alone")

-- 5. The globe's values in the game's PlanetCoords uniforms.
G.SetLight(list, { -1, 0, 0 }, { 409600, 2000000, -3600000 }, 3000000, 100)
local u = list[1].Material.uniforms
check(G.SUN_STRENGTH == 1.2 and G.RIM_STRENGTH == 0.0 and G.CLOUD_OPACITY == 0.35,
	"the look tuned against the Options film: sun 1.2 (1.4 was too strong), no rim on the planet (it turned the red limb pink), clouds at 35%")
check(math.abs(u.PlanetCoords0[1] + 1.2) < 1e-9 and u.PlanetCoords0[2] == 0 and u.PlanetCoords0[3] == 0 and u.PlanetCoords0[4] == 0.0,
	"PlanetCoords0: the light's direction, as long as the sun is strong; w on the planet: the rim's strength")
check(u.PlanetCoords1[1] == 4096 and u.PlanetCoords1[3] == -36000 and u.PlanetCoords1[4] == 30000, "PlanetCoords1: centre and radius in metres")
check(u.PlanetCoords1[4] > 1000, "a radius above 1000 m turns the mod's code on in the shader")
check(u.SbmSun == nil and u.SbmGlobe == nil and u.SbmLook == nil, "no uniforms the game's start-up list lacks")
check(list[1].updates == 1, "render data refreshed")
local t = G.Terraform()
check(math.abs(t.water - 735 * 40 / 1000 / 100) < 1e-9 and t.vegetation == 0.2 and t.temperature == 0.6 and t.atmosphere == 0.8,
	"the colony screen's terraforming values (PlanetScene.lua)")
G.SetTerraform(list, t)
check(t.water_progress == 0.4 and math.abs(t.water_full - 0.735) < 1e-9, "the water's progress and a fully watered Mars's sea level")
check(list[2].Material.uniforms.PlanetTemperature == 0.6 and list[3].Material.uniforms.PlanetWater == 0.4
	and math.abs(list[1].Material.uniforms.PlanetAtmosphere - 0.735) < 1e-9 and list[1].Material.uniforms.PlanetVegetation == 0.2,
	"applied to every mesh, terraforming the whole planet at once: progress in PlanetWater/PlanetVegetation, the full sea level in PlanetAtmosphere")
check(list[1].Material.uniforms.PlanetCoords0[4] == 0.0 and math.abs(list[3].Material.uniforms.PlanetCoords0[4] - 0.28) < 1e-9,
	"the planet's rim off, the clouds as thick as the atmosphere (80%) times the cloud opacity (35%)")
check(math.abs(list[3].Material.uniforms.PlanetCoords0[1] + 1.2) < 1e-9 and list[3].Material.uniforms.PlanetCoords1[4] == 30000,
	"terraforming keeps the light")
G.SetLight(list, { 0, 1, 0 }, { 0, 0, 0 }, 3000000, 100)
check(math.abs(list[3].Material.uniforms.PlanetCoords0[4] - 0.28) < 1e-9 and math.abs(list[3].Material.uniforms.PlanetCoords0[2] - 1.2) < 1e-9,
	"a light update keeps the clouds' opacity")
G.SUN_STRENGTH, G.RIM_STRENGTH, G.CLOUD_OPACITY = 2.0, 0.5, 1.0
G.SetLight(list, { 0, 0, -1 }, { 0, 0, 0 }, 3000000, 100)
G.SetTerraform(list, t)
check(list[1].Material.uniforms.PlanetCoords0[3] == -2.0 and list[1].Material.uniforms.PlanetCoords0[4] == 0.5
	and list[3].Material.uniforms.PlanetCoords0[4] == 0.8, "the strengths are read when the light and terraforming are set")
G.SUN_STRENGTH, G.RIM_STRENGTH, G.CLOUD_OPACITY = 1.2, 0.0, 0.35
-- Continuous: the raw values (GetTerraformParamPct divides integers in this engine).
local Gc, Wc = load_module()
Wc.globals.MaxTerraformingValue = 100000
Wc.globals.GetTerraformParam = function(k) return ({ Water = 40567, Vegetation = 20250, Temperature = 60001, Atmosphere = 79999 })[k] end
local tc = Gc.Terraform()
check(math.abs(tc.vegetation - 0.2025) < 1e-12 and math.abs(tc.water_progress - 0.40567) < 1e-12 and math.abs(tc.atmosphere - 0.79999) < 1e-12,
	"terraforming read continuously from the raw values, not in whole percent steps")

-- 6. The shipped shader: the game's PlanetObject.fx with guarded edits, no new uniforms.
local fx = read("GlobeShaders/PlanetObject.fx")
check(fx:find("#define SBM_GLOBE_ACTIVE (PlanetCoords1.w > 1000.0f)", 1, true), "the switch: a radius of kilometres")
check(not fx:find("DECL_UNIFORM(float4, Sbm", 1, true) and not fx:find("SbmSun", 1, true), "no new uniforms")
check(fx:find("if (SBM_GLOBE_ACTIVE)\n\t\tsbm_sun.DirWorld.xyz = normalize(PlanetCoords0.xyz);", 1, true), "the light from PlanetCoords0 on the globe only")
check(fx:find("if (!SBM_GLOBE_ACTIVE)\n\t\tmaterial_data.base_color.xyz = LightModelDesatBaseColor", 1, true), "the colony screen keeps the desaturation")
-- The globe lights itself, like the film (the scene's sun, sky light and ambient overexposed it).
check(fx:find("\tComputeEnvLight(fragmentData.diffuse, fragmentData.specular, material_data, shading.NoV, shading.R);", 1, true),
	"the game's ambient light, untouched for the colony screen")
check(fx:find("const float3 skyV = ComputePlanetV(float3(0.0f, 0.0f, 300.0f), fragmentData.view);", 1, true)
	and fx:find("fragmentData.color += PlanetSurfaceSunlight(skyV, material_data.normal);", 1, true), "the game's glow on the colony screen")
check(fx:find("fragmentData.color = SbmGlobeLight(material_data.diffuse_color, material_data.normal, material_data.geometry_normal,", 1, true)
	and not fx:find("SbmPlanetSurfaceSunlight", 1, true), "the globe: its own light replaces the scene's (no sky glow)")
check(fx:find("const float gain = length(light_travel);", 1, true) and fx:find("smoothstep(-0.12f, 0.30f, ng)", 1, true),
	"the sun's strength is the light vector's length; a soft terminator on the sphere's normal")
check(fx:find("SBM_GLOBE_ACTIVE\n\t\t? lerp(float3(0.06f, 0.30f, 0.36f), float3(0.01f, 0.13f, 0.22f)", 1, true)
	and fx:find(": lerp(float3(0.1f, 0.1f, 0.5f), float3(0, 0, 0.4f)", 1, true), "the film's teal seas on the globe, the game's water elsewhere")
check(fx:find("SBM_GLOBE_ACTIVE ? float3(0.17f, 0.26f, 0.06f) : float3(0.20f, 0.20f, 0.0f)", 1, true)
	and fx:find("SBM_GLOBE_ACTIVE ? float3(0.06f, 0.14f, 0.04f) : float3(0.0f, 0.04f, 0.0f)", 1, true), "the film's vegetation on the globe only")
check(fx:find("#if !defined(TERRAFORM)\n\t\t// The cloud shell carries the halo", 1, true) and fx:find("#define SBM_HALO 0.4f", 1, true),
	"the blue halo on the cloud shell, not on the planet")
check(fx:find("#define SBM_GLOBE_ALPHA (SBM_GLOBE_ACTIVE ? PlanetCoords0.w : 1.0f)", 1, true)
	and fx:find("#define SBM_RIM_STRENGTH PlanetCoords0.w\n#define SBM_GLOBE_ALPHA 1.0f", 1, true)
	and fx:find("FRAG_OUT(main) = float4(fragmentData.color, sbm_alpha);", 1, true),
	"alpha: the clouds' opacity on the globe's clouds; the planet's w is the rim (its alpha stays the texture's)")
check(fx:find("distance = min(distance, SBM_GLOBE_ACTIVE ? 10000.0f : new_distance);", 1, true), "landing-spot marks only on the colony screen")
-- Terraforming over the whole planet at once (the map is a sample of it), deserts left on the heights.
check(fx:find("#define SBM_WATER_LEVEL (SBM_GLOBE_ACTIVE ? PlanetAtmosphere : PlanetWater)", 1, true)
	and fx:find("float water_param = 1.0f - pow(1.0 - SBM_WATER_LEVEL, 3);", 1, true), "the globe's seas at a fully watered Mars's level")
check(fx:find("#define SBM_GLOBE_SATURATION 0.8f", 1, true)
	and fx:find("#if defined(TERRAFORM)\n\t\tfragmentData.color = lerp(dot(fragmentData.color, float3(0.2126f, 0.7152f, 0.0722f)).xxx, fragmentData.color, SBM_GLOBE_SATURATION);", 1, true),
	"the planet's colours softened to 80% (t9's were too strong)")
check(fx:find("if (SBM_GLOBE_ACTIVE)\n\t\twater_factor *= saturate(PlanetWater);", 1, true), "the seas fade in everywhere with the water's progress")
check(not fx:find("pow(1.0 - PlanetWater, 3)", 1, true), "the sea's extent is a fully watered Mars's, not the raw progress")
-- Life with height (Olympus Mons: "is it realistic that this island will stay a desert").
check(not fx:find("SBM_PLANT_REACH", 1, true) and not fx:find("SBM_VEGETATION_EXTENT", 1, true), "no fixed plant line (1245-1247)")
check(fx:find("const float sbm_alt = saturate((effective_height_for_water - water_height) / max(1.0f - water_height, 1e-3f));", 1, true),
	"heights measured from the terraformed sea (0) to the highest ground (1)")
check(fx:find("#define SBM_PLANTS_FULL 0.12f", 1, true) and fx:find("#define SBM_PLANTS_END 0.50f", 1, true)
	and fx:find("vegetation = (1.0f - smoothstep(SBM_PLANTS_FULL, SBM_PLANTS_END, sbm_alt)) * saturate(PlanetVegetation);", 1, true),
	"plants lush near the sea, thinning out with height, faded in with the progress")
check(fx:find("sbm_plants = lerp(sbm_plants, SBM_TUNDRA_COLOR, smoothstep(SBM_TUNDRA_FROM, SBM_TUNDRA_TO, sbm_alt));", 1, true)
	and fx:find("#define SBM_TUNDRA_COLOR float3(0.16f, 0.13f, 0.06f)", 1, true), "tundra's olive-brown higher up")
check(fx:find("const float sbm_snowline = lerp(SBM_SNOW_COLD, SBM_SNOW_WARM, saturate(PlanetTemperature));", 1, true)
	and fx:find("smoothstep(sbm_snowline, sbm_snowline + 0.08f, sbm_alt) * saturate(PlanetWater)", 1, true)
	and fx:find("#define SBM_SNOW_COLD 0.55f", 1, true) and fx:find("#define SBM_SNOW_WARM 0.72f", 1, true),
	"snow on the summits as the water comes; the snowline climbs as the planet warms")
check(fx:find("float vegetation_param = lerp(low, high, PlanetVegetation);", 1, true), "the colony screen's plants: the game's own")
check(not fx:find("SceneLights[0].DirWorld", 1, true), "the direction always comes from sbm_sun (the scene's, or the globe's)")
check(fx:find("#if defined(TERRAFORM)", 1, true), "the terraforming code is kept")
check(read("tests/tools/make_sbm_planet.py"):find("--from-pack", 1, true), "generated from the game's pack")
check(not io.open("GlobeShaders/SbmPlanet.fx", "rb"), "the mod's own-named shader (it asserts) is gone")

-- 7. The cache entries: zero-byte files named after the game's six programs.
check(#G.CACHE_ENTRIES == 6, "six entries")
for _, name in ipairs(G.CACHE_ENTRIES) do
	local f = io.open("GlobeShaderCache/" .. name, "rb")
	check(f, "shipped: " .. name)
	if f then check(#f:read("*a") == 0, "zero bytes: " .. name); f:close() end
end

-- 8. Shipping: deployed, packed, loaded.
local deploy = read("_ralph/tools/deploy.py")
check(deploy:find('"GlobeShaders"', 1, true) and deploy:find('"GlobeShaderCache"', 1, true), "the deploy ships both folders")
local metadata = read("metadata.lua")
local patterns = {}
for pattern in metadata:match("'ignore_files', (%b{})"):gmatch('"([^"]+)"') do patterns[#patterns + 1] = pattern end
local function wildcard(file, pattern)
	local lua_pattern = "^" .. pattern:gsub("[%.%-%+%?%(%)%[%]%^%$%%]", "%%%0"):gsub("%*", ".*") .. "$"
	return file:find(lua_pattern) ~= nil
end
check(#patterns > 0 and wildcard("tests/x.lua", "tests/*") and not wildcard("Code/a.lua", "tests/*"), "ignore_files read, wildcard rule")
-- The upload packs every file no ignore_files wildcard matches (GedModEditor.lua CreatePackageForUpload;
-- DbgPackMod on 1237: 108 files, all identical).
for _, file in ipairs({ "GlobeShaders/PlanetObject.fx", "GlobeShaderCache/" .. G.CACHE_ENTRIES[1], "Shaders/DarknessReveal.fx",
	"ShaderCache/123", "Code/sbm_globe_shader.lua" }) do
	for _, pattern in ipairs(patterns) do check(not wildcard(file, pattern), file .. " is packed (not matched by " .. pattern .. ")") end
end
check(metadata:find('"Code/sbm_globe_shader.lua"', 1, true) and read("items.lua"):find('"Code/sbm_globe_shader.lua"', 1, true), "loaded with the mod")
local config = read("Code/sbm_config.lua")
check(config:find("config.OverviewGlobeShader = true", 1, true) and config:find("C.OVERVIEW_GLOBE_SHADER = as_bool(config.OverviewGlobeShader)", 1, true),
	"config key, on by default")
local src = read("Code/sbm_globe_shader.lua")
check(src:find('local MOD_PATH = rawget(_G, "CurrentModPath")', 1, true), "the mod's folder is captured while its code loads")
check(src:find("GlobeShader.MOUNTED_EARLY, GlobeShader.MOUNT_EARLY_WHY = GlobeShader.MountEarly()", 1, true), "mounted at load")
check(not src:find('shaderid = "Sbm', 1, true), "never a shader file of the mod's own name")


-- Build-specific sources (sbm_game_build GlobeSource). Steam 1.2 and nda_server: the globe's copy of
-- 1.2's PlanetObject.fx and its cache misses ride in the darkness payload (ShadersNda/,
-- ShaderCacheNda/), which sbm_underground_darkness mounted while it loaded; the 1.1.1 GlobeShaders/
-- copy is never mounted there (1.2's planet shader is a different, bindless file).
local function build(source, why) return { GlobeSource = function() return source, why end } end
local G12, W12 = load_module({ build = build("payload"),
	state = { underground_darkness_mounted = true, underground_darkness_programs_from_mount = true } })
check(G12.MOUNTED_EARLY == true and #W12.mounts == 0, "1.2: ready from the mounted payload, nothing of its own mounted")
check(G12.Ensure() == true and W12.registry.sbm_globe and W12.registry.sbm_globe.shaderid == "PlanetObject.fx",
	"1.2: the globe's shaders register on the payload's PlanetObject.fx")
local Gn, Wn = load_module({ build = build("payload"),
	state = { underground_darkness_mounted = false, underground_darkness_mount_reason = "shader route disabled by configuration" } })
check(Gn.MOUNTED_EARLY == false and #Wn.mounts == 0 and Gn.MOUNT_EARLY_WHY:find("shader payload not mounted", 1, true)
	and Gn.MOUNT_EARLY_WHY:find("disabled by configuration", 1, true), "1.2 without the payload: the plain globe, with the reason")
local ok_n, why_n = Gn.Ensure()
check(ok_n == false and why_n:find("not mounted at mod load", 1, true), "1.2 without the payload: no shader registration")
local Gl = load_module({ build = build("payload"),
	state = { underground_darkness_mounted = true, underground_darkness_programs_from_mount = false } })
check(Gl.MOUNTED_EARLY == false and Gl.MOUNT_EARLY_WHY:find("restart", 1, true), "1.2 payload mounted after a map: restart needed")
local Gu, Wu = load_module({ build = build(false, "no globe shader for game build 420000/36000") })
check(Gu.MOUNTED_EARLY == false and #Wu.mounts == 0 and Gu.MOUNT_EARLY_WHY:find("no globe shader", 1, true),
	"an unvalidated build mounts no 1.1.1 globe file")
local Go, Wo = load_module({ build = build("own") })
check(Go.MOUNTED_EARLY == true and #Wo.mounts == 2 and Wo.mounts[1].folder:find("GlobeShaders/", 1, true), "1.1.1: its own overlays")
check(#G12.CACHE_ENTRIES_NDA == 6 and #G12.CACHE_ENTRIES == 6, "six programs per build")

print("globe shader: " .. checks .. " checks passed")
