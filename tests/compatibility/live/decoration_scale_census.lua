-- Run in the mod-creator game after an unequal-axis expanded surface reaches T1.
-- This reads final runtime objects and the placement report without moving the camera or props.
local function check(condition, message)
	if not condition then error(message) end
end
local map = MainMap
local mod = table.find_value(ModsLoaded, "id", "SuperBigMap").env.SuperBigMap
check(map and map.SuperBigMapSurfacePostPipelineRevalidationComplete, "surface did not reach T1")
local stretch = map.SuperBigMapDecorationAxisStretch
check(stretch, "requires unequal map axes")
local report = map.SuperBigMapDecorEnginePassReport
check(report.topup_scale_factor == math.max(stretch.x, stretch.y, stretch.z), "wrong top-up factor")
check(map.SuperBigMapDecorationSeating.support.unresolved == 0, "unresolved support")

local edits = map.SBMAxisScaleEdits
local result = {native = {}, topup = {}, native_count = 0, topup_count = 0,
	axes = {stretch.x, stretch.y, stretch.z}, topup_factor = report.topup_scale_factor}
for obj, recipe in pairs(edits) do
	if IsValid(obj) then
		check(obj:GetEntity() == recipe.variant and GetRenderingMeshLods(obj):get(), "incomplete native stretch")
		check(not obj.SuperBigMapDecorEnginePass, "top-up received an independent mesh")
		result.native[recipe.source] = (result.native[recipe.source] or 0) + 1
		result.native_count = result.native_count + 1
	end
end
map:MapForEach("map", "CObject", function(obj)
	if obj.SuperBigMapDecorEnginePass and mod.ObjectClone.ObjectScalesWithTerrain(obj) then
		check(not edits[obj] and not obj:GetEntity():match("^SBMAxisScale_"), "scaled entity leaked into top-ups")
		local entity = obj:GetEntity()
		result.topup[entity] = (result.topup[entity] or 0) + 1
		result.topup_count = result.topup_count + 1
	end
end)
check(result.native_count > 0 and result.topup_count > 0, "test needs native and top-up props")
for _, move in ipairs(map.SuperBigMapDecorationSeating.records) do
	check(move.topup, "native decoration was repositioned by the seating pass")
end
result.native_uniform = stretch.uniform
result.native_uniform_entities = table.keys(stretch.unsupported)
table.sort(result.native_uniform_entities)
SBMDecorationScaleCensus = result
