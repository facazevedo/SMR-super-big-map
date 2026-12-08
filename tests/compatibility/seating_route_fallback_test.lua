-- Rock seating without the mesh loader. A build that exposes ResourceManager.LoadToolResource seats
-- every rock against its CPU mesh ("mesh"). A platform without it (a console build may lack it)
-- seats rocks by RockGrounding's bounding boxes and engine collision rays ("bbox"), skips the
-- mesh-only steps and keeps decorations uniform. The route is chosen once per map.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

-- 1. Route selection (production sbm_decoration_geometry.lua).
local globals = {}
SuperBigMap = { Engine = { Global = function(name) return globals[name] end }, Config = {} }
dofile("Code/sbm_decoration_geometry.lua")
local G = SuperBigMap.DecorationGeometry
local loader = { GetResourceID = function(path) return path end, LoadToolResource = function() end }
globals.ResourceManager = loader
globals.GetRenderMeshProperties = function() end
check(G.SeatingRoute() == "mesh" and G.MeshSeating(), "the mesh loader selects mesh seating")
SuperBigMap.Config.ROCK_SEATING_MESHES = false
check(G.SeatingRoute() == "bbox" and not G.MeshSeating(), "the config can force the bounding-box route on PC")
SuperBigMap.Config.ROCK_SEATING_MESHES = nil
globals.ResourceManager = { GetResourceID = loader.GetResourceID } -- filtered: no LoadToolResource
globals.g_ConsoleFENV = false
check(G.ToolResources() == nil and G.SeatingRoute() == "bbox", "no mesh loader: bounding-box route")
SuperBigMap.Config.ROCK_SEATING_BOUNDING_BOX_FALLBACK = false
check(G.SeatingRoute() == nil, "fallback disabled: no route, the expansion is refused")
local refused = {}
check(G.ChooseSeatingRoute(refused) == nil and refused.SuperBigMapSeatingRoute == false, "a refused route is recorded")
SuperBigMap.Config.ROCK_SEATING_BOUNDING_BOX_FALLBACK = nil
local map = {}
check(G.ChooseSeatingRoute(map) == "bbox" and G.BoundingBoxSeating(map), "the map records its route")
globals.ResourceManager = loader
check(G.ChooseSeatingRoute(map) == "bbox", "a started map keeps its route when the loader appears later")
local other = {}
check(G.ChooseSeatingRoute(other) == "mesh" and not G.BoundingBoxSeating(other), "a new map chooses again")
check(not G.BoundingBoxSeating({}) and not G.BoundingBoxSeating(nil), "unrecorded maps are mesh maps")

-- 2. Seating on a bounding-box map: no mesh evidence, no validator, a readable report.
local released = 0
local validator_calls = 0
local validator = setmetatable({}, { __index = function() validator_calls = validator_calls + 1; return function()
	error("mesh validation must not run on a bounding-box map") end end })
SuperBigMap = {
	Engine = { Global = function(name) return globals[name] end,
		MapDataEnvironment = function(data) return data.Environment end },
	Config = {},
	DecorationValidation = validator,
	TerrainCopy = {
		VerifyNativeHeightReference = function() error("the mesh path must not run") end,
		ReleaseNativeHeightReference = function() released = released + 1 end,
	},
}
globals.GetPreciseTicks = function() return 0 end
dofile("Code/sbm_decoration_seating.lua")
local S = SuperBigMap.DecorationSeating
local surface = { mapdata = { Environment = "Surface" }, SuperBigMapSeatingRoute = "bbox",
	SuperBigMapRockGroundingStats = { lowered = 12, failures = 0 } }
local report = S.Run(surface, {})
check(report.route == "bbox" and report.layer == "Surface" and report.grounded == 12, "surface bounding-box report")
check(report.rejected == 0 and not report.error and surface.SuperBigMapDecorationSeating == report, "surface report published")
check(released == 1 and validator_calls == 0, "the native height reference is released and no validator runs")
check(not S.MeshRoute(surface) and S.MeshRoute({}), "MeshRoute reads the map's route")
local underground = { mapdata = { Environment = "Underground" }, SuperBigMapSeatingRoute = "bbox" }
report = S.RunUnderground(underground)
check(report.route == "bbox" and report.layer == "Underground" and underground.SuperBigMapUndergroundDecorationSeating == report,
	"underground bounding-box report")
check(validator_calls == 0, "underground mesh seating skipped")
-- A mesh map still takes the exact path (here: the stubbed reference check fails loudly).
check(not pcall(S.Run, { mapdata = { Environment = "Surface" } }, {}), "a mesh map still runs the mesh seating")

-- 3. RockGrounding keeps the whole job on a bounding-box map.
local function grounding_map(route)
	return { SuperBigMapSeatingRoute = route, SuperBigMapDirectSourceTerrainStretched = true,
		SuperBigMapSourceWidthTiles = 4096, SuperBigMapSourceHeightTiles = 4096,
		SuperBigMapDesiredWidthTiles = 8192, SuperBigMapZScaleMul = 2, SuperBigMapZScaleDiv = 1,
		mapdata = { Environment = "Surface" }, GetMapSize = function() return 819200, 819200 end }
end
globals.const = { HeightTileSize = 100 }
SuperBigMap = {
	Engine = { Global = function(name) return globals[name] end,
		MapDataEnvironment = function(data) return data.Environment end },
	Config = {}, ObjectClone = {},
	DecorationSeating = { Run = function() end },
	DecorationValidation = { WithCorrectionEvidence = function() end, SurfaceSupportSummary = function() end },
}
dofile("Code/sbm_rock_grounding.lua")
local source = { GetMapSize = function() return 409600, 409600 end }
local mesh_map = grounding_map(nil)
check(SuperBigMap.RockGrounding.BeginCapture(mesh_map, source) == false
	and mesh_map.SuperBigMapRockGroundingStats.strict_final_handoff == true, "a mesh map hands seating to the exact pass")
local bbox_map = grounding_map("bbox")
check(SuperBigMap.RockGrounding.BeginCapture(bbox_map, source) == true
	and bbox_map.SuperBigMapRockGroundingStats.strict_final_handoff == false, "a bounding-box map keeps the grounding pass")

-- 4. The decor density top-up needs mesh plans: skipped on a bounding-box map.
SuperBigMap = {
	Engine = { Global = function(name) return globals[name] end, SafeCall = pcall,
		MapDataEnvironment = function(data) return data.Environment end },
	Config = { STRETCH_DECOR_ENGINE_PASS = true }, ObjectClone = {},
}
dofile("Code/sbm_decor_topup.lua")
local topup_map = { mapdata = { Environment = "Surface" }, SuperBigMapSeatingRoute = "bbox",
	MapForEach = function() error("the top-up must not scan a bounding-box map") end }
local ok, stats = SuperBigMap.DecorTopUp.Run(topup_map)
check(ok == true and stats.reason == "no mesh data" and stats.placed == 0, "top-up skipped without mesh data")
check(topup_map.SuperBigMapDecorEnginePassReport == stats, "the skip is recorded on the map")

-- 5. Generation wiring (production source).
local generation = read("Code/sbm_map_generation.lua")
check(generation:find("seating_route = geometry.ChooseSeatingRoute(map)", 1, true)
	and generation:find("if not seating_route then", 1, true), "the surface gate refuses only when no route exists")
check(not generation:find("and not geometry.CanReadSupportMeshes() then", 1, true), "the old mesh-only gate is gone")
check(generation:find("and not geometry.ChooseSeatingRoute(map) then", 1, true), "the underground chooses its route too")
check(generation:find('or geometry.ChooseSeatingRoute(destination) ~= "bbox"', 1, true),
	"composition capture is skipped on a bounding-box map")
check(generation:find('map.SuperBigMapSeatingRoute == "bbox" and { unresolved = 0, route = "bbox" }', 1, true),
	"the final mesh census is skipped on a bounding-box map")
local config = read("Code/sbm_config.lua")
check(config:find("config.RockSeatingMeshes = true", 1, true)
	and config:find("config.RockSeatingBoundingBoxFallback = true", 1, true), "both seating switches default on")
print("seating route fallback: " .. checks .. " checks passed")
