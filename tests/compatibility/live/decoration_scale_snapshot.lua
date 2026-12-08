-- Run on the same paused expanded map before saving and after a fresh-process load.
-- Compare the two SBMDecorationScaleSnapshot results. Generated mesh IDs change
-- across processes, so fingerprint their actual render bounds and native collision.
local map = MainMap
local mod = table.find_value(ModsLoaded, "id", "SuperBigMap").env.SuperBigMap
if type(g_SessionOptions.SuperBigMapIndependentDecorations) ~= "boolean" then error("new colony lost its scaling option") end
local edits = map.SBMAxisScaleEdits or {}
local independent, uniform = {}, {}
local checked_sources = {}
local function check_render_layout(lods, source)
	if checked_sources[source] then return end
	for lod = 1, lods:size("lods") do
		for part = 1, lods:size("lods", lod, "meshes") do
			local mesh = lods:get("lods", lod, "meshes", part, "mesh")
			local formats = {}
			for _, attr in ipairs(mesh:AsAnyRef():get("geom", "vertexLayout", "attributes")) do
				formats[attr.name] = attr.format
			end
			if formats.pos_xy ~= const.fmt_sint16_c2 or formats.pos_z ~= const.fmt_sint16_c1 then
				error("rock material received unpacked vertex positions for " .. source)
			end
		end
	end
	checked_sources[source] = true
end
local function row(obj, entity)
	local bounds = obj:GetSurfacesBBox(EntitySurfaces.Collision)
	return table.concat({obj.class, entity, tostring(obj:GetPos()), tostring(obj:GetAxis()),
		obj:GetAngle(), obj:GetScale(), tostring(bounds)}, "|")
end
map:MapForEach("map", "CObject", function(obj)
	local recipe = edits[obj]
	if recipe then
		local lods = GetRenderingMeshLods(obj)
		if obj:GetEntity() ~= recipe.variant or not lods or not lods:get() then
			error("missing render or collision variant for " .. recipe.source)
		end
		check_render_layout(lods, recipe.source)
		local mesh = lods:get("lods", 1, "meshes", 1, "mesh")
		local box = GetRenderMeshProperties(mesh:GetID()).Box
		local x1,y1,z1 = box:min():values()
		local x2,y2,z2 = box:max():values()
		independent[#independent+1] = row(obj, recipe.variant)
			.. string.format("|%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",x1,y1,z1,x2,y2,z2)
	elseif mod.RockGrounding.Eligible(obj) then
		uniform[#uniform+1] = row(obj, obj:GetEntity())
	end
end)
-- The colony keeps the scaling mode it started with: independent X, Y, Z scaling stretches some rocks
-- per axis, while the default dependent scaling keeps every rock uniform.
local per_axis = mod.AxisScale.IndependentDecorationsEnabled()
if per_axis and #independent == 0 then error("expected independently scaled rocks") end
if not per_axis and #independent > 0 then error("dependent scaling produced per-axis rocks") end
if #uniform == 0 then error("expected uniformly scaled rocks") end
table.sort(independent)
table.sort(uniform)
-- The testing aids appear only when the config enables them (off by default).
local function shown(key) local w = mod.State[key]; return w and w.window_state ~= "destroyed" and w:GetVisible() end
local config = mod.Config
if (shown("place_elevator_button_window") and true or false) ~= (config.PLACE_ELEVATOR_BUTTON_ENABLED == true) then
	error("Place Elevator visibility does not follow the config")
end
for _, key in ipairs({"reveal_surface_sectors_button_window","reveal_underground_all_button_window"}) do
	if (shown(key) and true or false) ~= (config.MAP_REVEAL_BUTTONS_ENABLED == true) then
		error("reveal control visibility does not follow the config: " .. key)
	end
end
local switch = mod.State.switch_to_underground_button_window
if switch and switch:GetVisible() then error("unexpected Switch to Underground control") end
SBMDecorationScaleSnapshot = {independent_count=#independent, uniform_rock_count=#uniform,
	independent_hash=tostring(xxhash(table.concat(independent, "\n"))),
	uniform_hash=tostring(xxhash(table.concat(uniform, "\n")))}
