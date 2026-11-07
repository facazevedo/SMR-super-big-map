-- The overview globe's own shader (owner 2026-11-06, "Own planet shader"): GlobeShaders/SbmPlanet.fx,
-- the game's PlanetObject.fx with a sun uniform, mounted from the mod's folder through FuncResolver
-- (MountFolder is blacklisted for mods), registered once per process as a depth-tested procedural
-- mesh shader, and the PlanetMars sub-meshes built on it as the colony screen builds its globe, with
-- the PlanetClouds cloud layer (blended, faded with the atmosphere) and the landing-spot coordinates.
-- Each engine step was verified live in MarsDebug; this pins the calls, the failure paths and the
-- shipped shader's edits.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local function load_module(opts)
	opts = opts or {}
	local world = { mounts = {}, registered = {}, uniforms = {}, attached = {}, made = 0, inserts = 0 }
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
			world.placed = (world.placed or 0) + 1
			return o
		end,
		IsValidEntity = function(e) return e == "PlanetMars" or (e == "PlanetClouds" and not opts.no_clouds) end,
		MarsScreenLandingSpots = opts.spots,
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
						return opts.mount_error
					end
				elseif name == "MountsByLabel" then
					return function(label)
						local n = 0
						for _, mm in ipairs(world.mounts) do if mm.flags:find(label, 1, true) then n = n + 1 end end
						return n
					end
				end
			end
		end,
		ProcMaterial = { new = function(_, _, shader, depth) world.made = world.made + 1; local m = material(); m.shader, m.depth = shader, depth; return m end },
		ProcRenderable = { new = function(_, props, map)
			local r = { Material = props.Material, Mesh = props.Mesh, map = map, updates = 0 }
			function r:UpdateRenderData() self.updates = self.updates + 1 end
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
	local SuperBigMap = { Config = opts.config or {}, Engine = { Global = function(name) return globals[name] end } }
	local env = setmetatable({ SuperBigMap = SuperBigMap, CurrentModPath = opts.path == nil and "AppData/Mods/super-big-map/" or opts.path or nil },
		{ __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_globe_shader.lua", "t", env))()
	return SuperBigMap.GlobeShader, world
end

-- 1. Mount and register once.
local G, W = load_module()
local ok = G.Ensure()
check(ok == true, "ready")
check(#W.mounts == 1 and W.mounts[1].path == "Shaders" and W.mounts[1].folder == "AppData/Mods/super-big-map/GlobeShaders/",
	"the mod's GlobeShaders folder over Shaders")
check(W.mounts[1].flags == "priority:high,seethrough,label:SuperBigMapGlobeShaders", "seethrough, its own label")
local e = W.registry.sbm_globe
check(e and e.shaderid == "SbmPlanet.fx" and e.defines[1] == "TERRAFORM", "the shipped shader, terraforming variant")
check(e.depth_test == "runtime" and e.pass_type == 3 and e.cull_mode == 2 and e.blend_mode == 0,
	"depth-tested (the game's planet entries draw with 'always', over the map), forward, opaque")
local c = W.registry.sbm_globe_clouds
check(c and c.shaderid == "SbmPlanet.fx" and #c.defines == 0 and c.blend_mode == 5 and c.depth_test == "runtime",
	"the cloud layer: the same shader, no TERRAFORM, blended (as the game's planet_clouds)")
check(G.Ensure() == true and W.inserts == 1 and #W.mounts == 1, "once: a second registration would assert")
do
	-- A reload of the mod (or a second load in one process): already registered, nothing again.
	local G2, W2 = load_module()
	W2.registry.sbm_globe = { name = "sbm_globe" }
	W2.registry.sbm_globe_clouds = { name = "sbm_globe_clouds" }
	check(G2.Ensure() == true and W2.inserts == 0 and #W2.mounts == 0, "already registered in this process: nothing to do")
	-- A process that ran 1233 (planet only): only the cloud entry is added.
	local G3, W3 = load_module()
	W3.registry.sbm_globe = { name = "sbm_globe" }
	check(G3.Ensure() == true and W3.inserts == 1 and W3.registry.sbm_globe.name == "sbm_globe" and W3.registry.sbm_globe_clouds,
		"only the missing entry is registered")
end

-- 2. Failure paths: no globe shader, the plain globe instead (and the reason kept).
for _, case in ipairs({
	{ { config = { OVERVIEW_GLOBE_SHADER = false } }, "disabled by configuration" },
	{ { pc = false }, "not the PC build" },
	{ { path = false }, "mod content path unavailable" },
	{ { no_mount = true }, "MountFolder unavailable" },
	{ { mount_error = "denied" }, "shader mount failed: denied" },
}) do
	local Gx = load_module(case[1])
	local okx, why = Gx.Ensure()
	check(okx == false and why == case[2], "fails: " .. case[2])
	check(Gx.Status().ready == false and Gx.Status().why == case[2], "status keeps why: " .. case[2])
end

-- 3. The globe's meshes, as the colony screen builds them.
local parent = { attached = {} }
function parent:Attach(o) self.attached[#self.attached + 1] = o end
local list, extra = G.Build("surface", parent)
check(#list == 3, "two planet sub-meshes and the cloud layer")
check(#extra == 1 and parent.attached[3] == extra[1], "the cloud holder hangs on the chain's end")
local holder = extra[1]
check(holder.entity == "InvisibleObject" and holder.scale == 101 and holder.ef & 31 == 0 and holder.gof & 32 == 0,
	"the holder: invisible, 101% (as the colony screen), never saved, no collision, selection or shadows")
check(#holder.attached == 1 and holder.attached[1] == list[3], "the clouds hang on the holder")
check(list[3].Material.shader == "sbm_globe_clouds" and list[3].sbm_clouds == true and list[3].sbm_opacity == 0.0,
	"the clouds: blended shader, unseen until the terraforming says")
check(list[1].sbm_clouds == false and list[1].sbm_opacity == 1.0, "the planet: opaque")
check(list[3].Material.uniforms.BaseColorMap == "map10@id:cloudmat", "the clouds' own texture")
local Gn = load_module({ no_clouds = true })
Gn.Ensure()
local pn = { attached = {} }
function pn:Attach(o) self.attached[#self.attached + 1] = o end
local ln, en = Gn.Build("surface", pn)
check(#ln == 2 and #en == 0, "no cloud entity: the planet alone")
local m = list[1].Material
check(m.shader == "sbm_globe" and m.depth == true and list[1].map == "surface", "the mod's shader, depth-tested, on the map")
check(m.uniforms.BaseColorMap == "map10@id:mat1" and m.uniforms.NormalMap == "map11@id:mat1" and m.uniforms.RMMap == "map12@id:mat1"
	and m.uniforms.SIMap == "map13@id:mat1" and m.uniforms.HeightMap == "map14@id:mat1", "the entity's own textures")
check(list[2].Material.uniforms.BaseColorMap == "map10@id:mat2", "each sub-mesh its material")

-- 4. Light and terraforming.
G.SetLight(list, { -1, 0, 0 }, { 409600, 2000000, -3600000 }, 3000000, 100)
local u = list[1].Material.uniforms
check(u.SbmSun[1] == -1 and u.SbmSun[4] == 1.0, "the sun's direction")
check(u.SbmGlobe[1] == 4096 and u.SbmGlobe[3] == -36000 and u.SbmGlobe[4] == 30000, "centre and radius in metres")
check(u.SbmLook[1] == G.GLOW and u.SbmLook[2] == G.AMBIENT and G.GLOW == 0.5 and G.AMBIENT == 0.25, "the tuned look (half glow, quarter ambient)")
check(list[1].updates == 1 and list[2].updates == 1, "render data refreshed")
local t = G.Terraform()
check(math.abs(t.water - 735 * 40 / 1000 / 100) < 1e-9 and t.vegetation == 0.2 and t.temperature == 0.6 and t.atmosphere == 0.8,
	"the colony screen's terraforming values (PlanetScene.lua)")
G.SetTerraform(list, t)
check(list[2].Material.uniforms.PlanetTemperature == 0.6, "applied to every mesh")
check(list[1].Material.uniforms.SbmLook[3] == 1.0 and list[3].Material.uniforms.SbmLook[3] == 0.8,
	"the planet opaque, the clouds as thick as the atmosphere (80%)")
G.SetLight(list, { -1, 0, 0 }, { 0, 0, 0 }, 100, 100)
check(list[3].Material.uniforms.SbmLook[3] == 0.8, "a light update keeps the clouds' opacity")
-- The landing spots the colony screen marks (PlanetScene.lua: add_hr_info_onplace), up to four.
local c0, c1 = G.LandingCoords({
	{ add_hr_info_onplace = true, longitude = -120, latitude = 45 },
	{ add_hr_info_onplace = false, longitude = 10, latitude = 10 },
	{ add_hr_info_onplace = true, longitude = 30, latitude = -20 },
})
local k = 3.14159 / 180.0
check(math.abs(c0[1] - -120 * k) < 1e-9 and math.abs(c0[2] - (45 + 90) * k) < 1e-9, "our colony: longitude, latitude + 90 deg")
check(math.abs(c0[3] - 30 * k) < 1e-9 and math.abs(c0[4] - 70 * k) < 1e-9 and c1[1] == 0.0, "a rival colony; unmarked spots skipped")
local Gs, Ws = load_module({ spots = { { add_hr_info_onplace = true, longitude = -120, latitude = 45 } } })
Gs.Ensure()
local ps = { attached = {} }
function ps:Attach(o) self.attached[#self.attached + 1] = o end
local ls = Gs.Build("surface", ps)
Gs.SetTerraform(ls, Gs.Terraform())
check(math.abs(ls[1].Material.uniforms.PlanetCoords0[1] - -120 * k) < 1e-9, "the game's landing spots reach the shader")

-- 5. The shipped shader: the game's PlanetObject.fx with exactly these edits.
local fx = read("GlobeShaders/SbmPlanet.fx")
check(fx:find("DECL_UNIFORM(float4, SbmSun) \\", 1, true) and fx:find("DECL_UNIFORM(float4, SbmGlobe) \\", 1, true)
	and fx:find("DECL_UNIFORM(float4, SbmLook) \\", 1, true), "three uniforms declared (continuation backslashes intact)")
check(fx:find("sbm_sun.DirWorld.xyz = normalize(SbmSun.xyz);", 1, true), "the sun comes from SbmSun")
check(not fx:find("SceneLights[0].DirWorld", 1, true), "never the scene light's direction")
check(fx:find("broadcast3(SceneLights[0].Intensity * SbmSun.w)", 1, true), "the scene key light's strength")
check(not fx:find("= LightModelDesatBaseColor(", 1, true), "no lightmodel desaturation (it turned the globe pale pink)")
check(fx:find("SbmComputePlanetV(SbmGlobe.xyz, SbmGlobe.w, fragmentData.view)", 1, true)
	and not fx:find("ComputePlanetV(float3(0.0f, 0.0f, 300.0f)", 1, true), "the glow follows the globe, not the colony screen's planet")
check(fx:find("fragmentData.diffuse += sbm_env_diffuse * SbmLook.y;", 1, true), "ambient scaled")
check(fx:find("#if defined(TERRAFORM)", 1, true), "the terraforming code is kept")
check(fx:find("FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w * SbmLook.z);", 1, true),
	"the output alpha carries the clouds' opacity")
local gen = read("tests/tools/make_sbm_planet.py")
check(gen:find("--from-pack", 1, true) and gen:find("assert n == count", 1, true), "generated from the game's pack, every edit asserted")

-- 6. Shipping and wiring.
check(read("_ralph/tools/deploy.py"):find('"GlobeShaders"', 1, true), "the deploy ships GlobeShaders")
local metadata = read("metadata.lua")
check(metadata:find('"Code/sbm_globe_shader.lua"', 1, true) and read("items.lua"):find('"Code/sbm_globe_shader.lua"', 1, true), "loaded with the mod")
local config = read("Code/sbm_config.lua")
check(config:find("config.OverviewGlobeShader = true", 1, true) and config:find("C.OVERVIEW_GLOBE_SHADER = as_bool(config.OverviewGlobeShader)", 1, true),
	"config key, on by default")
local src = read("Code/sbm_globe_shader.lua")
check(src:find('local MOD_PATH = rawget(_G, "CurrentModPath")', 1, true), "the mod's folder is captured while its code loads")

-- 7. The upload package carries the shader: the game packs every mod file that no ignore_files
-- wildcard matches (GedModEditor.lua CreatePackageForUpload). Verified 2026-11-07 with DbgPackMod on
-- the deployed 1237: 108 files packed, all identical, GlobeShaders/SbmPlanet.fx included.
local patterns = {}
for pattern in metadata:match("'ignore_files', (%b{})"):gmatch('"([^"]+)"') do patterns[#patterns + 1] = pattern end
check(#patterns > 0, "ignore_files read")
local function wildcard(file, pattern)
	local lua_pattern = "^" .. pattern:gsub("[%.%-%+%?%(%)%[%]%^%$%%]", "%%%0"):gsub("%*", ".*") .. "$"
	return file:find(lua_pattern) ~= nil
end
check(wildcard("tests/x.lua", "tests/*") and wildcard("a/.git/b", "*.git/*") and not wildcard("Code/a.lua", "tests/*"), "the wildcard rule")
for _, file in ipairs({ "GlobeShaders/SbmPlanet.fx", "Shaders/DarknessReveal.fx", "ShaderCache/123", "Code/sbm_globe_shader.lua" }) do
	for _, pattern in ipairs(patterns) do
		check(not wildcard(file, pattern), file .. " is packed (not matched by " .. pattern .. ")")
	end
end

print("globe shader: " .. checks .. " checks passed")
