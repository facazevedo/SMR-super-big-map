-- Static prop scaling for map generation and the Map Editor. Render meshes and native collision
-- surfaces are both baked in entity coordinates around the prop's original pivot.
local SBM = rawget(_G, "SuperBigMap")
local Global = SBM.Engine.Global
local Geometry = SBM.DecorationGeometry
local AxisScale = {}
SBM.AxisScale = AxisScale

local action_id = "SBMScaleObjectAxes"
local var_name = "SBMAxisScaleEdits"
local asset_folder = "AppData/SuperBigMap/AxisScale/"
local ui_title = "Scale X/Y/Z"
local mesh_serial = 0
local variants = {}
local edit_thread
local map_var = Global("MapVar")
local map_var_values = Global("MapVarValues")
if type(map_var) == "function" and not (map_var_values and map_var_values[var_name]) then
	map_var(var_name, {})
end

local function ValidPercent(n)
	return type(n) == "number" and n >= 10 and n <= 1000
end

local function ReadS16(bytes, offset)
	local value = bytes[offset] + 256 * bytes[offset + 1]
	return value >= 32768 and value - 65536 or value
end

local function Unit(x, y, z)
	local length = math.sqrt(x*x + y*y + z*z)
	if length < 0.000001 then error("degenerate mesh tangent frame") end
	return x / length, y / length, z / length
end

local function ReadDirection(byte)
	-- The native rock vertex packer stores -1, 0, +1 as 0, 127, 254.
	return (byte - 127) / 127.0
end

local function PackDirection(value)
	return math.floor((value + 1.0) * 127 + 0.5)
end

-- A map stretch is diagonal in world coordinates. In a rotated prop's frame
-- it is the symmetric matrix R-transpose * diag(x,y,z) * R.
local function Transform(m, x, y, z)
	return m[1]*x + m[4]*y + m[5]*z,
		m[4]*x + m[2]*y + m[6]*z, m[5]*x + m[6]*y + m[3]*z
end

local function MapMatrix(obj, x, y, z)
	local axis = obj:GetAxis()
	if obj:GetAngle() == 0 or (x == y and axis:x() == 0 and axis:y() == 0) then
		return {x, y, z, 0, 0, 0}
	end
	local point = Global("point")
	local origin = obj:GetRelativePoint(point(0, 0, 0))
	local offsets = {{1000000,0,0}, {0,1000000,0}, {0,0,1000000}}
	local columns = {}
	for i, offset in ipairs(offsets) do
		local direction = obj:GetRelativePoint(point(table.unpack(offset))) - origin
		columns[i] = {Unit(direction:xyz())}
	end
	local function entry(i, j)
		local a, b = columns[i], columns[j]
		local v = a[1]*b[1]*x + a[2]*b[2]*y + a[3]*b[3]*z
		return math.floor(v * 1e7 + 0.5) / 1e7
	end
	return {entry(1,1), entry(2,2), entry(3,3), entry(1,2), entry(1,3), entry(2,3)}
end

local function BuildMesh(path, factors, for_generation)
	local inspected = Geometry.ReadMesh(path)
	local decoded = inspected.geometry
	if not decoded or decoded.animated then error(inspected.reason or "animated mesh") end

	local resources = Geometry.ToolResources()
	local source = resources.LoadToolResource(resources.GetResourceID(path))
	local geom = source:AsAnyRef():get("geom")
	local layout, bytes = geom.vertexLayout, geom.vertices
	local formats = Global("const")
	-- Send float positions, UVs and binormals through the native mesh builder. It packs them
	-- and computes the new render bounds. Keep the native packed tangent format, which the
	-- builder passes through. Refuse extra attributes until we can preserve them.
	local required = {
		pos_xy = {formats.fmt_sint16_c2, 4}, pos_z = {formats.fmt_sint16_c1, 2},
		tc1 = {formats.fmt_sint16_c2, 4}, tangent = {formats.fmt_unorm8_c4, 4},
		binormal_xy = {formats.fmt_unorm8_c2, 2}, binormal_z = {formats.fmt_unorm8_c1, 1},
	}
	local offsets, stride = {}, layout.streams[1].stride
	for _, attr in ipairs(layout.attributes) do
		local expected = required[attr.name]
		if not expected or attr.format ~= expected[1] or attr.stream ~= 0 or attr.flags ~= "vafNone"
			or attr.offset < 0 or attr.offset + expected[2] > stride then
			error("unsupported vertex attribute " .. attr.name)
		end
		offsets[attr.name] = attr.offset
	end
	for name in pairs(required) do
		if not offsets[name] then error("mesh is missing " .. name) end
	end
	local vertices, uv, tangents, binormals = {}, {}, {}, {}
	for i, v in ipairs(decoded.vertices) do
		local at = (i - 1) * stride + 1
		local vx, vy, vz = Transform(factors, table.unpack(v))
		table.insert(vertices, vx)
		table.insert(vertices, vy)
		table.insert(vertices, vz)
		local tex = at + offsets.tc1
		table.insert(uv, ReadS16(bytes, tex) / 4000.0)
		table.insert(uv, ReadS16(bytes, tex + 2) / 4000.0)

		-- The cross product of the two transformed directions gives the inverse
		-- transpose normal for the stretch. Keep tangent handedness.
		local t = at + offsets.tangent
		local tx, ty, tz = Unit(Transform(factors, ReadDirection(bytes[t]),
			ReadDirection(bytes[t + 1]), ReadDirection(bytes[t + 2])))
		table.insert(tangents, PackDirection(tx))
		table.insert(tangents, PackDirection(ty))
		table.insert(tangents, PackDirection(tz))
		table.insert(tangents, bytes[t + 3])

		local b = at + offsets.binormal_xy
		local bx, by, bz = Unit(Transform(factors, ReadDirection(bytes[b]),
			ReadDirection(bytes[b + 1]), ReadDirection(bytes[at + offsets.binormal_z])))
		table.insert(binormals, bx)
		table.insert(binormals, by)
		table.insert(binormals, bz)
	end
	local data = Global("CreateGeomData")({
		{ name = "pos", format = formats.fmt_float32_c3, values = vertices },
		{ name = "tc1", format = formats.fmt_float32_c2, values = uv },
		{ name = "tangent", format = formats.fmt_unorm8_c4, values = tangents },
		{ name = "binormal", format = formats.fmt_float32_c3, values = binormals },
		indices = geom.indices,
	})
	mesh_serial = mesh_serial + 1
	local name = string.format("SBMAxisScale_%s_%d", tostring(Global("GetPreciseTicks")()), mesh_serial)
	local mesh = Global("CreateMesh")(name)
	if for_generation then
		-- Rock materials use the engine's packed vertex stream. Keep the CPU
		-- copy as well so placement reads the same triangles the GPU draws.
		Global("MeshSetGeomData")(mesh, data, true, false)
		Geometry.RegisterGeneratedMesh(mesh)
	else
		Global("MeshSetGeomData")(mesh, data)
	end
	return mesh
end

local function BuildLods(entity, factors, for_generation)
	local state = Global("EntityStates").idle
	local native = Global("GetStateMeshLodsData")(entity, state)
	local lod_count = native and native:size("lods") or 0
	if lod_count == 0 then error("no render mesh") end
	local lods = Global("TypeInfo").CreateValue("RCPtr<MeshLodsData>", true)
	lods:resize("lods", lod_count)
	local get_parts = Global("GetStateLODMeshData")
	local resources = Global("ResourceManager")
	local get_props, vec, guim = Global("GetRenderMeshProperties"), Global("vec3f"), Global("guim")
	local native_lods = {}
	local generated = {}
	for lod = 1, lod_count do
		local parts = get_parts(entity, state, lod - 1)
		local distance = native:get("lods", lod, "maxDistance")
		if not parts or #parts == 0 or type(distance) ~= "number" then error("incomplete render LOD") end
		lods:set("lods", lod, "maxDistance", distance)
		lods:resize("lods", lod, "meshes", #parts)
		local lower, upper = {}, {}
		for i, part in ipairs(parts) do
			local material = Geometry.Material(part.material)
			if not material.complete then error(material.reason or "unsupported material") end
			local material_ref = resources.GetResource(resources.GetResourceID(part.material), true)
			if not material_ref or not material_ref:HasObject() then error("material is unavailable") end
			local mesh = generated[part.mesh] or BuildMesh(part.mesh, factors, for_generation)
			generated[part.mesh] = mesh
			lods:set("lods", lod, "meshes", i, "mesh", mesh)
			lods:set("lods", lod, "meshes", i, "material", material_ref)
			local bounds = get_props(mesh:GetID()).Box
			local lo, hi = {bounds:min():values()}, {bounds:max():values()}
			for axis = 1, 3 do
				lower[axis] = math.min(lower[axis] or math.huge, lo[axis] * guim)
				upper[axis] = math.max(upper[axis] or -math.huge, hi[axis] * guim)
			end
		end
		local lo, hi = vec(table.unpack(lower)), vec(table.unpack(upper))
		native_lods[lod] = {
			idx = lod - 1, distance = math.floor(distance + 0.5), meshes_data = parts,
			boxMin = lo, boxMax = hi, bsCenter = (lo + hi) * 0.5,
			bsRadius = (hi - lo):length() * 0.5,
		}
	end
	return lods, native_lods
end

local function BuildSurfaces(entity, factors, allow_empty)
	local for_each, vec = Global("ForEachSurface"), Global("vec3f")
	local surface_types = Global("const").SurfaceTypes
	local surfaces, collision_count = {}, 0
	local supported = {collision = "eCollision", selection = "eSelection"}
	local function ScalePoint(p)
		return vec(Transform(factors, p:xyz()))
	end
	-- Terrain and passage surfaces have additional gameplay semantics. Only
	-- ordinary collision and selection are supported for this static prop tool.
	for name, index in pairs(surface_types) do
		local surface_type = supported[name]
		local found = false
		for_each(entity, "idle", 1 << index, function(a, b, c)
			found = true
			if surface_type then
				surfaces[#surfaces + 1] = {type = surface_type, points = {ScalePoint(a), ScalePoint(b), ScalePoint(c)}}
				if name == "collision" then collision_count = collision_count + 1 end
			end
		end)
		if found and not surface_type then error("unsupported " .. name .. " surface") end
	end
	if collision_count == 0 and not allow_empty then error("the prop has no native collision surface") end
	return surfaces
end

local function VariantName(entity, x, y, z)
	return string.format("SBMAxisScale_%x", Global("xxhash")("xyz1",
		Global("AssetsRevision"), entity, tostring(x), tostring(y), tostring(z)))
end

local function BuildVariant(recipe)
	local name = recipe.variant
	local cached = variants[name]
	if cached and Global("IsValidEntity")(name) then return cached end
	local x, y, z = table.unpack(recipe.scale)
	local factors = recipe.matrix or {x / 100.0, y / 100.0, z / 100.0, 0, 0, 0}
	local surfaces = BuildSurfaces(recipe.source, factors, recipe.matrix ~= nil)
	local render_lods, native_lods = BuildLods(recipe.source, factors, recipe.matrix ~= nil)
	if not Global("IsValidEntity")(name) then
		local path = asset_folder .. name .. ".entjson"
		local err, files = Global("ExportEntityPersist")({
			strPath = path, strName = name,
			states = {{name = "idle", mesh_ref = "mesh"}},
			meshDescriptions = {{id = "mesh", lods = native_lods, surfaces = surfaces}},
			animMasks = {},
		})
		if err then error(tostring(err)) end
		if type(files) ~= "table" or #files == 0 then error("the game did not export the scaled entity") end
		Global("AsyncLoadAdditionalEntities")({path})
		if not Global("IsValidEntity")(name) then error("the game could not register " .. name) end
	end
	variants[name] = render_lods
	return render_lods
end

local function SetObjectVariant(obj, entity, lods)
	obj:ChangeEntity(entity)
	if obj:GetEntity() ~= entity then error("the object did not accept the scaled entity") end
	Global("SetRenderingMeshLods")(obj, lods)
end

local function ApplyRecipe(obj, recipe, reset, render_lods)
	local prior_entity = obj:GetEntity()
	local prior_lods = Global("GetRenderingMeshLods")(obj)
	if prior_lods and not prior_lods:get() then prior_lods = nil end
	if not reset and not render_lods then render_lods = BuildVariant(recipe) end
	local ok, err = pcall(SetObjectVariant, obj, reset and recipe.source or recipe.variant, render_lods)
	if not ok then
		pcall(SetObjectVariant, obj, prior_entity, prior_lods)
		error(err)
	end
end

-- Only starting a new expanded colony sets this saved option. A 1213 or
-- earlier colony has no entry, including when it first opens its underground.
local session_option = "SuperBigMapIndependentDecorations"
-- The player's choice in Options / Mods / Super Big Map ("Independent X, Y, Z scaling of
-- decorations"), stored with the account. Off (the default) keeps the dependent, uniform scale.
AxisScale.PLAYER_OPTION = "SuperBigMapIndependentDecorationScale"

-- The mode a new expanded colony starts with: the player's option when set, else the config default.
-- The game hides AccountStorage from mods, so the value is read through ModOptions.AccountValue
-- (the engine's GetAccountStorageOptionValue).
function AxisScale.PlayerChoice()
	local value
	if SBM.ModOptions and type(SBM.ModOptions.AccountValue) == "function" then
		value = SBM.ModOptions.AccountValue(AxisScale.PLAYER_OPTION)
	else
		local storage = Global("AccountStorage")
		local options = type(storage) == "table" and storage.Options
		if type(options) == "table" then value = options[AxisScale.PLAYER_OPTION] end
	end
	if type(value) == "boolean" then return value end
	return SBM.Config.scale_decorations_independently == true
end

-- Independent scaling builds per-axis mesh variants, so a platform without the mesh loader
-- (Geometry.SeatingRoute "bbox") always starts with the dependent, uniform scale.
function AxisScale.StartExpandedColony()
	local options = Global("g_SessionOptions")
	if type(options) == "table" then
		local meshes = not (Geometry and type(Geometry.MeshSeating) == "function") or Geometry.MeshSeating()
		options[session_option] = AxisScale.PlayerChoice() and meshes
	end
end

function AxisScale.IndependentDecorationsEnabled()
	local options = Global("g_SessionOptions")
	return type(options) == "table" and options[session_option] == true
end

function AxisScale.MapStretch(map, x, y)
	if not AxisScale.IndependentDecorationsEnabled() then return end
	local mul, div = map.SuperBigMapZScaleMul, map.SuperBigMapZScaleDiv
	-- Without a height-transform stamp the map only resampled the height grid in XY.
	local z = type(mul) == "number" and type(div) == "number" and div > 0 and (mul + 0.0) / div or 1
	if x == y and x == z then return end
	return {x = x, y = y, z = z, largest = math.max(x, y, z),
		scaled = 0, uniform = 0, skipped = {}, unsupported = {}}
end

function AxisScale.UniformPercent(authored_percent, factor)
	return math.min(SBM.Engine.MaxObjectScale(), math.max(1, math.floor(authored_percent * factor + 0.5)))
end

local function MapRecipe(map, obj, stretch)
	local valid, kind = Global("IsValid"), Global("IsKindOf")
	if kind(obj, "Building") or kind(obj, "Unit") or valid(obj:GetParent())
		or obj:GetNumAttaches() > 0 or obj:GetState() ~= Global("EntityStates").idle
		or obj:GetGameFlags(Global("const").gofPermanent) == 0 then
		return nil, "not a standalone static decoration"
	end
	local edits = map[var_name]
	local previous = edits and edits[obj]
	local entity = previous and previous.source or obj:GetEntity()
	if not previous then
		local existing = Global("GetRenderingMeshLods")(obj)
		if existing and existing:get() then return nil, "existing render override" end
	end
	if stretch.unsupported[entity] then return nil, stretch.unsupported[entity] end
	local m = MapMatrix(obj, stretch.x, stretch.y, stretch.z)
	local name = string.format("SBMAxisScale_%x", Global("xxhash")("map-xyz1",
		Global("AssetsRevision"), entity, table.concat(m, ",")))
	local recipe = {source = entity, variant = name, matrix = m,
		scale = {100 * stretch.x, 100 * stretch.y, 100 * stretch.z}}
	local ok, lods = pcall(BuildVariant, recipe)
	if not ok then
		local reason = tostring(lods)
		stretch.unsupported[entity] = reason
		return nil, reason
	end
	ApplyRecipe(obj, recipe, false, lods)
	if not edits then edits = {}; map[var_name] = edits end
	edits[obj] = recipe
	return true
end

-- Keep the authored uniform object size when the map factors are baked into
-- its entity. Other prop types retain their existing native scaling policy.
function AxisScale.ScaleGenerated(map, obj, source_scale, uniform_factor, stretch)
	if stretch then
		local ok, applied, reason = pcall(MapRecipe, map, obj, stretch)
		if ok and applied then
			obj:SetScale(source_scale)
			stretch.scaled = stretch.scaled + 1
			return true
		end
		local why = tostring(ok and reason or applied)
		stretch.skipped[why] = (stretch.skipped[why] or 0) + 1
		stretch.uniform = stretch.uniform + 1
	end
	obj:SetScale(AxisScale.UniformPercent(source_scale, uniform_factor))
	return false
end

function AxisScale.SourceEntity(obj)
	local map = obj:GetMap()
	local edits = map and map[var_name]
	local recipe = edits and edits[obj]
	return recipe and recipe.source or obj:GetEntity()
end

function AxisScale.ScaleTopUpClone(clone, source, authored_percent, stretch, source_is_variant)
	if source_is_variant then
		clone:ChangeEntity(AxisScale.SourceEntity(source))
		clone:SetAxis(source:GetAxis())
		clone:SetAngle(source:GetAngle())
		clone:SetMirrored(source:GetMirrored())
	end
	clone:SetScale(AxisScale.UniformPercent(authored_percent, stretch.largest))
end

function AxisScale.Apply(obj, x, y, z)
	if not (ValidPercent(x) and ValidPercent(y) and ValidPercent(z)) then
		return false, "Enter three percentages from 10 to 1000."
	end
	local valid, kind = Global("IsValid"), Global("IsKindOf")
	if not valid(obj) or not kind(obj, "CObject") or not obj:IsValidPos() then
		return false, "Select a placed prop."
	end
	local map = obj:GetMap()
	if not map then return false, "Object has no map." end
	local edits = map[var_name] or {}
	local previous = edits[obj]
	local reset = x == 100 and y == 100 and z == 100
	local set_lods = Global("SetRenderingMeshLods")
	if type(set_lods) ~= "function" then return false, "This build cannot replace render meshes." end
	if reset then
		if previous then
			local ok, reason = pcall(ApplyRecipe, obj, previous, true)
			if not ok then return false, tostring(reason) end
			edits[obj] = nil
		end
		return true
	end
	if kind(obj, "Building") or kind(obj, "Unit") or valid(obj:GetParent())
		or obj:GetGameFlags(Global("const").gofPermanent) == 0
		or obj:GetState() ~= Global("EntityStates").idle
		or not obj:GetCollision() then
		return false, "Select a standalone static prop with collision."
	end
	if not previous then
		local existing = Global("GetRenderingMeshLods")(obj)
		if existing and existing:get() then return false, "Object already has a mesh override." end
	end
	local source = previous and previous.source or obj:GetEntity()
	local recipe = {source = source, variant = VariantName(source, x, y, z), scale = {x, y, z}}
	local ok, reason = pcall(ApplyRecipe, obj, recipe, false)
	if not ok then return false, tostring(reason) end
	map[var_name] = edits
	edits[obj] = recipe
	return true
end

local function RestoreMap(map)
	local recipes = map and map[var_name]
	for obj, recipe in pairs(recipes or {}) do
		if Global("IsValid")(obj) then
			local ok, reason = pcall(ApplyRecipe, obj, recipe, false)
			if not ok then Global("print")("[SuperBigMap] Axis scale could not be restored: " .. tostring(reason)) end
		else
			recipes[obj] = nil
		end
	end
end

local function OpenTool()
	local editor = Global("editor")
	local selection = editor.GetSel()
	local prompt = Global("WaitInputText")
	local message = Global("CreateMessageBox")
	if #selection == 0 then
		message(nil, ui_title, "Select one or more static props with collision.")
		return
	end
	local selected = table.copy(selection)
	local map = Global("CurrentMap")
	local recipes = map and map[var_name] or {}
	local previous = recipes[selected[1]]
	local value = prompt(nil, "X Y Z scale (%)", table.concat(previous and previous.scale or {100, 100, 100}, " "),
		40, nil, "SBMAxisScaleInput", "Scales the selected props and their collision. Enter 100 100 100 to reset.")
	if not value or Global("CurrentMap") ~= map or not Global("IsEditorActive")() then return end
	local x, y, z = value:match("^%s*([%d.]+)[,%s]+([%d.]+)[,%s]+([%d.]+)%s*$")
	x, y, z = tonumber(x), tonumber(y), tonumber(z)
	if not (ValidPercent(x) and ValidPercent(y) and ValidPercent(z)) then
		message(nil, ui_title, "Enter three percentages from 10 to 1000, for example 200 80 150.")
		return
	end
	local failed, first_reason = 0
	for _, obj in ipairs(selected) do
		local ok, reason = AxisScale.Apply(obj, x, y, z)
		if not ok then
			failed = failed + 1
			first_reason = first_reason or reason
		end
	end
	if failed > 0 then
		message(nil, ui_title, string.format("%d of %d props could not be scaled.\n%s", failed, #selected, first_reason))
	end
end

local function InstallAction(host)
	local action = Global("XAction")
	-- On a cold mod load the class table can exist before its constructor.
	-- Shortcuts and GameEnterEditor call this again once the UI is ready.
	if not host or type(host.ActionById) ~= "function" or type(action) ~= "table"
		or type(action.new) ~= "function" or host:ActionById(action_id) then return end
	action:new({
		ActionId = action_id,
		ActionName = ui_title,
		ActionTranslate = false,
		ActionMode = "Editor",
		ActionShortcut = "Ctrl-Shift-R",
		ActionToolbar = "XEditorToolbar",
		ActionToolbarSection = "Objects",
		ActionIcon = "CommonAssets/UI/Editor/Tools/ScaleGizmo.tga",
		ActionSortKey = "35",
		RolloverText = "Scale selected props and their collision on X/Y/Z (Ctrl+Shift+R).",
		IgnoreRepeated = true,
		OnAction = function()
			if not edit_thread or not Global("IsValidThread")(edit_thread) then
				edit_thread = Global("CreateRealTimeThread")(OpenTool)
			end
		end,
	}, host)
end

SBM.Engine.ChainOnMsg("Shortcuts", InstallAction)
SBM.Engine.ChainOnMsg("GameEnterEditor", function() InstallAction(Global("XShortcutsTarget")) end)
local function RestoreLoadedMaps()
	-- The save keeps the edits. Render resources are temporary and are rebuilt
	-- after the map and its objects have been restored.
	Global("CreateRealTimeThread")(function()
		for _, map in ipairs(Global("LoadedMaps") or {}) do RestoreMap(map) end
	end)
end
SBM.Engine.ChainOnMsg("GatherGameMetadata", function(metadata)
	local names = {}
	for _, map in ipairs(Global("LoadedMaps") or {}) do
		for obj, recipe in pairs(map[var_name] or {}) do
			if Global("IsValid")(obj) then names[recipe.variant] = true end
		end
	end
	if next(names) then metadata.sbm_axis_scale_entities = names end
end)
SBM.Engine.ChainOnMsg("PreLoadGame", function(metadata)
	-- Register cached collision entities before the save reconstructs objects.
	local names = metadata and metadata.sbm_axis_scale_entities
	if type(names) ~= "table" then return end
	local paths = {}
	for name in pairs(names) do
		if type(name) == "string" and name:match("^SBMAxisScale_[a-f0-9]+$") and not Global("IsValidEntity")(name) then
			paths[#paths + 1] = asset_folder .. name .. ".entjson"
		end
	end
	if #paths > 0 then Global("AsyncLoadAdditionalEntities")(paths) end
end)
SBM.Engine.ChainOnMsg("PostLoadGame", RestoreLoadedMaps)
SBM.Engine.ChainOnMsg("ModsReloaded", RestoreLoadedMaps)
SBM.Engine.ChainOnMsg("ModUnloadLua", function(mod_id)
	if mod_id ~= rawget(_G, "CurrentModId") then return end
	local host = Global("XShortcutsTarget")
	local action = host and type(host.ActionById) == "function" and host:ActionById(action_id)
	if action and type(host.RemoveAction) == "function" then host:RemoveAction(action) end
	local valid = Global("IsValid")
	for _, map in ipairs(Global("LoadedMaps") or {}) do
		for obj, recipe in pairs(map[var_name] or {}) do
			if valid(obj) then pcall(ApplyRecipe, obj, recipe, true) end
		end
	end
end)
InstallAction(Global("XShortcutsTarget"))
