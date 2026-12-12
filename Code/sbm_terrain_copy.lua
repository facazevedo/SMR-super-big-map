-- Super Big Map -- stretch-only terrain expansion.
--
-- Owns proportional terrain-grid resampling, decoration/marker/entrance transforms,
-- stretch-specific correction passes, renderer refresh, and sector-geometry lookups.
-- Object classification and generic enrichment cloning live in sbm_object_clone.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

local Engine = SuperBigMap.Engine
local math,string,table=math,string,table
local type,tonumber,tostring,ipairs,pairs,pcall,next=type,tonumber,tostring,ipairs,pairs,pcall,next
local Global = Engine.Global
local SafeCall = Engine.SafeCall
local IsKindOfSafe = Engine.IsKindOf
local ObjectPosition = Engine.ObjectPos

local function cfg_bool(key, default)
	local value = (SuperBigMap.Config or {})[key]
	if type(value) == "boolean" then
		return value
	end
	return default
end

local function cfg_str(key, default)
	local value = (SuperBigMap.Config or {})[key]
	if type(value) == "string" and value ~= "" then
		return value
	end
	return default
end

local function cfg_number(key, default)
	local value = (SuperBigMap.Config or {})[key]
	if type(value) == "number" then
		return value
	end
	return default
end

local function LoadingBegin(name, map, data)
	local diagnostics = SuperBigMap.Diagnostics
	return diagnostics and type(diagnostics.LoadingBegin) == "function"
		and diagnostics.LoadingBegin(name, map, data) or false
end

local function LoadingEnd(token, data, ok)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.LoadingEnd) == "function" then
		diagnostics.LoadingEnd(token, data, ok)
	end
end

local function LoadingStep(name, data, map)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.LoadingStep) == "function" then
		diagnostics.LoadingStep(name, data, map)
	end
end

-- Owner ruling (2026-09-07): ported optimizations have no silent fallback. When an optimized path
-- cannot run or fails its own check, record it where the rules probe reads it, print it
-- unconditionally, and show the player a message once the loading screen is gone. The caller still
-- raises the error, so the run ends with a [LUA ERROR] instead of a quietly repaired map.
local function OptimizationFailure(unit, reason, map)
	local State = SuperBigMap.State or {}
	SuperBigMap.State = State
	State.optimization_failures = State.optimization_failures or {}
	State.optimization_failures[#State.optimization_failures + 1] = {
		unit = tostring(unit), reason = tostring(reason), map = map and tostring(map.name) or nil,
	}
	local print_fn = Global("print")
	if type(print_fn) == "function" then
		print_fn("[Super Big Map][OptimizationFailure] " .. tostring(unit) .. ": " .. tostring(reason))
	end
	local create_thread = Global("CreateRealTimeThread")
	local create_box = Global("CreateMessageBox")
	if type(create_thread) == "function" and type(create_box) == "function" then
		create_thread(function()
			local sleep = Global("Sleep")
			local get_loading_screen = Global("GetLoadingScreenDialog")
			for _ = 1, 1200 do
				local ok_ls, ls = type(get_loading_screen) == "function" and pcall(get_loading_screen)
				if not (ok_ls and ls) then break end
				if type(sleep) == "function" then sleep(500) else break end
			end
			local L = SuperBigMap.Localization
			pcall(create_box, nil, L and L.Text("generation_failed_title") or "Super Big Map: map generation failed",
				tostring(unit) .. "\n\n" .. tostring(reason)
					.. "\n\n" .. (L and L.Text("map_invalid") or "This map is not valid. Please start a new game."))
		end)
	end
end

local function TerrainCreaseAudit(event, data, map)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.TerrainCreaseRepair) == "function" then
		diagnostics.TerrainCreaseRepair(event, data, map)
	end
end

local function OuterResourceRetryProvenance(event, data, map)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.OuterResourceRetryProvenance) == "function" then
		diagnostics.OuterResourceRetryProvenance(event, data, map)
	end
end

local function NotifyDeterminismCaptureForTest(stage, map, details)
	local generation = SuperBigMap.MapGeneration
	local notify = type(generation) == "table"
		and generation.NotifyDeterminismCaptureForTest or nil
	if type(notify) ~= "function" then return false end
	return notify(stage, map, details)
end

local function EntranceAudit(event, data, map)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.Elevator) == "function" then
		diagnostics.Elevator(event, data, map)
	end
end

-- Diagnostics.Elevator swallows a record when its channel is off, which is the right default for
-- one-line audits. A record whose DATA is expensive to collect must ask first.
local function EntranceAuditEnabled()
	local diagnostics = SuperBigMap.Diagnostics
	if type(diagnostics) ~= "table" then return false end
	local supply = type(diagnostics.ElevatorSupplyEnabled) == "function"
		and diagnostics.ElevatorSupplyEnabled() == true
	local enrichment = type(diagnostics.EnrichmentEnabled) == "function"
		and diagnostics.EnrichmentEnabled() == true
	return supply or enrichment
end

local function UndergroundDecorationAudit(event, data, map)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.UndergroundDecoration) == "function" then
		diagnostics.UndergroundDecoration(event, data, map)
	end
end

local function UndergroundDecorationAuditEnabled(map)
	local mapdata = map and map.mapdata
	if type(mapdata) ~= "table" or Engine.MapDataEnvironment(mapdata) ~= "Underground" then return false end
	local diagnostics = SuperBigMap.Diagnostics
	return diagnostics and type(diagnostics.UndergroundDecorationEnabled) == "function"
		and diagnostics.UndergroundDecorationEnabled() == true
end

-- The wall-forming, selectable underground blockers are CaveInRubble and TunnelBlockerRubble
-- objects. The latter are the live "Collapsed Tunnel" objects spawned from TunnelBlockerMarker.
-- RemovableRocks are ordinary scatter/removal decorations and must not be used as a proxy: doing
-- so made the audit report hundreds of correctly moved rocks while the actual rubble walls
-- (Buildings, and thus skipped by the cosmetic-decoration pass) stayed at source position/size.
local function IsCaveInObject(obj)
	if not obj then return false end
	if IsKindOfSafe(obj, "CaveInRubble") or IsKindOfSafe(obj, "TunnelBlockerRubble") then
		return true
	end
	local class = obj.class
	return class == "CaveInRubble" or class == "TunnelBlockerRubble"
end

local function TerrainSize(map)
	-- Map size = mapdata tiles x const.HeightTileSize (world units per tile). This is
	-- exactly how the engine reports map size (see MapData.lua) and is ASSERT-FREE.
	-- We must NOT call map:GetMapSize() OR terrain.GetMapSize(map): they are the SAME
	-- engine function (map.GetMapSize == terrain.GetMapSize) and it asserts
	-- "HGE::l_GetMapSize: Map expected" for some map objects -- the function-field
	-- check passes but the CALL asserts, and pcall cannot suppress that dialog.
	-- mapdata.Width is synced to the (expanded) grid size before this runs.
	local mapdata = map and map.mapdata
	local const_tbl = Global("const")
	local tile = type(const_tbl) == "table" and const_tbl.HeightTileSize or nil
	if type(mapdata) == "table" and type(mapdata.Width) == "number" and type(mapdata.Height) == "number"
		and type(tile) == "number" and tile > 0 then
		return mapdata.Width * tile, mapdata.Height * tile
	end

	return map and map.Width or 0, map and map.Height or 0
end

local function PointXY(pos)
	if not pos then
		return false
	end
	if type(pos.xy) == "function" then
		local x, y = SafeCall(pos.xy, pos)
		return x, y
	end
	if type(pos.x) == "number" and type(pos.y) == "number" then
		return pos.x, pos.y
	end
	return false
end

-- Object-side helpers live in sbm_object_clone (loaded first).
local ObjectClone = SuperBigMap.ObjectClone
assert(type(ObjectClone) == "table",
	"sbm_terrain_copy: SuperBigMap.ObjectClone missing -- load sbm_object_clone before this file")
local ShouldSkipObject = ObjectClone.ShouldSkipObject
local IsImportantSectorObject = ObjectClone.IsImportantSectorObject
local CloneObjectAtOffset = ObjectClone.CloneObjectAtOffset
local ObjectScalesWithTerrain = ObjectClone.ObjectScalesWithTerrain
assert(type(ShouldSkipObject) == "function" and type(CloneObjectAtOffset) == "function"
	and type(IsImportantSectorObject) == "function"
	and type(ObjectScalesWithTerrain) == "function",
	"sbm_terrain_copy: required ObjectClone helpers missing (check sbm_object_clone exports)")

-- Re-invalidate the entire terrain so the renderer re-streams height and texture
-- across the expanded terrain. Called from the lifecycle PostNewMapLoaded hook
-- as a second-chance refresh: if the MapGenerated-time invalidation didn't take
-- effect (e.g. the renderer wasn't ready, or the engine clamped the invalidate
-- bbox to the original PlayArea), this pass forces the texture/height to
-- re-render across the whole expanded map. Safe to call repeatedly.
-- Full-map invalidation bbox in WORLD units, or false if the engine box() ctor
-- is unavailable (some calls then fall back to a whole-map invalidate).
local function FullMapInvalidateBox(map_width, map_height)
	local box_fn = Global("box")
	if type(box_fn) ~= "function" then
		return false
	end
	return box_fn(0, 0, map_width, map_height)
end

-- Repaint/refresh the expanded terrain: the renderer may not stream textures into the expanded area
-- until terrain is explicitly invalidated. Called after map generation and again
-- on load (save preserves grid data but not the renderer's streamed state).
local function ReinvalidateExpandedTerrain(map, defer_gameplay_rebuild)
	local terrain_api = Global("terrain")
	if type(terrain_api) ~= "table" then
		return false
	end
	local map_width, map_height = TerrainSize(map)
	if not map_width or map_width <= 0 or not map_height or map_height <= 0 then
		return false
	end

	-- Detect "this map was expanded by the mod" without relying on transient
	-- per-map markers (SuperBigMapSourceWidthTiles etc.), which are set during
	-- generation but NOT persisted in a save. The reliable indicator is the
	-- ratio between map.Width (world units) and mapdata.Width (tile units): on a
	-- vanilla map both report 4096/4096 -> 100 wu/tile. On an expanded map the
	-- mapdata stays at the .fpk's native tile count while map.Width covers the
	-- expanded world extent (e.g. mapdata=6144 but map.Width=819200, ratio 133),
	-- OR the mapdata itself was forced larger (e.g. 8192 mapdata for an 8192
	-- map.Width). Both cases produce a wider map than the native source would
	-- on its own, so we treat anything where wu/tile > 100 OR mapdata > 4096 as
	-- expanded.
	local const_tbl = Global("const")
	local height_tile = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number" and const_tbl.HeightTileSize > 0)
		and const_tbl.HeightTileSize
		or 100
	local mapdata = map and map.mapdata
	local mapdata_width = type(mapdata) == "table" and type(mapdata.Width) == "number" and mapdata.Width or 0
	local wu_per_tile = mapdata_width > 0 and (map_width / mapdata_width) or height_tile
	local has_markers = map and (map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles or map.SuperBigMapDesiredWidthTiles)
	local expanded = has_markers or wu_per_tile > height_tile + 1 or mapdata_width > 4096

	if not expanded then
		return false
	end

	local invalidate_box = FullMapInvalidateBox(map_width, map_height)
	map.SuperBigMapRevalidationRebuiltGrids = false
	-- StretchSourceToFull has just installed and invalidated the new height/type grids. During the
	-- underground first-access transaction, decorations and wonders still have to move before the
	-- authoritative RebuildPassability/RebuildBuildableGrid pair can run. RebuildGrids here rebuilt
	-- those gameplay grids against an intermediate object layout, costing another full-map pass that
	-- was always discarded a few seconds later. Preserve the cheap border/hash refresh but defer the
	-- gameplay rebuild when the caller guarantees that final synchronization point.
	if defer_gameplay_rebuild == true then
		if type(terrain_api.FixHeightBorder) == "function" and invalidate_box then
			pcall(terrain_api.FixHeightBorder, map, invalidate_box)
		end
		if type(terrain_api.HashGrids) == "function" then
			pcall(terrain_api.HashGrids, map)
		end
		return true
	end

	-- RebuildGrids is the editor's authoritative post-height-edit entry point. It already
	-- invalidates terrain and rebuilds passability/buildable/water/object-Z state, so running
	-- InvalidateHeight + InvalidateType + RebuildPassability immediately before it duplicates
	-- the most expensive work. Keep the old sequence as a fail-safe fallback.
	local consolidated = cfg_bool("OPTIMIZE_STRETCH_REVALIDATION", true)
		and type(map.RebuildGrids) == "function" and invalidate_box
	local consolidated_ok = false
	if consolidated then
		consolidated_ok = pcall(map.RebuildGrids,
			map, invalidate_box) == true
		-- Engine methods commonly return nil on success; pcall success is the signal. The helper
		-- returns pcall's boolean first, so consolidated_ok is true even with a nil method result.
		if consolidated_ok then
			map.SuperBigMapRevalidationRebuiltGrids = true
			-- Preserve the explicit vanilla border repair. It is kept outside the consolidated
			-- call because RebuildGrids does not consistently repair it on expanded terrain.
			if type(terrain_api.FixHeightBorder) == "function" then
				pcall(terrain_api.FixHeightBorder,
					map, invalidate_box)
			end
		end
	end
	if not consolidated_ok then
		if type(terrain_api.InvalidateHeight) == "function" then
			if invalidate_box then
				pcall(terrain_api.InvalidateHeight, map, invalidate_box)
			else
				pcall(terrain_api.InvalidateHeight, map)
			end
		end
		if type(terrain_api.InvalidateType) == "function" then
			if invalidate_box then
				pcall(terrain_api.InvalidateType, map, invalidate_box)
			else
				pcall(terrain_api.InvalidateType, map)
			end
		end
		if type(terrain_api.RebuildPassability) == "function" then
			if invalidate_box then
				pcall(terrain_api.RebuildPassability, map, invalidate_box)
			else
				pcall(terrain_api.RebuildPassability, map)
			end
		end
		if type(terrain_api.FixHeightBorder) == "function" and invalidate_box then
			pcall(terrain_api.FixHeightBorder, map, invalidate_box)
		end
		if type(map.RebuildGrids) == "function" and invalidate_box then
			local rebuild_ok = pcall(map.RebuildGrids, map, invalidate_box)
			if rebuild_ok == true then map.SuperBigMapRevalidationRebuiltGrids = true end
		end
	end
	-- HashGrids rolls the engine's terrain-hash, which some systems poll to
	-- detect "terrain changed, redraw me" (e.g. clutter, decals). If present,
	-- bumping the hash should kick anything still cached.
	if type(terrain_api.HashGrids) == "function" then
		pcall(terrain_api.HashGrids, map)
	end
	return true
end


-- Sector geometry helpers used by stretch-time start-sector and entrance handling.
local function SectorWorldRect(area)
	if not area or type(area.Center) ~= "function" or type(area.sizex) ~= "function" or type(area.sizey) ~= "function" then
		return nil
	end
	local c = SafeCall(area.Center, area)
	local w = SafeCall(area.sizex, area)
	local h = SafeCall(area.sizey, area)
	if not c or type(w) ~= "number" or type(h) ~= "number" then
		return nil
	end
	local cx, cy = c:xy()
	return cx - math.floor(w / 2), cy - math.floor(h / 2), cx + math.floor(w / 2), cy + math.floor(h / 2)
end

local function FindSectorByName(map, name)
	local city = map and map.City
	local sectors = city and city.MapSectors
	if type(sectors) ~= "table" then
		return nil
	end
	for col = 1, #sectors do
		local rowt = sectors[col]
		if type(rowt) == "table" then
			for row = 1, #rowt do
				local s = rowt[row]
				if s and tostring(s.display_name) == name then
					return s
				end
			end
		end
	end
	return nil
end

-- World coordinate of the shared edge between two adjacent named sectors. axis "x" -> the
-- vertical seam between side-by-side columns; axis "y" -> the horizontal seam between rows.
local function SectorBoundary(map, a_name, b_name, axis)
	local a = FindSectorByName(map, a_name)
	local b = FindSectorByName(map, b_name)
	if not a or not b then return nil end
	local ax1, ay1 = SectorWorldRect(a.area)
	local bx1, by1 = SectorWorldRect(b.area)
	if not ax1 or not bx1 then return nil end
	if axis == "x" then return math.max(ax1, bx1) end
	return math.max(ay1, by1)
end

-- Resample one EDITOR MapGrid (colour / biome) from the source region (from_box)
-- up to the full map (to_box). These are compute-backed grids, so editor.GetGrid returns a
-- resample-able grid directly (unlike the NATIVE height/type grids, which need the terrain API and
-- assert in GridResample). GridToCompute guards the odd case. Destination dimensions come from
-- GetGridRef and the source sub-grid supplies the same storage format, avoiding a discarded
-- full-map GetGrid copy. The old full read remains as a compatibility fallback. Returns success.
local function ResampleMapGrid(map, name, from_box, to_box, interpolate)
	local editor_api = Global("editor")
	local GridToCompute = Global("GridToCompute")
	local GridResample = Global("GridResample")
	local GridRepack = Global("GridRepack")
	local IsComputeGrid = Global("IsComputeGrid")
	if type(editor_api) ~= "table" or type(editor_api.GetGrid) ~= "function"
		or type(editor_api.SetGrid) ~= "function" or type(GridToCompute) ~= "function"
		or type(GridResample) ~= "function" then
		return false
	end
	local function free_grid(x)
		if x and (type(x) == "table" or type(x) == "userdata") then
			pcall(function() if type(x.free) == "function" then x:free() end end)
		end
	end

	-- SIZE GUARD: some MapGrids (e.g. BiomeGrid) are allocated only for the generated SOURCE region,
	-- NOT the full expanded map. GetGrid(to_box = full) on such a grid overflows its storage and
	-- trips a C assert (dtGrid.h: x2 <= src.m_width) that pcall CANNOT catch. Detect it without
	-- issuing the bad read: for a FULL-map grid the source sub-grid is ~frac of the ref; for a
	-- SOURCE-sized grid it is ~all of it. If the source region already fills most of the grid, the
	-- grid does not cover the full map -> skip (leaving it source-only rather than asserting).
	local function grid_size(g)
		if not g or type(g.size) ~= "function" then return nil, nil end
		local ok, w, h = pcall(function() return g:size() end)
		if not ok or type(w) ~= "number" or type(h) ~= "number" then return nil, nil end
		return w, h
	end
	local function grid_format(g)
		if not g or type(IsComputeGrid) ~= "function" then return nil, nil end
		local ok, fmt, bits = pcall(IsComputeGrid, g)
		if not ok then return nil, nil end
		return fmt, bits
	end
	-- GetGrid(from_box) is ALWAYS safe: the source region is within any grid's coverage. Keep this
	-- separate from conversion/resampling so the next runtime log identifies the real BiomeGrid
	-- bottleneck instead of reporting one opaque multi-second step.
	local source_token = LoadingBegin("terrain map grid " .. tostring(name)
		.. ": source extraction", map)
	local ok_s, src = pcall(editor_api.GetGrid, map, name, from_box)
	local src_w0, src_h0
	if ok_s and src then src_w0, src_h0 = grid_size(src) end
	LoadingEnd(source_token, {
		source_cells = tostring(src_w0 or "?") .. "x" .. tostring(src_h0 or "?"),
	}, ok_s and src ~= nil)
	if not ok_s then return false, "MapGrid source extraction failed: " .. tostring(src) end
	if not src then return false end
	local frac = 1.0
	if type(to_box.sizex) == "function" and type(from_box.sizex) == "function" then
		local ok_t, tw = pcall(function() return to_box:sizex() end)
		local ok_f, fw = pcall(function() return from_box:sizex() end)
		if ok_t and ok_f and type(tw) == "number" and tw > 0 and type(fw) == "number" then
			frac = (fw + 0.0) / tw
		end
	end
	local metadata_token = LoadingBegin("terrain map grid " .. tostring(name)
		.. ": destination metadata", map)
	local ref = (type(editor_api.GetGridRef) == "function")
		and SafeCall(editor_api.GetGridRef, map, name) or nil
	local ref_w, ref_h = grid_size(ref)
	local src_w = grid_size(src)
	local target_fmt, target_bits = grid_format(ref)
	if not target_fmt then target_fmt, target_bits = grid_format(src) end
	LoadingEnd(metadata_token, {
		destination_cells = tostring(ref_w or "?") .. "x" .. tostring(ref_h or "?"),
		target_format = tostring(target_fmt or "hierarchical"),
		target_bits = tostring(target_bits or "?"),
	}, true)
	if type(ref_w) == "number" and ref_w > 0 and type(src_w) == "number"
		and src_w > ref_w * (frac + 1.0) / 2 then
		free_grid(src)
		return false
	end
	local dw, dh = ref_w, ref_h
	local dst_ref
	local metadata_source = "grid_ref"
	-- A nil format is valid for ordinary/hierarchical grids: the old path also saw nil from
	-- IsComputeGrid(dst_ref) and skipped GridRepack. Read the full destination only when its
	-- dimensions are unavailable from GetGridRef.
	if type(dw) ~= "number" or dw <= 0 or type(dh) ~= "number" or dh <= 0 then
		local fallback_token = LoadingBegin("terrain map grid " .. tostring(name)
			.. ": destination fallback read", map)
		local ok_d
		ok_d, dst_ref = pcall(editor_api.GetGrid, map, name, to_box)
		LoadingEnd(fallback_token, nil, ok_d and dst_ref ~= nil)
		if not ok_d or not dst_ref then
			free_grid(src)
			return false
		end
		dw, dh = grid_size(dst_ref)
		if not target_fmt then target_fmt, target_bits = grid_format(dst_ref) end
		metadata_source = "full_destination_fallback"
	end
	local src_c, stretched, out
	local write_mode = "editor_set_grid"
	local ok_all, res, failure = pcall(function()
		local convert_token = LoadingBegin("terrain map grid " .. tostring(name)
			.. ": compute conversion", map)
		local ok_convert, converted = pcall(GridToCompute, src)
		LoadingEnd(convert_token, nil, ok_convert and converted ~= nil)
		if not ok_convert or not converted then
			return false, "MapGrid compute conversion failed: " .. tostring(converted)
		end
		src_c = converted
		-- A zero source remains exactly zero under either native resampler and
		-- every storage format. Clear the already-sized live grid directly; this
		-- avoids allocating/resampling/copying millions of identical values.
		-- Nonzero or unavailable range evidence retains the ordinary path.
		local minmax = Global("GridMinMax")
		local get_ref = Global("MapGridGetRef")
		local source_format, source_bits = grid_format(src_c)
		local integer_source = (tostring(source_format):lower() == "u"
			or tostring(source_format):lower() == "s") and (source_bits == 8 or source_bits == 16)
		if cfg_bool("OPTIMIZE_MAP_GRID_DIRECT_COPY", true) and ref
			and integer_source
			and type(ref.clear) == "function" and type(minmax) == "function"
			and type(get_ref) == "function" and get_ref(map, name) == ref then
			local lo, hi = minmax(src_c)
			if lo == 0 and hi == 0 then
				local token = LoadingBegin("terrain map grid " .. tostring(name) .. ": zero fill", map)
				local cleared, why = pcall(ref.clear, ref, 0)
				LoadingEnd(token, nil, cleared)
				if not cleared then return false, "MapGrid zero fill failed: " .. tostring(why) end
				local invalidate = Global("DbgInvalidateTerrainOverlay")
				if type(invalidate) == "function" then pcall(invalidate, to_box) end
				local msg = Global("Msg")
				if type(msg) == "function" then pcall(msg, "OnMapGridChanged", map, name, to_box) end
				return true
			end
		end

		local resample_token = LoadingBegin("terrain map grid " .. tostring(name)
			.. ": resample", map, {
				destination_cells = tostring(dw) .. "x" .. tostring(dh),
				interpolate = tostring(interpolate == true),
			})
		local ok_resample, resampled = pcall(GridResample, src_c, dw, dh,
			interpolate == true)
		LoadingEnd(resample_token, nil, ok_resample and resampled ~= nil)
		if not ok_resample or not resampled then
			return false, "MapGrid resample failed: " .. tostring(resampled)
		end
		stretched = resampled
		out = stretched
		local stretched_fmt, stretched_bits = grid_format(stretched)
		if type(GridRepack) == "function" and target_fmt
			and (stretched_fmt ~= target_fmt or stretched_bits ~= target_bits) then
			local repack_token = LoadingBegin("terrain map grid " .. tostring(name)
				.. ": format repack", map)
			local ok_repack, repacked = pcall(GridRepack, stretched, target_fmt, target_bits)
			LoadingEnd(repack_token, nil, ok_repack and repacked ~= nil)
			if not ok_repack or not repacked then
				return false, "MapGrid repack failed: " .. tostring(repacked)
			end
			out = repacked
		end

		local write_token = LoadingBegin("terrain map grid " .. tostring(name)
			.. ": destination write", map)
		local ok_set = false
		local map_grid_get_ref = Global("MapGridGetRef")
		local direct_ref = type(map_grid_get_ref) == "function"
			and SafeCall(map_grid_get_ref, map, name) or nil
		local out_w, out_h = grid_size(out)
		local can_direct_copy = cfg_bool("OPTIMIZE_MAP_GRID_DIRECT_COPY", true)
			and direct_ref and direct_ref == ref and type(ref.copy) == "function"
			and out_w == ref_w and out_h == ref_h
		if can_direct_copy then
			ok_set = pcall(ref.copy, ref, out)
			if ok_set then
				write_mode = "vanilla_map_import_direct_copy"
				local invalidate_overlay = Global("DbgInvalidateTerrainOverlay")
				if type(invalidate_overlay) == "function" then
					pcall(invalidate_overlay, to_box)
				end
				local msg = Global("Msg")
				if type(msg) == "function" then pcall(msg, "OnMapGridChanged", map, name, to_box) end
			end
		end
		if not ok_set then
			write_mode = can_direct_copy and "editor_set_grid_after_direct_failure"
				or "editor_set_grid"
			ok_set = pcall(editor_api.SetGrid, map, name, out, to_box)
		end
		LoadingEnd(write_token, { mode = write_mode }, ok_set)
		if not ok_set then return false, "MapGrid destination write failed" end
		return true
	end)
	if out and out ~= stretched then free_grid(out) end
	if stretched and stretched ~= src_c then free_grid(stretched) end
	if src_c and src_c ~= src then free_grid(src_c) end
	free_grid(dst_ref)
	free_grid(src)
	if not ok_all then failure = tostring(res) end
	if failure then
		LoadingStep("terrain map grid " .. tostring(name) .. ": pipeline error", {
			error = failure, metadata_source = metadata_source,
		}, map)
	end
	return ok_all and res == true, failure
end

-- True once BiomeGrid has been resized to the full expanded map. Same source-vs-ref size test as the ResampleMapGrid guard: for a full-map grid the
-- source sub-grid is ~frac of the ref; for a source-only grid it is ~all of it. Returns true if
-- biome is full-map OR absent (nothing to wait for). Polled before the stretch instead of a fixed
-- settle -- lets the load proceed the instant biome is ready rather than always waiting the cap.
local function StretchBiomeReady(map)
	if not map then return true end
	local editor_api = Global("editor")
	if type(editor_api) ~= "table" or type(editor_api.GetGrid) ~= "function"
		or type(editor_api.GetGridRef) ~= "function" then return true end
	local box_fn = Global("box")
	if type(box_fn) ~= "function" then return true end
	local const_tbl = Global("const")
	local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
	local sw = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local sh = map.SuperBigMapSourceHeightTiles or map.SuperBigMapGeneratorHeightTiles
	local full = map.SuperBigMapDesiredWidthTiles or (map.mapdata and map.mapdata.Width)
	if not (type(sw) == "number" and type(full) == "number" and full > sw) then return true end
	local from_box = box_fn(0, 0, sw * hts, (sh or sw) * hts)
	local ok_s, src = pcall(editor_api.GetGrid, map, "BiomeGrid", from_box)
	if not ok_s or not src then return true end -- absent -> nothing to wait for
	local function gw(g)
		if not g or type(g.size) ~= "function" then return nil end
		local ok, w = pcall(function() return g:size() end)
		return ok and type(w) == "number" and w or nil
	end
	local ref = SafeCall(editor_api.GetGridRef, map, "BiomeGrid")
	local rw, sw2 = gw(ref), gw(src)
	pcall(function() if type(src.free) == "function" then src:free() end end)
	if type(rw) ~= "number" or type(sw2) ~= "number" or rw <= 0 then return true end
	local frac = (sw + 0.0) / full
	return sw2 <= rw * (frac + 1.0) / 2
end

-- Resample the generated source terrain up to the full destination as one continuous terrain. Features come out
-- ~full/source (about 1.33x) larger -- a "zoomed" version of the real generated terrain.
--
-- Scope: HEIGHT + TERRAIN-TYPE only (shape + ground texture -- enough to judge the look). Biome/
-- colour and objects/deposits are NOT touched here (separate passes). We must go through the
-- engine's COMPUTE-grid terrain API the same way the map generator does: editor.GetGrid returns
-- NATIVE storage grids that GridResample rejects ("Grid Type Not Supported"), so each grid is
-- converted to a compute grid (GridToCompute) before resampling and written back through the
-- terrain setter (terrain.SetHeightGrid / SetTypeGrid accept a compute grid). Returns (ok, done).
-- After the x(full/source) HEIGHT-VALUE scale the map's declared height RANGES go stale:
-- BuildableGrid:Build marks every hex outside mapdata.visible_height_range as UNBUILDABLE
-- (map_max_height = range.to*guim), and playable_height_range gates playable-area checks
-- the same way. Terrain that sat near the top of a range EXCEEDS it after the x1.333 scale,
-- so the post-stretch RebuildBuildableGrid marked e.g. the underground floor around a
-- passage unbuildable -- and placing the elevator's underground construction site asserted
-- in C (HGE::FlattenTerrainInShape: z != nUnbuildableZ, the flatten target z was the
-- unbuildable sentinel). Scale both ranges by the same factor, rounding OUTWARD (floor the
-- bottom, ceil the top). Ranges are in METERS; the scale is a pure ratio, so meters scale by
-- the same mul/div. Deliberately NOT calling terrain.SetPassableHeight: vanilla only applies
-- it from the map-editor property handler, so calling it in-game would ADD a restriction
-- vanilla games don't have. Idempotent per map (flag stamp). MUST run before the stretch
-- branches' RebuildBuildableGrid.
-- measured_max is the measured final grid maximum when whole-map normalization was required.
-- It caps the declared upper range at the terrain ceiling instead of allowing the original
-- range endpoint's affine projection to extend beyond what the buildable grid can represent.
local function ScaleHeightRanges(map, mul, div, add_wu, measured_max)
	if cfg_bool("STRETCH_SCALE_HEIGHTS", true) ~= true then return false end
	local mapdata = map and map.mapdata
	if type(mapdata) ~= "table" or type(mul) ~= "number" or type(div) ~= "number" or div <= 0 then
		return false
	end
	if mapdata.SuperBigMapHeightRangesScaled == true then
		return false
	end
	-- Ranges are in METERS; the height transform is affine in world units
	-- (h' = h*mul/div + add_wu), so the meter transform is v*mul/div + add_wu/guim.
	add_wu = type(add_wu) == "number" and add_wu or 0
	local guim_v = Global("guim") or 1000
	local function scale_out(v, up)
		local scaled = (v * mul + 0.0) / div + (add_wu + 0.0) / guim_v
		return up and math.ceil(scaled) or math.floor(scaled)
	end
	-- Grid height units -> metres. The engine states the terrain ceiling as
	-- const.MaxTerrainHeight world units over const.TerrainHeightScale units per grid step.
	local measured_to
	if type(measured_max) == "number" and measured_max > 0 then
		local const_tbl = Global("const")
		local hscale = (type(const_tbl) == "table" and type(const_tbl.TerrainHeightScale) == "number"
			and const_tbl.TerrainHeightScale > 0) and const_tbl.TerrainHeightScale or 1
		measured_to = math.ceil((measured_max * hscale + 0.0) / guim_v)
	end
	local function scale_range(tag, range)
		if type(range) ~= "table" or type(range.from) ~= "number" or type(range.to) ~= "number" then
			return
		end
		local from0, to0 = range.from, range.to
		range.from = scale_out(from0, false)
		range.to = measured_to or scale_out(to0, true)
		if range.to <= range.from then range.to = range.from + 1 end
	end
	-- mapdata is a shared preset and survives Map destruction. Preserve the exact
	-- vanilla ranges so the next non-expanded game does not inherit stretched-height
	-- bounds from the previous expanded session.
	if mapdata.SuperBigMapOriginalHeightRangesCaptured ~= true then
		mapdata.SuperBigMapOriginalHeightRangesCaptured = true
		if type(mapdata.visible_height_range) == "table" then
			mapdata.SuperBigMapOriginalVisibleHeightFrom = mapdata.visible_height_range.from
			mapdata.SuperBigMapOriginalVisibleHeightTo = mapdata.visible_height_range.to
		end
		if type(mapdata.playable_height_range) == "table" then
			mapdata.SuperBigMapOriginalPlayableHeightFrom = mapdata.playable_height_range.from
			mapdata.SuperBigMapOriginalPlayableHeightTo = mapdata.playable_height_range.to
		end
	end
	scale_range("visible_height_range", mapdata.visible_height_range)
	scale_range("playable_height_range", mapdata.playable_height_range)
	-- Some engine paths read the range straight off the MAP object (Pathfinding
	-- GetPlayableAreaNearby reads map.playable_height_range); scale it too when it is a
	-- separate table (if it aliases mapdata's, the scale above already covered it).
	if type(map.playable_height_range) == "table" and map.playable_height_range ~= mapdata.playable_height_range then
		scale_range("map.playable_height_range", map.playable_height_range)
	end
	if type(map.visible_height_range) == "table" and map.visible_height_range ~= mapdata.visible_height_range then
		scale_range("map.visible_height_range", map.visible_height_range)
	end
	mapdata.SuperBigMapHeightRangesScaled = true
	return true
end

-- ---------------------------------------------------------------------------------------------
-- WHOLE-MAP HEIGHT NORMALIZATION
--
-- Version 738's surface transform normalized the full SOURCE height span into the available U16
-- range. Its one-metre floor leaves almost the entire range available for relief, avoiding the
-- visibly flattened mountains produced by reserving a five-metre floor.
local Z_FLOOR_WU = 1000

-- Resource raster shaping can leave the final THREE samples above the terrain that immediately
-- precedes them. These samples are rendered; repairing the earlier stretch grid cannot catch a
-- defect introduced by this later writer. Do not taper the map border: remove only a coherent positive
-- terminal step, by continuing its adjacent interior slope across those three samples.
-- Detection is read-only and orientation-independent; normal slopes, downward skirts, isolated
-- peaks, and every sample farther than three cells from the boundary remain untouched.
local function RepairRaisedTerminalHeightStrips(grid)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	local w, h = grid:size()
	if w < 16 or h < 16 then return false, { reason = "height grid too small", modified = 0 } end
	local mn, mx = Global("GridMinMax")(grid)
	local threshold = math.max(128, math.floor((mx - mn) * 0.002 + 0.5))
	local plans = {}
	local sides = {
		{ name = "left", n = h, x = 0, y = 0, dx = 1, dy = 0, ax = 0, ay = 1 },
		{ name = "right", n = h, x = w - 1, y = 0, dx = -1, dy = 0, ax = 0, ay = 1 },
		{ name = "top", n = w, x = 0, y = 0, dx = 0, dy = 1, ax = 1, ay = 0 },
		{ name = "bottom", n = w, x = 0, y = h - 1, dx = 0, dy = -1, ax = 1, ay = 0 },
	}
	for _, side in ipairs(sides) do
		local rows = {}
		for along = 0, side.n - 1 do
			local x, y = side.x + along * side.ax, side.y + along * side.ay
			local function at(depth) return grid:get(x + depth * side.dx, y + depth * side.dy) end
			local anchor = at(3)
			local slope = anchor - at(4) -- outward slope of the untouched interior
			local outer_slope = at(1) - at(2)
			local flank = math.max(1, math.abs(slope), math.abs(outer_slope), math.abs(at(4) - at(5)))
			local excess = at(2) - anchor - slope
			-- A true terminal strip has an abrupt entry followed by a smooth outer flank.
			local smooth_outer = math.abs(at(0) - at(1) - outer_slope) <= math.max(4, flank / 4)
			rows[along] = { x = x, y = y, anchor = anchor, slope = slope,
				weak = smooth_outer and excess > 8,
				strong = smooth_outer and excess >= threshold and excess >= flank * 4 }
		end
		local first, last, strong, misses
		local function finish()
			if first and strong >= 16 and last - first + 1 >= 32 then
				plans[#plans + 1] = { side = side, rows = rows, first = first, last = last }
			end
			first, last, strong, misses = nil, nil, 0, 0
		end
		finish()
		for along = 0, side.n - 1 do
			local row = rows[along]
			if row.weak then
				first, last, misses = first or along, along, 0
				if row.strong then strong = strong + 1 end
			elseif first then
				misses = misses + 1
				if misses >= 4 then finish() end
			end
		end
		finish()
	end
	local modified, max_drop, spans, dirty_regions = 0, 0, {}, {}
	for _, plan in ipairs(plans) do
		local side = plan.side
		spans[#spans + 1] = side.name .. ":" .. plan.first .. "-" .. plan.last
		local plan_modified = 0
		for along = plan.first, plan.last do
			local row = plan.rows[along]
			-- Fade the small tail residual to zero; no hard end-cap at the detection threshold.
			local t = math.min(1,
				plan.first == 0 and 1 or (along - plan.first) / 8.0,
				plan.last == side.n - 1 and 1 or (plan.last - along) / 8.0)
			local alpha = t * t * (3 - 2 * t)
			for depth = 0, 2 do
				local x, y = row.x + depth * side.dx, row.y + depth * side.dy
				local old = grid:get(x, y)
				local target = math.max(0, row.anchor + row.slope * (3 - depth))
				local drop = math.floor(math.max(0, old - target) * alpha + 0.5)
				if drop > 0 then
					grid:set(x, y, old - drop)
					modified = modified + 1
					plan_modified = plan_modified + 1
					max_drop = math.max(max_drop, drop)
				end
			end
		end
		if plan_modified > 0 then
			local x0, y0, x1, y1
			if side.name == "left" then
				x0, y0, x1, y1 = 0, plan.first, 3, plan.last + 1
			elseif side.name == "right" then
				x0, y0, x1, y1 = w - 3, plan.first, w, plan.last + 1
			elseif side.name == "top" then
				x0, y0, x1, y1 = plan.first, 0, plan.last + 1, 3
			else
				x0, y0, x1, y1 = plan.first, h - 3, plan.last + 1, h
			end
			dirty_regions[#dirty_regions + 1] = {
				source = "terminal", side = side.name,
				x0 = x0, y0 = y0, x1 = x1, y1 = y1,
			}
		end
	end
	return modified > 0, { reason = modified > 0 and "raised three-cell terminal strips lowered"
		or "no coherent raised terminal strip", modified = modified, max_drop = max_drop,
		width = 3, spans = table.concat(spans, ","), threshold = threshold,
		dirty_regions = dirty_regions }
end

-- A few vanilla height fields contain long one-cell discontinuities in their perimeter terrain.
-- Resampling makes those bad source edges much easier to see as striped vertical walls. Detect
-- coherent steps facing any grid edge within the two-sector outer ring. Qualified wide-ring tracks
-- are repaired on the vanilla grid before resampling; the immediate-edge destination pass still
-- performs version 839's complete translation and quintic interpolation. The central 16 x 16
-- sectors are never scanned, ordinary broken Rough Terrain cliffs fail the long/dense-track gate,
-- and version 738's affine transform still runs exactly once.
-- Read-only native prefilter. U16 differences/doubled flanks are exact in f32.
-- Export a superset (both edge directions) of the original scalar offers, sorted
-- back into perpendicular order. The scalar predicates/ties and ALL writes stay
-- in RepairInternalHeightStep; refinement never reuses these discovery indexes.
local function BuildHeightStepDiscoveryIndex(api, grid, axis, perp0, perp1, along_n,
		sample_step, max_width, threshold, with_offers, edge_sign)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	local required = { "IsComputeGrid", "GridRepack", "GridMulDivAdd", "GridAdd",
		"GridAbs", "GridMask", "GridCount", "GridForeach", "NewComputeGrid", "box", "point" }
	for _, key in ipairs(required) do
		if type(api[key]) ~= "function" then return nil, "native crease API unavailable: " .. key end
	end
	local format, bits = api.IsComputeGrid(grid)
	if tostring(format):lower() ~= "u" or bits ~= 16 then
		return nil, "native crease discovery requires U16 input"
	end
	local w, h = grid:size()
	local perp_n = axis == "x" and w or h
	if (axis ~= "x" and axis ~= "y") or along_n ~= (axis == "x" and h or w)
		or perp0 < 1 or perp1 > perp_n - 3 or sample_step < 1
		or (max_width ~= 1 and max_width ~= 3) or threshold < 2 then
		return nil, "invalid native crease discovery bounds"
	end
	if edge_sign ~= nil and (not with_offers or (edge_sign ~= 1 and edge_sign ~= -1)) then
		return nil, "invalid native crease edge direction"
	end
	local stats = { cells = 0, enumerated = 0, candidates = 0, sampled_rows = 0, copies = 0 }
	if perp1 < perp0 then return {}, stats end
	local owned, owned_set = {}, {}
	local function own(value)
		if not value or value == grid then return nil end
		if not owned_set[value] then owned_set[value] = true; owned[#owned + 1] = value end
		return value
	end
	local function work()
		local rows, row_seen, offers = {}, {}, {}
		local sampled_rows = math.floor((along_n - 1) / sample_step) + 1
		local span = math.min(perp_n - 1, perp1 + max_width + 1) - (perp0 - 1) + 1
		local sw, sh = axis == "x" and span or sampled_rows, axis == "x" and sampled_rows or span
		local sampled = own(grid:new_instance(sw, sh))
		if not sampled then return nil, "native crease sampled allocation failed" end
		-- Source uses exactly the old every-eighth row/column, never interpolated rows.
		-- Destination uses one contiguous slab copy per edge.
		if sample_step == 1 then
			local bounds = axis == "x" and api.box(perp0 - 1, 0, perp0 - 1 + span, along_n)
				or api.box(0, perp0 - 1, along_n, perp0 - 1 + span)
			sampled:copyrect(grid, bounds, api.point(0, 0)); stats.copies = 1
		else
			for i = 0, sampled_rows - 1 do
				local along = i * sample_step
				local bounds = axis == "x"
					and api.box(perp0 - 1, along, perp0 - 1 + span, along + 1)
					or api.box(along, perp0 - 1, along + 1, perp0 - 1 + span)
				local destination = axis == "x" and api.point(0, i) or api.point(i, 0)
				sampled:copyrect(grid, bounds, destination); stats.copies = stats.copies + 1
			end
		end
		stats.sampled_rows = sampled_rows
		for width = 1, max_width do
			local positions = math.min(perp1, perp_n - width - 2) - perp0 + 1
			if positions > 0 then
				local local_w = axis == "x" and positions or sampled_rows
				local local_h = axis == "x" and sampled_rows or positions
				local function operand(offset)
					local raw = own(grid:new_instance(local_w, local_h))
					if not raw then return nil end
					local bounds = axis == "x" and api.box(offset, 0, offset + positions, sampled_rows)
						or api.box(0, offset, sampled_rows, offset + positions)
					raw:copyrect(sampled, bounds, api.point(0, 0))
					return own(api.GridRepack(raw, "f", 32, true))
				end
				local v0, a, b, v3 = operand(0), operand(1), operand(width + 1), operand(width + 2)
				if not v0 or not a or not b or not v3 then return nil, "native crease operand allocation failed" end
				local flank0, flank1, magnitude = own(a:clone()), own(v3:clone()), own(b:clone())
				if not flank0 or not flank1 or not magnitude then return nil, "native crease clone failed" end
				api.GridMulDivAdd(v0, -1, 1, 0); api.GridAdd(flank0, v0); api.GridAbs(flank0)
				api.GridMulDivAdd(b, -1, 1, 0); api.GridAdd(flank1, b); api.GridAbs(flank1)
				api.GridMulDivAdd(a, -1, 1, 0); api.GridAdd(magnitude, a)
				local signed = with_offers and own(magnitude:clone())
				api.GridAbs(magnitude)
				local accepted, mask = own(api.NewComputeGrid(local_w, local_h, "f", 32)),
					own(api.NewComputeGrid(local_w, local_h, "f", 32))
				local doubled = own(magnitude:clone())
				if not accepted or not mask or not doubled then return nil, "native crease mask allocation failed" end
				-- Integer gaps make both inclusive/exclusive native lower bounds equivalent.
				api.GridMulDivAdd(doubled, 2, 1, 0)
				api.GridMask(doubled, accepted, 2 * threshold - 1, 2147483647)
				for _, flank in ipairs({ flank0, flank1 }) do
					local margin = own(magnitude:clone())
					if not margin then return nil, "native crease margin allocation failed" end
					api.GridMulDivAdd(flank, -2, 1, 0); api.GridAdd(margin, flank)
					-- Smallest possible margin is -131070. Keep mask thresholds unsigned-safe.
					api.GridMulDivAdd(margin, 2, 1, 262140)
					api.GridMask(margin, mask, 262139, 2147483647)
					api.GridMulDivAdd(accepted, mask, 1, 0)
				end
				local enumeration = magnitude
				if signed then
					-- U16 differences plus this bias are exact in f32, positive and
					-- nonzero. Export the already-tested sign/width/jump as well as
					-- the position, avoiding a second set of native height reads.
					api.GridMulDivAdd(signed, 1, 1, 65537)
					if edge_sign then
						-- Destination acceptance already requires the low side to
						-- face this edge. Reject the opposite sign in the native
						-- mask, before allocating Lua offers that cannot be used.
						-- Accepted jumps are >= threshold, so 65537 is never a
						-- boundary value (both native mask conventions agree).
						api.GridMask(signed, mask, edge_sign == 1 and 65537 or 1,
							edge_sign == 1 and 2147483647 or 65537)
						api.GridMulDivAdd(accepted, mask, 1, 0)
					end
					api.GridMulDivAdd(signed, accepted, 1, 0)
					enumeration = signed
				end
				api.GridMulDivAdd(magnitude, accepted, 1, 0)
				local expected = api.GridCount(magnitude, 1, 2147483647)
				local count, callback_error, emitted = 0, nil, {}
				api.GridForeach(enumeration, function(value, x, y)
					if callback_error then return end
					local signed_jump = signed and value - 65537 or value
					local jump = math.abs(signed_jump)
					if type(x) ~= "number" or type(y) ~= "number" or type(jump) ~= "number"
						or x ~= math.floor(x) or y ~= math.floor(y) or jump ~= math.floor(jump)
						or x < 0 or y < 0 or x >= local_w or y >= local_h
						or jump < threshold or jump > 65535 then
						callback_error = "native crease enumeration coordinate/value invalid"; return
					end
					local key = y * local_w + x
					if emitted[key] then callback_error = "duplicate native crease enumeration"; return end
					emitted[key] = true; count = count + 1
					local along = (axis == "x" and y or x) * sample_step
					local perp = perp0 + (axis == "x" and x or y)
					if signed then
						local offer_row = offers[along] or {}; offers[along] = offer_row
						local position = offer_row[perp] or {}; offer_row[perp] = position
						position[width] = signed_jump
					end
					local seen = row_seen[along]
					if not seen then seen = {}; row_seen[along] = seen; rows[along] = {} end
					if not seen[perp] then
						seen[perp] = true; rows[along][#rows[along] + 1] = perp
						stats.candidates = stats.candidates + 1
					end
				end, 1, 2147483647)
				if callback_error then return nil, callback_error end
				if type(expected) ~= "number" or count ~= expected then
					return nil, "native crease enumeration count mismatch"
				end
				stats.enumerated = stats.enumerated + count
				stats.cells = stats.cells + local_w * local_h
			end
		end
		for _, row in pairs(rows) do table.sort(row) end
		return rows, stats, offers
	end
	local ok, rows, detail, offers = pcall(work)
	local cleanup_error
	for i = #owned, 1, -1 do
		local freed, err = pcall(owned[i].free, owned[i])
		if not freed then cleanup_error = tostring(err) end
	end
	if not ok then return nil, tostring(rows) end
	if cleanup_error then return nil, "native crease cleanup failed: " .. cleanup_error end
	return rows, detail, offers
end

-- Batched translation of independent rows within ONE already-selected track.
-- No feather/refinement/track reordering. Caller feathers these rows immediately.
local function TranslateHeightTrack(api, grid, axis, before_edge, rows, maximum)
	if #rows==0 then return 0 end
	for _,name in ipairs({'NewComputeGrid','GridRepack',
		'GridFill','GridMulDivAdd','GridAdd','GridMask','GridClamp','box','point','IsComputeGrid'}) do
		if type(api[name])~='function' then return nil,'missing track translation API: '..name end
	end
	local format,bits=api.IsComputeGrid(grid)
	if tostring(format):lower()~='u' or bits~=16 then return nil,'track translation requires U16' end
	if (axis~='x' and axis~='y') or maximum<0 or maximum>65535 or maximum~=math.floor(maximum) then
		return nil,'invalid track translation axis or clamp'
	end
	local w,h=grid:size();local pn,an=axis=='x' and w or h,axis=='x' and h or w
	local p0,p1,a0,a1,modified=pn,0,an,0,0
	local last=-1
	for _,row in ipairs(rows) do
		if row.along<=last or row.along<0 or row.along>=an or row.lo<0 or row.hi>=pn
			or row.lo>row.hi or row.offset<=0 or row.offset>65535
			or row.along~=math.floor(row.along) or row.lo~=math.floor(row.lo)
			or row.hi~=math.floor(row.hi) or row.offset~=math.floor(row.offset)
			or (before_edge and row.lo~=0) or (not before_edge and row.hi~=pn-1) then
			return nil,'invalid or dependent track translation rows'
		end
		last=row.along;p0=math.min(p0,row.lo);p1=math.max(p1,row.hi)
		a0=math.min(a0,row.along);a1=math.max(a1,row.along)
		modified=modified+row.hi-row.lo+1
	end
	-- A qualified physical-edge track has many rows and a nontrivial edge strip.
	-- Singleton slabs use two-cell extents; padded cells retain their original heights.
	if p1==p0 then if p1<pn-1 then p1=p1+1 else p0=p0-1 end end
	if a1==a0 then if a1<an-1 then a1=a1+1 else a0=a0-1 end end
	local owned={}
	local function own(value)
		if value then owned[#owned+1]=value end
		return value
	end
	local function work()
		local pw,ah=p1-p0+1,a1-a0+1
		local lw,lh=axis=='x' and pw or ah,axis=='x' and ah or pw
		local x0,y0=axis=='x' and p0 or a0,axis=='x' and a0 or p0
		local raw=own(grid:new_instance(lw,lh))
		local boundary=own(api.NewComputeGrid(axis=='x' and 1 or ah,axis=='x' and ah or 1,'f',32))
		local offsets=own(api.NewComputeGrid(axis=='x' and 1 or ah,axis=='x' and ah or 1,'f',32))
		local ramp=own(api.NewComputeGrid(axis=='x' and pw or 1,axis=='x' and 1 or pw,'f',32))
		if not raw or not boundary or not offsets or not ramp then return nil,'track allocation failed' end
		raw:copyrect(grid,api.box(x0,y0,x0+lw,y0+lh),api.point(0,0))
		api.GridFill(boundary,131072);api.GridFill(offsets,0);api.GridFill(ramp,0)
		for p=0,pw-1 do ramp:set(axis=='x' and p or 0,axis=='x' and 0 or p,2*p) end
		for _,row in ipairs(rows) do
			local a=row.along-a0;local x,y=axis=='x' and 0 or a,axis=='x' and a or 0
			local bound=before_edge and (2*(row.hi-p0)+1) or (2*(row.lo-p0)-1)
			boundary:set(x,y,131072+bound);offsets:set(x,y,row.offset)
		end
		-- Replicate integer rows/columns by non-overlapping native copies, never
		-- resample the along-axis. Even nominally identity resampling can alter
		-- a large row's offset through native coordinate quantization.
		local function replicate(seed)
			local sw,sh=seed:size()
			local target=own(api.NewComputeGrid(lw,lh,'f',32))
			if not target then return nil end
			target:copyrect(seed,api.box(0,0,sw,sh),api.point(0,0))
			while sw<lw do
				local count=math.min(sw,lw-sw)
				target:copyrect(target,api.box(0,0,count,sh),api.point(sw,0));sw=sw+count
			end
			while sh<lh do
				local count=math.min(sh,lh-sh)
				target:copyrect(target,api.box(0,0,sw,count),api.point(0,sh));sh=sh+count
			end
			return target
		end
		local source=own(api.GridRepack(raw,'f',32,true))
		local margin=replicate(boundary)
		local delta=replicate(offsets)
		local coordinate=replicate(ramp)
		local mask=own(api.NewComputeGrid(lw,lh,'f',32))
		if not source or not margin or not delta or not coordinate or not mask then return nil,'track conversion failed' end
		if before_edge then
			api.GridMulDivAdd(coordinate,-1,1,0);api.GridAdd(margin,coordinate)
		else
			api.GridMulDivAdd(margin,-1,1,262144);api.GridAdd(margin,coordinate)
		end
		api.GridMask(margin,mask,131072,2147483647)
		api.GridMulDivAdd(delta,mask,1,0);api.GridAdd(source,delta)
		api.GridClamp(source,0,maximum)
		local result=own(api.GridRepack(source,format,bits,true))
		if not result then return nil,'track result conversion failed' end
		local rw,rh=result:size()
		if rw~=lw or rh~=lh then return nil,'track result dimensions changed' end
		grid:copyrect(result,api.box(0,0,lw,lh),api.point(x0,y0))
		return modified
	end
	local ok,value,err=pcall(work)
	for i=#owned,1,-1 do local freed,why=pcall(owned[i].free,owned[i]);if not freed then ok=false;value=why end end
	if not ok then return nil,tostring(value) end
	return value,err
end

local function RepairInternalHeightStep(grid, wide_ring_only)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	local GridMinMax = Global("GridMinMax")
	if type(GridMinMax) ~= "function" or not grid or type(grid.size) ~= "function"
		or type(grid.get) ~= "function" or type(grid.set) ~= "function" then
		return false, { reason = "height-grid access unavailable" }
	end
	local ok_size, w, h = pcall(grid.size, grid)
	if not ok_size or type(w) ~= "number" or type(h) ~= "number" or w < 8 or h < 2 then
		return false, { reason = "height grid too small" }
	end
	local ok_mm, mn, mx = pcall(GridMinMax, grid)
	if not ok_mm or type(mn) ~= "number" or type(mx) ~= "number" or mx <= mn then
		return false, { reason = "height range unavailable" }
	end


	local relief = mx - mn
	-- A source crease can be about 0.7-1.0% of total relief per cell. The former 2.5%
	-- threshold was therefore higher than the wall itself and guaranteed a no-op on that map.
	-- Once a source path satisfies the wide-ring coherence gate, smaller companion creases in
	-- the same vanilla perimeter field must remain discoverable too.  A 0.2%-relief one-cell
	-- step is still far above normal local gradients, while the long/dense/straight/flank tests
	-- below continue to reject ordinary Rough Terrain.  Keep v839's destination threshold exact.
	local threshold = wide_ring_only
		and math.max(128, math.floor(relief * 0.002 + 0.5))
		or math.max(256, math.floor(relief * 0.005 + 0.5))
	-- The expanded map has 20 sectors per side. Scan exactly the two outermost sector widths.
	-- Some maps also carry a second coherent defect farther inside the outer ring, hundreds of samples
	-- from the physical edge, which the former 64-cell skirt scan could never observe.
	local edge_margin = math.min(math.min(w, h) - 3,
		math.max(8, math.ceil(math.min(w, h) * 2 / 20)))
	-- Preserve the inexpensive full-resolution scan used by v839 beside the physical edge. The
	-- remainder of the two-sector ring is sampled every eight rows; a qualified sampled path is
	-- still refined on every individual row below.
	local near_margin = math.min(64, math.max(8, math.floor(math.min(w, h) / 192)))
	local wide_sample_step = 8
	-- The last eight samples are the engine's physical map-edge guard, not rendered terrain. A
	-- coherent sentinel transition there can dwarf the real source-skirt crease and must never be
	-- translated into the map. Source boundaries can resample tens of cells inward.
	local outer_guard = math.min(8, math.max(2, math.floor(math.min(w, h) / 1024)))
	local max_per_row = 6
	local max_row_gap = 4
	local tracks = {}
	local track_counts = { left = 0, right = 0, top = 0, bottom = 0 }
	local selected_tracks = {}
	local discovery_api = {}
	for _, key in ipairs({ "IsComputeGrid", "GridRepack", "GridMulDivAdd", "GridAdd",
		"GridAbs", "GridMask", "GridCount", "GridForeach", "NewComputeGrid", "box", "point",
		"GridFill", "GridClamp" }) do
		discovery_api[key] = Global(key)
	end
	local discovery_error, translation_error
	local discovery_stats = { cells = 0, enumerated = 0, candidates = 0, sampled_rows = 0, copies = 0 }
	local ticks = Global("GetPreciseTicks") or function() return 0 end

	-- Reuse immutable native-discovery exclusions only inside their complete domain
	-- and only until an earlier selected track touches the exact read neighbourhood.
	local function NewHeightStepRefinementGuide()
		local domains, writes_x, writes_y, empty = {}, {}, {}, {}
		local stats = { indexed = 0, live = 0, writes = 0 }
		local function register_domain(axis, edge, lo, hi, step, rows, offers)
			if step == 1 then domains[axis .. ":" .. edge] = { lo = lo, hi = hi, rows = rows, offers = offers } end
		end
		local function register_write(axis, along, lo, hi)
			local index = axis == "x" and writes_x or writes_y
			local row = index[along]
			if not row then row = {}; index[along] = row end
			row[#row + 1] = { lo, hi }
			stats.writes = stats.writes + 1
		end
		local function intersects(intervals, lo, hi)
			for _, interval in ipairs(intervals or empty) do
				if interval[1] <= hi and interval[2] >= lo then return true end
			end
			return false
		end
		local function candidates(track, along, lo, hi, last_read)
			local domain = domains[track.axis .. ":" .. track.edge]
			if not domain or lo < domain.lo or hi > domain.hi then
				stats.live = stats.live + 1; return false
			end
			local own = track.axis == "x" and writes_x or writes_y
			local cross = track.axis == "x" and writes_y or writes_x
			if intersects(own[along], lo - 1, last_read) then
				stats.live = stats.live + 1; return false
			end
			for perp = lo - 1, last_read do
				if intersects(cross[perp], along, along) then
					stats.live = stats.live + 1; return false
				end
			end
			stats.indexed = stats.indexed + 1
			return domain.rows[along] or empty, domain.offers and (domain.offers[along] or empty)
		end
		return { RegisterDomain = register_domain, RegisterWrite = register_write,
			Candidates = candidates, stats = stats }
	end
	-- HEIGHT_REFINEMENT_GUIDE_END
	-- Read-only scalar confirmation of a certified native discovery superset.
	-- Ordered perpendicular positions and width order preserve strict tie handling.
	local function RefineIndexedHeightStep(at, track, along, predicted, lo, hi, max_width, threshold, indexed, offers)
		if offers then
			-- The guide has proved that no prior translation/join touched ANY
			-- input of these exact native predicates. Reuse their signed widths
			-- and strict tie order instead of fetching the same heights again.
			local best_perp,best_width,best_distance,best_jump
			local before_edge=track.edge=="left" or track.edge=="top"
			for _,perp in ipairs(indexed) do
				if perp>hi then break end
				if perp>=lo then
					local position=offers[perp] or {}
					for width=1,max_width do
						local signed=position[width]
						if signed and (signed>0)==track.low_before and (signed>0)==before_edge then
							local jump,distance=math.abs(signed),math.abs(perp-predicted)
							if not best_distance or distance<best_distance or (distance==best_distance and jump>best_jump) then
								best_perp,best_width,best_distance,best_jump=perp,width,distance,jump
							end
						end
					end
				end
			end
			return best_perp,best_width
		end
		local cache = {}
		local function sample(perp)
			local value = cache[perp]
			if value == nil then
				value = at(track.axis, perp, along)
				if value == nil then cache[perp] = false else cache[perp] = value end
			end
			return value ~= false and value or nil
		end
		local before_edge = track.edge == "left" or track.edge == "top"
		local best_perp, best_width, best_distance, best_jump
		for _, perp in ipairs(indexed) do
			if perp > hi then break end
			if perp >= lo then
				for width = 1, max_width do
					local v0, a = sample(perp - 1), sample(perp)
					local b, v3 = sample(perp + width), sample(perp + width + 1)
					if type(v0) == "number" and type(a) == "number" and type(b) == "number"
						and type(v3) == "number" then
						local low_before = a < b
						local points_to_edge = (before_edge and low_before)
							or (not before_edge and not low_before)
						local jump = math.abs(b - a)
						local flank = math.max(math.abs(a - v0), math.abs(v3 - b), 1)
						local distance = math.abs(perp - predicted)
						if low_before == track.low_before and points_to_edge
							and jump >= threshold and jump >= flank * 2
							and (not best_distance or distance < best_distance
								or (distance == best_distance and jump > best_jump)) then
							best_perp, best_width = perp, width
							best_distance, best_jump = distance, jump
						end
					end
				end
			end
		end
		return best_perp, best_width
	end
	-- INDEXED_HEIGHT_REFINE_END
	local refinement_guide = not wide_ring_only and NewHeightStepRefinementGuide() or nil

	local function at(axis, perp, along)
		if axis == "x" then return grid:get(perp, along) end
		return grid:get(along, perp)
	end

	local function put(axis, perp, along, value)
		if axis == "x" then grid:set(perp, along, value) else grid:set(along, perp, value) end
	end

	local join_basis_cache = {}
	local function feather_join(axis, along, lo, hi)
		-- A quintic Hermite join preserves compatible endpoint slopes and has zero endpoint
		-- curvature. Blending unbounded extrapolated lines instead can turn opposing/steep
		-- endpoint slopes into an artificial peak inside this narrow band (15S67E edge spikes).
		-- Limit only those incompatible tangents: the equivalent Bezier controls must stay ordered,
		-- which guarantees a monotone join inside the endpoint height range. No wider rim is shaped.
		if hi - lo < 4 then return 0 end
		local v0, v0_prev = at(axis, lo, along), at(axis, lo - 1, along)
		local v1, v1_next = at(axis, hi, along), at(axis, hi + 1, along)
		if type(v0) ~= "number" or type(v0_prev) ~= "number"
			or type(v1) ~= "number" or type(v1_next) ~= "number" then return 0 end
		local slope0, slope1 = v0 - v0_prev, v1_next - v1
		local span, changed = hi - lo, 0
		local delta = v1 - v0
		local sign = delta < 0 and -1 or 1
		local m0, m1 = math.max(0, sign * slope0 * span), math.max(0, sign * slope1 * span)
		-- With zero endpoint curvature, the inner Bezier controls are v0+2*m0/5 and v1-2*m1/5.
		-- Keeping them ordered bounds the sum of the normalized tangents by 5*abs(delta)/2.
		local budget = math.abs(delta) * 2.5
		if m0 + m1 > budget then
			local scale = budget / (m0 + m1 + 0.0)
			m0, m1 = m0 * scale, m1 * scale
		end
		m0, m1 = sign * m0, sign * m1
		local lower, upper = math.min(v0, v1), math.max(v0, v1)
		-- These coefficients depend only on integer span and relative position.
		-- Preserve their original floating-point expressions and final evaluation order.
		local basis = join_basis_cache[span]
		if not basis then
			basis = {}
			for relative = 1, span - 1 do
				local t = (relative + 0.0) / span
				local t3 = t * t * t
				local t4, t5 = t3 * t, t3 * t * t
				basis[relative] = { 10 * t3 - 15 * t4 + 6 * t5,
					t - 6 * t3 + 8 * t4 - 3 * t5, -4 * t3 + 7 * t4 - 3 * t5 }
			end
			join_basis_cache[span] = basis
		end
		for p = lo + 1, hi - 1 do
			local coefficients = basis[p - lo]
			local value = math.floor(v0 + delta * coefficients[1]
				+ m0 * coefficients[2] + m1 * coefficients[3] + 0.5)
			put(axis, p, along, math.max(lower, math.min(upper, value)))
			changed = changed + 1
		end
		return changed
	end

	local function join_range(track, perp, width, low_perp)
		local join_lo, join_hi
		if track.edge == "left" or track.edge == "top" then
			join_lo = math.max(outer_guard + 1, perp - 6)
			-- The guard is a detection/preferred-join limit, not a no-write
			-- border: translation above already reaches the physical edge.
			-- Never stop inside the ramp and leave a notch next to the
			-- translated low endpoint. Retain every non-clipped join.
			join_lo = math.min(join_lo, low_perp)
			join_hi = math.min(track.perp_n - 2, perp + width + 12)
		else
			join_lo = math.max(1, perp - 12)
			join_hi = math.min(track.perp_n - outer_guard - 2, perp + width + 6)
			join_hi = math.max(join_hi, low_perp)
		end
		return join_lo, join_hi
	end

	local function quintic(t)
		t = math.max(0, math.min(1, t))
		return t * t * t * (t * (t * 6 - 15) + 10)
	end

	-- The seam's jump in another row, measured at a translated row's low and high cells.
	local function live_jump(track, row, along)
		local low = at(track.axis, row.low_perp, along)
		local high = at(track.axis, row.high_perp, along)
		if type(low) ~= "number" or type(high) ~= "number" then return 0 end
		return high - low
	end

	-- Repair one row outside a track's translated rows as a translated row would be repaired
	-- (low region raised by offset, then the same join), and keep alpha of that change.
	local function blend_row(track, along, row, offset, alpha)
		local axis, perp, width = track.axis, row.perp, row.width
		local before_edge = track.edge == "left" or track.edge == "top"
		local perp0 = before_edge and 0 or perp + width
		local perp1 = before_edge and perp or track.perp_n - 1
		local join_lo, join_hi = join_range(track, perp, width, row.low_perp)
		local lo, hi = math.min(perp0, join_lo), math.max(perp1, join_hi)
		local original = {}
		for p = lo, hi do original[p] = at(axis, p, along) end
		for p = perp0, perp1 do put(axis, p, along, math.min(mx, original[p] + offset)) end
		feather_join(axis, along, join_lo, join_hi)
		local changed = 0
		for p = lo, hi do
			local full = at(axis, p, along)
			local value = math.floor(original[p] + (full - original[p]) * alpha + 0.5)
			if value ~= full then put(axis, p, along, value) end
			if value ~= original[p] then changed = changed + 1 end
		end
		refinement_guide.RegisterWrite(axis, along, math.min(perp0, join_lo + 1),
			math.max(perp1, join_hi - 1))
		return changed
	end

	local function offer_candidate(row, axis, perp, width, edge, low_before, jump)
		-- Collapse several adjacent samples from the same cliff face to its strongest edge.
		for i = 1, #row do
			if row[i].edge == edge and math.abs(row[i].perp - perp) <= 3 then
				if jump > row[i].jump then
					row[i] = {
						axis = axis, perp = perp, width = width, edge = edge,
						low_before = low_before, jump = jump,
					}
				end
				return
			end
		end
		row[#row + 1] = {
			axis = axis, perp = perp, width = width, edge = edge,
			low_before = low_before, jump = jump,
		}
		table.sort(row, function(a, b) return a.jump > b.jump end)
		if #row > max_per_row then row[#row] = nil end
	end

	local function scan_line_range(row, axis, along, perp0, perp1, edge)
		if perp1 < perp0 then return end
		local max_width = wide_ring_only and 1 or 3
		local v0, a = at(axis, perp0 - 1, along), at(axis, perp0, along)
		local n1, n2 = at(axis, perp0 + 1, along), at(axis, perp0 + 2, along)
		local n3, n4
		if not wide_ring_only then
			n3, n4 = at(axis, perp0 + 3, along), at(axis, perp0 + 4, along)
		end
		for perp = perp0, perp1 do
			-- Bilinear resampling spreads a one-source-cell step across two destination cells at
			-- 6144 -> 8192. Inspect spans through three cells so two half-jumps at a resampled
			-- x=8160/8161 boundary are evaluated as the original coherent discontinuity. Endpoint
			-- flanks still reject an ordinary sustained slope. On the vanilla-size source pass the
			-- discontinuity is still one cell wide, so wider probes only waste startup time.
			for width = 1, max_width do
				local b, v3
				if width == 1 then b, v3 = n1, n2
				elseif width == 2 then b, v3 = n2, n3
				else b, v3 = n3, n4 end
				if type(v0) == "number" and type(a) == "number" and type(b) == "number"
					and type(v3) == "number" then
					local jump = math.abs(b - a)
					local flank = math.max(math.abs(a - v0), math.abs(v3 - b), 1)
					local low_before = a < b
					local before_edge = edge == "left" or edge == "top"
					local low_points_to_edge = (before_edge and low_before)
						or (not before_edge and not low_before)
					-- Wide-ring discovery is sign agnostic: a resampling defect may be either a
					-- depressed or a raised strip.  The immediate physical-edge pass retains the
					-- proven v839 rule (only translate a lower region toward its adjacent edge).
					if (wide_ring_only or low_points_to_edge)
						and jump >= threshold and jump >= flank * 2 then
						offer_candidate(row, axis, perp, width, edge, low_before, jump)
					end
				end
			end
			-- Samples are local to this read-only invocation. The next refinement call
			-- observes any height writes made by a previously repaired track.
			if perp < perp1 then
				v0, a, n1 = a, n1, n2
				if wide_ring_only then n2 = at(axis, perp + 3, along)
				else n2, n3, n4 = n3, n4, at(axis, perp + 5, along) end
			end
		end
	end

	local function collect_axis(axis, perp_n, along_n, before_edge, after_edge,
			before_perp0, before_perp1, after_perp0, after_perp1, sample_step)
		if discovery_error then return end
		local active = {}
		sample_step = math.max(1, sample_step or 1)
		local function index(lo, hi, edge)
			local rows, detail, offers = BuildHeightStepDiscoveryIndex(discovery_api, grid, axis,
				lo, hi, along_n, sample_step, wide_ring_only and 1 or 3, threshold, not wide_ring_only,
				not wide_ring_only and ((edge == "left" or edge == "top") and 1 or -1) or nil)
			if not rows then discovery_error = tostring(detail); return nil end
			for key in pairs(discovery_stats) do
				discovery_stats[key] = discovery_stats[key] + (detail[key] or 0)
			end
			return rows, offers
		end
		local before, before_offers = index(before_perp0, before_perp1, before_edge)
		if not before then return end
		local after, after_offers = index(after_perp0, after_perp1, after_edge)
		if not after then return end
		if refinement_guide then
			refinement_guide.RegisterDomain(axis, before_edge, before_perp0, before_perp1, sample_step, before, before_offers)
			refinement_guide.RegisterDomain(axis, after_edge, after_perp0, after_perp1, sample_step, after, after_offers)
		end
		local function accept(row, along, perp, edge, offers)
			local position = offers and offers[along] and offers[along][perp]
			if not position then scan_line_range(row, axis, along, perp, perp, edge); return end
			for width = 1, 3 do
				local jump = position[width]
				if jump then
					local low_before = jump > 0
					if low_before == (edge == "left" or edge == "top") then
						offer_candidate(row, axis, perp, width, edge, low_before, math.abs(jump))
					end
				end
			end
		end
		for along = 0, along_n - 1, sample_step do
			local row = {}
			-- Exact scalar acceptance, width order and edge order are unchanged. Only
			-- positions proven unable to offer any width are omitted by the native index.
			for _, perp in ipairs(before[along] or {}) do
				accept(row, along, perp, before_edge, before_offers)
			end
			for _, perp in ipairs(after[along] or {}) do
				accept(row, along, perp, after_edge, after_offers)
			end

			local used = {}
			for _, candidate in ipairs(row) do
				local best_i, best_distance
				for i, track in ipairs(active) do
					if not used[i] and candidate.edge == track.edge
						and candidate.low_before == track.low_before
						and along - track.last_along <= max_row_gap * sample_step then
						local distance = math.abs(candidate.perp - track.last_perp)
						-- Wide-ring discovery is deliberately grid-aligned: inherited height-field seams
						-- stay almost fixed in the perpendicular coordinate. Do not let a sampled path
						-- wander onto a neighbouring natural contour between eight-row samples.
						local allowed_distance = sample_step > 1 and 3
							or 5 * (along - track.last_along)
						if distance <= allowed_distance
							and (not best_distance or distance < best_distance) then
							best_i, best_distance = i, distance
						end
					end
				end
				local track = best_i and active[best_i] or nil
				if not track then
					track = {
						axis = axis, edge = candidate.edge, low_before = candidate.low_before,
							perp_n = perp_n, along_n = along_n,
							sample_step = sample_step,
						first_along = along, last_along = along,
						last_perp = candidate.perp, count = 0,
						sum_jump = 0, max_jump = 0, points = {},
					}
					tracks[#tracks + 1] = track
					track_counts[candidate.edge] = track_counts[candidate.edge] + 1
					active[#active + 1] = track
					best_i = #active
				end
				used[best_i] = true
				track.last_along, track.last_perp = along, candidate.perp
				track.count = track.count + 1
				track.sum_jump = track.sum_jump + candidate.jump
				track.max_jump = math.max(track.max_jump, candidate.jump)
				track.points[#track.points + 1] = {
					perp = candidate.perp, width = candidate.width,
					along = along, jump = candidate.jump,
				}
			end

			local still_active = {}
			for _, track in ipairs(active) do
				if along - track.last_along <= max_row_gap * sample_step then
					still_active[#still_active + 1] = track
				end
			end
			active = still_active
		end
	end

	local function refine_step(track, along, predicted)
		local before_edge = track.edge == "left" or track.edge == "top"
		local lo = math.max(1, predicted - 6)
		local hi = math.min(track.perp_n - 3, predicted + 6)
		local best_perp, best_width, best_distance, best_jump
		if hi < lo then return nil, nil end
		local max_width = wide_ring_only and 1 or 3
		-- The native superset remains usable only where every influencing height is
		-- unchanged. Intersecting earlier translations/joins require live refinement.
		local indexed,offers
		if refinement_guide then indexed,offers=refinement_guide.Candidates(track, along,
			lo, hi, hi + max_width + 1) end
		if indexed then
			return RefineIndexedHeightStep(at, track, along, predicted, lo, hi, max_width, threshold, indexed, offers)
		end
		local v0, a = at(track.axis, lo - 1, along), at(track.axis, lo, along)
		local n1, n2 = at(track.axis, lo + 1, along), at(track.axis, lo + 2, along)
		local n3, n4
		if not wide_ring_only then
			n3, n4 = at(track.axis, lo + 3, along), at(track.axis, lo + 4, along)
		end
		for perp = lo, hi do
			-- Source discovery admits only the real one-cell discontinuity.  Allowing the
			-- validation pass to widen it to three cells moved the recorded edge outward and
			-- caused every later source-qualified repair to leave the actual wall untouched.
			for width = 1, max_width do
				local b, v3
				if width == 1 then b, v3 = n1, n2
				elseif width == 2 then b, v3 = n2, n3
				else b, v3 = n3, n4 end
				if type(v0) == "number" and type(a) == "number" and type(b) == "number"
					and type(v3) == "number" then
					local low_before = a < b
					local points_to_edge = (before_edge and low_before)
						or (not before_edge and not low_before)
					local jump = math.abs(b - a)
					local flank = math.max(math.abs(a - v0), math.abs(v3 - b), 1)
					local distance = math.abs(perp - predicted)
					-- Interpolated gaps must satisfy the identical directional, contrast, and flank
					-- tests as stored candidates. Choosing an arbitrary stronger outward drop here
					-- could extend a repaired strip to a neighbouring natural contour.
					local direction_matches = low_before == track.low_before
					if direction_matches and (wide_ring_only or points_to_edge)
						and jump >= threshold and jump >= flank * 2
						and (not best_distance or distance < best_distance
							or (distance == best_distance and jump > best_jump)) then
						best_perp, best_width = perp, width
						best_distance, best_jump = distance, jump
					end
				end
			end
			-- Samples are local to this read-only invocation. The next refinement call
			-- observes any height writes made by a previously repaired track.
			if perp < hi then
				v0, a, n1 = a, n1, n2
				if wide_ring_only then n2 = at(track.axis, perp + 3, along)
				else n2, n3, n4 = n3, n4, at(track.axis, perp + 5, along) end
			end
		end
		return best_perp, best_width
	end

	local function validate_sampled_track(track)
		if (track.sample_step or 1) <= 1 then return end
		local predictions = {}
		local function add_prediction(along, perp, width, jump)
			if along >= 0 and along < track.along_n then
				predictions[#predictions + 1] = {
					along = along, perp = perp, width = width, jump = jump,
				}
			end
		end
		for i, point in ipairs(track.points) do
			add_prediction(point.along, point.perp, point.width, point.jump)
			local next_point = track.points[i + 1]
			if next_point then
				local gap = next_point.along - point.along
				for da = 1, gap - 1 do
					local t = (da + 0.0) / gap
					add_prediction(point.along + da,
						math.floor(point.perp + (next_point.perp - point.perp) * t + 0.5),
						math.floor(point.width + (next_point.width - point.width) * t + 0.5),
						math.floor(point.jump + (next_point.jump - point.jump) * t + 0.5))
				end
			end
		end
		local validated = {}
		local function validated_point(along, predicted)
			local perp, width = refine_step(track, along, predicted)
			if not perp then return end
			local a = at(track.axis, perp, along)
			local b = at(track.axis, perp + width, along)
			return { along = along, perp = perp, width = width, jump = math.abs(b - a) }
		end
		for _, prediction in ipairs(predictions) do
			local point = validated_point(prediction.along, prediction.perp)
			if point then validated[#validated + 1] = point end
		end

		-- A sampled endpoint may fall just before a taper where only the two/three-cell validation
		-- probe still sees the inherited step. Walk outward until four consecutive rows fail instead
		-- of leaving a short segment-end cap after the last width-one hit.
		if #validated > 0 then
			local prefix, first = {}, validated[1]
			local misses = 0
			for delta = 1, track.sample_step * 4 do
				local along = first.along - delta
				if along < 0 then break end
				local point = validated_point(along, first.perp)
				if point then
					prefix[#prefix + 1] = point
					misses = 0
				else
					misses = misses + 1
					if misses >= 4 then break end
				end
			end
			for i = 1, #prefix do table.insert(validated, 1, prefix[i]) end

			local last = validated[#validated]
			misses = 0
			for delta = 1, track.sample_step * 4 do
				local along = last.along + delta
				if along >= track.along_n then break end
				local point = validated_point(along, last.perp)
				if point then
					validated[#validated + 1] = point
					misses = 0
				else
					misses = misses + 1
					if misses >= 4 then break end
				end
			end
		end

		local sum_jump, max_jump = 0, 0
		for _, point in ipairs(validated) do
			sum_jump = sum_jump + point.jump
			max_jump = math.max(max_jump, point.jump)
		end
		track.points = validated
		track.count = #validated
		track.sum_jump = sum_jump
		track.max_jump = max_jump
		track.sample_step = 1
		if #validated > 0 then
			track.first_along = validated[1].along
			track.last_along = validated[#validated].along
			track.last_perp = validated[#validated].perp
		end
	end

	local pause = Global("PauseInfiniteLoopDetection")
	local resume = Global("ResumeInfiniteLoopDetection")
	if type(pause) == "function" then pcall(pause, "SBMInternalHeightStepRepair") end
	local ok_repair, repair_err = pcall(function()
		-- X scans catch left/right edge-facing walls; transposed Y scans catch top/bottom walls.
		-- Keep v839's full-resolution near-edge pass, then coarsely discover paths in the rest of
		-- the two-sector ring. Every accepted coarse path is refined per-row before it can write.
		local function collect_ring(axis, perp_n, along_n, before_edge, after_edge)
			if not wide_ring_only then
				collect_axis(axis, perp_n, along_n, before_edge, after_edge,
					outer_guard, math.min(near_margin, perp_n - 3),
					math.max(1, perp_n - near_margin - 2),
					perp_n - outer_guard - 3, 1)
			elseif edge_margin > near_margin + 4 then
				collect_axis(axis, perp_n, along_n, before_edge, after_edge,
					near_margin + 1, math.min(edge_margin, perp_n - 3),
					math.max(1, perp_n - edge_margin - 2),
					perp_n - near_margin - 3, wide_sample_step)
			end
		end
		local phase_started = ticks()
		collect_ring("x", w, h, "left", "right")
		collect_ring("y", h, w, "top", "bottom")
		discovery_stats.discovery_ms = ticks() - phase_started
		phase_started = ticks()
		if discovery_error then return end -- No qualification or height writes on failure.
		if refinement_guide then discovery_stats.refinement = refinement_guide.stats end

		local qualified = {}
		for _, track in ipairs(tracks) do
			local coarse_span = track.last_along - track.first_along + 1
			local coarse_min_perp, coarse_max_perp
			for _, point in ipairs(track.points) do
				coarse_min_perp = not coarse_min_perp and point.perp
					or math.min(coarse_min_perp, point.perp)
				coarse_max_perp = not coarse_max_perp and point.perp
					or math.max(coarse_max_perp, point.perp)
			end
			local coarse_perp_span = (coarse_max_perp or 0) - (coarse_min_perp or 0)
			local coarse_straight = not wide_ring_only
				or coarse_perp_span <= math.max(3, math.floor(coarse_span / 100))
			-- Coarse discovery is read-only. Before a wide-ring path can write anything, rescan its
			-- complete physical span and require the same per-row contrast/direction test as v839.
			if coarse_straight then validate_sampled_track(track) end
			local span = track.last_along - track.first_along + 1
			local samples_in_span = math.floor((span - 1) / track.sample_step) + 1
			-- This runtime performs integer division for int/int. Promote explicitly: otherwise a
			-- real 1,192-of-1,194-cell boundary track reads as density ZERO and is discarded.
			local dense = samples_in_span > 0
				and (track.count + 0.0) / samples_in_span or 0
			local average = track.count > 0 and track.sum_jump / track.count or 0
			-- A span-based detector also sees short steep pieces of ordinary outer mountains. Only
			-- a long, dense line is the inherited source-grid boundary that can become the user's
			-- segmented wall. This retains the long coherent perimeter runs while rejecting the
			-- 1,200+ short fragments found by the first multi-cell candidate.
			local min_span = math.max(96, math.floor(track.along_n / 50))
			local min_count = math.max(8, math.ceil(min_span / track.sample_step))
			local min_perp, max_perp
			for _, point in ipairs(track.points) do
				min_perp = not min_perp and point.perp or math.min(min_perp, point.perp)
				max_perp = not max_perp and point.perp or math.max(max_perp, point.perp)
			end
			local perp_span = (max_perp or 0) - (min_perp or 0)
			local straight = not wide_ring_only
				or perp_span <= math.max(3, math.floor(span / 100))
			if coarse_straight and straight and track.count >= min_count and dense >= 0.95
				and average >= threshold * 1.25 and track.max_jump >= threshold * 1.75 then
				track.score = track.sum_jump * dense
				qualified[#qualified + 1] = track
			end
		end
		discovery_stats.qualification_ms = ticks() - phase_started
		if #qualified == 0 then return end
		if not wide_ring_only then
			-- Where two vanilla seam lines run side by side (about eleven cells apart), repair the
			-- one deeper inside the map first. Its translation lifts both sides of the outer seam
			-- and its join stops short of it; the outer join then only smooths an inner seam
			-- that is already repaired. The other way round, the outer join ramped the inner seam
			-- in some rows and the inner track lifted it in the next (17S11W: 569 units).
			for _, track in ipairs(qualified) do
				local counts, perps, line, best = {}, {}, nil, -1
				for _, point in ipairs(track.points) do
					if not counts[point.perp] then perps[#perps + 1] = point.perp end
					counts[point.perp] = (counts[point.perp] or 0) + 1
				end
				table.sort(perps)
				for _, perp in ipairs(perps) do
					local pair = counts[perp] + (counts[perp + 1] or 0)
					if pair > best then line, best = perp, pair end
				end
				track.line = line
				track.depth = (track.edge == "left" or track.edge == "top") and line
					or track.perp_n - 1 - line
			end
			table.sort(qualified, function(a, b)
				if a.depth ~= b.depth then return a.depth > b.depth end
				return a.score > b.score
			end)
			-- Resampling puts a vanilla seam in the same destination cells in every row, but the
			-- contrast test picks among equally good cells: about half the rows chose 8159-8162 and
			-- half 8160-8163, which shifted the translated strip and the join band by a cell from
			-- row to row and left streaks of up to 255 units across repaired strips. Translate and
			-- join every row of a seam line with one span, the smallest one containing the spans
			-- that at least a tenth of its on-line detections use (tracks on one line share it).
			local groups, order = {}, {}
			for _, track in ipairs(qualified) do
				local key = track.axis .. ":" .. track.edge .. ":" .. track.line
				local group = groups[key]
				if not group then
					group = { n = 0, starts = {}, ends = {} }
					groups[key] = group
					order[#order + 1] = key
				end
				for _, point in ipairs(track.points) do
					if point.perp >= track.line - 1 and point.perp <= track.line + 2 then
						local e = point.perp + point.width
						group.n = group.n + 1
						group.starts[point.perp] = (group.starts[point.perp] or 0) + 1
						group.ends[e] = (group.ends[e] or 0) + 1
					end
				end
				track.span_group = group
			end
			for _, key in ipairs(order) do
				local group = groups[key]
				for perp, count in pairs(group.starts) do
					if count * 10 >= group.n and (not group.first or perp < group.first) then
						group.first = perp
					end
				end
				for e, count in pairs(group.ends) do
					if count * 10 >= group.n and (not group.last or e > group.last) then
						group.last = e
					end
				end
			end
		else
			table.sort(qualified, function(a, b) return a.score > b.score end)
		end
		-- The length/density/average/max gate above reduces the first multi-cell attempt's 1,249
		-- fragments to a small coherent boundary cohort. Keep all of those tracks: a
		-- second relative-score cutoff discarded a real bottom segment and left a 1,171-cell wall.
		selected_tracks = qualified
		phase_started = ticks()

		for _, selected in ipairs(selected_tracks) do
			-- Fill short detection gaps so the translated region cannot retain isolated wall stripes.
			local points = {}
			local first_point = selected.points[1]
			if first_point and selected.sample_step > 1 then
				for along = math.max(0, first_point.along - selected.sample_step + 1),
						first_point.along - 1 do
					points[#points + 1] = {
						perp = first_point.perp, width = first_point.width,
						along = along, jump = first_point.jump,
					}
				end
			end
			for i, point in ipairs(selected.points) do
				points[#points + 1] = point
				local next_point = selected.points[i + 1]
				if next_point and next_point.along > point.along + 1 then
					local gap = next_point.along - point.along
					for da = 1, gap - 1 do
						local t = (da + 0.0) / gap
						points[#points + 1] = {
							perp = math.floor(point.perp
								+ (next_point.perp - point.perp) * t + 0.5),
							width = math.floor(point.width
								+ (next_point.width - point.width) * t + 0.5),
							along = point.along + da,
							jump = math.floor(point.jump
								+ (next_point.jump - point.jump) * t + 0.5),
						}
					end
				end
			end
			local last_point = selected.points[#selected.points]
			if last_point and selected.sample_step > 1 then
				for along = last_point.along + 1,
						math.min(selected.along_n - 1,
							last_point.along + selected.sample_step - 1) do
					points[#points + 1] = {
						perp = last_point.perp, width = last_point.width,
						along = along, jump = last_point.jump,
					}
				end
			end

			local modified, detected, extended = 0, 0, 0
			local translation_rows = {}
			local min_offset, max_offset
			for _, point in ipairs(points) do
				local along = point.along
				local perp, width = refine_step(selected, along, point.perp)
				if perp then
					local before_edge = selected.edge == "left" or selected.edge == "top"
					-- Wide discovery is sign agnostic, so derive the low/high samples from
					-- the measured boundary direction instead of assuming the low side is
					-- always the side facing the physical edge.  The near-edge write pass
					-- has already admitted only that direction, making this equivalent there.
					local low_perp = selected.low_before and perp or perp + width
					local high_perp = selected.low_before and perp + width or perp
					local low = at(selected.axis, low_perp, along)
					local high = at(selected.axis, high_perp, along)
					if type(low) == "number" and type(high) == "number" and high > low then
						local offset = high - low
						min_offset = not min_offset and offset or math.min(min_offset, offset)
						max_offset = not max_offset and offset or math.max(max_offset, offset)
						detected = detected + 1
						-- Wide-ring discovery is read-only here.  Its qualified tracks are repaired by
						-- RepairQualifiedSourceHeightSteps after this detector returns; the immediate
						-- physical-edge path below retains v839's destination behavior.
						if not wide_ring_only then
							-- Translate the low region. The feather below then replaces the inherited
							-- resampling ramp and a few samples on both sides with a slope-matched join.
							local perp0 = before_edge and 0 or perp + width
							local perp1 = before_edge and perp or selected.perp_n - 1
							local row = { along = along, lo = perp0, hi = perp1, offset = offset,
								perp = perp, width = width, low_perp = low_perp, high_perp = high_perp }
							translation_rows[#translation_rows + 1] = row
							row.join_lo, row.join_hi = join_range(selected, perp, width, low_perp)
						end
					end
				end
			end
			-- A vanilla seam stays on one grid line, which resampling spreads over two adjacent cells.
			-- A steep natural slope passes the three-cell contrast test too (its jump is three
			-- flanks), so a track can wander off its seam onto one, and some short tracks follow
			-- nothing else. At 39S130W's right edge the off-line tail of a 3,797-row seam also
			-- smeared the stronger seam beside it in alternate rows: walls of up to 1,873 units.
			-- Translate only the rows on the track's dominant line pair; the rows between them are
			-- filled below, and a track whose line alone no longer qualifies is left untouched.
			if not wide_ring_only and #translation_rows > 0 then
				local counts, perps, line, best = {}, {}, nil, -1
				for _, row in ipairs(translation_rows) do
					if not counts[row.perp] then perps[#perps + 1] = row.perp end
					counts[row.perp] = (counts[row.perp] or 0) + 1
				end
				table.sort(perps)
				for _, perp in ipairs(perps) do
					local pair = counts[perp] + (counts[perp + 1] or 0)
					if pair > best then line, best = perp, pair end
				end
				local kept = {}
				for _, row in ipairs(translation_rows) do
					if row.perp >= line - 1 and row.perp <= line + 2 then kept[#kept + 1] = row end
				end
				local min_count = math.max(8, math.max(96, math.floor(selected.along_n / 50)))
				local span = #kept > 0 and kept[#kept].along - kept[1].along + 1 or 0
				if #kept < min_count or (#kept + 0.0) / span < 0.95 then kept = {} end
				selected.off_line = #translation_rows - #kept
				translation_rows = kept
				local group = selected.span_group
				if #translation_rows > 0 and group and group.first and group.last then
					local perp, width = group.first, group.last - group.first
					local before_edge = selected.edge == "left" or selected.edge == "top"
					local low_perp = selected.low_before and perp or perp + width
					local high_perp = selected.low_before and perp + width or perp
					local join_lo, join_hi = join_range(selected, perp, width, low_perp)
					for i, row in ipairs(translation_rows) do
						local low = at(selected.axis, low_perp, row.along)
						local high = at(selected.axis, high_perp, row.along)
						translation_rows[i] = { along = row.along,
							lo = before_edge and 0 or perp + width,
							hi = before_edge and perp or selected.perp_n - 1,
							offset = (type(low) == "number" and type(high) == "number") and high - low or 0,
							perp = perp, width = width, low_perp = low_perp, high_perp = high_perp,
							join_lo = join_lo, join_hi = join_hi }
					end
				end
			end
			if #translation_rows > 0 then
				-- Refinement and joins read only their own along-row. Batch translations
				-- within this selected track, then finish every original join before the
				-- next track can refine against the live, already-repaired grid.
				-- A row whose span is not a step there (rare) keeps the join alone, below.
				local raised, level = {}, {}
				for _, row in ipairs(translation_rows) do
					if row.offset > 0 then raised[#raised + 1] = row else level[#level + 1] = row end
				end
				local call_ok, count, err = pcall(TranslateHeightTrack, discovery_api, grid, selected.axis,
					selected.edge == "left" or selected.edge == "top", raised, mx)
				if not call_ok or not count then
					translation_error = tostring(call_ok and err or count); return
				end
				modified = modified + count
				for _, row in ipairs(raised) do
					modified = modified + feather_join(selected.axis, row.along, row.join_lo, row.join_hi)
					-- Include the whole possible join, even when clipping/no-op values made
					-- fewer writes. Never reuse pre-write exclusions for a later crossing track.
					refinement_guide.RegisterWrite(selected.axis, row.along,
						math.min(row.lo, row.join_lo + 1), math.max(row.hi, row.join_hi - 1))
				end
				for _, row in ipairs(level) do
					modified = modified + blend_row(selected, row.along, row, 0, 1)
				end
				-- The contrast test loses a fading seam while it is still about a threshold high, and
				-- skips rows where it dips inside the track (as does the line test above). Stopping
				-- the translation there left a perpendicular wall across the edge strip (39S130W A0:
				-- 289 units, every track end on that map 190-280). Follow the seam's live jump at the
				-- nearest translated row's position instead: repair skipped rows fully; beyond each
				-- end keep the full repair while the seam stays above half the threshold (one taper
				-- at most), then blend it out over another taper. Away from the track the offset
				-- only ever shrinks; where it reaches zero the join still fades out on schedule, as
				-- stopping there left a wall of its own.
				local first, last = translation_rows[1], translation_rows[#translation_rows]
				local taper = math.min(32, math.max(16, math.floor((last.along - first.along + 1) / 6)))
				for i = 2, #translation_rows do
					local a, b = translation_rows[i - 1], translation_rows[i]
					for along = a.along + 1, b.along - 1 do
						local near = along - a.along <= b.along - along and a or b
						local offset = math.min(live_jump(selected, near, along), math.max(a.offset, b.offset))
						modified = modified + blend_row(selected, along, near, math.max(0, offset), 1)
						extended = extended + 1
					end
				end
				for _, dir in ipairs({ -1, 1 }) do
					local row = dir < 0 and first or last
					local offset, fade_from = row.offset, nil
					for k = 1, 2 * taper do
						local along = row.along + dir * k
						if along < 0 or along >= selected.along_n then break end
						offset = math.min(offset, math.max(0, live_jump(selected, row, along)))
						if not fade_from and (k > taper or offset * 2 < threshold) then fade_from = k - 1 end
						local alpha = fade_from and 1 - quintic((k - fade_from) / (taper + 0.0)) or 1
						if alpha <= 0 then break end
						modified = modified + blend_row(selected, along, row, offset, alpha)
						extended = extended + 1
					end
				end
			end
			selected.modified = modified
			selected.extended = extended
			selected.detected = detected
			selected.min_offset = min_offset
			selected.max_offset = max_offset
		end
		selected_tracks[1].qualified = #qualified
		discovery_stats.application_ms = ticks() - phase_started
	end)
	if type(resume) == "function" then pcall(resume, "SBMInternalHeightStepRepair") end
	if translation_error then
		return false, { reason = "native crease translation failed", error = translation_error,
			error_stage = "native crease translation" }, nil, discovery_stats
	end
	if discovery_error then
		return false, { reason = "native crease discovery failed", error = discovery_error }, nil, discovery_stats
	end
	if not ok_repair then
		return false, { reason = tostring(repair_err), threshold = threshold, min = mn, max = mx }
	end

	local modified, detected, extended, off_line = 0, 0, 0, 0
	local edges, axes = {}, {}
	local min_offset, max_offset
	for _, selected in ipairs(selected_tracks) do
		modified = modified + (selected.modified or 0)
		detected = detected + (selected.detected or 0)
		extended = extended + (selected.extended or 0)
		off_line = off_line + (selected.off_line or 0)
		edges[#edges + 1] = selected.edge
		axes[#axes + 1] = selected.axis
		if selected.min_offset then
			min_offset = not min_offset and selected.min_offset
				or math.min(min_offset, selected.min_offset)
			max_offset = not max_offset and selected.max_offset
				or math.max(max_offset, selected.max_offset)
		end
	end
	if (wide_ring_only and detected <= 0) or (not wide_ring_only and modified <= 0) then
		return false, {
			reason = "no edge-facing outer-ring step", threshold = threshold,
			edge_margin = wide_ring_only and edge_margin or near_margin,
			outer_guard = outer_guard, candidates = #tracks,
			left_tracks = track_counts.left, right_tracks = track_counts.right,
			top_tracks = track_counts.top, bottom_tracks = track_counts.bottom,
			min = mn, max = mx,
		}, nil, discovery_stats
	end
	local primary = selected_tracks[1]
	return true, {
		reason = wide_ring_only
			and "vanilla outer-ring steps qualified for pre-resample repair"
			or "destination edge lower regions translated with slope-matched feathered joins",
		threshold = threshold,
		edge_margin = wide_ring_only and edge_margin or near_margin, outer_guard = outer_guard,
		axis = table.concat(axes, ","), edge = table.concat(edges, ","),
		first_along = primary.first_along, last_along = primary.last_along,
		edge_perp = primary.last_perp, rows = primary.count,
		repairs = #selected_tracks, qualified = primary.qualified,
		modified = modified, detected = detected, extended = extended, off_line = off_line,
		min_offset = min_offset, max_offset = max_offset,
		left_tracks = track_counts.left, right_tracks = track_counts.right,
		top_tracks = track_counts.top, bottom_tracks = track_counts.bottom,
		min = mn, max = mx,
	}, selected_tracks, discovery_stats
end

-- Repair already-qualified outer-ring creases on the vanilla grid, before interpolation can
-- magnify a one-cell discontinuity into a broad destination-space lighting scar.  Preserve every
-- source relief sample and tilt only the edge-facing side: the measured continuity correction at
-- the crease decays to exactly zero height/slope/curvature at a distant outer anchor.  The complete
-- correction is blended on and off along the finite detected track with another quintic envelope.
-- Discovery remains the strict, sign-agnostic outer-ring pass above; this function never scans or
-- admits additional terrain.
local function RepairQualifiedSourceHeightSteps(grid, source_tracks)
	if not grid or type(grid.size) ~= "function" or type(grid.get) ~= "function"
		or type(grid.set) ~= "function" or type(source_tracks) ~= "table"
		or #source_tracks == 0 then
		return false, { reason = "no qualified source tracks" }
	end
	local ok_size, w, h = pcall(grid.size, grid)
	if not ok_size or type(w) ~= "number" or type(h) ~= "number" then
		return false, { reason = "source height grid unavailable" }
	end
	local function at(axis, perp, along)
		if axis == "x" then return grid:get(perp, along) end
		return grid:get(along, perp)
	end
	local function put(axis, perp, along, value)
		if axis == "x" then grid:set(perp, along, value) else grid:set(along, perp, value) end
	end
	local function quintic(t)
		t = math.max(0, math.min(1, t))
		return t * t * t * (t * (t * 6 - 15) + 10)
	end
	local modified, rows = 0, 0
	for _, track in ipairs(source_tracks) do
		local points = {}
		for _, point in ipairs(track.points or empty_table) do points[point.along] = point end
		local first_point = points[track.first_along]
		local last_point = points[track.last_along]
		if first_point and last_point then
			local perp_n = track.perp_n or (track.axis == "x" and w or h)
			local support = math.max(72, math.min(112, math.floor(perp_n / 64)))
			local taper = math.min(32, math.max(16,
				math.floor((track.last_along - track.first_along + 1) / 6)))
			local hold = taper
			local full_first = track.first_along - hold
			local full_last = track.last_along + hold
			local lo_along = math.max(0, full_first - taper)
			local along_n = track.along_n or (track.axis == "x" and h or w)
			local hi_along = math.min(along_n - 1, full_last + taper)
			-- Measure the correction field before writing.  Raw per-row jump amplitudes contain
			-- small high-frequency changes which become transverse contour terraces after a wide
			-- tilt.  They are measurement noise, not longitudinal terrain relief (the original
			-- row remains untouched and is retained below), so smooth only these two coefficients.
			local specs, offsets, derivatives = {}, {}, {}
			for along = lo_along, hi_along do
				local sample = points[along]
					or (along < track.first_along and first_point or last_point)
				local before_edge = track.edge == "left" or track.edge == "top"
				local outward = before_edge and -1 or 1
				local inner_perp = before_edge and sample.perp + sample.width or sample.perp
				local edge_perp = before_edge and sample.perp or sample.perp + sample.width
				local inner_next = inner_perp - outward
				local edge_next = edge_perp + outward
				local inner = at(track.axis, inner_perp, along)
				local inner_neighbor = at(track.axis, inner_next, along)
				local edge_value = at(track.axis, edge_perp, along)
				local edge_neighbor = at(track.axis, edge_next, along)
				local available = outward > 0 and perp_n - 2 - edge_perp or edge_perp - 1
				local span = math.min(support, available)
				if span >= 8 and type(inner) == "number" and type(inner_neighbor) == "number"
					and type(edge_value) == "number" and type(edge_neighbor) == "number" then
					local inner_slope = inner - inner_neighbor
					local edge_slope = edge_neighbor - edge_value
					specs[along] = { edge_perp = edge_perp, outward = outward, span = span }
					offsets[along] = inner + inner_slope * sample.width - edge_value
					derivatives[along] = (inner_slope - edge_slope) * span
				end
			end
			local smooth_radius = math.min(12, math.max(6,
				math.floor((track.last_along - track.first_along + 1) / 16)))
			for along = lo_along, hi_along do
				local spec = specs[along]
				if spec then
					local offset_sum, derivative_sum, count = 0, 0, 0
					for q = math.max(lo_along, along - smooth_radius),
							math.min(hi_along, along + smooth_radius) do
						if type(offsets[q]) == "number" and type(derivatives[q]) == "number" then
							offset_sum = offset_sum + offsets[q]
							derivative_sum = derivative_sum + derivatives[q]
							count = count + 1
						end
					end
					local offset = count > 0 and offset_sum / count or offsets[along]
					local d0 = count > 0 and derivative_sum / count or derivatives[along]
					local row_residual = offsets[along] - offset
					local row_derivative_residual = derivatives[along] - d0
					local derivative_limit = math.max(128, math.abs(offset) * 3 / 2)
					d0 = math.max(-derivative_limit, math.min(derivative_limit, d0))
					-- Quintic correction: offset and slope adjustment at the crease, then
					-- zero correction, slope, and curvature at the untouched outer anchor.
					local a0, a1, a2 = offset, d0, 0
					local aa = -a0 - a1
					local bb = -a1
					local cc = 0
					local a3 = 10 * aa - 4 * bb + cc / 2
					local a4 = -15 * aa + 7 * bb - cc
					local a5 = 6 * aa - 3 * bb + cc / 2
					local end_alpha = 1
					if along < full_first then end_alpha = quintic((along - lo_along) / taper)
					elseif along > full_last then end_alpha = quintic((hi_along - along) / taper) end
					local changed = false
					local correction_lo = math.min(0, offset) - math.abs(offset) / 4
					local correction_hi = math.max(0, offset) + math.abs(offset) / 4
					for distance = 0, spec.span - 1 do
						local perp = spec.edge_perp + spec.outward * distance
						local original = at(track.axis, perp, along)
						if type(original) == "number" then
							local t = (distance + 0.0) / spec.span
							local correction = a0 + a1 * t + a2 * t * t + a3 * t ^ 3
								+ a4 * t ^ 4 + a5 * t ^ 5
							correction = math.max(correction_lo, math.min(correction_hi, correction))
							-- Cancel the measured row's wall exactly at distance zero, but let
							-- its noisy residual disappear inside a short C2 collar.  The broad
							-- correction remains the along-smoothed field, preventing terraces.
							local residual_span = math.min(10, math.max(6,
								math.floor(spec.span / 12)))
							if distance < residual_span then
								local rt = (distance + 0.0) / residual_span
								local ra0 = row_residual
								local ra1 = row_derivative_residual
									* residual_span / spec.span
								local raa = -ra0 - ra1
								local rbb = -ra1
								local ra3 = 10 * raa - 4 * rbb
								local ra4 = -15 * raa + 7 * rbb
								local ra5 = 6 * raa - 3 * rbb
								correction = correction + ra0 + ra1 * rt + ra3 * rt ^ 3
									+ ra4 * rt ^ 4 + ra5 * rt ^ 5
							end
							local value = math.floor(original + correction * end_alpha + 0.5)
							if value ~= original then
								put(track.axis, perp, along, value)
								modified, changed = modified + 1, true
							end
						end
					end
					if changed then rows = rows + 1 end
				end
			end
		end
	end
	return modified > 0, {
		reason = modified > 0 and "qualified vanilla crease side tilted before resampling"
			or "no qualified source crease repaired",
		modified = modified, rows = rows, tracks = #source_tracks,
	}
end

-- Vanilla keeps a 1,024-cell unplayable border, and some vanilla height fields carry a straight
-- one-cell seam a few cells inside the physical edge. The expanded map is playable to its edge.
-- The destination pass translates only long seams whose low side faces the edge, so shorter pieces
-- and raised edge strips on the same seam lines stayed as straight ridges (49N28E, sector A0: a
-- strip 300 units proud at depth 7 over 52 rows, on the line of a 1,650-row lowered seam).
-- Find those pieces at vanilla resolution, where the seam is still one cell wide, and bend only
-- the narrow edge-side strip onto the inner surface: height and slope match at the seam, the
-- slope change fades out by the physical edge, and every inner cell stays exactly vanilla. A
-- piece qualifies only on an exactly grid-aligned line that also carries a long seam, so ordinary
-- cliffs never match. Seams the destination pass already repairs are left to it unchanged.
local function RepairNearEdgeSourceSeams(api, grid)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	if type(api) ~= "table" or type(api.GridMinMax) ~= "function" or not grid
		or type(grid.size) ~= "function" or type(grid.get) ~= "function"
		or type(grid.set) ~= "function" then
		return false, { reason = "height-grid access unavailable" }
	end
	local w, h = grid:size()
	local mn, mx = api.GridMinMax(grid)
	if type(w) ~= "number" or type(h) ~= "number" or math.min(w, h) < 64
		or type(mn) ~= "number" or type(mx) ~= "number" or mx <= mn then
		return false, { reason = "height grid unavailable" }
	end
	local relief = mx - mn
	-- The limits of RepairInternalHeightStep: its source-pass contrast threshold, its destination
	-- threshold and span (to recognise seams that pass repairs), its guard and near band.
	local threshold = math.max(128, math.floor(relief * 0.002 + 0.5))
	local destination_threshold = math.max(256, math.floor(relief * 0.005 + 0.5))
	local outer_guard = math.min(8, math.max(2, math.floor(math.min(w, h) / 1024)))
	local near_margin = math.min(64, math.max(8, math.floor(math.min(w, h) / 192)))
	local min_rows, max_gap = 16, 4
	local report = { threshold = threshold, candidates = 0, pieces = 0, qualified = 0,
		ends = 0, rows = 0, modified = 0 }
	local pieces, line_hits = {}, {}
	local function scan(axis, edge, perp0, perp1)
		local along_n = axis == "x" and h or w
		local rows, detail, offers = BuildHeightStepDiscoveryIndex(api, grid, axis, perp0, perp1,
			along_n, 1, 1, threshold, true)
		if not rows then return tostring(detail) end
		report.candidates = report.candidates + (detail.candidates or 0)
		local alongs, open = {}, {}
		for along in pairs(offers) do alongs[#alongs + 1] = along end
		table.sort(alongs)
		local function close(run)
			-- Isolated hits are ordinary relief; only coherent runs support a seam line.
			if run.count >= 4 then
				local key = edge .. ":" .. run.perp
				line_hits[key] = (line_hits[key] or 0) + run.count
			end
			if run.count >= min_rows then pieces[#pieces + 1] = run end
		end
		for _, along in ipairs(alongs) do
			local perps = {}
			for perp in pairs(offers[along]) do perps[#perps + 1] = perp end
			table.sort(perps)
			for _, perp in ipairs(perps) do
				local jump = offers[along][perp][1]
				if jump then
					local run = open[perp]
					if run and (along - run.last > max_gap or (jump > 0) ~= run.low_before) then
						close(run); run = nil
					end
					if not run then
						run = { axis = axis, edge = edge, perp = perp, along_n = along_n,
							perp_n = axis == "x" and w or h, first = along, last = along,
							count = 0, sum = 0, max = 0, low_before = jump > 0 }
						open[perp] = run
					end
					run.last, run.count = along, run.count + 1
					run.sum = run.sum + math.abs(jump)
					run.max = math.max(run.max, math.abs(jump))
				end
			end
		end
		local keys = {}
		for perp in pairs(open) do keys[#keys + 1] = perp end
		table.sort(keys)
		for _, perp in ipairs(keys) do close(open[perp]) end
	end
	for _, band in ipairs({
		{ "x", "left", outer_guard, near_margin },
		{ "x", "right", w - near_margin - 2, w - outer_guard - 3 },
		{ "y", "top", outer_guard, near_margin },
		{ "y", "bottom", h - near_margin - 2, h - outer_guard - 3 },
	}) do
		local failure = scan(band[1], band[2], band[3], band[4])
		if failure then
			report.reason, report.error = "near-edge seam discovery failed", failure
			return false, report
		end
	end
	report.pieces = #pieces

	local qualified, lines, destination_pieces = {}, {}, {}
	for _, piece in ipairs(pieces) do
		local span = piece.last - piece.first + 1
		local dense = (piece.count + 0.0) / span
		local average = (piece.sum + 0.0) / piece.count
		local before_edge = piece.edge == "left" or piece.edge == "top"
		local low_faces_edge = piece.low_before == before_edge
		local min_span = math.max(96, math.floor(piece.along_n / 50))
		local destination_repairs = low_faces_edge and span >= min_span
			and average >= destination_threshold * 1.25
		if destination_repairs then destination_pieces[#destination_pieces + 1] = piece end
		if dense >= 0.9 and average >= threshold * 1.25 and piece.max >= threshold * 1.75
			and (line_hits[piece.edge .. ":" .. piece.perp] or 0) >= min_span
			and not destination_repairs then
			piece.average = math.floor(average + 0.5)
			qualified[#qualified + 1] = piece
		end
	end
	local edge_order = { left = 1, right = 2, top = 3, bottom = 4 }
	table.sort(qualified, function(a, b)
		if a.edge ~= b.edge then return edge_order[a.edge] < edge_order[b.edge] end
		if a.perp ~= b.perp then return a.perp < b.perp end
		return a.first < b.first
	end)
	report.qualified = #qualified

	local function at(axis, perp, along)
		if axis == "x" then return grid:get(perp, along) end
		return grid:get(along, perp)
	end
	local function put(axis, perp, along, value)
		if axis == "x" then grid:set(perp, along, value) else grid:set(along, perp, value) end
	end
	local function clamp(value, lo, hi) return math.max(lo, math.min(hi, value)) end
	local function quintic(t)
		t = clamp(t, 0, 1)
		return t * t * t * (t * (t * 6 - 15) + 10)
	end
	for _, piece in ipairs(qualified) do
		local axis = piece.axis
		local before_edge = piece.edge == "left" or piece.edge == "top"
		local outward = before_edge and -1 or 1
		local edge_perp = before_edge and piece.perp or piece.perp + 1
		local inner_perp = edge_perp - outward
		-- Cells from the edge-side seam cell to the physical edge cell.
		local reach = before_edge and edge_perp or piece.perp_n - 1 - edge_perp
		local length = piece.last - piece.first + 1
		-- The seam usually fades rather than stops where the contrast test loses it, so keep the
		-- full measured correction for one taper beyond each end, then blend it out over another.
		local taper = math.min(32, math.max(16, math.floor(length / 6)))
		piece.taper = taper
		local full_first, full_last = piece.first - taper, piece.last + taper
		local lo = math.max(0, full_first - taper)
		local hi = math.min(piece.along_n - 1, full_last + taper)
		local limit = piece.max * 3 / 2
		local offsets, bends = {}, {}
		for along = lo, hi do
			local inner = at(axis, inner_perp, along)
			local inner_slope = inner - at(axis, inner_perp - outward, along)
			local edge_value = at(axis, edge_perp, along)
			local edge_slope = at(axis, edge_perp + outward, along) - edge_value
			-- Continue the inner surface one cell across the seam.
			offsets[along] = clamp(inner + inner_slope - edge_value, -limit, limit)
			bends[along] = inner_slope - edge_slope
		end
		-- Per-row offsets and bends are differences of 8-unit quantised heights; applied per row
		-- they roughened the strip threefold along the edge (1132 harness). A running median
		-- removes that noise but, unlike a mean, keeps an abrupt piece end sharp instead of
		-- smearing its correction into the neighbouring rows.
		local radius = math.min(12, math.max(6, math.floor(length / 16)))
		local function median(values, along)
			-- A centred window: a one-sided one near lo/hi would shift a sloping offset there.
			local r = math.min(radius, along - lo, hi - along)
			local window = {}
			for q = along - r, along + r do
				window[#window + 1] = values[q]
			end
			table.sort(window)
			local n = #window
			local middle = math.floor((n + 1) / 2)
			if n % 2 == 1 then return window[middle] + 0.0 end
			return (window[middle] + window[middle + 1]) / 2.0
		end
		local collar = math.min(3, reach)
		local rows = 0
		for along = lo, hi do
			local offset = median(offsets, along)
			-- The seam cell still lands exactly on the continued inner surface in its own row: this
			-- residual fades out within three cells with zero slope at both ends.
			local residual = offsets[along] - offset
			-- The slope change must not move the physical edge farther than the seam itself.
			local bend_limit = math.max(math.abs(offset), threshold) * 3.0 / reach
			local bend = clamp(median(bends, along), -bend_limit, bend_limit)
			local alpha = 1
			if along < full_first then alpha = quintic((along - (full_first - taper)) / (taper + 0.0))
			elseif along > full_last then alpha = quintic(((full_last + taper) - along) / (taper + 0.0)) end
			local changed = false
			for distance = 0, reach do
				local perp = edge_perp + outward * distance
				local original = at(axis, perp, along)
				local t = distance / (reach + 0.0)
				-- Height and slope match at the seam; zero slope change and curvature at the edge.
				local correction = offset + bend * reach * (t - t * t + t * t * t / 3)
				if distance < collar then
					local u = distance / (collar + 0.0)
					correction = correction + residual * (1 - u * u * (3 - 2 * u))
				end
				local value = clamp(math.floor(original + correction * alpha + 0.5), 0, 65535)
				if value ~= original then
					put(axis, perp, along, value)
					report.modified, changed = report.modified + 1, true
				end
			end
			if changed then rows = rows + 1 end
		end
		report.rows = report.rows + rows
		lines[#lines + 1] = string.format("%s:%d:%d-%d:%s:%d", piece.edge, piece.perp, piece.first,
			piece.last, piece.low_before == before_edge and "low" or "raised", piece.average)
	end
	report.lines = table.concat(lines, ",")

	-- The same vanilla border is built from offset blocks, so seam pieces also end in short
	-- grid-aligned steps perpendicular to the edge (15S67E bottom edge: up to 920 units at the
	-- edge). Often the block inside the seam is tilted too, so the end step is a wedge: largest at
	-- the physical edge, fading to nothing inside the band. A block end starts at the edge, ends
	-- inside the band and lies along a repaired seam piece; an ordinary cliff does not do all of
	-- that on one grid line. Split each block-end step between its two sides and blend it out
	-- over twelve cells, row by row.
	local band = near_margin + 3
	local end_runs = {}
	local function scan_ends(edge)
		local across = edge == "left" or edge == "right"
		local axis = across and "y" or "x"
		local n = across and h or w
		local sub = grid:new_instance(across and band or w, across and h or band)
		if not sub then return "near-edge block-end band allocation failed" end
		local origin = (edge == "right" and w - band) or (edge == "bottom" and h - band) or 0
		local bounds = across and api.box(origin, 0, origin + band, h)
			or api.box(0, origin, w, origin + band)
		local ok, rows, detail, offers = pcall(function()
			sub:copyrect(grid, bounds, api.point(0, 0))
			return BuildHeightStepDiscoveryIndex(api, sub, axis, 1, n - 3, band, 1, 1, threshold, true)
		end)
		pcall(sub.free, sub)
		if not ok then return tostring(rows) end
		if not rows then return tostring(detail) end
		report.candidates = report.candidates + (detail.candidates or 0)
		local open = {}
		local function close(run)
			if run.count >= 8 then end_runs[#end_runs + 1] = run end
		end
		for index = 0, band - 1 do
			-- Depth counted inward from the physical edge.
			local depth = (edge == "right" or edge == "bottom") and band - 1 - index or index
			local row = offers[index] or {}
			local positions = {}
			for pos in pairs(row) do positions[#positions + 1] = pos end
			table.sort(positions)
			for _, pos in ipairs(positions) do
				local jump = row[pos][1]
				local run = open[pos]
				if run and (index - run.last_index > 2 or (jump > 0) ~= run.rising) then
					close(run); run = nil
				end
				if not run then
					run = { edge = edge, pos = pos, n = n, rising = jump > 0, count = 0, sum = 0,
						max = 0, near = depth, far = depth, last_index = index }
					open[pos] = run
				end
				run.last_index, run.count = index, run.count + 1
				run.near, run.far = math.min(run.near, depth), math.max(run.far, depth)
				run.sum, run.max = run.sum + math.abs(jump), math.max(run.max, math.abs(jump))
			end
		end
		local keys = {}
		for pos in pairs(open) do keys[#keys + 1] = pos end
		table.sort(keys)
		for _, pos in ipairs(keys) do close(open[pos]) end
	end
	for _, edge in ipairs({ "left", "right", "top", "bottom" }) do
		local failure = scan_ends(edge)
		if failure then
			report.reason, report.error = "near-edge block-end discovery failed", failure
			return false, report
		end
	end
	local ends = {}
	for _, run in ipairs(end_runs) do
		local span = run.far - run.near + 1
		local average = (run.sum + 0.0) / run.count
		-- Only block ends along a stretch whose seam was repaired above qualify (the contrast test
		-- often finds a seam a few rows inside its block, and the repair covers those rows), so a
		-- block end passes the same seam-line gate. Destination-pass seams are translated later,
		-- ends included.
		local function within(list, margin_of)
			for _, piece in ipairs(list) do
				local margin = margin_of(piece)
				if piece.edge == run.edge and run.pos >= piece.first - 1 - margin
					and run.pos <= piece.last + margin then
					return true
				end
			end
			return false
		end
		if run.near <= outer_guard + 2 and run.far <= near_margin - 2
			and (run.count + 0.0) / span >= 0.9 and average >= threshold * 1.25
			and run.max >= threshold * 1.75
			and within(qualified, function(piece) return piece.taper end)
			and not within(destination_pieces, function() return 3 end) then
			run.average = math.floor(average + 0.5)
			ends[#ends + 1] = run
		end
	end
	table.sort(ends, function(a, b)
		if a.edge ~= b.edge then return edge_order[a.edge] < edge_order[b.edge] end
		return a.pos < b.pos
	end)
	report.ends = #ends
	local width = 12
	local end_lines = {}
	for _, run in ipairs(ends) do
		local across = run.edge == "left" or run.edge == "right"
		local depth_n = across and w or h
		local far_side = run.edge == "right" or run.edge == "bottom"
		local function height(pos, depth)
			local d = far_side and depth_n - 1 - depth or depth
			if across then return grid:get(d, pos) end
			return grid:get(pos, d)
		end
		local function set_height(pos, depth, value)
			local d = far_side and depth_n - 1 - depth or depth
			if across then grid:set(d, pos, value) else grid:set(pos, d, value) end
		end
		-- The wedge fades below the contrast test before it ends; keep the measured correction for
		-- one taper beyond the detected inner end, then blend it out over another.
		local taper = math.max(8, math.min(16, math.floor((run.far - run.near + 1) / 2)))
		local full_far = run.far + taper
		local last_depth = math.min(depth_n - 1, full_far + taper)
		local c = run.pos
		local limit = run.max * 3 / 2
		local excess = {}
		for depth = 0, last_depth do
			local v0, a = height(c - 1, depth), height(c, depth)
			local b, v3 = height(c + 1, depth), height(c + 2, depth)
			-- The step beyond the average slope of the cells on either side.
			excess[depth] = clamp((b - a) - ((a - v0) + (v3 - b)) / 2.0, -limit, limit)
		end
		local radius = 3
		local rows = 0
		for depth = 0, last_depth do
			-- Centred, so the wedge's slope does not bias the value at either end of the range.
			local r = math.min(radius, depth, last_depth - depth)
			local window = {}
			for q = depth - r, depth + r do
				window[#window + 1] = excess[q]
			end
			table.sort(window)
			local middle = math.floor((#window + 1) / 2)
			local e = #window % 2 == 1 and window[middle]
				or (window[middle] + window[middle + 1]) / 2.0
			local alpha = 1
			if depth > full_far then alpha = quintic((last_depth - depth) / (taper + 0.0)) end
			local changed = false
			for i = 0, width - 1 do
				local g = 1 - quintic(i / (width + 0.0))
				for side = -1, 1, 2 do
					local pos = side < 0 and c - i or c + 1 + i
					if pos >= 0 and pos < run.n then
						local original = height(pos, depth)
						-- Raise the low side and lower the high side by half the excess each.
						local value = clamp(math.floor(original - side * e / 2 * g * alpha + 0.5),
							0, 65535)
						if value ~= original then
							set_height(pos, depth, value)
							report.modified, changed = report.modified + 1, true
						end
					end
				end
			end
			if changed then rows = rows + 1 end
		end
		report.rows = report.rows + rows
		end_lines[#end_lines + 1] = string.format("%s:%d:d%d-%d:%d", run.edge, run.pos, run.near,
			run.far, run.average)
	end
	report.end_lines = table.concat(end_lines, ",")
	report.reason = report.modified > 0 and "near-edge seam pieces bent onto the inner surface"
		or "no near-edge seam piece outside the destination pass"
	return report.modified > 0, report
end

-- Reserve genuinely buildable foothill opportunities without drawing artificial platforms into
-- the terrain. This runs on the final destination height grid, AFTER the exact v738 affine Z
-- transform has been captured/dumped and BEFORE the authoritative passability and buildable-grid
-- rebuilds. Candidate discovery is deterministic and geometry-only: ground must have substantial
-- higher terrain in several directions, and only the final configurable perimeter band is
-- considered. No scenario/coordinate special case is involved.
--
-- Each accepted patch has a gently tilted planar core (rather than a level shelf), oriented with
-- its short axis toward the adjacent mountain. A wide, slightly lobed quintic feather blends the
-- core into the original height field. The quintic has zero first and second derivative at both
-- ends, so neither the core join nor the untouched outer boundary leaves a lighting scar.
-- Full-resolution native apron blend. Rounding envelopes wider than the allowed
-- stored-height tolerance use the original scalar expression. Strict callers
-- default to zero; release foothills permit one height quantum per patch.
-- NATURAL_APRON_BUILDABLE_POLICY_BEGIN
local function NaturalApronBuildableCorePolicy(minimum_area, minimum_delta,
		cells_per_hex, configured_core, configured_feather)
	local values = {minimum_area, minimum_delta, cells_per_hex, configured_core, configured_feather}
	for index = 1, 5 do
		local value = values[index]
		if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
			return nil, "non-finite native apron buildability policy"
		end
	end
	if minimum_area < 0 or minimum_area > 1000000 or minimum_delta <= 2
		or cells_per_hex <= 0 or configured_core <= 0 or configured_feather <= 0 then
		return nil, "invalid native apron buildability policy"
	end
	-- Native ProcessBuildableGrid requires STRICTLY more than minimum_area
	-- connected hexes. Keep three extra rings for hex alignment, the complete
	-- terrain sample footprint, and the native unbuildable-neighbour erosion.
	local rings = 0
	while 1 + 3 * rings * (rings + 1) <= minimum_area do rings = rings + 1 end
	-- The apron mask's short-axis variant is at least .952 and its angular
	-- boundary at least .91. Use .90 here to leave a rounding margin.
	local core = math.max(configured_core, math.ceil((rings + 3) / (0.952 * 0.90)))
	local feather = math.max(configured_feather, core + 2, math.ceil(core / 0.75))
	-- A native flood fill can start at either side of the patch and tests
	-- 2*abs(z-start_z) <= minimum_delta. Bound the entire plane's diameter,
	-- including the longest variant/lobe and two U16 rounding quanta.
	local maximum_radius = core * cells_per_hex * 1.35 * 1.036 * 1.09
	local maximum_gradient = (minimum_delta - 2.0) / (4 * maximum_radius)
	return {core_hexes = core, feather_hexes = feather,
		maximum_gradient = maximum_gradient, support_rings = rings,
		minimum_area = minimum_area, minimum_delta = minimum_delta}
end
-- NATURAL_APRON_BUILDABLE_POLICY_END

local function RasterNaturalMountainBaseAprons(api, grid, selected, policy)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	local floor, ceil, min, max, sqrt = math.floor, math.ceil, math.min, math.max, math.sqrt
	local rounding_tolerance=policy.rounding_tolerance==1 and 1 or 0
	local stats = { modified=0, shaped=0, raster_cells=0, mask_samples=0, exact_samples=0,
		bounded_rounding_cells=0,rounding_tolerance=rounding_tolerance,
		mask_cells_skipped=0, mask_fast_zero=0, mask_fast_one=0,
		native_mask_cells=0, native_mask_patches=0, scalar_mask_patches=0 }
	local W, H = 16777216, 256
	local NativeApronMask = function(api, own, candidate, policy, short_radius, long_radius, x0, y0, w, h)
	    local Q, S, W = 4194304, 1048576, 16777216
	    local function finite(v) return type(v)=='number' and v==v and math.abs(v)<=1048576 end
	    if not finite(policy.core_fraction) or policy.core_fraction<0.2 or policy.core_fraction>0.75
	        or short_radius<0.00000095367431640625 or long_radius<0.00000095367431640625 or w<2 or h<2 or w>16384 or h>16384 then return nil end
	    for _,v in ipairs({candidate.x,candidate.y,candidate.mountain_x,candidate.mountain_y,
	        short_radius,long_radius,x0,y0}) do if not finite(v) then return nil end end
	    local specs={}
	    for _,component in ipairs({'u','v'}) do
	        local radius=component=='u' and short_radius or long_radius
	        local cx=component=='u' and candidate.mountain_x or -candidate.mountain_y
	        local cy=component=='u' and candidate.mountain_y or candidate.mountain_x
	        local xv,yv={},{}
	        for x=0,w-1 do xv[x]=(x+x0-candidate.x)*cx/radius end
	        for y=0,h-1 do yv[y]=(y+y0-candidate.y)*cy/radius end
	        for _,values in ipairs({xv,yv}) do
	            for _,value in pairs(values) do if not finite(value) or math.abs(value)>4 then return nil end end
	        end
	        for _,x in ipairs({0,w-1}) do for _,y in ipairs({0,h-1}) do
	            if math.abs(xv[x]+yv[y])>4 then return nil end
	            -- Quantized corner sums must still be exactly representable f32 integers.
	            if math.abs(math.floor(xv[x]*Q+0.5)+math.floor(yv[y]*Q+0.5))>W then return nil end
	        end end
	        specs[component]={x=xv,y=yv}
	    end
	    local function field(values,axis)
	        -- The native setter is unsigned even for f32. Adapt the positive
	        -- bias to this axis, then decode with native signed arithmetic.
	        local encoded_values,minimum,maximum={},nil,nil
	        for index,value in pairs(values) do
	            local encoded=math.floor(value*Q+0.5)
	            encoded_values[index]=encoded
	            minimum=minimum and math.min(minimum,encoded) or encoded
	            maximum=maximum and math.max(maximum,encoded) or encoded
	        end
	        if maximum-minimum>W then return nil end
	        local grid=own(api.NewComputeGrid(w,h,'f',32))
	        if not grid then return nil,'native mask coordinate allocation failed' end
	        for index,value in pairs(encoded_values) do
	            local encoded=value-minimum
	            if axis=='x' then grid:set(index,0,encoded) else grid:set(0,index,encoded) end
	        end
	        local filled,extent=1,axis=='x' and h or w
	        while filled<extent do
	            local count=math.min(filled,extent-filled)
	            local bounds=axis=='x' and api.box(0,0,w,count) or api.box(0,0,count,h)
	            local destination=axis=='x' and api.point(0,filled) or api.point(filled,0)
	            grid:copyrect(grid,bounds,destination)
	            filled=filled+count
	        end
	        api.GridMulDivAdd(grid,1,1,minimum)
	        api.GridMulDivAdd(grid,1,Q,0)
	        return grid
	    end
	    local function plane(component)
	        local spec=specs[component]
	        local x,why=field(spec.x,'x');if not x then return nil,why end
	        local y,why=field(spec.y,'y');if not y then return nil,why end
	        api.GridAdd(x,y)
	        return x
	    end
	    local function zero_count(grid,lower)
	        local count=api.GridCount(grid,lower,2147483647)
	        return type(count)=='number' and count==0
	    end
	    local function reciprocal(grid)
	        local original=own(grid:clone())
	        if not original then return nil,'native mask reciprocal snapshot allocation failed' end
	        api.GridPow(grid,-1,1)
	        api.GridMulDivAdd(original,grid,1,-1);api.GridAbs(original)
	        api.GridMulDivAdd(original,W,1,0)
	        if not zero_count(original,16) then return nil,'native mask reciprocal residual failed' end
	        return true
	    end
	    local u,why=plane('u');if not u then return nil,why end
	    local v,why=plane('v');if not v then return nil,why end
	    local radius,v2=own(u:clone()),own(v:clone())
	    if not radius or not v2 then return nil,'native mask square allocation failed' end
	    api.GridMulDivAdd(radius,u,1,0);api.GridMulDivAdd(v2,v,1,0)
	    api.GridAdd(radius,v2)
	    local squared=own(radius:clone())
	    if not squared then return nil,'native mask root snapshot allocation failed' end
	    api.GridPow(radius,1,2)
	    local residual=own(radius:clone())
	    if not residual then return nil,'native mask root certificate allocation failed' end
	    api.GridMulDivAdd(residual,radius,1,0)
	    api.GridAddMulDiv(residual,squared,-1);api.GridAbs(residual)
	    api.GridAddMulDiv(residual,squared,-1,S)
	    api.GridMulDivAdd(residual,W,1,0)
	    if not zero_count(residual,1) then return nil,'native mask square-root residual failed' end
	    local inverse=own(radius:clone())
	    if not inverse then return nil,'native mask inverse allocation failed' end
	    -- Clamp away the singularity strictly inside the minimum allowed core.
	    api.GridMulDivAdd(inverse,8,1,0); api.GridClamp(inverse,1,2147483647)
	    local valid,why=reciprocal(inverse);if not valid then return nil,why end
	    api.GridMulDivAdd(inverse,8,1,0)
	    api.GridMulDivAdd(u,inverse,1,0); api.GridMulDivAdd(v,inverse,1,0)
	    local u2=own(u:clone())
	    if not u2 then return nil,'native mask normalized square allocation failed' end
	    api.GridMulDivAdd(u2,u,1,0)
	    api.GridMulDivAdd(v,v,1,0)
	    local lobe3=own(u2:clone())
	    if not lobe3 then return nil,'native mask lobe allocation failed' end
	    api.GridMulDivAdd(lobe3,u,1,0)
	    local cross=own(v:clone())
	    if not cross then return nil,'native mask cross allocation failed' end
	    api.GridMulDivAdd(cross,u,1,0)
	    api.GridAddMulDiv(lobe3,cross,-3)
	    local lobe2=own(u2:clone())
	    if not lobe2 then return nil,'native mask second lobe allocation failed' end
	    api.GridAddMulDiv(lobe2,v,-1)
	    -- Coefficients use integer-ratio native arguments, never float API arguments.
	    api.GridMulDivAdd(lobe3,55,1000,1)
	    api.GridAddMulDiv(lobe3,lobe2,35,1000)
	    local valid,why=reciprocal(lobe3);if not valid then return nil,why end
	    api.GridMulDivAdd(radius,lobe3,1,0)
	    local core=math.floor(policy.core_fraction*W+0.5)
	    api.GridMulDivAdd(radius,W,1,-core)
	    api.GridMulDivAdd(radius,1,W-core,0)
	    api.GridClamp(radius,0,1)
	    local polynomial=own(radius:clone())
	    if not polynomial then return nil,'native mask polynomial allocation failed' end
	    api.GridMulDivAdd(polynomial,6,1,-15)
	    api.GridMulDivAdd(polynomial,radius,1,10)
	    local cube=own(radius:clone())
	    if not cube then return nil,'native mask cubic allocation failed' end
	    api.GridMulDivAdd(cube,radius,1,0);api.GridMulDivAdd(cube,radius,1,0)
	    api.GridMulDivAdd(polynomial,cube,1,0)
	    api.GridMulDivAdd(polynomial,-1,1,1)
	    api.GridClamp(polynomial,0,1)
	    api.GridMulDivAdd(polynomial,W,1,0)
	    api.GridRound(polynomial)
	    return polynomial
	end
	local required = {"NewComputeGrid","GridRepack","IsComputeGrid","GridResample",
		"GridMulDivAdd","GridAddMulDiv","GridAdd","GridClamp","GridAbs","GridCount","GridForeach",
		"GridFill","GridRound","GridMinMax","GridPow","box","point"}
	for _,key in ipairs(required) do
		if type(api[key])~="function" then return false,stats,"native apron API unavailable: "..key end
	end
	local width,height=grid:size()
	local format,bits=api.IsComputeGrid(grid)
	if tostring(format):lower()~="u" or bits~=16 then
		return false,stats,"native apron requires an unsigned 16-bit height grid"
	end
	local core_radius2=(policy.core_fraction*0.90)*(policy.core_fraction*0.90)
	local function mask_row_bounds(candidate, short_radius, long_radius, x0,x1)
		-- Conservative enclosing ellipse, NOT a different mask. The original weight
		-- is zero at radius>=1.12; enclose radius1.14 and pad two whole cells against
		-- floating-point endpoint error. Every retained cell uses the original weight.
		local mx,my=candidate.mountain_x,candidate.mountain_y
		local short2,long2=short_radius*short_radius,long_radius*long_radius
		local a=mx*mx/short2+my*my/long2
		if a<=0 then return function() return x0,x1 end end
		local cross=mx*my*(1/short2-1/long2)
		local norm2=mx*mx+my*my
		-- det/quadratic-leading-coefficient avoids subtracting nearly equal terms.
		local vertical2=(norm2/(short_radius*long_radius))^2/a
		return function(y)
			local dy=y-candidate.y
			local remaining=1.14*1.14-vertical2*dy*dy
			if remaining<0 then return 1,0 end
			local center=candidate.x-cross*dy/a
			local radius=sqrt(remaining/a)
			return max(x0,floor(center-radius)-2),min(x1,ceil(center+radius)+2)
		end
	end
	local function weight(candidate, short_radius, long_radius, dx,dy)
		local u=dx*candidate.mountain_x+dy*candidate.mountain_y
		local v=-dx*candidate.mountain_y+dy*candidate.mountain_x
		local ru,rv=u/short_radius,v/long_radius
		local radius2=ru*ru+rv*rv
		-- On a unit direction lobe2/lobe3 are in [-1,1], so boundary is in
		-- [0.91,1.09]. The generous 0.90/1.10 gaps keep roundoff away from the
		-- certificates. Transition cells retain the exact original expression.
		if radius2>=1.21 then stats.mask_fast_zero=stats.mask_fast_zero+1;return 0 end
		if policy.core_fraction>=0 and radius2<=core_radius2 then
			stats.mask_fast_one=stats.mask_fast_one+1;return 1
		end
		local radius=sqrt(radius2)
		if radius>=1.12 then return 0 end
		local nx,ny=1,0
		if radius>0.0001 then nx,ny=ru/radius,rv/radius end
		local lobe3=nx*nx*nx-3*nx*ny*ny
		local lobe2=nx*nx-ny*ny
		local boundary=1+0.055*lobe3+0.035*lobe2
		local normalized=radius/boundary
		if normalized>=1 then return 0 end
		if normalized<=policy.core_fraction then return 1 end
		local t=(normalized-policy.core_fraction)/(1-policy.core_fraction)
		return 1-t*t*t*(t*(t*6-15)+10)
	end
	for index,candidate in ipairs(selected) do
		if candidate.requires_edit then
			local owned, seen = {},{}
			local function own(value)
				if not value then return nil end
				if value~=grid and not seen[value] then seen[value]=true;owned[#owned+1]=value end
				return value
			end
			local ok,reason=pcall(function()
				local variant=((candidate.sector_x*17+candidate.sector_y*31+index*13)%9)-4
				local short_radius=policy.outer_short*(1+variant*0.012)
				local long_radius=policy.outer_long*(1-variant*0.009)
				local x0=max(0,floor(candidate.x-long_radius-2))
				local y0=max(0,floor(candidate.y-long_radius-2))
				local x1=min(width-1,ceil(candidate.x+long_radius+2))
				local y1=min(height-1,ceil(candidate.y+long_radius+2))
				local w,h=x1-x0+1,y1-y0+1
				if w<2 or h<2 then return "empty native apron bounds" end
				local source=own(grid:new_instance(w,h))
				if not source then return "native apron snapshot allocation failed" end
				source:copyrect(grid,api.box(x0,y0,x1+1,y1+1),api.point(0,0))
				local float_source=own(api.GridRepack(source,"f",32,true))
				local seed=own(api.NewComputeGrid(2,2,"f",32))
				local mask
				if not float_source or not seed then return "native apron grid allocation failed" end
				local function target(x,y)
					return candidate.gx*(x-candidate.x)+candidate.gy*(y-candidate.y)
				end
				-- ComputeGrid:set takes unsigned values, even for an f32 grid. Encode the
				-- signed plane as nonnegative integers, then remove the bias natively.
				local p00,p10=floor(target(x0,y0)*H+0.5),floor(target(x1,y0)*H+0.5)
				local p01,p11=floor(target(x0,y1)*H+0.5),floor(target(x1,y1)*H+0.5)
				local bias=max(0,-min(p00,p10,p01,p11))
				if max(p00,p10,p01,p11)+bias>16777216 then
					return "native apron plane exceeds exact f32 integer encoding"
				end
				seed:set(0,0,p00+bias);seed:set(1,0,p10+bias)
				seed:set(0,1,p01+bias);seed:set(1,1,p11+bias)
				api.GridMulDivAdd(seed,1,1,-bias)
				local plane=own(api.GridResample(seed,w,h,true))
				if not plane then return "native apron plane allocation failed" end
				local native_mask,mask_error=NativeApronMask(api,own,candidate,policy,short_radius,long_radius,x0,y0,w,h)
				if mask_error then return mask_error end
				local mask_samples=0
				if native_mask then
					mask=native_mask
					stats.native_mask_cells=stats.native_mask_cells+w*h
					stats.native_mask_patches=stats.native_mask_patches+1
				else
					stats.scalar_mask_patches=stats.scalar_mask_patches+1
					mask=own(api.NewComputeGrid(w,h,"f",32))
					if not mask then return "native apron scalar-mask allocation failed" end
					api.GridFill(mask,0)
				local row_bounds=mask_row_bounds(candidate,short_radius,long_radius,x0,x1)
				mask_samples=0
				for y=y0,y1 do
					local row0,row1=row_bounds(y)
					mask_samples=mask_samples+max(0,row1-row0+1)
					for x=row0,row1 do
						local value=weight(candidate,short_radius,long_radius,x-candidate.x,y-candidate.y)
						if value>0 then mask:set(x-x0,y-y0,floor(value*W+0.5)) end
					end
				end
				end
				local cube=own(mask:clone())
				if not cube then return "native apron mask clone failed" end
				api.GridMulDivAdd(cube,mask,W,0)
				api.GridMulDivAdd(cube,mask,W,0)
				local inverse=own(cube:clone())
				if not inverse then return "native apron inverse clone failed" end
				api.GridMulDivAdd(inverse,-1,1,W)
				local result=own(float_source:clone())
				if not result then return "native apron result clone failed" end
				-- Blend offsets from the integer center, not absolute elevations. This reduces
				-- f32 cancellation and keeps the rounding bracket small even near the height cap.
				api.GridMulDivAdd(result,1,1,-candidate.center)
				local relative_min,relative_max=api.GridMinMax(result)
				api.GridMulDivAdd(result,H,1,0)
				-- Adaptively biased Q22 coordinates and the unchanged residual certificate bound error
				-- by5/65536 through core0.60, and7/65536 for the remaining qualified cores.
				local error_numerator = policy.core_fraction <= 0.60 and 5 or 7
				-- Cubic Lipschitz bound uses the upper possible local weight, not global 1.
				local uncertainty=own(result:clone())
				if not uncertainty then return "native apron uncertainty allocation failed" end
				api.GridAddMulDiv(uncertainty,plane,-1);api.GridAbs(uncertainty)
				local sensitivity=own(mask:clone())
				if not sensitivity then return "native apron sensitivity allocation failed" end
				api.GridMulDivAdd(sensitivity,1,1,error_numerator*256);api.GridClamp(sensitivity,0,W)
				api.GridMulDivAdd(sensitivity,sensitivity,W,0)
				api.GridMulDivAdd(uncertainty,sensitivity,W,0)
				api.GridMulDivAdd(uncertainty,3*error_numerator,65536,0)
				if not native_mask then api.GridFill(uncertainty,0) end
				api.GridMulDivAdd(result,inverse,W,0)
				api.GridMulDivAdd(plane,cube,W,0)
				api.GridAdd(result,plane)
				-- Conservative f32/plane/mask rounding bracket. The live probe compares every
				-- candidate cell with the literal pre-port raster before this can become production.
				local magnitude=max(math.abs(target(x0,y0)),math.abs(target(x1,y0)),
					math.abs(target(x0,y1)),math.abs(target(x1,y1)))
				local margin=ceil((max(math.abs(relative_min),math.abs(relative_max))+magnitude)*H/524288)+4
				local function rounded(offset)
					local value=own(result:clone())
					if not value then return nil end
					api.GridAddMulDiv(value,uncertainty,offset<0 and -1 or 1)
					api.GridMulDivAdd(value,1,1,offset)
					api.GridMulDivAdd(value,1,H,0)
					api.GridRound(value)
					api.GridMulDivAdd(value,1,1,candidate.center)
					api.GridClamp(value,0,65535)
					return own(api.GridRepack(value,api.IsComputeGrid(grid)))
				end
				local packed,upper=rounded(-margin),rounded(margin)
				if not packed or not upper then return "native apron rounding allocation failed" end
				local difference=own(api.GridRepack(upper,"f",32,true))
				local lower=own(api.GridRepack(packed,"f",32,true))
				if not difference or not lower then return "native apron comparison allocation failed" end
				api.GridAddMulDiv(difference,lower,-1)
				api.GridAbs(difference)
				-- Separate zero and nonzero integer differences by a gap, so callback filtering
				-- is unambiguous for either inclusive or exclusive native lower-bound semantics.
				api.GridMulDivAdd(difference,2,1,0)
				-- A one-quantum envelope already bounds the stored height to within
				-- one U16 terrain step of the literal double-precision expression.
				-- Release foothill blending accepts that tiny quantization difference;
				-- larger/uncertified envelopes still execute the exact scalar repair.
				-- Strict differential callers retain tolerance zero by default.
				local ambiguous=api.GridCount(difference,0,2147483647)
				local expected_exact=rounding_tolerance==0 and ambiguous
					or api.GridCount(difference,2*rounding_tolerance,2147483647)
				stats.bounded_rounding_cells=stats.bounded_rounding_cells+ambiguous-expected_exact
				local exact,callback_error=0,nil
				api.GridForeach(difference,function(value,x,y)
					if callback_error then return end
					if type(x)~="number" or type(y)~="number" or x~=floor(x) or y~=floor(y)
						or x<0 or y<0 or x>=w or y>=h then
						callback_error="native apron rounding coordinate escaped patch";return
					end
					local dx,dy=x+x0-candidate.x,y+y0-candidate.y
					local blend=weight(candidate,short_radius,long_radius,dx,dy)
					local old=source:get(x,y)
					local aim=candidate.center+candidate.gx*dx+candidate.gy*dy
					local retention=1-blend*blend*blend
					local expected=floor(aim+(old-aim)*retention+0.5)
					packed:set(x,y,max(0,min(65535,expected)))
					exact=exact+1
				end,1+2*rounding_tolerance,2147483647)
				if callback_error then return callback_error end
				if exact~=expected_exact then return "native apron rounding enumeration mismatch" end
				-- Count exact U16 changes before publication; preserve the existing report.
				local delta=own(api.GridRepack(packed,"f",32,true))
				if not delta then return "native apron census allocation failed" end
				api.GridAddMulDiv(delta,float_source,-1)
				api.GridAbs(delta)
				local modified=api.GridCount(delta,0,2147483647)
				grid:copyrect(packed,api.box(0,0,w,h),api.point(x0,y0))
				stats.modified=stats.modified+modified;stats.shaped=stats.shaped+1
				stats.raster_cells=stats.raster_cells+w*h;stats.mask_samples=stats.mask_samples+mask_samples
				stats.mask_cells_skipped=stats.mask_cells_skipped+(native_mask and 0 or w*h-mask_samples)
				stats.exact_samples=stats.exact_samples+exact
			end)
			local cleanup={}
			for i=#owned,1,-1 do
				local freed,err=pcall(owned[i].free,owned[i]);if not freed then cleanup[#cleanup+1]=tostring(err) end
			end
			if not ok or reason then return false,stats,tostring(reason) end
			if #cleanup>0 then return false,stats,"native apron cleanup: "..table.concat(cleanup," | ") end
		end
	end
	return true,stats
end

local function CreateNaturalMountainBaseBuildableAprons(map, grid)
	if not cfg_bool("CREATE_NATURAL_MOUNTAIN_BASE_BUILDABLE_APRONS", true) then
		return false, { reason = "disabled", created = 0, modified = 0 }
	end
	local mapdata = map and map.mapdata
	if type(mapdata) ~= "table" or Engine.MapDataEnvironment(mapdata) == "Underground"
		or not grid or type(grid.size) ~= "function"
		or type(grid.get) ~= "function" or type(grid.set) ~= "function" then
		return false, { reason = "surface height grid unavailable", created = 0, modified = 0 }
	end
	local ok_size, width, height = pcall(grid.size, grid)
	if not ok_size or type(width) ~= "number" or type(height) ~= "number"
		or width < 512 or height < 512 then
		return false, { reason = "destination height grid too small", created = 0, modified = 0 }
	end
	-- Candidate discovery and the scalar raster repeat these pure numeric primitives across the
	-- complete outer-sector opportunity set. Bind them once so the hot paths avoid global table
	-- lookups without changing arguments, call order, grid operations, or rounding.
	local apron_floor, apron_ceil = math.floor, math.ceil
	local apron_min, apron_max, apron_sqrt = math.min, math.max, math.sqrt

	local ring_sectors = apron_max(0,
		apron_floor(cfg_number("MOUNTAIN_BASE_APRON_OUTER_RING_SECTORS", 2)))
	local maximum_count = apron_max(0,
		apron_floor(cfg_number("MOUNTAIN_BASE_APRON_MAXIMUM_COUNT", 288)))
	if ring_sectors <= 0 or maximum_count <= 0 then
		return false, { reason = "empty apron policy", created = 0, modified = 0 }
	end

	local const_tbl = Global("const")
	local height_tile = (type(const_tbl) == "table"
		and type(const_tbl.HeightTileSize) == "number" and const_tbl.HeightTileSize > 0)
		and const_tbl.HeightTileSize or 100
	local hex_size = (type(const_tbl) == "table"
		and type(const_tbl.HexSize) == "number" and const_tbl.HexSize > 0)
		and const_tbl.HexSize or 1000
	local guim_v = tonumber(Global("guim")) or 100
	local cells_per_hex = apron_max(1, (hex_size + 0.0) / height_tile)
	local core_hexes = apron_max(2,
		cfg_number("MOUNTAIN_BASE_APRON_CORE_RADIUS_HEXES", 4))
	local feather_hexes = apron_max(core_hexes + 2,
		cfg_number("MOUNTAIN_BASE_APRON_FEATHER_RADIUS_HEXES", 12))
	local buildable_policy, policy_error = NaturalApronBuildableCorePolicy(
		Global("g_NCF_MinArea"), Global("g_NCF_FlatThresholdAreaMinHeightDelta"),
		cells_per_hex, core_hexes, feather_hexes)
	if not buildable_policy then error(policy_error) end
	core_hexes, feather_hexes = buildable_policy.core_hexes, buildable_policy.feather_hexes
	local core_fraction = apron_min(0.75, apron_max(0.20,
		(core_hexes + 0.0) / feather_hexes))
	local outer_short = feather_hexes * cells_per_hex
	local outer_long = outer_short * 1.35
	local edge_margin = apron_ceil(outer_long + cells_per_hex * 2)

	-- A sector remains the vanilla 409.6 height tiles wide. Derive the final count from the grid
	-- rather than reading process-global const.SectorCount, which can temporarily describe the
	-- other map during paired surface/underground generation.
	local vanilla_sector_tiles = (4096 + 0.0) / 10
	local count_x = apron_max(10, apron_floor(width / vanilla_sector_tiles + 0.5))
	local count_y = apron_max(10, apron_floor(height / vanilla_sector_tiles + 0.5))
	ring_sectors = apron_min(ring_sectors, apron_floor(apron_min(count_x, count_y) / 2))
	local sector_w = (width + 0.0) / count_x
	local sector_h = (height + 0.0) / count_y

	local function sample(x, y)
		x = apron_max(0, apron_min(width - 1, apron_floor(x + 0.5)))
		y = apron_max(0, apron_min(height - 1, apron_floor(y + 0.5)))
		local value = grid:get(x, y)
		return type(value) == "number" and value or nil
	end
	-- Candidates are judged in world units (slopes, rises, the native flatness gradient). A
	-- height-patched surface stores world * 3/4 (sbm_height_patch.lua): its samples are scaled
	-- here and the candidate's plane is converted back to stored units for the raster.
	local height_patch = SuperBigMap.HeightPatch
	local unit_scale = type(height_patch) == "table" and height_patch.UnitScale(map) or 1
	local sample_world = sample
	if unit_scale ~= 1 then
		sample_world = function(x, y)
			local value = sample(x, y)
			return value and value * unit_scale
		end
	end

	local directions = {
		{ 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
		{ 0.70710678, 0.70710678 }, { -0.70710678, 0.70710678 },
		{ 0.70710678, -0.70710678 }, { -0.70710678, -0.70710678 },
	}
	local relief_rings = {
		{ 4 * cells_per_hex, 4 },
		{ 8 * cells_per_hex, 2 },
		{ 12 * cells_per_hex, 1 },
	}
	local fit_radius = apron_max(2, apron_floor(2 * cells_per_hex + 0.5))
	local minimum_rise = apron_max(5 * guim_v, 400)
	-- Eight irregular interior samples per axis expose narrow foothill bands without ever touching
	-- the sector boundary. The resulting opportunity set is ranked by minimum terrain work first
	-- and a coordinate hash second, giving reproducible pseudorandom choices without consuming or
	-- perturbing the game's generation RNG stream.
	local offsets = { 0.12, 0.229, 0.337, 0.446, 0.554, 0.663, 0.771, 0.88 }
	local candidates = {}
	local considered, relief_rejections, slope_rejections = 0, 0, 0

	local function qualify(cx, cy, sx, sy)
		considered = considered + 1
		if cx < edge_margin or cy < edge_margin
			or cx >= width - edge_margin or cy >= height - edge_margin then return nil end
		local center = sample_world(cx, cy)
		local left, right = sample_world(cx - fit_radius, cy), sample_world(cx + fit_radius, cy)
		local top, bottom = sample_world(cx, cy - fit_radius), sample_world(cx, cy + fit_radius)
		if not (center and left and right and top and bottom) then return nil end

		local gx = (right - left + 0.0) / (2 * fit_radius)
		local gy = (bottom - top + 0.0) / (2 * fit_radius)
		local maximum_local_slope = apron_max(math.abs(gx), math.abs(gy))
		for _, direction in ipairs(directions) do
			local z = sample_world(cx + direction[1] * fit_radius,
				cy + direction[2] * fit_radius)
			if z then
				maximum_local_slope = apron_max(maximum_local_slope,
					math.abs(z - center) / fit_radius)
			end
		end
		-- Ground below about five degrees is already useful and must remain bit-for-bit untouched.
		-- Above about thirteen degrees even a broad apron needs a perceptible cut wall, so reject it.
		if maximum_local_slope > 24 then
			slope_rejections = slope_rejections + 1
			return nil
		end

		local relief_score, maximum_rise, higher_samples, lower_samples = 0, 0, 0, 0
		local mountain_x, mountain_y = 0, 0
		for _, ring in ipairs(relief_rings) do
			for _, direction in ipairs(directions) do
				local z = sample_world(cx + direction[1] * ring[1],
					cy + direction[2] * ring[1])
				if z then
					local rise = z - center
					if rise >= minimum_rise then higher_samples = higher_samples + 1 end
					if rise <= -minimum_rise then lower_samples = lower_samples + 1 end
					if rise > 0 then
						relief_score = relief_score + rise * ring[2]
						maximum_rise = apron_max(maximum_rise, rise)
						mountain_x = mountain_x + direction[1] * rise * ring[2]
						mountain_y = mountain_y + direction[2] * rise * ring[2]
					end
				end
			end
		end
		if maximum_rise < minimum_rise or higher_samples < 3 or lower_samples > 7 then
			relief_rejections = relief_rejections + 1
			return nil
		end

		local mountain_length = apron_sqrt(mountain_x * mountain_x + mountain_y * mountain_y)
		if mountain_length < 1 then
			mountain_x, mountain_y = gx, gy
			mountain_length = apron_sqrt(mountain_x * mountain_x + mountain_y * mountain_y)
		end
		if mountain_length < 1 then mountain_x, mountain_y, mountain_length = 1, 0, 1 end
		mountain_x, mountain_y = mountain_x / mountain_length, mountain_y / mountain_length

		-- A locally gentle slope can still fail the native minimum connected-area
		-- and total-height-spread tests. Derive the retained grade from those tests.
		local gradient_length = apron_sqrt(gx * gx + gy * gy)
		if gradient_length > buildable_policy.maximum_gradient then
			gx, gy = gx * buildable_policy.maximum_gradient / gradient_length,
				gy * buildable_policy.maximum_gradient / gradient_length
		end
		local edit_tier = maximum_local_slope < 9 and 0
			or apron_max(1, apron_ceil((maximum_local_slope - 8) / 4))
		local pseudorandom_rank = (apron_floor(cx + 0.5) * 73856093
			+ apron_floor(cy + 0.5) * 19349663
			+ sx * 83492791 + sy * 2654435761) % 2147483647
		if unit_scale ~= 1 then
			center, gx, gy = sample(cx, cy), gx / unit_scale, gy / unit_scale
		end
		return {
			x = apron_floor(cx + 0.5), y = apron_floor(cy + 0.5),
			sector_x = sx, sector_y = sy, center = center,
			gx = gx, gy = gy, mountain_x = mountain_x, mountain_y = mountain_y,
			score = relief_score - maximum_local_slope * guim_v * 2
				- lower_samples * minimum_rise,
			maximum_rise = maximum_rise, local_slope = maximum_local_slope,
			requires_edit = maximum_local_slope >= 9,
			edit_tier = edit_tier, pseudorandom_rank = pseudorandom_rank,
		}
	end

	-- Keep one low-impact pseudorandom candidate in each outer sector. This creates broad
	-- geographic coverage without turning one scenic basin into a cluster of platforms.
	for sy = 0, count_y - 1 do
		for sx = 0, count_x - 1 do
			local outer = sx < ring_sectors or sy < ring_sectors
				or sx >= count_x - ring_sectors or sy >= count_y - ring_sectors
			if outer then
				local best
				for _, oy in ipairs(offsets) do
					for _, ox in ipairs(offsets) do
						local candidate = qualify((sx + ox) * sector_w, (sy + oy) * sector_h,
							sx, sy)
						if candidate and (not best
							or candidate.edit_tier < best.edit_tier
							or (candidate.edit_tier == best.edit_tier
								and candidate.pseudorandom_rank < best.pseudorandom_rank)) then
							best = candidate
						end
					end
				end
				if best then candidates[#candidates + 1] = best end
			end
		end
	end
	table.sort(candidates, function(a, b)
		if a.edit_tier ~= b.edit_tier then return a.edit_tier < b.edit_tier end
		if a.pseudorandom_rank ~= b.pseudorandom_rank then
			return a.pseudorandom_rank < b.pseudorandom_rank
		end
		if a.score == b.score then
			if a.sector_y == b.sector_y then return a.sector_x < b.sector_x end
			return a.sector_y < b.sector_y
		end
		return a.score > b.score
	end)

	local selected = {}
	local minimum_spacing = outer_long * 2.15
	local minimum_spacing_sq = minimum_spacing * minimum_spacing
	for _, candidate in ipairs(candidates) do
		local separated = true
		for _, prior in ipairs(selected) do
			local dx, dy = candidate.x - prior.x, candidate.y - prior.y
			if dx * dx + dy * dy < minimum_spacing_sq then separated = false break end
		end
		if separated then
			selected[#selected + 1] = candidate
			if #selected >= maximum_count then break end
		end
	end
	local pause = Global("PauseInfiniteLoopDetection")
	local resume = Global("ResumeInfiniteLoopDetection")
	if type(pause) == "function" then pcall(pause, "SBMMountainBaseAprons") end
	local api = {}
	for _, name in ipairs({"NewComputeGrid", "GridRepack", "IsComputeGrid", "GridResample",
		"GridMulDivAdd", "GridAddMulDiv", "GridAdd", "GridClamp", "GridAbs", "GridCount",
		"GridForeach", "GridFill", "GridRound", "GridMinMax", "GridPow", "box", "point"}) do
		api[name] = Global(name)
	end
	local ok_call, ok_apply, stats, apply_error = pcall(RasterNaturalMountainBaseAprons,
		api, grid, selected, {outer_short=outer_short, outer_long=outer_long,
			core_fraction=core_fraction,rounding_tolerance=1})
	if not ok_call then apply_error=ok_apply;ok_apply=false;stats={} end
	local modified, shaped = stats.modified or 0, stats.shaped or 0
	map.SuperBigMapNativeApronStats = stats
	if not ok_apply then OptimizationFailure("native mountain-base aprons", apply_error, map) end
	if type(resume) == "function" then pcall(resume, "SBMMountainBaseAprons") end

	local centers = {}
	if ok_apply then
		for _, candidate in ipairs(selected) do
			centers[#centers + 1] = {
				x = apron_floor(candidate.x * height_tile + 0.5),
				y = apron_floor(candidate.y * height_tile + 0.5),
				sector_x = candidate.sector_x, sector_y = candidate.sector_y,
				maximum_rise = candidate.maximum_rise,
				original_local_slope = candidate.local_slope,
				terrain_modified = candidate.requires_edit == true,
				pseudorandom_rank = candidate.pseudorandom_rank,
			}
		end
	end
	map.SuperBigMapNaturalMountainBaseApronCenters = centers
	local report = {
		reason = ok_apply and (#selected > 0 and "reserved" or "no qualifying mountain bases")
			or "height-grid write failed",
		created = ok_apply and #selected or 0,
		shaped = ok_apply and shaped or 0,
		unchanged = ok_apply and (#selected - shaped) or 0,
		modified = ok_apply and modified or 0,
		candidates = #candidates, considered = considered,
		relief_rejections = relief_rejections, slope_rejections = slope_rejections,
		ring_sectors = ring_sectors, error = ok_apply and "" or tostring(apply_error),
		buildable_core_policy = buildable_policy,
	}
	map.SuperBigMapNaturalMountainBaseApronReport = report
	LoadingStep("natural mountain-base buildable aprons", report, map)
	return ok_apply and #selected > 0, report
end

-- Score the centers after the engine has rebuilt its destination-sized buildable grid. This does
-- not move or relax a top-up candidate; it proves how many of the terrain edits actually became
-- usable construction coordinates under the game's own final grid.
local function AuditNaturalMountainBaseBuildableAprons(map)
	local diagnostics = SuperBigMap.Diagnostics
	if not (diagnostics and diagnostics.GenerationAuditEnabled
		and diagnostics.GenerationAuditEnabled()) then
		if map then map.SuperBigMapNaturalMountainBaseApronAudit = nil end
		return true, { skipped = true, reason = "diagnostic audit disabled" }
	end
	local centers = map and map.SuperBigMapNaturalMountainBaseApronCenters
	if type(centers) ~= "table" or #centers == 0 then
		return true, { created = 0, buildable_centers = 0, reason = "no aprons" }
	end
	local world_to_hex = Global("WorldToHex")
	local point_fn = Global("point")
	local unbuildable_fn = Global("buildUnbuildableZ")
	local buildable = map and map.buildable
	local get_z = buildable and buildable.GetZ
	if type(world_to_hex) ~= "function" or type(point_fn) ~= "function"
		or type(unbuildable_fn) ~= "function"
		or not buildable or type(get_z) ~= "function" then
		return false, { created = #centers, buildable_centers = 0,
			reason = "buildable-grid API unavailable" }
	end
	local ok_u, unbuildable = pcall(unbuildable_fn)
	if not ok_u or type(unbuildable) ~= "number" then
		return false, { created = #centers, buildable_centers = 0,
			reason = "unbuildable sentinel unavailable" }
	end
	local buildable_centers = 0
	for _, center in ipairs(centers) do
		local ok_h, q, r = pcall(world_to_hex, point_fn(center.x, center.y))
		if ok_h and type(q) == "number" and type(r) == "number" then
			local ok_z, z = pcall(get_z, buildable, q, r)
			if ok_z and type(z) == "number" and z ~= unbuildable then
				buildable_centers = buildable_centers + 1
			end
		end
	end
	local report = {
		created = #centers, buildable_centers = buildable_centers,
		failed_centers = #centers - buildable_centers,
		reason = buildable_centers > 0 and "final grid contains usable apron centers"
			or "no apron center became buildable",
	}
	map.SuperBigMapNaturalMountainBaseApronAudit = report
	LoadingStep("natural mountain-base buildable apron audit", report, map)
	return buildable_centers > 0, report
end

-- The resource layout is not known when the stretch-time foothill opportunity grid is prepared.
-- Complete the terrain contract after TopUpDeposits has committed its final marker coordinates:
-- exposed resources need a rover-passable collection hex, extractor resources need a compact
-- buildable footprint, and a mountain cluster of four or more resources may receive one nearby
-- RocketLandingSite footprint.  No marker is moved.  Flat/passable/buildable terrain is left
-- byte-for-byte unchanged; only failed footprints are shaped. Building gameplay cores remain exact
-- planes, while surface collection cores retain a safe fitted grade. A slope-aligned, irregular-width
-- C2 quintic feather prevents either transition from reading as a stamped circular terrace.
-- A protected, already-usable deposit must keep its original footprint, but a hard zero in a
-- neighboring pad's deformation mask cuts a circular wall around that footprint. Fade the
-- DEFORMATION (not the source terrain) to zero with matching slope/curvature at both ends.
local function ProtectedTerrainBlendWeight(distance, radius, transition)
	if distance <= radius then return 0 end
	if transition <= 0 or distance >= radius + transition then return 1 end
	local t = (distance - radius) / (transition + 0.0)
	return t * t * t * (t * (t * 6 - 15) + 10)
end

-- The old predicates reject distance < minimum, not <= minimum. Axial hex
-- distance is integral, so ceil(minimum)-1 is the exact forbidden disk radius.
-- Each preparation owns its indexes; only selected pads extend the mutable one.
local function NewRocketClearanceIndex(minimum)
	local rows = {}
	local radius = math.ceil(minimum) - 1
	local function add(q, r)
		for dq = -radius, radius do
			local row = rows[q + dq]
			if not row then row = {}; rows[q + dq] = row end
			local first = math.max(-radius, -dq - radius)
			local last = math.min(radius, -dq + radius)
			for dr = first, last do row[r + dr] = true end
		end
	end
	local function contains(q, r)
		local row = rows[q]
		return row ~= nil and row[r] == true
	end
	return { Add = add, Contains = contains }
end
-- ROCKET_CLEARANCE_INDEX_END

-- Deterministic candidate-first rocket search; no engine/global RNG dependency.
local function NewBoundedRocketSearch(search_limit, preferred_minimum, seed)
	local preferred, remaining = {}, {}
	for dq = -search_limit, search_limit do
		for dr = -search_limit, search_limit do
			local distance = math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr))
			if distance <= search_limit then
				local list = distance >= preferred_minimum and preferred or remaining
				list[#list + 1] = { dq, dr, distance }
			end
		end
	end
	local stats = { seed = seed, universe = #preferred + #remaining,
		groups = 0, attempts = 0, continued_groups = 0, exhausted_groups = 0 }
	local function permutation(list, value)
		local count, cursor = #list, 0
		if count == 0 then return function() return nil end end
		local first = value % count
		local step = math.max(1, math.floor(value / count) % count)
		local function coprime(a, b)
			while b ~= 0 do a, b = b, a % b end
			return a == 1
		end
		while not coprime(step, count) do
			step = step + 1
			if step >= count then step = 1 end
		end
		return function()
			if cursor >= count then return nil end
			local value = list[(first + cursor * step) % count + 1]
			cursor = cursor + 1
			return value
		end
	end
	local function choose(plan, score)
		local value = (seed + plan * 83492791 + (stats.groups + 1) * 19349663) % 2147483647
		local next_preferred = permutation(preferred, value)
		local next_remaining = permutation(remaining, (value + 104729) % 2147483647)
		local best, attempts = nil, 0
		local function visit(next_offset, budget)
			for _ = 1, budget do
				local offset = next_offset()
				if not offset then return end
				attempts = attempts + 1
				local candidate = score(offset[1], offset[2], offset[3], best and best.score)
				if candidate and (not best or candidate.score < best.score) then best = candidate end
			end
		end
		-- A quality sample, not an acceptance waiver: every surviving candidate goes
		-- through the unchanged scorer. Preserve the historical 3:1 sampling balance.
		visit(next_preferred, 192)
		visit(next_remaining, 256 - attempts)
		if not best then
			stats.continued_groups = stats.continued_groups + 1
			-- Continue these same finite iterators without re-testing a single offset.
			-- Sparse terrain cannot fail merely because the first budget was unlucky.
			while not best and attempts < stats.universe do
				local before = attempts
				visit(next_preferred, 192)
				visit(next_remaining, 256 - (attempts - before))
				if attempts == before then break end
			end
		end
		stats.groups = stats.groups + 1
		stats.attempts = stats.attempts + attempts
		if not best then stats.exhausted_groups = stats.exhausted_groups + 1 end
		return best, attempts
	end
	return { Choose = choose, stats = stats }
end
-- BOUNDED_ROCKET_SEARCH_END

-- The generator object is transient. Cache this private phase seed on its map so
-- later terrain-repair attempts cannot silently switch to a constant-zero seed.
local function ResolveBoundedRocketSeed(map)
	local cached = map.SuperBigMapBoundedRocketSeed
	if cached ~= nil then
		if type(cached) ~= "number" or cached ~= math.floor(cached) or cached < 1 or cached >= 2147483647 then
			return nil, "invalid cached private rocket seed"
		end
		return cached
	end
	local generator = map.RandomMapGenObject
	local numeric = tonumber(type(generator) == "table" and generator.Seed or nil)
		or tonumber(map.SuperBigMapPlacementSeed)
	if not numeric then return nil, "map generation seed unavailable for rocket planning" end
	local private_seed = math.abs(math.floor(numeric)) % 2147483647
	local material = tostring(type(generator) == "table" and generator.GenerationHash or "")
		.. "|" .. tostring(map.mapdata and map.mapdata.RandomMapPreset or "")
		.. "|sbm-bounded-rocket-v1"
	for index = 1, #material do
		private_seed = (private_seed * 48271 + string.byte(material, index) + 1) % 2147483647
	end
	if private_seed == 0 then private_seed = 1 end
	map.SuperBigMapBoundedRocketSeed = private_seed
	return private_seed
end
-- BOUNDED_ROCKET_SEED_END

local function NewRocketBlendEdgeGuard(width, height, core, outer, transition, cells_per_hex)
	-- Bound the complete native raster, not just the landing footprint. These are
	-- the raster's adaptive cap and maximum angular width; the regression checks
	-- them against the application code so a future change cannot stale this bound.
	local radius = core + math.max(outer - core, transition,
		36 * cells_per_hex, 2 * cells_per_hex) * 1.35
	-- Two cells of interpolation margin plus outward four-cell alignment on both
	-- ends. Keep the physical boundary strictly outside even the rounded rectangle.
	local clearance = radius + 10
	return function(cx, cy)
		return cx > clearance and cy > clearance
			and cx < width - 1 - clearance and cy < height - 1 - clearance
	end
end
-- ROCKET_BLEND_EDGE_GUARD_END

-- Independent X, Y, Z scaling keeps each original decoration at its stretched pose: the same place and
-- the same height above the ground, scaled from vanilla, with no later re-seating. The outer resource
-- pass reshapes ground after that pose was set (resource access sites and landing pads), so carry each
-- original decoration in the reshaped regions with its ground: capture the ground under it before the
-- new heights are installed, and afterwards move it up or down by the change. Terrain-following
-- objects (no explicit Z) already move with the ground. Regions are height-grid cells. Returns nil when
-- this colony re-seats its decorations instead (uniform scaling).
local function CaptureDecorationGround(map, regions, terrain_api, tile)
	if not map.SuperBigMapRetainNativeDecorationPositions or type(regions) ~= "table" or #regions == 0 then
		return nil
	end
	local box_fn = Global("box")
	local get_height = type(terrain_api) == "table" and terrain_api.GetHeight or nil
	if type(box_fn) ~= "function" or type(get_height) ~= "function" or type(map.MapForEach) ~= "function"
		or type(tile) ~= "number" or tile <= 0 then
		return nil
	end
	local candidates, seen = {}, {}
	for _, region in ipairs(regions) do
		local area = box_fn(region.x0 * tile - tile, region.y0 * tile - tile,
			region.x1 * tile + tile, region.y1 * tile + tile)
		pcall(map.MapForEach, map, area, "CObject", function(obj)
			if not seen[obj] then
				seen[obj] = true
				candidates[#candidates + 1] = obj
			end
		end)
	end
	local records = {}
	for _, obj in ipairs(candidates) do
		if obj.SuperBigMapDecorEnginePass ~= true and ObjectScalesWithTerrain(obj)
			and type(obj.IsValidZ) == "function" and SafeCall(obj.IsValidZ, obj) == true then
			local pos = ObjectPosition(obj)
			local x, y = PointXY(pos)
			local ok_h, h = pcall(get_height, map, x, y)
			if type(x) == "number" and ok_h and type(h) == "number" then
				records[#records + 1] = {obj = obj, x = x, y = y, z = pos:z(), ground = h}
			end
		end
	end
	return records
end

local function CarryDecorationsWithGround(map, records, terrain_api)
	local carried, failures = 0, 0
	local point_fn, is_valid = Global("point"), Global("IsValid")
	for _, record in ipairs(records or {}) do
		local obj = record.obj
		if type(is_valid) ~= "function" or SafeCall(is_valid, obj) == true then
			local ok_h, h = pcall(terrain_api.GetHeight, map, record.x, record.y)
			if ok_h and type(h) == "number" and h ~= record.ground then
				local ok_set = pcall(obj.SetPos, obj, point_fn(record.x, record.y, record.z + (h - record.ground)))
				if ok_set then carried = carried + 1 else failures = failures + 1 end
			end
		end
	end
	return carried, failures
end

local function PrepareOuterResourceTerrain(map)
	local math, type, ipairs, pairs, table = math, type, ipairs, pairs, table
	if not cfg_bool("PREPARE_OUTER_RESOURCE_TERRAIN", true) then
		return false, { reason = "disabled", resources = 0, patches = 0 }
	end
	local mapdata = map and map.mapdata
	if type(mapdata) ~= "table" or Engine.MapDataEnvironment(mapdata) == "Underground"
		or type(map.MapForEach) ~= "function" then
		return false, { reason = "surface map unavailable", resources = 0, patches = 0 }
	end
	local terrain_api = Global("terrain")
	local grid_to_compute = Global("GridToCompute")
	local world_to_hex = Global("WorldToHex")
	local hex_to_world = Global("HexToWorld")
	local point_fn = Global("point")
	if type(terrain_api) ~= "table" or type(terrain_api.GetHeightGrid) ~= "function"
		or type(terrain_api.SetHeightGrid) ~= "function"
		or type(grid_to_compute) ~= "function" or type(world_to_hex) ~= "function"
		or type(hex_to_world) ~= "function" or type(point_fn) ~= "function" then
		return false, { reason = "terrain/hex APIs unavailable", resources = 0, patches = 0 }
	end

	local raw = terrain_api.GetHeightGrid(map)
	local grid = raw and grid_to_compute(raw) or nil
	if not grid or type(grid.size) ~= "function" or type(grid.get) ~= "function"
		or type(grid.set) ~= "function" then
		return false, { reason = "height compute grid unavailable", resources = 0, patches = 0 }
	end
	local ok_size, width, height = pcall(grid.size, grid)
	if not ok_size or type(width) ~= "number" or type(height) ~= "number"
		or width < 512 or height < 512 then
		if grid ~= raw and type(grid.free) == "function" then pcall(grid.free, grid) end
		return false, { reason = "height grid dimensions unavailable", resources = 0, patches = 0 }
	end

	local const_tbl = Global("const")
	local height_tile = (type(const_tbl) == "table"
		and type(const_tbl.HeightTileSize) == "number" and const_tbl.HeightTileSize > 0)
		and const_tbl.HeightTileSize or 100
	local hex_size = (type(const_tbl) == "table"
		and type(const_tbl.HexSize) == "number" and const_tbl.HexSize > 0)
		and const_tbl.HexSize or 1000
	local guim_v = tonumber(Global("guim")) or 100
	-- A height-patched surface (sbm_height_patch.lua) reads its grid in stored units (world * 3/4):
	-- the world-unit thresholds below are converted to them.
	local height_patch = SuperBigMap.HeightPatch
	local unit_scale = type(height_patch) == "table" and height_patch.UnitScale(map) or 1
	local mountain_rise = 5 * guim_v
	local surface_grade_cap = 3
	if unit_scale ~= 1 then
		mountain_rise, surface_grade_cap = mountain_rise / unit_scale, surface_grade_cap / unit_scale
	end
	local cells_per_hex = math.max(1, (hex_size + 0.0) / height_tile)
	local map_w, map_h = TerrainSize(map)
	local ring_sectors = math.max(0, math.min(20,
		math.floor(cfg_number("MOUNTAIN_BASE_APRON_OUTER_RING_SECTORS", 2))))
	local band_x = map_w * ring_sectors / 20
	local band_y = map_h * ring_sectors / 20
	local function in_outer_band(x, y)
		return type(x) == "number" and type(y) == "number"
			and x >= 0 and y >= 0 and x < map_w and y < map_h
			and (x < band_x or y < band_y or x >= map_w - band_x or y >= map_h - band_y)
	end
	local function axial_distance(q1, r1, q2, r2)
		local dq, dr = q1 - q2, r1 - r2
		return math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr))
	end
	local function grid_value(x, y)
		x = math.max(0, math.min(width - 1, math.floor(x + 0.5)))
		y = math.max(0, math.min(height - 1, math.floor(y + 0.5)))
		local value = grid:get(x, y)
		return type(value) == "number" and value or nil
	end
	local function world_xy(q, r)
		local ok, x, y = pcall(hex_to_world, q, r)
		if ok and type(x) == "number" and type(y) == "number" then return x, y end
		return nil, nil
	end

	-- The first authoritative rebuild can expose a footprint that the pre-rebuild
	-- grid reported as valid.  Audit marks that exact prior site as unverified;
	-- carry the marker identity into the bounded retry so it becomes a patch
	-- candidate even if a transient grid read says it is ready again.  This does
	-- not broaden terrain edits: all other ready footprints remain protected.
	local retry_failed_sites, retry_failed_markers, retry_failed_resource_kinds = {}, {}, {}
	if type(map.SuperBigMapOuterResourceTerrainSites) == "table" then
		for _, previous in ipairs(map.SuperBigMapOuterResourceTerrainSites) do
			if previous and previous.verified ~= true
				and type(previous.q) == "number" and type(previous.r) == "number" then
				local key = tostring(previous.kind) .. "|" .. tostring(previous.resource)
					.. "|" .. tostring(previous.q) .. "|" .. tostring(previous.r)
				retry_failed_sites[key] = true
				retry_failed_markers[previous.marker] = key
				retry_failed_resource_kinds[tostring(previous.kind) .. "|"
					.. tostring(previous.resource)] = true
				OuterResourceRetryProvenance("PRIOR_FAILURE", {
					prior_key = key, kind = tostring(previous.kind),
					resource = tostring(previous.resource), q = previous.q, r = previous.r,
					ready_before = tostring(previous.ready_before == true),
					modified = tostring(previous.modified == true),
				}, map)
			end
		end
	end
	local function resource_site_key(kind, resource, q, r)
		return tostring(kind) .. "|" .. tostring(resource) .. "|" .. tostring(q)
			.. "|" .. tostring(r)
	end

	local resources = {}
	local class_counts = { surface = 0, extractor = 0 }
	local scan_ok, scan_error = pcall(map.MapForEach, map, "map", "DepositMarker", function(marker)
		if not marker then return end
		local surface = IsKindOfSafe(marker, "SurfaceDepositMarker")
		local extractor = IsKindOfSafe(marker, "SubsurfaceDepositMarker")
			or IsKindOfSafe(marker, "TerrainDepositMarker")
		if not surface and not extractor then return end
		local pos = ObjectPosition(marker)
		local x, y = PointXY(pos)
		if not in_outer_band(x, y) then return end
		local ok_hex, q, r = pcall(world_to_hex, point_fn(x, y))
		if not ok_hex or type(q) ~= "number" or type(r) ~= "number" then return end
		local kind = extractor and "extractor" or "surface"
		class_counts[kind] = class_counts[kind] + 1
		local resource = tostring(marker.resource or marker.class or "?")
		resources[#resources + 1] = {
			marker = marker, x = x, y = y, q = q, r = r, kind = kind,
			resource = resource,
			force_retry = retry_failed_sites[resource_site_key(kind, resource, q, r)] == true,
			cluster_plan = tonumber(marker.SuperBigMapResourceClusterPlan),
			cluster_strength = marker.SuperBigMapResourceClusterStrength,
			cluster_resource_target = tonumber(marker.SuperBigMapResourceClusterResourceTarget),
			cluster_extractor_target = tonumber(marker.SuperBigMapResourceClusterExtractorTarget),
			cluster_anomaly_capacity = tonumber(
				marker.SuperBigMapResourceClusterAnomalyCapacity),
			cluster_reward_capacity = tonumber(
				marker.SuperBigMapResourceClusterRewardCapacity),
			cluster_dome_bonus = marker.SuperBigMapResourceClusterDomeBonus == true,
			cluster_anchor = marker.SuperBigMapResourceClusterAnchor == true,
			cluster_premium = marker.SuperBigMapResourceClusterPremium == true,
			cluster_premium_limit = tonumber(marker.SuperBigMapResourceClusterPremiumLimit),
			cluster_settled = marker.SuperBigMapResourceClusterSettled == true,
		}
	end)
	local found = {}
	local seen_by_plan = {}
	for _, entry in ipairs(resources) do
		found[entry.marker] = true
		if entry.cluster_plan then
			seen_by_plan[entry.cluster_plan] = (seen_by_plan[entry.cluster_plan] or 0) + 1
		end
	end
	local missing_cluster_markers = {}
	local captured_by_plan, plan_differences = {}, {}
	for _, original in ipairs(map.SuperBigMapTopUpClusterMarkerDebug or {}) do
		captured_by_plan[original.plan] = (captured_by_plan[original.plan] or 0) + 1
		local current_plan = tonumber(original.marker
			and original.marker.SuperBigMapResourceClusterPlan)
		if current_plan ~= original.plan then
			plan_differences[#plan_differences + 1] = tostring(original.plan)
				.. "->" .. tostring(current_plan) .. "@" .. tostring(original.x)
				.. "," .. tostring(original.y)
		end
		if not found[original.marker] then
			local marker = original.marker
			local position = ObjectPosition(marker)
			local x, y = PointXY(position)
			missing_cluster_markers[#missing_cluster_markers + 1] = string.format(
				"plan=%s resource=%s initial=%s,%s current=%s,%s class=%s surface=%s subsurface=%s terrain=%s band=%s",
				tostring(original.plan), tostring(original.resource), tostring(original.x),
				tostring(original.y), tostring(x), tostring(y), tostring(marker and marker.class),
				tostring(IsKindOfSafe(marker, "SurfaceDepositMarker")),
				tostring(IsKindOfSafe(marker, "SubsurfaceDepositMarker")),
				tostring(IsKindOfSafe(marker, "TerrainDepositMarker")),
				tostring(in_outer_band(x, y)))
		end
	end
	local plan_counts = {}
	for plan, count in pairs(captured_by_plan) do
		plan_counts[#plan_counts + 1] = tostring(plan) .. ":" .. tostring(count)
			.. "/" .. tostring(seen_by_plan[plan] or 0)
	end
	table.sort(plan_counts)
	map.SuperBigMapTopUpClusterMarkerDebugSummary =
		"scan=" .. tostring(scan_ok) .. " error=" .. tostring(scan_error)
		.. " captured=" .. tostring(#(map.SuperBigMapTopUpClusterMarkerDebug or {}))
		.. " plans=" .. table.concat(plan_counts, ",")
		.. " plan_differences=" .. table.concat(plan_differences, "; ")
		.. " missing=" .. table.concat(missing_cluster_markers, "; ")
	table.sort(resources, function(a, b)
		if a.q == b.q then
			if a.r == b.r then return a.resource < b.resource end
			return a.r < b.r
		end
		return a.q < b.q
	end)

	local buildable = map.buildable
	local buildable_get_z = buildable and buildable.GetZ
	local unbuildable_fn = Global("buildUnbuildableZ")
	local ok_unbuildable, unbuildable = false, nil
	if type(unbuildable_fn) == "function" then
		ok_unbuildable, unbuildable = pcall(unbuildable_fn)
	end
	local function hex_passable(q, r)
		if type(terrain_api.IsPassable) ~= "function" then return true end
		local x, y = world_xy(q, r)
		if not x then return false end
		local ok, value = pcall(terrain_api.IsPassable, map, point_fn(x, y))
		return ok and value == true
	end
	local function axial_disk_ready(q, r, radius, require_level)
		local level
		for dq = -radius, radius do
			for dr = -radius, radius do
				if math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr)) <= radius then
					local hq, hr = q + dq, r + dr
					if not hex_passable(hq, hr) then return false end
					if require_level then
						if not (buildable and type(buildable_get_z) == "function"
							and ok_unbuildable and type(unbuildable) == "number") then return false end
						local ok_z, z = pcall(buildable_get_z, buildable, hq, hr)
						if not ok_z or type(z) ~= "number" or z == unbuildable then return false end
						if level == nil then level = z elseif z ~= level then return false end end
				end
			end
		end
		return true
	end
	local function exact_offsets_ready(q, r, offsets, require_level)
		local level
		for _, offset in ipairs(offsets or {}) do
			local hq, hr = q + offset[1], r + offset[2]
			if not hex_passable(hq, hr) then return false end
			if require_level then
				if not (buildable and type(buildable_get_z) == "function"
					and ok_unbuildable and type(unbuildable) == "number") then return false end
				local ok_z, z = pcall(buildable_get_z, buildable, hq, hr)
				if not ok_z or type(z) ~= "number" or z == unbuildable then return false end
				if level == nil then level = z elseif z ~= level then return false end
			end
		end
		return type(offsets) == "table" and #offsets > 0
	end

	local rocket_shape, rocket_offsets = nil, {}
	local get_extended_shape = Global("GetExtendedSpawnShape")
	if type(get_extended_shape) == "function" then
		local ok_shape, shape = pcall(get_extended_shape, "RocketLandingSite", 1)
		if ok_shape and type(shape) == "table" and #shape > 0 then rocket_shape = shape end
	end
	local rocket_hex_radius = 0
	for _, shape_pt in ipairs(rocket_shape or {}) do
		local dq, dr = PointXY(shape_pt)
		if type(dq) == "number" and type(dr) == "number" then
			dq, dr = math.floor(dq + 0.5), math.floor(dr + 0.5)
			rocket_offsets[#rocket_offsets + 1] = { dq, dr }
			rocket_hex_radius = math.max(rocket_hex_radius,
				math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr)))
		end
	end
	if #rocket_offsets == 0 then
		rocket_hex_radius = 7
		for dq = -rocket_hex_radius, rocket_hex_radius do
			for dr = -rocket_hex_radius, rocket_hex_radius do
				if math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr))
					<= rocket_hex_radius then
					rocket_offsets[#rocket_offsets + 1] = { dq, dr }
				end
			end
		end
	end
	local function rocket_shape_ready(q, r)
		return exact_offsets_ready(q, r, rocket_offsets, true)
	end

	local patches, resource_sites, rocket_sites = {}, {}, {}
	local extractor_core = math.max(2,
		cfg_number("OUTER_RESOURCE_EXTRACTOR_CORE_RADIUS_HEXES", 3))
	local extractor_feather = math.max(extractor_core + 2,
		cfg_number("OUTER_RESOURCE_EXTRACTOR_FEATHER_RADIUS_HEXES", 7))
	local surface_core = math.max(1,
		cfg_number("OUTER_RESOURCE_SURFACE_CORE_RADIUS_HEXES", 1))
	local surface_feather = math.max(surface_core + 2,
		cfg_number("OUTER_RESOURCE_SURFACE_FEATHER_RADIUS_HEXES", 4))
	local transition_minimum_width = math.max(2,
		cfg_number("OUTER_RESOURCE_TRANSITION_MINIMUM_WIDTH_HEXES", 6))
	local transition_irregularity = math.max(0, math.min(0.45,
		cfg_number("OUTER_RESOURCE_TRANSITION_IRREGULARITY_PERCENT", 38) / 100))
	local function median_height(cx, cy, radius_cells)
		local values = {}
		local sample_radius = math.max(1, radius_cells * 0.75)
		local offsets = {
			{ 0, 0 }, { sample_radius, 0 }, { -sample_radius, 0 },
			{ 0, sample_radius }, { 0, -sample_radius },
			{ sample_radius * 0.7071, sample_radius * 0.7071 },
			{ -sample_radius * 0.7071, sample_radius * 0.7071 },
			{ sample_radius * 0.7071, -sample_radius * 0.7071 },
			{ -sample_radius * 0.7071, -sample_radius * 0.7071 },
		}
		for _, offset in ipairs(offsets) do
			local value = grid_value(cx + offset[1], cy + offset[2])
			if value then values[#values + 1] = value end
		end
		table.sort(values)
		return #values > 0 and values[math.floor((#values + 1) / 2)] or grid_value(cx, cy)
	end
	local function add_patch(kind, x, y, q, r, core_hexes, feather_hexes, details)
		local cx, cy = x / height_tile, y / height_tile
		local core_cells = core_hexes * cells_per_hex
		local outer_cells = math.max(feather_hexes,
			core_hexes + transition_minimum_width) * cells_per_hex
		local target = median_height(cx, cy, core_cells)
		if not target then return nil end
		-- Orient the broad asymmetry along the measured local relief.  Nearly level ground receives a
		-- deterministic coordinate-derived axis instead, so this visual naturalization never consumes
		-- or perturbs the map generator's random stream.
		local relief_probe = math.max(core_cells + cells_per_hex,
			(core_cells + outer_cells) * 0.5)
		local left, right = grid_value(cx - relief_probe, cy),
			grid_value(cx + relief_probe, cy)
		local top, bottom = grid_value(cx, cy - relief_probe),
			grid_value(cx, cy + relief_probe)
		local relief_x = left and right and right - left or 0
		local relief_y = top and bottom and bottom - top or 0
		local grade_x = relief_x / (2 * relief_probe)
		local grade_y = relief_y / (2 * relief_probe)
		-- Surface piles only need a rover-passable approach, not a level building pad. Preserve the
		-- mountain's fitted local grade and merely cap it below the terrain-normal limit; otherwise
		-- the exact collection core reads as a circular, constant-height stamp.
		if kind == "surface" then
			local grade_length = math.sqrt(grade_x * grade_x + grade_y * grade_y)
			if grade_length > surface_grade_cap then
				grade_x, grade_y = grade_x * surface_grade_cap / grade_length, grade_y * surface_grade_cap / grade_length
			end
		end
		local relief_length = math.sqrt(relief_x * relief_x + relief_y * relief_y)
		local phase = (math.abs(q * 37 + r * 61) % 6283) / 1000
		if relief_length < 1 then
			relief_x, relief_y = math.cos(phase), math.sin(phase)
		else
			relief_x, relief_y = relief_x / relief_length, relief_y / relief_length
		end
		local patch = {
			kind = kind, x = x, y = y, q = q, r = r, cx = cx, cy = cy,
			core_cells = core_cells, outer_cells = outer_cells, target = target,
			support_cells = core_cells,
			phase = phase, relief_x = relief_x, relief_y = relief_y,
			grade_x = grade_x, grade_y = grade_y,
		}
		if type(details) == "table" then
			for key, value in pairs(details) do patch[key] = value end
		end
		patches[#patches + 1] = patch
		return patch
	end
	local extractor_template_by_resource = {
		Concrete = "RegolithExtractor",
		Metals = "MetalsExtractor",
		PreciousMetals = "PreciousMetalsExtractor",
		Water = "WaterExtractor",
	}
	local extractor_offsets_by_resource = {}
	local function extractor_offsets(resource)
		if extractor_offsets_by_resource[resource] ~= nil then
			return extractor_offsets_by_resource[resource] or nil
		end
		local template_name = extractor_template_by_resource[resource]
		local offsets = {}
		if template_name and type(get_extended_shape) == "function" then
			-- Zero extension returns the building's live flatten shape.  This is the exact extractor
			-- footprint; the configured core is retained only as a conservative fallback for custom
			-- resource types without a standard surface extractor.
			local ok_shape, shape = pcall(get_extended_shape, template_name, 0)
			if ok_shape and type(shape) == "table" then
				for _, shape_pt in ipairs(shape) do
					local dq, dr = PointXY(shape_pt)
					if type(dq) == "number" and type(dr) == "number" then
						offsets[#offsets + 1] = {
							math.floor(dq + 0.5), math.floor(dr + 0.5),
						}
					end
				end
			end
		end
		extractor_offsets_by_resource[resource] = #offsets > 0 and offsets or false
		return #offsets > 0 and offsets or nil
	end
	local function offsets_radius(offsets, fallback)
		local radius = fallback or 0
		for _, offset in ipairs(offsets or {}) do
			radius = math.max(radius,
				math.max(math.abs(offset[1]), math.abs(offset[2]),
					math.abs(offset[1] + offset[2])))
		end
		return radius
	end
	local function offsets_world_radius_hexes(q, r, offsets, fallback)
		local center_x, center_y = world_xy(q, r)
		if not center_x then return fallback or 0 end
		local radius = fallback or 0
		for _, offset in ipairs(offsets or {}) do
			local x, y = world_xy(q + offset[1], r + offset[2])
			if x then
				radius = math.max(radius,
					math.sqrt((x - center_x) * (x - center_x) + (y - center_y) * (y - center_y))
						/ hex_size)
			end
		end
		return radius
	end

	local protected_ready_sites = {}
	local forced_resource_repairs = 0
	local maximum_resource_core = 0
	for _, entry in ipairs(resources) do
		local exact_extractor_offsets = entry.kind == "extractor"
			and extractor_offsets(entry.resource) or nil
		local radius = entry.kind == "extractor"
			and offsets_radius(exact_extractor_offsets, math.floor(extractor_core + 0.5)) or 0
		local world_radius = entry.kind == "extractor"
			and offsets_world_radius_hexes(entry.q, entry.r, exact_extractor_offsets, radius) or 0
		local required_core = entry.kind == "extractor"
			-- BuildableGrid samples beyond each occupied hex center. A five-hex guard keeps the
			-- live extractor boundary wholly inside one rebuilt buildable zone on rough terrain.
			and math.max(extractor_core, math.ceil(world_radius + 5))
			or surface_core + 2
		local level_core = entry.kind == "extractor"
			and math.max(extractor_core, math.ceil(world_radius + 1))
			-- Exposed piles need the surrounding two hexes passable for rover collection. This
			-- remains a compact three-hex core and is far smaller than an extractor platform.
			or surface_core + 2
		maximum_resource_core = math.max(maximum_resource_core, required_core)
		local grid_ready = exact_extractor_offsets
			and exact_offsets_ready(entry.q, entry.r, exact_extractor_offsets, true)
			or axial_disk_ready(entry.q, entry.r, radius, entry.kind == "extractor")
		local ready = grid_ready and entry.force_retry ~= true
		local site = {
			marker = entry.marker, x = entry.x, y = entry.y, q = entry.q, r = entry.r,
			kind = entry.kind, resource = entry.resource, ready_before = grid_ready,
			force_retry = entry.force_retry == true,
			core_radius = radius, world_core_radius = world_radius,
			required_core_radius = required_core, level_core_radius = level_core,
			extractor_offsets = exact_extractor_offsets,
			modified = false,
		}
		local patch_result = ready and "protected_ready" or "nil"
		local required_feather = entry.kind == "extractor"
			and math.max(extractor_feather, required_core + 4) or surface_feather
		if ready then
			-- A terrain patch for a nearby cluster must never invalidate a resource footprint that
			-- the engine had already accepted.  It remains byte-for-byte untouched inside this guard.
			protected_ready_sites[#protected_ready_sites + 1] = {
				cx = entry.x / height_tile, cy = entry.y / height_tile,
				radius = required_core * cells_per_hex,
				x = entry.x, y = entry.y, q = entry.q, r = entry.r,
				core_hexes = required_core, kind = entry.kind, site = site,
				level_core_hexes = level_core,
			}
		else
			if entry.force_retry then forced_resource_repairs = forced_resource_repairs + 1 end
			local patch = add_patch(entry.kind, entry.x, entry.y, entry.q, entry.r,
				level_core, required_feather,
				{ resource_site = site,
					support_cells = required_core * cells_per_hex })
			if patch then site.modified = true end
			patch_result = patch and "installed" or "nil"
		end
		if entry.force_retry or retry_failed_markers[entry.marker]
			or retry_failed_resource_kinds[entry.kind .. "|" .. entry.resource] then
			OuterResourceRetryProvenance("CURRENT_CANDIDATE", {
				current_key = resource_site_key(entry.kind, entry.resource, entry.q, entry.r),
				prior_marker_key = tostring(retry_failed_markers[entry.marker] or ""),
				force_retry = tostring(entry.force_retry == true), patch_result = patch_result,
				kind = entry.kind, resource = entry.resource, q = entry.q, r = entry.r,
				core_radius = radius, required_core_radius = required_core,
				level_core_radius = level_core, feather_radius = required_feather,
			}, map)
		end
		resource_sites[#resource_sites + 1] = site
	end

	-- A cluster is discovered from marker-to-marker axial distance, never from a scenario or sector
	-- identity.  Candidate landing centers are chosen beside (not on top of) the deposits, minimizing
	-- height range first and distance to the cluster second.
	local cluster_minimum = math.max(1,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MINIMUM_DEPOSITS", 1)))
	local cluster_maximum_resources = math.max(cluster_minimum,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_DEPOSITS", 5)))
	local cluster_minimum_extractors = math.max(1,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MINIMUM_EXTRACTOR_DEPOSITS", 1)))
	local cluster_maximum_extractors = math.max(cluster_minimum_extractors,
		math.min(cluster_maximum_resources,
			math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_EXTRACTOR_DEPOSITS", 3))))
	local cluster_radius = math.max(4,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_RADIUS_HEXES", 12)))
	-- One pad per cluster, so this ceiling may never sit below the cluster ceiling.
	local maximum_rocket_pads = math.max(
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_COUNT", 12)),
		math.floor(cfg_number("OUTER_RESOURCE_ROCKET_PAD_MAXIMUM_COUNT", 12)))
	local rocket_extra_feather = math.max(3,
		cfg_number("OUTER_RESOURCE_ROCKET_PAD_EXTRA_FEATHER_HEXES", 6))
	local radius_reference = resources[1]
	local rocket_world_radius = radius_reference
		and offsets_world_radius_hexes(radius_reference.q, radius_reference.r,
			rocket_offsets, rocket_hex_radius) or rocket_hex_radius
	local rocket_level_core = math.ceil(rocket_world_radius + 1)
	local rocket_required_core = math.ceil(rocket_world_radius + 3)
	-- The level core reaches the centres of the first ring outside the pad shape, not their outer
	-- halves. Against a steep slope that ring stays steep, and the engine then marks every shape
	-- edge hex with two such neighbours unbuildable (g_NCF_MinUnbuildableNeighbours), so the same
	-- patch fails again on every repair. A pad that failed the previous authoritative audit levels
	-- one more hex per repair (at most up to the required core); pads that passed are untouched.
	local rocket_level_boost = type(map.SuperBigMapRocketPadLevelBoost) == "table"
		and map.SuperBigMapRocketPadLevelBoost or {}
	for _, previous in ipairs(type(map.SuperBigMapOuterResourceRocketPads) == "table"
		and map.SuperBigMapOuterResourceRocketPads or {}) do
		if previous.verified == false and previous.cluster_plan ~= nil then
			rocket_level_boost[previous.cluster_plan] = math.min(
				rocket_required_core - rocket_level_core,
				(rocket_level_boost[previous.cluster_plan] or 0) + 1)
		end
	end
	map.SuperBigMapRocketPadLevelBoost = rocket_level_boost
	local rocket_outer_radius = rocket_required_core + rocket_extra_feather
	local rocket_blend_fits = NewRocketBlendEdgeGuard(width, height,
		rocket_level_core * cells_per_hex, rocket_outer_radius * cells_per_hex,
		transition_minimum_width * cells_per_hex, cells_per_hex)
	local resource_clearance_index = NewRocketClearanceIndex(
		rocket_required_core + maximum_resource_core + 1)
	for _, entry in ipairs(resources) do resource_clearance_index.Add(entry.q, entry.r) end
	local rocket_clearance_index = NewRocketClearanceIndex(rocket_hex_radius * 2 + 4)
	local function resource_clearance(q, r)
		return not resource_clearance_index.Contains(q, r)
	end
	local function separated_from_rocket_pads(q, r)
		return not rocket_clearance_index.Contains(q, r)
	end
	local relief_directions = {
		{ 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
		{ 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 },
	}
	-- Planning only collects patches: this compute grid is immutable until all pad winners
	-- have been chosen. Keep samples local to this invocation (including repair retries), update
	-- pad exclusions at each commit, never cache readiness, and retain strict score ties.
	local rocket_height_cache = {}
	local rocket_sampling = {
		height_hits = 0, height_misses = 0, viable_candidates = 0,
		selected_groups = 0, relief_reads = 0,
		pruned_score = 0, pruned_range = 0,
	}
	local function cached_rocket_height(q, r, known_x, known_y)
		local row = rocket_height_cache[q]
		if not row then row = {}; rocket_height_cache[q] = row end
		local value = row[r]
		if value ~= nil then
			rocket_sampling.height_hits = rocket_sampling.height_hits + 1
			return value ~= false and value or nil
		end
		rocket_sampling.height_misses = rocket_sampling.height_misses + 1
		local x, y = known_x, known_y
		if x == nil then x, y = world_xy(q, r) end
		value = x and grid_value(x / height_tile, y / height_tile) or nil
		row[r] = value ~= nil and value or false
		return value
	end
	local function candidate_score(q, r, cq, cr, best_score, known_distance)
		local distance = known_distance or axial_distance(q, r, cq, cr)
		-- Range is nonnegative, and even a ready footprint cannot score below this.
		-- Equality cannot replace the earlier winner: the traversal uses strict '<'.
		if best_score and -1000000000 + distance >= best_score then
			rocket_sampling.pruned_score = rocket_sampling.pruned_score + 1
			return nil
		end
		if not resource_clearance(q, r) or not separated_from_rocket_pads(q, r) then return nil end
		local x, y = world_xy(q, r)
		if not x or not in_outer_band(x, y) then return nil end
		local edge_world = (rocket_outer_radius + 1) * hex_size
		if x < edge_world or y < edge_world or x >= map_w - edge_world
			or y >= map_h - edge_world then return nil end
		local center = cached_rocket_height(q, r, x, y)
		if not center then return nil end
		local ready, score_bias
		if best_score then
			-- Read-only live predicate, not a cached verdict. Planning does not mutate
			-- terrain/buildability or pads within this group's candidate traversal.
			ready = rocket_shape_ready(q, r)
			score_bias = ready and -1000000000 or 0
			if score_bias + distance >= best_score then
				rocket_sampling.pruned_score = rocket_sampling.pruned_score + 1
				return nil
			end
		end
		local range_min, range_max = center, center
		for _, offset in ipairs(rocket_offsets) do
			local z = cached_rocket_height(q + offset[1], r + offset[2])
			if not z then return nil end
			range_min, range_max = math.min(range_min, z), math.max(range_max, z)
			-- Additional samples can only widen the range. Use the original score's
			-- operation order; no approximate tolerance, changed weights or quota.
			if best_score and score_bias + (range_max - range_min) * 100 + distance
				>= best_score then
				rocket_sampling.pruned_range = rocket_sampling.pruned_range + 1
				return nil
			end
		end
		rocket_sampling.viable_candidates = rocket_sampling.viable_candidates + 1
		if ready == nil then ready = rocket_shape_ready(q, r) end
		return {
			x = x, y = y, q = q, r = r, ready_before = ready,
			height_range = range_max - range_min,
			score = (ready and -1000000000 or 0) + (range_max - range_min) * 100
				+ distance,
		}
	end
	local function finalize_rocket_relief(best)
		-- Surrounding relief is descriptive metadata, not a selection predicate or score.
		-- Reuse the winning center and perform the same eight reads only after selection.
		-- A direct center read certifies the immutable planning epoch before publication.
		local row = rocket_height_cache[best.q]
		local center = row and row[best.r]
		local cx, cy = best.x / height_tile, best.y / height_tile
		local reloaded_center = grid_value(cx, cy)
		rocket_sampling.relief_reads = rocket_sampling.relief_reads + 1
		if type(center) ~= "number" or reloaded_center ~= center then
			return false, "deferred rocket relief immutable-grid certificate failed"
		end
		local maximum_rise, higher = 0, 0
		for _, direction in ipairs(relief_directions) do
			local z = grid_value(cx + direction[1] * 12 * cells_per_hex,
				cy + direction[2] * 12 * cells_per_hex)
			rocket_sampling.relief_reads = rocket_sampling.relief_reads + 1
			if z and z - center >= mountain_rise then
				maximum_rise = math.max(maximum_rise, z - center)
				higher = higher + 1
			end
		end
		best.mountain = maximum_rise >= mountain_rise and higher >= 2
		best.maximum_rise, best.higher_samples = maximum_rise, higher
		rocket_sampling.selected_groups = rocket_sampling.selected_groups + 1
		return true
	end
	local cluster_groups_by_plan, cluster_groups = {}, {}
	for index, entry in ipairs(resources) do
		if entry.cluster_plan then
			local group = cluster_groups_by_plan[entry.cluster_plan]
			if not group then
				group = {
					plan = entry.cluster_plan, members = {},
					strength = entry.cluster_strength,
					resource_target = entry.cluster_resource_target,
					extractor_target = entry.cluster_extractor_target,
					anomaly_capacity = entry.cluster_anomaly_capacity,
					dome_bonus = entry.cluster_dome_bonus == true,
					reward_capacity = entry.cluster_reward_capacity,
					anchors = 0, premiums = 0, premium_limit = 1, settled = false,
				}
				cluster_groups_by_plan[entry.cluster_plan] = group
				cluster_groups[#cluster_groups + 1] = group
			end
			group.members[#group.members + 1] = index
			if entry.cluster_anchor then group.anchors = group.anchors + 1 end
			if entry.cluster_premium then group.premiums = group.premiums + 1 end
			-- A cluster that settled (sbm_deposits) may hold more than one premium deposit.
			if entry.cluster_premium_limit then
				group.premium_limit = math.max(group.premium_limit, entry.cluster_premium_limit)
			end
			if entry.cluster_settled then group.settled = true end
		end
	end
	table.sort(cluster_groups, function(a, b) return a.plan < b.plan end)
	local search_limit = cluster_radius + rocket_outer_radius + maximum_resource_core + 4
	local private_seed, seed_error = ResolveBoundedRocketSeed(map)
	if not private_seed then
		OptimizationFailure("seeded rocket planner", seed_error, map)
		if grid ~= raw and type(grid.free) == "function" then pcall(grid.free, grid) end
		return false, { reason = "rocket planning failed", error = seed_error,
			resources = #resources, patches = 0, rocket_sampling = rocket_sampling }
	end
	local rocket_search = NewBoundedRocketSearch(search_limit,
		math.min(search_limit, math.ceil(cluster_radius + rocket_required_core + maximum_resource_core + 1)),
		private_seed)
	rocket_sampling.bounded = rocket_search.stats
	for _, group in ipairs(cluster_groups) do
		if #rocket_sites >= maximum_rocket_pads then break end
		local members, extractor_members, sum_q, sum_r = group.members, 0, 0, 0
		for _, index in ipairs(members) do
			local entry = resources[index]
			if entry.kind == "extractor" then
				extractor_members = extractor_members + 1
			end
			sum_q, sum_r = sum_q + entry.q, sum_r + entry.r
		end
		if #members >= cluster_minimum and #members <= cluster_maximum_resources
			and extractor_members >= cluster_minimum_extractors
			and extractor_members <= cluster_maximum_extractors then
				local cq = math.floor(sum_q / #members + 0.5)
				local cr = math.floor(sum_r / #members + 0.5)
				local best = rocket_search.Choose(group.plan, function(dq, dr, distance, incumbent)
					local x, y = world_xy(cq + dq, cr + dr)
					if not x or not rocket_blend_fits(x / height_tile, y / height_tile) then
						rocket_sampling.edge_rejected = (rocket_sampling.edge_rejected or 0) + 1
						return nil
					end
					return candidate_score(cq + dq, cr + dr, cq, cr, incumbent, distance)
				end)
				if not best then
					local reason = "finite seeded rocket search exhausted for cluster " .. tostring(group.plan)
					OptimizationFailure("seeded rocket planner", reason, map)
					if grid ~= raw and type(grid.free) == "function" then pcall(grid.free, grid) end
					return false, { reason = "rocket planning failed", error = reason,
						resources = #resources, patches = 0, rocket_sampling = rocket_sampling }
				end
				if best then
					local relief_ok, relief_error = finalize_rocket_relief(best)
					if not relief_ok then
						OptimizationFailure("rocket terrain sampling", relief_error, map)
						if grid ~= raw and type(grid.free) == "function" then pcall(grid.free, grid) end
						return false, { reason = "rocket planning failed", error = relief_error,
							resources = #resources, patches = 0, rocket_sampling = rocket_sampling }
					end
					best.members = #members
					best.extractor_members = extractor_members
					best.cluster_plan = group.plan
					best.strength = group.strength
					best.resource_target = group.resource_target
					best.extractor_target = group.extractor_target
					best.anomaly_capacity = group.anomaly_capacity
					best.dome_bonus = group.dome_bonus == true
					best.reward_capacity = group.reward_capacity
					best.anchor_members = group.anchors
					best.premium_members = group.premiums
					best.premium_limit = group.premium_limit
					best.settled = group.settled
					best.cluster_q, best.cluster_r = cq, cr
					-- Rebuild every planned landing footprint from the finalized height field. The
					-- engine's pre-rebuild buildable grid can report a pad ready and then invalidate an
					-- edge hex on the authoritative rebuild, so readiness is not safe as a write skip.
					best.modified = true
					best.shape_radius = rocket_hex_radius
					best.world_shape_radius = rocket_world_radius
					best.level_boost = rocket_level_boost[group.plan]
					add_patch("rocket", best.x, best.y, best.q, best.r,
						-- As with extractors, the live shape is center-based but the final buildable
						-- verdict consumes the surrounding cells of every edge hex. Keep that broad
						-- support band gently graded; only the shape plus one hex is perfectly level.
						rocket_level_core + (rocket_level_boost[group.plan] or 0),
						rocket_outer_radius,
						{ rocket_site = best,
							support_cells = rocket_required_core * cells_per_hex })
					rocket_sites[#rocket_sites + 1] = best
					rocket_clearance_index.Add(best.q, best.r)
				end
		end
	end

	-- If a required new core actually intersects an already-valid resource guard, preserving the old
	-- pixels cannot satisfy both footprints.  Promote just that connected guard to a shaped core;
	-- the component harmonization below gives the touching footprints one shared minimum-movement
	-- elevation.  Guards touched only by a feather remain completely unchanged.
	local promoted = true
	while promoted do
		promoted = false
		for index = #protected_ready_sites, 1, -1 do
			local protected = protected_ready_sites[index]
			local intersects_core = false
			for _, patch in ipairs(patches) do
				local dx, dy = protected.cx - patch.cx, protected.cy - patch.cy
				local radius = protected.radius + patch.support_cells
				if dx * dx + dy * dy <= radius * radius then
					intersects_core = true
					break
				end
			end
			if intersects_core then
				local site = protected.site
				local feather = protected.core_hexes
					+ (protected.kind == "extractor" and 4 or 3)
				if add_patch(protected.kind, protected.x, protected.y, protected.q, protected.r,
					protected.level_core_hexes, feather, { resource_site = site,
						support_cells = protected.core_hexes * cells_per_hex }) then
					site.modified = true
				end
				table.remove(protected_ready_sites, index)
				promoted = true
			end
		end
	end

	-- Overlapping required cores must describe one plane; otherwise the last patch would make the
	-- preceding footprint non-buildable.  Connected components are geometric and deterministic, and
	-- receive the median of their local target heights to minimize total vertical displacement.
	local parents = {}
	for index = 1, #patches do parents[index] = index end
	local function root(index)
		while parents[index] ~= index do
			parents[index] = parents[parents[index]]
			index = parents[index]
		end
		return index
	end
	local function join(a, b)
		a, b = root(a), root(b)
		if a ~= b then parents[math.max(a, b)] = math.min(a, b) end
	end
	for a = 1, #patches do
		for b = a + 1, #patches do
			local dx = patches[a].cx - patches[b].cx
			local dy = patches[a].cy - patches[b].cy
			local radius = patches[a].support_cells + patches[b].support_cells
			if dx * dx + dy * dy <= radius * radius then join(a, b) end
		end
	end
	local target_groups = {}
	for index, patch in ipairs(patches) do
		local group = root(index)
		target_groups[group] = target_groups[group] or {}
		target_groups[group][#target_groups[group] + 1] = patch.target
	end
	for group, targets in pairs(target_groups) do
		table.sort(targets)
		local target = targets[math.floor((#targets + 1) / 2)]
		for index, patch in ipairs(patches) do
			if root(index) == group then
				patch.target = target
				-- Touching footprints must share the whole plane, not just its center height.
				-- Otherwise restoring a sloped pile inside a level extractor cuts another rim.
				if #targets > 1 then patch.grade_x, patch.grade_y = 0, 0 end
			end
		end
	end

	-- A fixed feather width can be mathematically continuous yet remain visible when a mountain
	-- footprint needs a large cut or fill. Measure the finalized core delta after overlapping pads
	-- have been harmonized, then enlarge only its transition until the added grade is gentle. The
	-- cap bounds generation cost; the low-amplitude angular warp below adds shape without creating
	-- the scalloped shadow arcs produced by aggressive boundary distortion.
	local adaptive_transition_cap = 36 * cells_per_hex
	for _, patch in ipairs(patches) do
		local maximum_core_delta = 0
		for sample_index = 0, 23 do
			local angle = sample_index * math.pi * 2 / 24
			local dx = math.cos(angle) * patch.core_cells
			local dy = math.sin(angle) * patch.core_cells
			local old = grid_value(patch.cx + dx, patch.cy + dy)
			if old then
				local shape_target = patch.kind == "surface"
					and (patch.target + patch.grade_x * dx + patch.grade_y * dy)
					or patch.target
				-- World units: the transition width below is cells per world height unit.
				maximum_core_delta = math.max(maximum_core_delta,
					math.abs(old - shape_target) * unit_scale)
			end
		end
		local existing_transition = patch.outer_cells - patch.core_cells
		local adaptive_transition = math.min(adaptive_transition_cap,
			maximum_core_delta * 0.65)
		patch.outer_cells = patch.core_cells
			+ math.max(existing_transition, adaptive_transition)
		patch.maximum_core_delta = maximum_core_delta
	end
	-- Later feathers must preserve earlier gameplay cores as well as native-ready footprints.
	-- This lets one smooth pass satisfy every core without a hard-edged restoration pass afterward.
	local completed_patch_cores = {}
	local function protected_ready_sites_near(cx, cy, visit_radius, transition)
		local nearby = {}
		local function consider(protected)
			local dx, dy = protected.cx - cx, protected.cy - cy
			local reach = visit_radius + protected.radius + (transition or 0)
			if dx * dx + dy * dy <= reach * reach then
				nearby[#nearby + 1] = protected
			end
		end
		for _, protected in ipairs(protected_ready_sites) do consider(protected) end
		for _, protected in ipairs(completed_patch_cores) do consider(protected) end
		return nearby
	end

	-- Native raster (ported from the optimization line: adabf65, 217275b, caf42f4, 71b4948). The
	-- organic feather is intentionally low-frequency: evaluate its trigonometric boundary on one
	-- sample per four height cells, resample that bounded mask natively, keep the exact gameplay
	-- core/protected circles native at full resolution, and apply the same fixed-order height formula
	-- as the former pixel loop with native grid arithmetic on patch-local data. Terrain remains
	-- untouched until the one SetHeightGrid below.
	-- There is deliberately no scalar fallback. A missing primitive or a failed native step is an
	-- optimization failure that must be seen (OptimizationFailure), never a quietly repaired map.
	local native_new_grid = Global("NewComputeGrid")
	local native_resample = Global("GridResample")
	local native_mul_div_add = Global("GridMulDivAdd")
	local native_add_mul_div = Global("GridAddMulDiv")
	local native_add = Global("GridAdd")
	local native_circle_set = Global("GridCircleSet")
	local native_clamp = Global("GridClamp")
	local native_abs = Global("GridAbs")
	local native_count = Global("GridCount")
	local native_repack = Global("GridRepack")
	local native_is_compute = Global("IsComputeGrid")
	local mask_api = {}
	for _, name in ipairs({ "NewComputeGrid", "GridMulDivAdd",
		"GridAdd", "GridAddMulDiv", "GridPow", "GridAbs", "GridMask", "GridClamp",
		"GridRound", "GridCount", "GridForeach", "point", "box" }) do
		mask_api[name] = Global(name)
	end
	local box_fn = Global("box")
	local native_missing = {}
	local function require_native(name, value)
		if type(value) ~= "function" then native_missing[#native_missing + 1] = name end
	end
	require_native("NewComputeGrid", native_new_grid)
	require_native("GridResample", native_resample)
	require_native("GridMulDivAdd", native_mul_div_add)
	require_native("GridAddMulDiv", native_add_mul_div)
	require_native("GridAdd", native_add)
	require_native("GridCircleSet", native_circle_set)
	require_native("GridClamp", native_clamp)
	require_native("GridAbs", native_abs)
	require_native("GridCount", native_count)
	require_native("GridRepack", native_repack)
	require_native("IsComputeGrid", native_is_compute)
	for name, value in pairs(mask_api) do require_native(name, value) end
	for _, name in ipairs({ "GridPow", "GridMask", "GridRound", "GridForeach" }) do
		require_native(name, mask_api[name])
	end
	require_native("box", box_fn)
	require_native("grid.copyrect", grid.copyrect)
	require_native("grid.new_instance", grid.new_instance)
	if grid == raw then require_native("grid.clone", grid.clone) end
	local native_weight_scale, native_height_scale = 4096, 256
	local native_tile_step = math.floor(height_tile + 0.5)
	local native_sample_step = 4
	local native_raster_cells, native_mask_samples, dirty_height_regions = 0, 0, {}
	local modified_cells, shaped_patches = 0, 0

	local function patch_sort()
		-- Resource access first, then rocket pads. A rocket core therefore remains exactly level even
		-- where its feather overlaps a smaller resource-access feather.
		local patch_order = { surface = 1, extractor = 2, rocket = 3 }
		table.sort(patches, function(a, b)
			local a_order = patch_order[a.kind] or 2
			local b_order = patch_order[b.kind] or 2
			if a_order == b_order then
				if a.q == b.q then return a.r < b.r end
				return a.q < b.q
			end
			return a_order < b_order
		end)
	end

	local function aligned_native_bounds(patch, radius, margin, sample_step)
		local x0 = math.max(0, math.floor(patch.cx - radius - margin))
		local y0 = math.max(0, math.floor(patch.cy - radius - margin))
		local x1 = math.min(width - 1, math.ceil(patch.cx + radius + margin))
		local y1 = math.min(height - 1, math.ceil(patch.cy + radius + margin))
		if sample_step > 1 then
			x0 = math.max(0, math.floor(x0 / sample_step) * sample_step)
			y0 = math.max(0, math.floor(y0 / sample_step) * sample_step)
			x1 = math.min(width - 1, math.ceil(x1 / sample_step) * sample_step)
			y1 = math.min(height - 1, math.ceil(y1 / sample_step) * sample_step)
			local missing_x = (sample_step - ((x1 - x0) % sample_step)) % sample_step
			local missing_y = (sample_step - ((y1 - y0) % sample_step)) % sample_step
			if missing_x > 0 then
				if x1 + missing_x <= width - 1 then x1 = x1 + missing_x
				elseif x0 >= missing_x then x0 = x0 - missing_x
				else sample_step = 1 end
			end
			if sample_step > 1 and missing_y > 0 then
				if y1 + missing_y <= height - 1 then y1 = y1 + missing_y
				elseif y0 >= missing_y then y0 = y0 - missing_y
				else sample_step = 1 end
			end
		end
		return x0, y0, x1, y1, sample_step
	end

	-- Qualified f32 mask with scalar correction at uncertain rounding boundaries.
	-- Bounds and arithmetic premises: native_outer_mask_source_audit.md in _ralph.
	-- Unsupported numeric domains retain the literal scalar mask below.
	local NativeOuterMask = function(api, row, scalar, epsilon_numerator)
	    local math, type, ipairs = math, type, ipairs
	    local w, h, step = row.width, row.height, row.sample_step
	    local p = row.patch
	    local stats = { corrected = 0, changed_by_correction = 0, samples = w*h,
	        experimental_epsilon_numerator = epsilon_numerator, certificate_proved = false, domain_qualified = false }
	    local function integer(v) return type(v)=='number' and v==math.floor(v) end
	    local function finite(v) return type(v)=='number' and v==v and math.abs(v)<=1048576 end
	    local failure
	    local function require_value(ok, why)
	        if not ok then failure=failure or why;return false end
	        return true
	    end
	    if row.atan2_present or not integer(w) or not integer(h) or w<2 or h<2
	        or w>4096 or h>4096 or (step~=1 and step~=4) or not integer(row.x0)
	        or not finite(row.x0) or not integer(row.y0) or not finite(row.y0)
	        or not finite(p.core_cells) or p.core_cells<1 or not finite(p.phase)
	        or not finite(row.base_transition) or row.base_transition<1 or p.core_cells>row.base_transition
	        or not finite(p.relief_x) or not finite(p.relief_y)
	        or math.abs(p.relief_x)>1 or math.abs(p.relief_y)>1
	        or not finite(row.irregularity) or row.irregularity<0 or row.irregularity>0.45
	        or (epsilon_numerator~=nil and (not integer(epsilon_numerator)
	            or epsilon_numerator<1 or epsilon_numerator>16)) then
	        return nil, stats, 'unsupported research domain'
	    end
	    if not finite(row.radius) or row.radius~=p.core_cells+row.base_transition*1.35 then
	        return nil,stats,'outer radius does not match scalar bound'
	    end
	    local harmonic=.52*math.sin(p.phase)+.30*math.sin(-p.phase*1.37)+.18*math.sin(p.phase*.73)
	    if not finite(harmonic) or math.abs(harmonic)>1
	        or (row.cached_zero_harmonic~=nil and row.cached_zero_harmonic~=harmonic) then
	        return nil,stats,'native outer harmonic domain/cache'
	    end
	    local function domain(cx, cy)
	        if not integer(cx) or not finite(cx) or not integer(cy) or not finite(cy) then return false end
	        local dx=math.max(math.abs(row.x0-cx),math.abs(row.x0+(w-1)*step-cx))
	        local dy=math.max(math.abs(row.y0-cy),math.abs(row.y0+(h-1)*step-cy))
	        return dx*dx+dy*dy<=16777216
	    end
	    if not domain(p.cx,p.cy) then return nil,stats,'coordinate square domain' end
	    local allowance_units=324
	    local hard_cutoffs={}
	    for index,g in ipairs(row.guards) do
	        if not domain(g.cx,g.cy) or not finite(g.radius) or g.radius<1
	            or not finite(g.transition) or g.transition<0
	            or (g.transition>0 and (g.transition<0.25 or g.transition>128)) then
	            return nil,stats,'unsupported protection domain'
	        end
	        if g.transition>0 then allowance_units=allowance_units+82+6.0*g.radius/g.transition end
	        if g.transition==0 then
	            -- Numeric qualification precedes allocation. Retain the literal
	            -- scalar sqrt/tangency predicate, including its cutoff adjustment.
	            local cutoff=math.floor(g.radius*g.radius)
	            local resolved=false
	            for attempt=1,4 do
	                if cutoff>0 and math.sqrt(cutoff)>g.radius then cutoff=cutoff-1
	                elseif math.sqrt(cutoff+1)<=g.radius then cutoff=cutoff+1
	                else resolved=true;break end
	            end
	            if not resolved or cutoff<0 or cutoff>=8388608 then
	                return nil,stats,'hard guard threshold domain'
	            end
	            hard_cutoffs[index]=cutoff
	        end
	    end
	    local derived_numerator=math.ceil(allowance_units/256.0)
	    if derived_numerator>16 then return nil,stats,'research error budget exceeds supported range' end
	    if epsilon_numerator and epsilon_numerator<derived_numerator then
	        return nil,stats,'manual error budget below derived allowance'
	    end
	    epsilon_numerator=epsilon_numerator or derived_numerator
	    stats.experimental_epsilon_numerator=epsilon_numerator
	    stats.derived_numerator=derived_numerator
	    stats.domain_qualified = true
	    local owned, lookup = {}, {}
	    local function own(grid)
	        if not require_value(grid~=nil and grid~=false,'native outer allocation failed') then return nil end
	        if grid and not lookup[grid] then lookup[grid]=true;owned[#owned+1]=grid end
	        return grid
	    end
	    local function clone(grid) if not grid then return nil end;return own(grid:clone()) end
	    local function new() return own(api.NewComputeGrid(w,h,'f',32)) end
	    local function ratio(value)
	        if not require_value(finite(value),'nonfinite native coefficient') then return nil end
	        local q=1073741824
	        while math.abs(value)*q>16777215 do q=q/2 end
	        return math.floor(value*q+0.5),q
	    end
	    local function mul(grid,value)
	        local n,q=ratio(value)
	        if not n then return false end
	        api.GridMulDivAdd(grid,n,q,0)
	        return true
	    end
	    local function add(grid,value)
	        local n,q=ratio(value)
	        if not n then return false end
	        -- Powers-of-two scaling is exact; API arguments remain integral.
	        api.GridMulDivAdd(grid,q,1,n)
	        api.GridMulDivAdd(grid,1,q,0)
	        return true
	    end
	    local function finite_positive(grid)
	        return require_value(api.GridCount(grid,0,2147483647)==w*h,'nonfinite/out-of-range native arithmetic')
	    end
	    local function reciprocal(grid)
	        local original=clone(grid)
	        if not original then return false end
	        api.GridPow(grid,-1,1)
	        if not finite_positive(grid) then return false end
	        api.GridMulDivAdd(original,grid,1,-1);api.GridAbs(original)
	        api.GridMulDivAdd(original,16777216,1,0)
	        api.GridClamp(original,0,16)
	        if not require_value(api.GridCount(original,4,32)==0,'native outer reciprocal residual') then return false end
	        stats.reciprocal_checks=(stats.reciprocal_checks or 0)+1
	        return true
	    end
	    local function field(axis,center)
	        local grid=new()
	        if not grid then return nil end
	        local extent=axis=='x' and w or h
	        for i=0,extent-1 do
	            if axis=='x' then grid:set(i,0,i*step) else grid:set(0,i,i*step) end
	        end
	        local filled,across=1,axis=='x' and h or w
	        while filled<across do
	            local count=math.min(filled,across-filled)
	            local box=axis=='x' and api.box(0,0,w,count) or api.box(0,0,count,h)
	            local point=axis=='x' and api.point(0,filled) or api.point(filled,0)
	            grid:copyrect(grid,box,point)
	            filled=filled+count
	        end
	        api.GridMulDivAdd(grid,1,1,(axis=='x' and row.x0 or row.y0)-center)
	        return grid
	    end
	    local function distance(cx,cy,need_root)
	        local x,y=field('x',cx),field('y',cy)
	        if not x or not y then return nil end
	        local square,y2=clone(x),clone(y)
	        if not square or not y2 then return nil end
	        api.GridMulDivAdd(square,x,1,0);api.GridMulDivAdd(y2,y,1,0)
	        api.GridAdd(square,y2)
	        -- Squares/sum are exact within the qualified integer domain.
	        if need_root==false then return nil,x,y,square end
	        local squared=clone(square)
	        if not squared then return nil end
	        api.GridClamp(squared,1,2147483647)
	        local radius=clone(squared)
	        if not radius then return nil end
	        api.GridPow(radius,1,2)
	        if not finite_positive(radius) then return nil end
	        local residual=clone(radius)
	        if not residual then return nil end
	        api.GridMulDivAdd(residual,radius,1,0)
	        api.GridAddMulDiv(residual,squared,-1);api.GridAbs(residual)
	        api.GridAddMulDiv(residual,squared,-2,16777216)
	        api.GridMulDivAdd(residual,1073741824,1,0)
	        api.GridClamp(residual,0,16)
	        if not require_value(api.GridCount(residual,1,32)==0,'native outer root residual') then return nil end
	        stats.root_checks=(stats.root_checks or 0)+1
	        return radius,x,y,square
	    end
	    local function smooth(t)
	        local polynomial=clone(t)
	        if not polynomial then return nil end
	        api.GridMulDivAdd(polynomial,6,1,-15)
	        api.GridMulDivAdd(polynomial,t,1,10)
	        local cube=clone(t)
	        if not cube then return nil end
	        api.GridMulDivAdd(cube,t,1,0);api.GridMulDivAdd(cube,t,1,0)
	        api.GridMulDivAdd(polynomial,cube,1,0)
	        return polynomial
	    end
	    local result
	    local ok,why=pcall(function()
	        local radius,x,y=distance(p.cx,p.cy)
	        if not radius then return end
	        local inverse=clone(radius)
	        if not inverse then return end
	        api.GridClamp(inverse,1,2147483647)
	        if not reciprocal(inverse) then return end
	        api.GridMulDivAdd(x,inverse,1,0);api.GridMulDivAdd(y,inverse,1,0)
	        if not mul(x,p.relief_x) or not mul(y,p.relief_y) then return end
	        api.GridAdd(x,y)
	        local along=x
	        local width=clone(along)
	        if not width then return end
	        api.GridMulDivAdd(width,along,1,0);api.GridMulDivAdd(width,24,100,0)
	        if not add(width,1+row.irregularity*harmonic-.12) then return end
	        local linear=clone(along)
	        if not linear then return end
	        api.GridMulDivAdd(linear,-6,100,0);api.GridAdd(width,linear)
	        -- Clamp endpoints are integer-only: use the exactly scaled U24 interval.
	        api.GridMulDivAdd(width,16777216,1,0)
	        api.GridClamp(width,8388608,22649242)
	        api.GridMulDivAdd(width,1,16777216,0)
	        if not mul(width,row.base_transition) or not reciprocal(width) then return end
	        if not add(radius,-p.core_cells) then return end
	        api.GridMulDivAdd(radius,width,1,0)
	        api.GridClamp(radius,0,1)
	        local weight=smooth(radius)
	        if not weight then return end
	        api.GridMulDivAdd(weight,-1,1,1);api.GridClamp(weight,0,1)
	        for index,g in ipairs(row.guards) do
	            local d,_,_,square=distance(g.cx,g.cy,g.transition>0)
	            if not square or (g.transition>0 and not d) then return end
	            local protection
	            if g.transition==0 then
	                local cutoff=hard_cutoffs[index]
	                protection=new()
	                if not protection then return end
	                api.GridMulDivAdd(square,2,1,0)
	                -- Inputs are even exact integers; threshold is odd and <2^24.
	                api.GridMask(square,protection,2*cutoff+1,2147483647)
	                stats.hard_guards=(stats.hard_guards or 0)+1
	            else
	                if not add(d,-g.radius) then return end
	                -- Reciprocal coefficient is rounded on the CPU for this prototype;
	                -- its exact production error treatment remains an open proof obligation.
	                if not mul(d,1.0/g.transition) then return end
	                api.GridClamp(d,0,1)
	                protection=smooth(d)
	                if not protection then return end
	                api.GridClamp(protection,0,1)
	            end
	            api.GridMulDivAdd(weight,protection,1,0)
	        end
	        api.GridClamp(weight,0,1)
	        local lower,upper=clone(weight),clone(weight)
	        if not lower or not upper then return end
	        if not add(lower,-epsilon_numerator/65536.0) or not add(upper,epsilon_numerator/65536.0) then return end
	        api.GridClamp(lower,0,1);api.GridClamp(upper,0,1)
	        api.GridMulDivAdd(lower,4096,1,0);api.GridRound(lower)
	        api.GridMulDivAdd(upper,4096,1,0);api.GridRound(upper)
	        local uncertain=clone(upper)
	        if not uncertain then return end
	        api.GridAddMulDiv(uncertain,lower,-1)
	        api.GridMulDivAdd(uncertain,2,1,0) -- positive >=2; enumeration bound1 has no equality ambiguity
	        local expected=api.GridCount(uncertain,1,2147483647)
	        api.GridMulDivAdd(weight,4096,1,0);api.GridRound(weight)
	        local seen={}
	        api.GridForeach(uncertain,function(value,cx,cy)
	            if failure then return end
	            if not require_value(integer(cx) and integer(cy) and cx>=0 and cy>=0 and cx<w and cy<h,
	                'native outer correction coordinate escaped patch') then return end
	            local key=cy*w+cx
	            if not require_value(not seen[key],'duplicate native outer correction') then return end
	            seen[key]=true
	            local exact=scalar(cx,cy)
	            if not require_value(integer(exact) and exact>=0 and exact<=4096,'invalid scalar outer correction') then return end
	            if weight:get(cx,cy)~=exact then stats.changed_by_correction=stats.changed_by_correction+1 end
	            weight:set(cx,cy,exact);stats.corrected=stats.corrected+1
	        end,1,2147483647)
	        if failure then return end
	        if not require_value(type(expected)=='number' and expected==stats.corrected,'native outer correction census') then return end
	        result=weight
	        stats.allocations=#owned
	    end)
	    if failure then ok=false;why=failure end
	    local cleanup_error
	    for i=#owned,1,-1 do
	        if not ok or owned[i]~=result then
	            local freed,err=pcall(owned[i].free,owned[i])
	            if not freed then cleanup_error=tostring(err) end
	        end
	    end
	    if cleanup_error then
	        if result then pcall(result.free,result) end
	        return nil,stats,'native outer cleanup: '..cleanup_error
	    end
	    if not ok then return nil,stats,tostring(why) end
	    return result,stats
	end

	local native_mask_failure
	local function apply_native_patch(patch)
		local owned, owned_lookup = {}, {}
		local function own(value)
			if value and not owned_lookup[value] then
				owned_lookup[value] = true
				owned[#owned + 1] = value
			end
			return value
		end
		local ok, changed, raster_cells, mask_samples = pcall(function()
			local base_transition = math.max(cells_per_hex * 2,
				patch.outer_cells - patch.core_cells)
			-- The angular warp is applied to transition width, not total pad radius. Therefore even
			-- the narrowest inward lobe leaves the exact circular gameplay core wholly intact.
			local maximum_width_scale = 1.35
			local radius = patch.core_cells + base_transition * maximum_width_scale
			local margin = 2
			local sample_step = native_sample_step
			local protection_transition = transition_minimum_width * cells_per_hex
			local nearby_protected = protected_ready_sites_near(patch.cx, patch.cy, radius,
				protection_transition)
			local protection_blends = {}
			for _, protected in ipairs(nearby_protected) do
				local dx, dy = patch.cx - protected.cx, patch.cy - protected.cy
				-- Never attenuate the new exact gameplay core. Intersecting guards were already
				-- promoted and harmonized above; the remaining gap bounds this transition.
				local gap = math.sqrt(dx * dx + dy * dy) - protected.radius - patch.core_cells
				protection_blends[#protection_blends + 1] = {
					cx = protected.cx, cy = protected.cy, radius = protected.radius,
					transition = math.min(protection_transition, math.max(0, gap)),
				}
			end
			local x0, y0, x1, y1
			x0, y0, x1, y1, sample_step =
				aligned_native_bounds(patch, radius, margin, sample_step)
			local local_width, local_height = x1 - x0 + 1, y1 - y0 + 1
			assert(local_width > 0 and local_height > 0, "empty native patch bounds")
			assert(sample_step == 1
				or ((local_width - 1) % sample_step == 0
					and (local_height - 1) % sample_step == 0),
				"unaligned native mask bounds")
			local local_box = box_fn(0, 0, local_width, local_height)
			local source_box = box_fn(x0, y0, x1 + 1, y1 + 1)
			local source_native = own(grid:new_instance(local_width, local_height))
			assert(source_native and type(source_native.copyrect) == "function",
				"native source allocation failed")
			source_native:copyrect(grid, source_box, point_fn(0, 0))
			local source = own(native_repack(source_native, "f", 32, true))
			assert(source, "native signed source conversion failed")

			local height_grid = own(source:clone())
			native_mul_div_add(height_grid, native_height_scale, 1, 0)
			local plane_seed = own(native_new_grid(2, 2, "f", 32))
			assert(plane_seed, "native plane allocation failed")
			local function scaled_plane(x, y)
				-- Building feathers must interpolate toward their level target. Combining
				-- a fitted plane at w^3 with its level correction at w gives that plane
				-- the negative coefficient w^3-w: steep grades can excavate a moat (or
				-- raise a rim) outside a perfectly valid core. A constant building plane
				-- keeps every blended height between its original value and the target,
				-- without widening cores or changing the C2/protection masks.
				if patch.kind ~= "surface" then
					return math.floor(patch.target * native_height_scale + 0.5)
				end
				local value = patch.target + patch.grade_x * (x - patch.cx)
					+ patch.grade_y * (y - patch.cy)
				return math.floor(value * native_height_scale + 0.5)
			end
			plane_seed:set(0, 0, scaled_plane(x0, y0))
			plane_seed:set(1, 0, scaled_plane(x1, y0))
			plane_seed:set(0, 1, scaled_plane(x0, y1))
			plane_seed:set(1, 1, scaled_plane(x1, y1))
			local plane = own(native_resample(plane_seed, local_width, local_height, true))
			assert(plane, "native plane resample failed")

			local mask, samples = nil, 0
			local center_x = math.floor((patch.cx - x0) * height_tile + 0.5)
			local center_y = math.floor((patch.cy - y0) * height_tile + 0.5)
			local core_radius_world = math.floor(patch.core_cells * height_tile + 0.5)
			do
				local coarse_width = math.floor((local_width - 1) / sample_step) + 1
				local coarse_height = math.floor((local_height - 1) / sample_step) + 1
				local coarse = own(native_new_grid(coarse_width, coarse_height, "f", 32))
				assert(coarse, "native coarse-mask allocation failed")
				-- Missing atan2 deliberately means angle0. Reuse its literal harmonic
				-- within this patch; do not change that existing terrain fallback.
				local function fill_scalar_coarse()
				local cached_zero_sine, cached_zero_harmonic
				for coarse_y = 0, coarse_height - 1 do
					local y = y0 + coarse_y * sample_step
					for coarse_x = 0, coarse_width - 1 do
						local x = x0 + coarse_x * sample_step
						local dx, dy = x - patch.cx, y - patch.cy
						local distance = math.sqrt(dx * dx + dy * dy)
						local weight = 0
						if distance <= patch.core_cells then
							weight = 1
						elseif distance < radius then
							-- width_scale is capped at maximum_width_scale, so radius bounds
							-- every angular lobe. Neither the exact core nor the guaranteed-zero
							-- exterior needs trigonometry. Keep transition arithmetic unchanged.
							local angle = math.atan2 and math.atan2(dy, dx) or 0
							local ux, uy = 1, 0
							if distance > 0.0001 then ux, uy = dx / distance, dy / distance end
							local along_relief = ux * patch.relief_x + uy * patch.relief_y
							local sine = math.sin
							local harmonic
							if angle == 0 and sine == cached_zero_sine then
								harmonic = cached_zero_harmonic
							else
								harmonic = 0.52 * math.sin(3 * angle + patch.phase)
									+ 0.30 * math.sin(5 * angle - patch.phase * 1.37)
									+ 0.18 * math.sin(7 * angle + patch.phase * 0.73)
								if angle == 0 and sine == math.sin then
									cached_zero_sine, cached_zero_harmonic = sine, harmonic
								end
							end
							local width_scale = 1 + transition_irregularity * harmonic
								+ 0.12 * (2 * along_relief * along_relief - 1)
								- 0.06 * along_relief
							width_scale = math.max(0.50,
								math.min(maximum_width_scale, width_scale))
							local outer_radius = patch.core_cells + base_transition * width_scale
							if distance < outer_radius then
								local t = (distance - patch.core_cells)
									/ math.max(0.0001, outer_radius - patch.core_cells)
								t = math.max(0, math.min(1, t))
								local smooth = t * t * t * (t * (t * 6 - 15) + 10)
								weight = 1 - smooth
							end
						end
						for _, protected in ipairs(protection_blends) do
							-- Zero times any finite protection weight remains zero. Stop only
							-- at exact zero; do not quantize or prune a small nonzero feather.
							if weight == 0 then break end
							local px, py = x - protected.cx, y - protected.cy
							weight = weight * ProtectedTerrainBlendWeight(math.sqrt(px * px + py * py),
								protected.radius, protected.transition)
						end
						coarse:set(coarse_x, coarse_y,
							math.floor(weight * native_weight_scale + 0.5))
					end
				end
				end
                local cached_zero_sine, cached_zero_harmonic
                local function scalar_native_weight(cx, cy)
                    local x, y = x0 + cx * sample_step, y0 + cy * sample_step
local dx, dy = x - patch.cx, y - patch.cy
						local distance = math.sqrt(dx * dx + dy * dy)
						local weight = 0
						if distance <= patch.core_cells then
							weight = 1
						elseif distance < radius then
							-- width_scale is capped at maximum_width_scale, so radius bounds
							-- every angular lobe. Neither the exact core nor the guaranteed-zero
							-- exterior needs trigonometry. Keep transition arithmetic unchanged.
							local angle = math.atan2 and math.atan2(dy, dx) or 0
							local ux, uy = 1, 0
							if distance > 0.0001 then ux, uy = dx / distance, dy / distance end
							local along_relief = ux * patch.relief_x + uy * patch.relief_y
							local sine = math.sin
							local harmonic
							if angle == 0 and sine == cached_zero_sine then
								harmonic = cached_zero_harmonic
							else
								harmonic = 0.52 * math.sin(3 * angle + patch.phase)
									+ 0.30 * math.sin(5 * angle - patch.phase * 1.37)
									+ 0.18 * math.sin(7 * angle + patch.phase * 0.73)
								if angle == 0 and sine == math.sin then
									cached_zero_sine, cached_zero_harmonic = sine, harmonic
								end
							end
							local width_scale = 1 + transition_irregularity * harmonic
								+ 0.12 * (2 * along_relief * along_relief - 1)
								- 0.06 * along_relief
							width_scale = math.max(0.50,
								math.min(maximum_width_scale, width_scale))
							local outer_radius = patch.core_cells + base_transition * width_scale
							if distance < outer_radius then
								local t = (distance - patch.core_cells)
									/ math.max(0.0001, outer_radius - patch.core_cells)
								t = math.max(0, math.min(1, t))
								local smooth = t * t * t * (t * (t * 6 - 15) + 10)
								weight = 1 - smooth
							end
						end
						for _, protected in ipairs(protection_blends) do
							-- Zero times any finite protection weight remains zero. Stop only
							-- at exact zero; do not quantize or prune a small nonzero feather.
							if weight == 0 then break end
							local px, py = x - protected.cx, y - protected.cy
							weight = weight * ProtectedTerrainBlendWeight(math.sqrt(px * px + py * py),
								protected.radius, protected.transition)
						end
						return math.floor(weight * native_weight_scale + 0.5)
                end
                local native_coarse, mask_stats, mask_error = NativeOuterMask(mask_api, {
                    patch = patch, guards = protection_blends, radius = radius,
                    base_transition = base_transition, irregularity = transition_irregularity,
                    x0 = x0, y0 = y0, width = coarse_width, height = coarse_height,
                    sample_step = sample_step, atan2_present = math.atan2 ~= nil,
                }, scalar_native_weight)
                if native_coarse then
                    coarse = own(native_coarse)
                elseif mask_stats.domain_qualified then
                    -- Never install a partial working grid after a native failure.
                    native_mask_failure = tostring(mask_error or "native outer mask returned no result")
                    return nil, nil, nil
                else
                    -- Numeric nonqualification selects the original scalar mask,
                    -- matching the accepted apron mask's domain dispatch contract.
                    fill_scalar_coarse()
                end
				samples = coarse_width * coarse_height
				mask = own(native_resample(coarse, local_width, local_height, true))
				assert(mask, "native mask resample failed")
				native_clamp(mask, 0, native_weight_scale)
				local support = own(native_new_grid(local_width, local_height, "f", 32))
				assert(support, "native support-mask allocation failed")
				native_circle_set(support, native_weight_scale, center_x, center_y,
					math.ceil(radius * height_tile), 0, native_tile_step)
				native_mul_div_add(mask, support, native_weight_scale, 0)
				-- Resampling may soften the sampled core edge; restore its exact inclusive disk.
				native_circle_set(mask, native_weight_scale, center_x, center_y,
					core_radius_world, 0, native_tile_step)
			end

			-- The coarse field now meets every protected footprint smoothly. Enforce exact zero
			-- inside it after resampling, so no interpolation leakage can invalidate a ready site.
			for _, protected in ipairs(nearby_protected) do
				native_circle_set(mask, 0,
					math.floor((protected.cx - x0) * height_tile + 0.5),
					math.floor((protected.cy - y0) * height_tile + 0.5),
					math.floor(protected.radius * height_tile + 0.5),
					0, native_tile_step)
			end
			-- Blend the broad landform toward the pad elevation but return native small-scale relief
			-- much faster than the low-frequency grade (detail retention 1 - w^3), as before.
			local weight_cube = own(mask:clone())
			native_mul_div_add(weight_cube, mask, native_weight_scale, 0)
			native_mul_div_add(weight_cube, mask, native_weight_scale, 0)
			local inverse_cube = own(weight_cube:clone())
			native_mul_div_add(inverse_cube, -1, 1, native_weight_scale)

			local result = own(height_grid:clone())
			native_mul_div_add(result, inverse_cube, native_weight_scale, 0)
			local plane_term = own(plane:clone())
			native_mul_div_add(plane_term, weight_cube, native_weight_scale, 0)
			native_add(result, plane_term)

			-- No inner-rectangle restore here: the pixel loop this replaces wrote every cell a patch
			-- reached, and a core that straddles the ring boundary must stay flat to be buildable.

			-- Native integer division truncates. Add half a fixed-point height unit first to retain the
			-- legacy math.floor(value + 0.5) contract, then clamp to the U16 terrain range.
			native_mul_div_add(result, 1, 1, 128)
			native_mul_div_add(result, 1, native_height_scale, 0)
			native_clamp(result, 0, 65535)
			local difference = own(result:clone())
			native_add_mul_div(difference, source, -1)
			native_abs(difference)
			local changed_cells = native_count(difference, 1, 2147483647)
			local packed_result = own(native_repack(result, native_is_compute(grid)))
			assert(packed_result, "native result conversion failed")
			grid:copyrect(packed_result, local_box, point_fn(x0, y0))
			dirty_height_regions[#dirty_height_regions + 1] = {
				source = "patch", kind = patch.kind, q = patch.q, r = patch.r,
				x0 = x0, y0 = y0, x1 = x1 + 1, y1 = y1 + 1,
			}
			return changed_cells, local_width * local_height, samples
		end)
		for index = #owned, 1, -1 do
			local value = owned[index]
			if value and type(value.free) == "function" then pcall(value.free, value) end
		end
		if not ok then error(changed, 0) end
		return changed, raster_cells, mask_samples
	end

	local function apply_native_raster()
		patch_sort()
		for _, patch in ipairs(patches) do
			shaped_patches = shaped_patches + 1
			local changed, raster_cells, mask_samples = apply_native_patch(patch)
			if native_mask_failure then return end
			modified_cells = modified_cells + changed
			native_raster_cells = native_raster_cells + raster_cells
			native_mask_samples = native_mask_samples + mask_samples
			completed_patch_cores[#completed_patch_cores + 1] = {
				cx = patch.cx, cy = patch.cy, radius = patch.core_cells,
			}
		end
		-- Inspect the completed raster, not the earlier stretch input. Keep this in the existing
		-- transactional grid before its single installation and the subsequent gameplay rebuild.
		local repaired, report = RepairRaisedTerminalHeightStrips(grid)
		if repaired or not map.SuperBigMapTerminalHeightStripReport then
			map.SuperBigMapTerminalHeightStripReport = report
		end
		modified_cells = modified_cells + report.modified
		for _, region in ipairs(report.dirty_regions or {}) do
			dirty_height_regions[#dirty_height_regions + 1] = region
		end
		TerrainCreaseAudit(repaired and "TERMINAL_STRIP_REPAIRED" or "TERMINAL_STRIP_SKIPPED", report, map)
	end

	local pause = Global("PauseInfiniteLoopDetection")
	local resume = Global("ResumeInfiniteLoopDetection")
	if type(pause) == "function" then pcall(pause, "SBMOuterResourceTerrain") end
	local ok_apply, apply_error
	if #native_missing > 0 then
		ok_apply, apply_error = false,
			"native grid primitives unavailable: " .. table.concat(native_missing, ", ")
	else
		local clone_ok, clone_error = true, nil
		if grid == raw then
			clone_ok, clone_error = pcall(function()
				local working = grid:clone()
				assert(working and working ~= raw, "native transactional clone unavailable")
				grid = working
			end)
		end
		if clone_ok then
			ok_apply, apply_error = pcall(apply_native_raster)
		else
			ok_apply, apply_error = false, clone_error
		end
	end
	if type(resume) == "function" then pcall(resume, "SBMOuterResourceTerrain") end
	if native_mask_failure then ok_apply, apply_error = false, native_mask_failure end
	if not ok_apply then
		OptimizationFailure("outer resource terrain native raster", tostring(apply_error), map)
	end
	local set_ok, set_error = false, "no terrain changes"
	local decorations_carried, carry_failures = 0, 0
	if ok_apply and modified_cells > 0 then
		local ground = CaptureDecorationGround(map, dirty_height_regions, terrain_api, height_tile)
		set_ok, set_error = pcall(terrain_api.SetHeightGrid, map, grid)
		if set_ok and ground then
			decorations_carried, carry_failures = CarryDecorationsWithGround(map, ground, terrain_api)
		end
	elseif ok_apply then
		set_ok = true
	end
	if grid and grid ~= raw and type(grid.free) == "function" then pcall(grid.free, grid) end

	map.SuperBigMapOuterResourceTerrainSites = resource_sites
	map.SuperBigMapOuterResourceRocketPads = rocket_sites
	local report = {
		reason = not ok_apply and "height-grid shaping failed"
			or not set_ok and "height-grid installation failed"
			or modified_cells > 0 and "minimal resource terrain prepared"
			or "all resource terrain already valid",
		resources = #resources, surface_resources = class_counts.surface,
		extractor_resources = class_counts.extractor,
		resource_sites_modified = 0, rocket_pads = #rocket_sites,
		forced_resource_repairs = forced_resource_repairs,
		rocket_pads_modified = 0, rocket_shape_hexes = #rocket_offsets,
		rocket_sampling = rocket_sampling,
		rocket_shape_radius = rocket_hex_radius,
		patches = shaped_patches, modified_cells = modified_cells,
		ring_sectors = ring_sectors,
		resource_clusters = #rocket_sites,
		native_raster_cells = native_raster_cells,
		native_mask_samples = native_mask_samples,
		native_sample_step = native_sample_step,
		decorations_carried_with_ground = decorations_carried,
		decoration_carry_failures = carry_failures,
		dirty_region_certificate_version = 1,
		dirty_height_regions = dirty_height_regions,
		dirty_region_count = #dirty_height_regions,
		height_grid_width = width, height_grid_height = height,
		height_tile_size = height_tile, map_width = map_w, map_height = map_h,
		error = not ok_apply and tostring(apply_error)
			or not set_ok and tostring(set_error) or "",
	}
	for _, site in ipairs(resource_sites) do
		if site.modified then report.resource_sites_modified = report.resource_sites_modified + 1 end
	end
	for _, site in ipairs(rocket_sites) do
		if site.modified then report.rocket_pads_modified = report.rocket_pads_modified + 1 end
	end
	map.SuperBigMapOuterResourceTerrainReport = report
	LoadingStep("outer resource access and cluster landing terrain", report, map)
	local print_fn = cfg_bool("DEBUG_LOGGING_ENABLED", false)
		and cfg_bool("DEBUG_LOADING_TIMINGS", false) and Global("print") or nil
	if type(print_fn) == "function" then
		print_fn("[Super Big Map][OuterResourceTerrain] resources=" .. tostring(report.resources)
			.. " surface=" .. tostring(report.surface_resources)
			.. " extractor=" .. tostring(report.extractor_resources)
			.. " resource_modified=" .. tostring(report.resource_sites_modified)
			.. " rocket_pads=" .. tostring(report.rocket_pads)
			.. " rocket_modified=" .. tostring(report.rocket_pads_modified)
			.. " rocket_shape_radius=" .. tostring(report.rocket_shape_radius)
			.. " patches=" .. tostring(report.patches)
			.. " modified_cells=" .. tostring(report.modified_cells)
			.. " native_cells=" .. tostring(report.native_raster_cells)
			.. " native_samples=" .. tostring(report.native_mask_samples)
			.. " error=" .. tostring(report.error))
	end
	return set_ok and modified_cells > 0, report
end

-- Rebuild only the passability regions whose height cells were actually written by
-- PrepareOuterResourceTerrain. The certificate uses half-open height-grid boxes from the
-- production raster and terminal-strip writers; every box is expanded by the stock two-pass-tile
-- dependency before it reaches the engine. Buildability remains a single full-map rebuild because
-- the public API exposes no region form. There is deliberately no whole-map passability fallback.
local function RebuildOuterResourceTerrainRegions(map, preparation, stage)
	local unit = "outer resource terrain dirty-region rebuild"
	local function fail(reason)
		OptimizationFailure(unit, reason, map)
		error(unit .. ": " .. tostring(reason), 0)
	end
	if not map or type(preparation) ~= "table" then
		return fail("dirty-region certificate is missing")
	end
	if preparation.dirty_region_certificate_version ~= 1
		or type(preparation.dirty_height_regions) ~= "table" then
		return fail("dirty-region certificate version or region list is invalid")
	end
	local regions = preparation.dirty_height_regions
	if #regions < 1 or tonumber(preparation.dirty_region_count) ~= #regions then
		return fail("dirty-region certificate count is invalid")
	end
	local grid_w, grid_h = tonumber(preparation.height_grid_width),
		tonumber(preparation.height_grid_height)
	local height_tile = tonumber(preparation.height_tile_size)
	local map_w, map_h = TerrainSize(map)
	if grid_w ~= math.floor(grid_w or -1) or grid_h ~= math.floor(grid_h or -1)
		or grid_w < 1 or grid_h < 1 or type(height_tile) ~= "number" or height_tile <= 0
		or map_w <= 0 or map_h <= 0
		or tonumber(preparation.map_width) ~= map_w
		or tonumber(preparation.map_height) ~= map_h then
		return fail("dirty-region certificate geometry is invalid")
	end
	local terrain_api = Global("terrain")
	local rebuild_buildable = Global("RebuildBuildableGrid")
	local box_fn = Global("box")
	local const_tbl = Global("const")
	local pass_tile = type(const_tbl) == "table" and tonumber(const_tbl.PassTileSize) or nil
	if not (type(terrain_api) == "table"
		and type(terrain_api.InvalidateHeight) == "function"
		and type(terrain_api.InvalidateType) == "function"
		and type(terrain_api.RebuildPassability) == "function"
		and type(rebuild_buildable) == "function" and type(box_fn) == "function"
		and type(pass_tile) == "number" and pass_tile > 0) then
		return fail("dirty-region rebuild APIs are unavailable")
	end
	local dependency_margin = math.floor(pass_tile * 2)
	local pass_regions = {}
	for index, region in ipairs(regions) do
		local x0, y0, x1, y1 = tonumber(region.x0), tonumber(region.y0),
			tonumber(region.x1), tonumber(region.y1)
		if x0 ~= math.floor(x0 or -1) or y0 ~= math.floor(y0 or -1)
			or x1 ~= math.floor(x1 or -1) or y1 ~= math.floor(y1 or -1)
			or x0 < 0 or y0 < 0 or x1 <= x0 or y1 <= y0
			or x1 > grid_w or y1 > grid_h
			or (region.source ~= "patch" and region.source ~= "terminal") then
			return fail("dirty-region certificate box " .. tostring(index) .. " is invalid")
		end
		local world_x0 = math.max(0, math.floor(x0 * height_tile) - dependency_margin)
		local world_y0 = math.max(0, math.floor(y0 * height_tile) - dependency_margin)
		local world_x1 = math.min(map_w, math.ceil(x1 * height_tile) + dependency_margin)
		local world_y1 = math.min(map_h, math.ceil(y1 * height_tile) + dependency_margin)
		if world_x1 <= world_x0 or world_y1 <= world_y0 then
			return fail("dirty-region certificate box " .. tostring(index) .. " clamps empty")
		end
		pass_regions[index] = { x0=world_x0, y0=world_y0, x1=world_x1, y1=world_y1 }
	end
	-- The complete terrain transaction has already finished. Overlapping
	-- resource/pad certificates often rebuild the same cells several times.
	-- Coalesce only when the bounding box is the EXACT union. Overscanning the
	-- corners of a non-rectangular union can change native passability cells,
	-- even when the total scanned area decreases. Keep those calls separate.
	local source_regions = #pass_regions
	local merged = true
	while merged do
		merged = false
		for i=1,#pass_regions do
			local a=pass_regions[i]
			for j=i+1,#pass_regions do
				local b=pass_regions[j]
				if a.x0<=b.x1 and b.x0<=a.x1 and a.y0<=b.y1 and b.y0<=a.y1 then
					local x0,y0=math.min(a.x0,b.x0),math.min(a.y0,b.y0)
					local x1,y1=math.max(a.x1,b.x1),math.max(a.y1,b.y1)
					local separate=(a.x1-a.x0)*(a.y1-a.y0)+(b.x1-b.x0)*(b.y1-b.y0)
					local overlap=math.max(0,math.min(a.x1,b.x1)-math.max(a.x0,b.x0))
						*math.max(0,math.min(a.y1,b.y1)-math.max(a.y0,b.y0))
					if (x1-x0)*(y1-y0)==separate-overlap then
						pass_regions[i]={x0=x0,y0=y0,x1=x1,y1=y1}
						table.remove(pass_regions,j);merged=true;break
					end
				end
			end
			if merged then break end
		end
	end
	for i,region in ipairs(pass_regions) do
		pass_regions[i]=box_fn(region.x0,region.y0,region.x1,region.y1)
	end

	stage = tostring(stage or "outer resource terrain")
	local report = {
		stage = stage, regions = #pass_regions, source_regions = source_regions,
		dependency_margin = dependency_margin,
		passability_ms = 0, buildable_ms = 0, total_ms = 0, error = "",
	}
	local total_started = GetPreciseTicks()
	local pass_started = GetPreciseTicks()
	local pass_token = LoadingBegin(
		"surface outer resource dirty-region RebuildPassability (" .. stage .. ")", map,
		{ regions = #pass_regions, dependency_margin = dependency_margin })
	local pass_ok, pass_error = pcall(function()
		for _, region in ipairs(pass_regions) do
			terrain_api.InvalidateHeight(map, region)
			terrain_api.InvalidateType(map, region)
			terrain_api.RebuildPassability(map, region)
		end
	end)
	report.passability_ms = GetPreciseTicks() - pass_started
	LoadingEnd(pass_token, { error = pass_ok and "" or tostring(pass_error),
		regions = #pass_regions }, pass_ok)
	if not pass_ok then
		report.error = "dirty-region passability rebuild failed: " .. tostring(pass_error)
		map.SuperBigMapOuterResourceDirtyRebuildReport = report
		return fail(report.error)
	end
	local buildable_started = GetPreciseTicks()
	local buildable_token = LoadingBegin(
		"surface outer resource RebuildBuildableGrid (" .. stage .. ")", map)
	local buildable_ok, buildable_error = pcall(rebuild_buildable, map)
	report.buildable_ms = GetPreciseTicks() - buildable_started
	report.total_ms = GetPreciseTicks() - total_started
	LoadingEnd(buildable_token, { error = buildable_ok and "" or tostring(buildable_error) },
		buildable_ok)
	if not buildable_ok then
		report.error = "outer resource buildable-grid rebuild failed: "
			.. tostring(buildable_error)
		map.SuperBigMapOuterResourceDirtyRebuildReport = report
		return fail(report.error)
	end
	map.SuperBigMapOuterResourceDirtyRebuildReport = report
	map.SuperBigMapRevalidationRebuiltGrids = true
	return true, report
end

-- Run only after the engine has rebuilt passability and the buildable grid from the edited height
-- field.  This is the hard gameplay verdict and also publishes the only perimeter coordinates at
-- which a dome-effect top-up may bypass the ordinary exclusion ring.
local function AuditOuterResourceTerrain(map)
	local resource_sites = map and map.SuperBigMapOuterResourceTerrainSites
	local rocket_sites = map and map.SuperBigMapOuterResourceRocketPads
	if type(resource_sites) ~= "table" then
		return false, { reason = "resource terrain plan missing", resource_failures = 1 }
	end
	rocket_sites = type(rocket_sites) == "table" and rocket_sites or {}
	local terrain_api = Global("terrain")
	local point_fn = Global("point")
	local hex_to_world = Global("HexToWorld")
	local buildable = map and map.buildable
	local get_z = buildable and buildable.GetZ
	local unbuildable_fn = Global("buildUnbuildableZ")
	if type(terrain_api) ~= "table" or type(point_fn) ~= "function"
		or type(hex_to_world) ~= "function" or not buildable or type(get_z) ~= "function"
		or type(unbuildable_fn) ~= "function" then
		return false, { reason = "final terrain APIs unavailable", resource_failures = #resource_sites }
	end
	local ok_u, unbuildable = pcall(unbuildable_fn)
	if not ok_u then
		return false, { reason = "unbuildable sentinel unavailable", resource_failures = #resource_sites }
	end
	local function ready_offsets(q, r, offsets, require_level)
		local level
		for _, offset in ipairs(offsets) do
			local hq, hr = q + offset[1], r + offset[2]
			local ok_xy, x, y = pcall(hex_to_world, hq, hr)
			if not ok_xy or type(x) ~= "number" or type(y) ~= "number" then
				return false, "world"
			end
			if type(terrain_api.IsPassable) == "function" then
				local ok_p, passable = pcall(terrain_api.IsPassable, map, point_fn(x, y))
				if not ok_p or passable ~= true then return false, "passability" end
			end
			if require_level then
				local ok_z, z = pcall(get_z, buildable, hq, hr)
				if not ok_z or type(z) ~= "number" or z == unbuildable then
					return false, "unbuildable"
				end
				if level == nil then level = z elseif z ~= level then return false, "zone_mismatch" end
			end
		end
		return true, "ready"
	end
	local function disk_offsets(radius)
		local offsets = {}
		for dq = -radius, radius do
			for dr = -radius, radius do
				if math.max(math.abs(dq), math.abs(dr), math.abs(dq + dr)) <= radius then
					offsets[#offsets + 1] = { dq, dr }
				end
			end
		end
		return offsets
	end
	local const_tbl = Global("const")
	-- This audit is read-only. It once tried to "repair" a failed footprint with
	-- terrain.SetPassability(map, box, value), a signature the engine rejects ("Grid expected"):
	-- it never cleared anything and only logged a mod error, which surfaced as the game's "mod
	-- problem detected" popup when a player's building blocked a footprint and the surface map
	-- was re-entered (owner report 2026-09-26). A failed footprint is reported as a failure.
	local passability_clears = 0
	local surface_offsets = { { 0, 0 } }
	local extractor_radius = math.max(2,
		math.floor(cfg_number("OUTER_RESOURCE_EXTRACTOR_CORE_RADIUS_HEXES", 3) + 0.5))
	local extractor_offsets = disk_offsets(extractor_radius)
	local rocket_offsets = {}
	local get_extended_shape = Global("GetExtendedSpawnShape")
	if type(get_extended_shape) == "function" then
		local ok_shape, shape = pcall(get_extended_shape, "RocketLandingSite", 1)
		if ok_shape and type(shape) == "table" then
			for _, shape_pt in ipairs(shape) do
				local dq, dr = PointXY(shape_pt)
				if type(dq) == "number" and type(dr) == "number" then
					rocket_offsets[#rocket_offsets + 1] = {
						math.floor(dq + 0.5), math.floor(dr + 0.5),
					}
				end
			end
		end
	end
	if #rocket_offsets == 0 then
		local radius = map.SuperBigMapOuterResourceTerrainReport
			and map.SuperBigMapOuterResourceTerrainReport.rocket_shape_radius or 7
		rocket_offsets = disk_offsets(math.max(1, math.floor(radius)))
	end

	local resource_failures, surface_passable, extractor_buildable = 0, 0, 0
	local resource_failure_breakdown, first_resource_failure = {}, nil
	local invalid_z = type(const_tbl) == "table" and const_tbl.InvalidZ or nil
	for _, site in ipairs(resource_sites) do
		local offsets = site.kind == "extractor"
			and (type(site.extractor_offsets) == "table" and #site.extractor_offsets > 0
				and site.extractor_offsets or extractor_offsets) or surface_offsets
		local ready, failure_reason = ready_offsets(
			site.q, site.r, offsets, site.kind == "extractor")
		site.verified = ready
		site.failure_reason = ready and nil or failure_reason
		if ready then
			if site.kind == "extractor" then
				extractor_buildable = extractor_buildable + 1
			else
				surface_passable = surface_passable + 1
			end
		else
			resource_failures = resource_failures + 1
			resource_failure_breakdown[failure_reason] =
				(resource_failure_breakdown[failure_reason] or 0) + 1
			first_resource_failure = first_resource_failure or (tostring(site.kind) .. ":"
				.. tostring(site.resource) .. "@" .. tostring(site.q) .. ":" .. tostring(site.r)
				.. ":xy=" .. tostring(site.x) .. "," .. tostring(site.y)
				.. ":" .. tostring(failure_reason)
				.. ":ready_before=" .. tostring(site.ready_before == true)
				.. ":modified=" .. tostring(site.modified == true)
				.. ":core=" .. tostring(site.required_core_radius or site.core_radius or "?"))
		end
		-- Height edits do not change XY.  Re-snap both the marker and any revealed deposit so their
		-- visuals and interaction point agree with the rebuilt terrain.
		if invalid_z ~= nil and site.marker and type(site.marker.SetPos) == "function" then
			pcall(site.marker.SetPos, site.marker, site.x, site.y, invalid_z)
			local placed = site.marker.placed_obj
			if placed and type(placed.SetPos) == "function" then
				pcall(placed.SetPos, placed, site.x, site.y, invalid_z)
			end
		end
	end
	local verified_mountain_pads, rocket_failures = {}, 0
	local rocket_failure_breakdown, first_rocket_failure = {}, nil
	for _, site in ipairs(rocket_sites) do
		local ready, failure_reason = ready_offsets(site.q, site.r, rocket_offsets, true)
		site.verified = ready
		site.failure_reason = ready and nil or failure_reason
		if not ready then
			rocket_failures = rocket_failures + 1
			rocket_failure_breakdown[failure_reason] =
				(rocket_failure_breakdown[failure_reason] or 0) + 1
			first_rocket_failure = first_rocket_failure or (tostring(site.q) .. ":"
				.. tostring(site.r) .. ":" .. tostring(failure_reason))
		elseif site.modified == true and site.mountain == true then
			-- Publish the same pad object used by anomaly planning so the combined resource/anomaly/effect
			-- member count remains one shared source of truth through all three placement passes.
			verified_mountain_pads[#verified_mountain_pads + 1] = site
		end
	end
	map.SuperBigMapVerifiedMountainRocketPads = verified_mountain_pads
	local cluster_minimum = math.max(0,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MINIMUM_COUNT", 8)))
	local cluster_maximum = math.max(cluster_minimum,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_COUNT", 12)))
	local cluster_shortfall = math.max(0, cluster_minimum - #rocket_sites)
	local cluster_excess = math.max(0, #rocket_sites - cluster_maximum)
	local cluster_resource_minimum = math.max(1,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MINIMUM_DEPOSITS", 1)))
	local cluster_resource_maximum = math.max(cluster_resource_minimum,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_DEPOSITS", 5)))
	local cluster_extractor_minimum = math.max(1,
		math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MINIMUM_EXTRACTOR_DEPOSITS", 1)))
	local cluster_extractor_maximum = math.max(cluster_extractor_minimum,
		math.min(cluster_resource_maximum,
			math.floor(cfg_number("OUTER_RESOURCE_CLUSTER_MAXIMUM_EXTRACTOR_DEPOSITS", 3))))
	local minimum_cluster_resources, maximum_cluster_resources = nil, 0
	local cluster_resource_shortfall, cluster_resource_excess = 0, 0
	local minimum_cluster_extractors, maximum_cluster_extractors = nil, 0
	local cluster_extractor_shortfall, cluster_extractor_excess = 0, 0
	local cluster_weighted_composition_failures = 0
	local cluster_anchor_failures, cluster_premium_excess = 0, 0
	local cluster_settled = 0
	local first_cluster_failure = nil
	for _, site in ipairs(rocket_sites) do
		local resources = math.max(0, math.floor(tonumber(site.members) or 0))
		minimum_cluster_resources = minimum_cluster_resources == nil
			and resources or math.min(minimum_cluster_resources, resources)
		maximum_cluster_resources = math.max(maximum_cluster_resources, resources)
		cluster_resource_shortfall = cluster_resource_shortfall
			+ math.max(0, cluster_resource_minimum - resources)
		cluster_resource_excess = cluster_resource_excess
			+ math.max(0, resources - cluster_resource_maximum)
		local count = math.max(0, math.floor(tonumber(site.extractor_members) or 0))
		minimum_cluster_extractors = minimum_cluster_extractors == nil
			and count or math.min(minimum_cluster_extractors, count)
		maximum_cluster_extractors = math.max(maximum_cluster_extractors, count)
		cluster_extractor_shortfall = cluster_extractor_shortfall
			+ math.max(0, cluster_extractor_minimum - count)
		cluster_extractor_excess = cluster_extractor_excess
			+ math.max(0, count - cluster_extractor_maximum)
		-- Oasis clusters (owner ruling 2026-09-26): a surface badge that has run out is replaced by
		-- a distinct extractor badge, so extractors may exceed their target up to the cap above.
		if resources ~= math.max(0, math.floor(tonumber(site.resource_target) or -1))
			or count < math.max(0, math.floor(tonumber(site.extractor_target) or -1)) then
			cluster_weighted_composition_failures = cluster_weighted_composition_failures + 1
		end
		if math.max(0, math.floor(tonumber(site.anchor_members) or 0)) ~= 1 then
			cluster_anchor_failures = cluster_anchor_failures + 1
		end
		local premium_limit = math.max(1, math.floor(tonumber(site.premium_limit) or 1))
		cluster_premium_excess = cluster_premium_excess
			+ math.max(0, math.floor(tonumber(site.premium_members) or 0) - premium_limit)
		if site.settled == true then cluster_settled = cluster_settled + 1 end
		if not first_cluster_failure and (resources < cluster_resource_minimum
			or resources > cluster_resource_maximum
			or count < cluster_extractor_minimum or count > cluster_extractor_maximum
			or resources ~= math.max(0, math.floor(tonumber(site.resource_target) or -1))
			or count < math.max(0, math.floor(tonumber(site.extractor_target) or -1))
			or math.max(0, math.floor(tonumber(site.anchor_members) or 0)) ~= 1
			or math.max(0, math.floor(tonumber(site.premium_members) or 0)) > premium_limit) then
			first_cluster_failure = string.format(
				"plan=%s members=%s target=%s extractors=%s target=%s anchors=%s premiums=%s",
				tostring(site.cluster_plan), tostring(resources), tostring(site.resource_target),
				tostring(count), tostring(site.extractor_target),
				tostring(site.anchor_members), tostring(site.premium_members))
		end
	end
	local report = {
		resources = #resource_sites, surface_passable = surface_passable,
		extractor_buildable = extractor_buildable, resource_failures = resource_failures,
		rocket_pads = #rocket_sites, rocket_failures = rocket_failures,
		resource_failure_breakdown = resource_failure_breakdown,
		passability_clears = passability_clears,
		rocket_failure_breakdown = rocket_failure_breakdown,
		first_resource_failure = first_resource_failure or "",
		first_rocket_failure = first_rocket_failure or "",
		verified_modified_mountain_rocket_pads = #verified_mountain_pads,
		resource_clusters = #rocket_sites, cluster_minimum = cluster_minimum,
		cluster_maximum = cluster_maximum, cluster_shortfall = cluster_shortfall,
		cluster_excess = cluster_excess,
		cluster_resource_minimum = cluster_resource_minimum,
		cluster_resource_maximum = cluster_resource_maximum,
		minimum_cluster_resources = minimum_cluster_resources or 0,
		maximum_cluster_resources = maximum_cluster_resources,
		cluster_resource_shortfall = cluster_resource_shortfall,
		cluster_resource_excess = cluster_resource_excess,
		cluster_extractor_minimum = cluster_extractor_minimum,
		cluster_extractor_maximum = cluster_extractor_maximum,
		minimum_cluster_extractors = minimum_cluster_extractors or 0,
		maximum_cluster_extractors = maximum_cluster_extractors,
		cluster_extractor_shortfall = cluster_extractor_shortfall,
		cluster_extractor_excess = cluster_extractor_excess,
		cluster_weighted_composition_failures = cluster_weighted_composition_failures,
		cluster_anchor_failures = cluster_anchor_failures,
		cluster_premium_excess = cluster_premium_excess,
		cluster_settled = cluster_settled,
		first_cluster_failure = first_cluster_failure or "",
		reason = resource_failures == 0 and rocket_failures == 0
			and cluster_shortfall == 0 and cluster_excess == 0
			and cluster_resource_shortfall == 0 and cluster_resource_excess == 0
			and cluster_extractor_shortfall == 0 and cluster_extractor_excess == 0
			and cluster_weighted_composition_failures == 0
			and cluster_anchor_failures == 0 and cluster_premium_excess == 0
			and "all outer resource terrain contracts verified" or "final terrain contract failed",
	}
	map.SuperBigMapOuterResourceTerrainAudit = report
	LoadingStep("outer resource terrain final audit", report, map)
	local print_fn = cfg_bool("DEBUG_LOGGING_ENABLED", false)
		and cfg_bool("DEBUG_LOADING_TIMINGS", false) and Global("print") or nil
	if type(print_fn) == "function" then
		print_fn("[Super Big Map][OuterResourceTerrainAudit] resources=" .. tostring(report.resources)
			.. " surface_passable=" .. tostring(report.surface_passable)
			.. " extractor_buildable=" .. tostring(report.extractor_buildable)
			.. " resource_failures=" .. tostring(report.resource_failures)
			.. " rocket_pads=" .. tostring(report.rocket_pads)
			.. " rocket_failures=" .. tostring(report.rocket_failures)
			.. " passability_clears=" .. tostring(report.passability_clears)
			.. " resource_clusters=" .. tostring(report.resource_clusters)
			.. " cluster_shortfall=" .. tostring(report.cluster_shortfall)
			.. " cluster_excess=" .. tostring(report.cluster_excess)
			.. " cluster_resources=" .. tostring(report.minimum_cluster_resources)
			.. "-" .. tostring(report.maximum_cluster_resources)
			.. " cluster_resource_excess=" .. tostring(report.cluster_resource_excess)
			.. " cluster_min_extractors=" .. tostring(report.minimum_cluster_extractors)
			.. " cluster_max_extractors=" .. tostring(report.maximum_cluster_extractors)
			.. " cluster_extractor_shortfall=" .. tostring(report.cluster_extractor_shortfall)
			.. " cluster_extractor_excess=" .. tostring(report.cluster_extractor_excess)
			.. " weighted_failures=" .. tostring(report.cluster_weighted_composition_failures)
			.. " anchor_failures=" .. tostring(report.cluster_anchor_failures)
			.. " premium_excess=" .. tostring(report.cluster_premium_excess)
			.. " settled_clusters=" .. tostring(report.cluster_settled)
			.. " first_resource_failure=" .. tostring(report.first_resource_failure)
			.. " first_rocket_failure=" .. tostring(report.first_rocket_failure)
			.. " verified_mountain_effect_candidates="
			.. tostring(report.verified_modified_mountain_rocket_pads))
	end
	return resource_failures == 0 and rocket_failures == 0
		and cluster_shortfall == 0 and cluster_excess == 0
		and cluster_resource_shortfall == 0 and cluster_resource_excess == 0
		and cluster_extractor_shortfall == 0 and cluster_extractor_excess == 0
		and cluster_weighted_composition_failures == 0
		and cluster_anchor_failures == 0 and cluster_premium_excess == 0, report
end

-- TEST-ONLY SEAM (config StretchHeightGridDumpPath, empty = off). Writes a destination height
-- grid to "<prefix>-<environment>-<stage>.raw" so the offline gate can score the PURE transform
-- between its own input ("pre", straight out of GridResample) and its output ("post", right after
-- the Z transform) -- the engine's resample arithmetic is not reproducible offline, and by the end
-- of generation later terrain edits (flatten pads, the landing pit) have overwritten transformed
-- ground. Diagnostic only: a failure is logged and generation continues unaffected.
local function ZDumpHeightGrid(map, stage, grid)
	local prefix = cfg_str("STRETCH_HEIGHT_GRID_DUMP_PATH", nil)
	if not prefix or not grid then return end
	local save = Global("GridSaveRaw")
	if type(save) ~= "function" then return end
	local environment = (type(map.mapdata) == "table"
		and Engine.MapDataEnvironment(map.mapdata) == "Underground") and "underground" or "surface"
	local path = prefix .. "-" .. environment .. "-" .. stage .. ".raw"
	local ok, err = pcall(save, path, grid)
	LoadingStep("terrain height grid test dump", {
		stage = stage,
		environment = environment,
		path = path,
		error = ok and tostring(err or "") or tostring(err),
	}, map)
end

-- source_map is optional. When supplied, height/type are read directly from that native-sized
-- map and written at full size to map, avoiding the old source -> destination-corner -> full-size
-- round trip. terrain_only is used by temporary-source migration; the normal surface tail still
-- owns MapGrid resampling and the authoritative gameplay-grid invalidation.
local function StretchSourceToFull(map, source_map, terrain_only)
	if not map then return false, 0 end
	local terrain_api = Global("terrain")
	local GridToCompute = Global("GridToCompute")
	local GridResample = Global("GridResample")
	local IsComputeGrid = Global("IsComputeGrid")
	local NewComputeGrid = Global("NewComputeGrid")
	local box_fn = Global("box")
	local point_fn = Global("point")
	if type(terrain_api) ~= "table" or type(GridToCompute) ~= "function" or type(GridResample) ~= "function"
		or type(IsComputeGrid) ~= "function" or type(NewComputeGrid) ~= "function"
		or type(box_fn) ~= "function" or type(point_fn) ~= "function" then
		return false, 0
	end
	local sw_tiles = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local sh_tiles = map.SuperBigMapSourceHeightTiles or map.SuperBigMapGeneratorHeightTiles
	local full_tw = map.SuperBigMapDesiredWidthTiles
	local full_th = map.SuperBigMapDesiredHeightTiles
	if type(full_tw) ~= "number" or full_tw <= 0 then
		local mapdata = map.mapdata
		full_tw = (type(mapdata) == "table" and type(mapdata.Width) == "number") and mapdata.Width or nil
		full_th = (type(mapdata) == "table" and type(mapdata.Height) == "number") and mapdata.Height or full_tw
	end
	if type(sw_tiles) ~= "number" or type(sh_tiles) ~= "number" or sw_tiles <= 0 or sh_tiles <= 0
		or type(full_tw) ~= "number" or type(full_th) ~= "number" or full_tw <= 0 or full_th <= 0 then
		return false, 0
	end
	if full_tw <= sw_tiles and full_th <= sh_tiles then
		return false, 0
	end
	-- Force FLOAT division: this engine's Lua does INTEGER division on int/int (6144/8192 -> 0),
	-- which would collapse the source corner to 1x1 and stretch a single pixel across the map.
	-- (+ 0.0) promotes to float (matching the game's own DivToStr idiom) -> 0.75 as intended.
	local frac_w = (sw_tiles + 0.0) / full_tw
	local frac_h = (sh_tiles + 0.0) / full_th

	local function free_grid(x)
		if x and (type(x) == "table" or type(x) == "userdata") then
			pcall(function() if type(x.free) == "function" then x:free() end end)
		end
	end

	-- Read the full grid via get_fn, take its source corner (cells [0..scw]x[0..sch]), resample
	-- that up to the full cell dims (all in compute-grid space so GridResample accepts it), then
	-- write back via set_fn (+ invalidate). Extract the corner in the raw/native format BEFORE
	-- GridToCompute so only the 6144^2 source cells are converted instead of all 8192^2 cells.
	-- The original full-grid conversion remains the compatibility fallback. The 'raw' grid from
	-- get_fn is left for the engine.
	local direct_source = source_map and source_map ~= map
	local terrain_source = direct_source and source_map or map
	-- Relaunched stores terrain clutter in a native grid with a public writer but no reliable reader
	-- during generation on a temporary/non-current map slot. The generator wrapper captures vanilla's
	-- final SetClutterGrid input (or ClearClutterGrid value) while it is alive. Prefer that exact
	-- capture, retaining editor.GetGridRef only as a compatibility fallback for engine builds that do
	-- expose the native grid. Grass-like ground scatter is part of this clutter/object layer rather
	-- than a separate "grass_density" grid.
	local function stretch_clutter()
		if map.SuperBigMapClutterGridStretched == true then
			return true, false
		end
		local editor_api = Global("editor")
		if type(terrain_api.SetClutterGrid) ~= "function" then
			return false, false
		end
		local function grid_size(grid)
			if not grid or type(grid.size) ~= "function" then return nil, nil end
			local ok, width, height = pcall(grid.size, grid)
			if not ok or type(width) ~= "number" or type(height) ~= "number" then
				return nil, nil
			end
			return width, height
		end
		local function clutter_ref(owner)
			if type(editor_api) ~= "table" or type(editor_api.GetGridRef) ~= "function" then return nil end
			for _, alias in ipairs({ "clutter", "clutter_density" }) do
				local ref = SafeCall(editor_api.GetGridRef, owner, alias)
				if ref then return ref, alias end
			end
		end

		local token = LoadingBegin("terrain clutter grid stretch", map, {
			direct_source = tostring(direct_source == true),
		})
		local captured_grid = terrain_source.SuperBigMapCapturedClutterGrid
		local captured_fill = terrain_source.SuperBigMapCapturedClutterFill
		local source_ref, source_alias
		if captured_grid then
			source_ref, source_alias = captured_grid, "captured_SetClutterGrid"
		else
			source_ref, source_alias = clutter_ref(terrain_source)
		end
		local destination_ref, destination_alias = clutter_ref(map)
		local source_w, source_h = grid_size(source_ref)
		local destination_w, destination_h = grid_size(destination_ref)
		if captured_fill ~= nil and not source_ref then
			local clear_ok, clear_result = pcall(terrain_api.ClearClutterGrid, map, captured_fill)
			local success = clear_ok and clear_result == true
			if success then map.SuperBigMapClutterGridStretched = true end
			terrain_source.SuperBigMapCapturedClutterFill = nil
			LoadingEnd(token, {
				source_alias = "captured_ClearClutterGrid",
				destination_alias = "native_clear",
				source_cells = "uniform",
				destination_cells = "uniform",
				extraction_path = "uniform_native_clear",
				error = success and "" or tostring(clear_result),
			}, success)
			return success, success
		end
		if source_w and source_h and (not destination_w or not destination_h) then
			destination_w = math.max(1, math.floor((source_w * full_tw + 0.0) / sw_tiles + 0.5))
			destination_h = math.max(1, math.floor((source_h * full_th + 0.0) / sh_tiles + 0.5))
			destination_alias = "scaled_source_dimensions"
		end
		if not source_w or not source_h or not destination_w or not destination_h then
			LoadingEnd(token, {
				error = "captured/native clutter source unavailable",
				source_alias = source_alias or "none",
				destination_alias = destination_alias or "none",
			}, false)
			if captured_grid then
				terrain_source.SuperBigMapCapturedClutterGrid = nil
				free_grid(captured_grid)
			end
			return false, false
		end

		local source_is_captured = captured_grid ~= nil
		local source_cells_w = (direct_source or source_is_captured) and source_w
			or math.max(1, math.min(source_w, math.floor(destination_w * frac_w + 0.5)))
		local source_cells_h = (direct_source or source_is_captured) and source_h
			or math.max(1, math.min(source_h, math.floor(destination_h * frac_h + 0.5)))
		local native_sub, source_compute, full_compute, stretched
		local extraction_path = source_is_captured and "captured_generator_grid"
			or direct_source and "direct_source_ref" or "unknown"
		local ok_all, result = pcall(function()
			if direct_source or source_is_captured then
				source_compute = GridToCompute(source_ref)
				if not source_compute then error("native source clutter conversion failed") end
			elseif type(source_ref.new_instance) == "function" then
				local corner_ok = pcall(function()
					native_sub = source_ref:new_instance(source_cells_w, source_cells_h)
					if not native_sub or type(native_sub.copyrect) ~= "function" then
						error("native clutter corner allocation failed")
					end
					native_sub:copyrect(source_ref,
						box_fn(0, 0, source_cells_w, source_cells_h), point_fn(0, 0))
					source_compute = GridToCompute(native_sub)
					if not source_compute then error("native clutter corner conversion failed") end
				end)
				if corner_ok then
					extraction_path = "native_corner_then_compute"
				else
					if source_compute and source_compute ~= native_sub then free_grid(source_compute) end
					source_compute = nil
					free_grid(native_sub)
					native_sub = nil
				end
			end
			if not source_compute then
				full_compute = GridToCompute(source_ref)
				if not full_compute then error("full clutter grid conversion failed") end
				local format, bits = IsComputeGrid(full_compute)
				source_compute = NewComputeGrid(source_cells_w, source_cells_h, format, bits)
				if not source_compute then error("compute clutter corner allocation failed") end
				source_compute:copyrect(full_compute,
					box_fn(0, 0, source_cells_w, source_cells_h), point_fn(0, 0))
				extraction_path = "full_compute_then_corner"
			end

			stretched = GridResample(source_compute, destination_w, destination_h, true)
			if not stretched then error("clutter resample failed") end
			local set_ok, set_result = pcall(terrain_api.SetClutterGrid, map, stretched)
			if not set_ok or set_result ~= true then
				error("terrain.SetClutterGrid failed: " .. tostring(set_result))
			end
			local msg = Global("Msg")
			if type(msg) == "function" then pcall(msg, "OnMapGridChanged", map, "clutter", false) end
			return true
		end)
		if native_sub then free_grid(native_sub) end
		if stretched and stretched ~= source_compute then free_grid(stretched) end
		if source_compute and source_compute ~= source_ref and source_compute ~= full_compute
			and source_compute ~= native_sub then
			free_grid(source_compute)
		end
		if full_compute and full_compute ~= source_ref then free_grid(full_compute) end
		if captured_grid then
			if terrain_source.SuperBigMapCapturedClutterGrid == captured_grid then
				terrain_source.SuperBigMapCapturedClutterGrid = nil
			end
			free_grid(captured_grid)
		end
		local success = ok_all and result == true
		if success then map.SuperBigMapClutterGridStretched = true end
		LoadingEnd(token, {
			source_alias = source_alias,
			destination_alias = destination_alias,
			source_cells = tostring(source_cells_w) .. "x" .. tostring(source_cells_h),
			destination_cells = tostring(destination_w) .. "x" .. tostring(destination_h),
			extraction_path = extraction_path,
			error = ok_all and "" or tostring(result),
		}, success)
		return success, success
	end
	local function stretch_one(label, get_fn, set_fn, invalidate_fn, interpolate, scale_values)
		local grid_token = LoadingBegin("terrain grid stretch: " .. tostring(label), map, {
			interpolate = tostring(interpolate == true),
			scale_values = tostring(scale_values == true),
		})
		if type(get_fn) ~= "function" or type(set_fn) ~= "function" then
			LoadingEnd(grid_token, { error = "terrain getter/setter unavailable" }, false)
			return false
		end
		local ok_g, raw = pcall(get_fn, terrain_source)
		if not ok_g or not raw then
			LoadingEnd(grid_token, { error = "terrain getter failed" }, false)
			return false
		end
		local measured_fw, measured_fh
		local extraction_path = "unknown"
		local internal_step_repair
		local function merge_step_report(report)
			if not report then return end
			if internal_step_repair then
				internal_step_repair = {
					reason = tostring(internal_step_repair.reason) .. "; " .. tostring(report.reason),
					rows = (internal_step_repair.rows or 0) + (report.rows or 0),
					modified = (internal_step_repair.modified or 0) + (report.modified or 0),
				}
			else
				internal_step_repair = report
			end
		end
		local ok_all, res = pcall(function()
			local full_c
			local ok_size, fw, fh = pcall(function() return raw:size() end)
			if not ok_size or type(fw) ~= "number" or type(fh) ~= "number" then
				full_c = GridToCompute(raw)
				fw, fh = full_c:size()
				extraction_path = "full_grid_compute_fallback"
			end
			local source_fw, source_fh = fw, fh
			if direct_source then
				local destination_raw = get_fn(map)
				if not destination_raw or type(destination_raw.size) ~= "function" then
					error("direct destination terrain grid unavailable")
				end
				local ok_destination_size, destination_fw, destination_fh =
					pcall(destination_raw.size, destination_raw)
				if not ok_destination_size or type(destination_fw) ~= "number"
					or type(destination_fh) ~= "number" then
					error("direct destination terrain grid size unavailable")
				end
				fw, fh = destination_fw, destination_fh
			end
			measured_fw, measured_fh = fw, fh
			local scw = direct_source and source_fw
				or math.max(1, math.min(fw, math.floor(fw * frac_w + 0.5)))
			local sch = direct_source and source_fh
				or math.max(1, math.min(fh, math.floor(fh * frac_h + 0.5)))
			local src_sub, native_sub
			if direct_source then
				src_sub = full_c or GridToCompute(raw)
				if not src_sub then error("direct source GridToCompute failed") end
				extraction_path = "direct_source_compute"
			elseif not full_c and type(raw.new_instance) == "function" then
				local ok_corner = pcall(function()
					native_sub = raw:new_instance(scw, sch)
					if not native_sub or type(native_sub.copyrect) ~= "function" then
						error("native corner grid/copyrect unavailable")
					end
					native_sub:copyrect(raw, box_fn(0, 0, scw, sch), point_fn(0, 0))
					src_sub = GridToCompute(native_sub)
					if not src_sub then error("native corner GridToCompute failed") end
				end)
				if not ok_corner then
					if src_sub and src_sub ~= native_sub then free_grid(src_sub) end
					src_sub = nil
					free_grid(native_sub)
					native_sub = nil
				else
					extraction_path = "native_corner_then_compute"
				end
			end
			if not src_sub then
				full_c = full_c or GridToCompute(raw)
				extraction_path = "full_grid_compute_then_corner"
				local fmt, bits = IsComputeGrid(full_c)
				src_sub = NewComputeGrid(scw, sch, fmt, bits)
				src_sub:copyrect(full_c, box_fn(0, 0, scw, sch), point_fn(0, 0))
			end
			if native_sub and src_sub ~= native_sub then
				free_grid(native_sub)
				native_sub = nil
			end
			local environment = type(map.mapdata) == "table" and Engine.MapDataEnvironment(map.mapdata) or nil
			-- Owner ruling 2026-09-25: vanilla's own rock compositions stay as vanilla authored them.
			-- Keep the untouched native heights (before any repair) so surface seating can compare
			-- each rock with its recorded vanilla pose; seating releases it. A missing or mismatched
			-- reference fails the stretch rather than silently seating against the wrong ground.
			if scale_values and environment ~= "Underground" then
				-- The fourth argument forces a new grid: without it GridRepack returns src_sub itself
				-- when it is already U16, and the stretch frees src_sub below.
				local repack = Global("GridRepack")
				local reference = type(repack) == "function" and repack(src_sub, "U", 16, true) or nil
				if not reference then error("native height reference unavailable") end
				if rawequal(reference, src_sub) then error("native height reference is not a copy") end
				local const_tbl = Global("const")
				local tile = const_tbl.HeightTileSize
				local height_scale = const_tbl.TerrainHeightScale or 1
				local samples = {}
				for _, cell in ipairs({ { 0, 0 }, { scw // 2, sch // 2 }, { scw - 1, sch - 1 }, { scw // 3, (2 * sch) // 3 } }) do
					local expected = terrain_api.GetHeight(terrain_source, point_fn(cell[1] * tile, cell[2] * tile))
					local value = reference:get(cell[1], cell[2])
					if math.abs(value * height_scale - expected) > 1 then
						free_grid(reference)
						error("native height reference does not match the source terrain")
					end
					samples[#samples + 1] = { cell[1], cell[2], value }
				end
				local references = SuperBigMap.NativeHeightReferences
				if not references then
					references = setmetatable({}, { __mode = "k" })
					SuperBigMap.NativeHeightReferences = references
				end
				if references[map] then free_grid(references[map].grid) end
				references[map] = { grid = reference, w = scw, h = sch, tile = tile, height_scale = height_scale,
					samples = samples }
			end
			-- Detect and repair coherent perimeter defects while the grid is still at vanilla
			-- resolution.  The engine's interpolation then carries the C2 surface into the expanded
			-- destination without fitting the already-repaired track a second time.
			-- Diagnostic source dumps are test-only because the configured prefix is empty in release.
			if scale_values then ZDumpHeightGrid(map, "source-pre", src_sub) end
			if scale_values and environment ~= "Underground"
				and cfg_bool("STRETCH_REPAIR_INTERNAL_HEIGHT_STEP", true) then
				local repair_token = LoadingBegin("height source crease discovery and repair", map)
				local detected, report, tracks, stats = RepairInternalHeightStep(src_sub, true)
				map.SuperBigMapCreaseSamplingStats = { source = stats }
				if report and report.error then
					OptimizationFailure("native crease discovery", report.error, map)
					free_grid(src_sub)
					if full_c ~= raw and full_c ~= src_sub then free_grid(full_c) end
					return false
				end
				internal_step_repair = report
				TerrainCreaseAudit(detected and "SOURCE_DETECTED" or "SOURCE_SKIPPED", report, map)
				if detected and tracks then
					local repaired, source_report = RepairQualifiedSourceHeightSteps(src_sub, tracks)
					TerrainCreaseAudit(repaired and "SOURCE_REPAIRED"
						or "SOURCE_REPAIR_SKIPPED", source_report, map)
					merge_step_report(source_report)
				end
				if cfg_bool("STRETCH_REPAIR_NEAR_EDGE_SEAMS", true) then
					local seam_api = {}
					for _, key in ipairs({ "IsComputeGrid", "GridRepack", "GridMulDivAdd", "GridAdd",
						"GridAbs", "GridMask", "GridCount", "GridForeach", "NewComputeGrid", "box",
						"point", "GridMinMax" }) do
						seam_api[key] = Global(key)
					end
					local ticks = Global("GetPreciseTicks") or function() return 0 end
					local seam_started = ticks()
					local bent, seam_report = RepairNearEdgeSourceSeams(seam_api, src_sub)
					map.SuperBigMapCreaseSamplingStats.near_edge = {
						candidates = seam_report.candidates, pieces = seam_report.pieces,
						qualified = seam_report.qualified, rows = seam_report.rows,
						modified = seam_report.modified, lines = seam_report.lines,
						ends = seam_report.ends, end_lines = seam_report.end_lines,
						ms = ticks() - seam_started,
					}
					if seam_report.error then
						OptimizationFailure("near-edge seam discovery", seam_report.error, map)
						free_grid(src_sub)
						if full_c ~= raw and full_c ~= src_sub then free_grid(full_c) end
						return false
					end
					TerrainCreaseAudit(bent and "NEAR_EDGE_REPAIRED" or "NEAR_EDGE_SKIPPED",
						seam_report, map)
					if bent then merge_step_report(seam_report) end
				end
				LoadingEnd(repair_token)
			end
			if scale_values then ZDumpHeightGrid(map, "source-post", src_sub) end
			local fmt, bits = IsComputeGrid(src_sub)
			local resample_token = LoadingBegin("terrain native resample: " .. tostring(label), map)
			local stretched = GridResample(src_sub, fw, fh, interpolate == true)
			LoadingEnd(resample_token)
			NotifyDeterminismCaptureForTest("pre_z_transform", map, {
				grid = stretched,
				grid_kind = scale_values and "surface_height" or "surface_terrain",
			})
			if scale_values then ZDumpHeightGrid(map, "pre", stretched) end
			-- Retain v839's proven full-resolution destination-edge pass. The source-side pass above
			-- only handles deeper, grid-aligned defects; this one keeps the immediate resampled skirt
			-- seamless exactly as before.  It runs only after the source repair has been resampled.
			if scale_values and environment ~= "Underground"
				and cfg_bool("STRETCH_REPAIR_INTERNAL_HEIGHT_STEP", true) then
				local repair_token = LoadingBegin("height destination crease discovery and repair", map)
				local repaired, report, _, stats = RepairInternalHeightStep(stretched, false)
				map.SuperBigMapCreaseSamplingStats = map.SuperBigMapCreaseSamplingStats or {}
				map.SuperBigMapCreaseSamplingStats.destination = stats
				if report and report.error then
					if report.error_stage == "native crease translation" then
						OptimizationFailure("native crease translation", report.error, map)
					else
						OptimizationFailure("native crease discovery", report.error, map)
					end
					free_grid(src_sub)
					if stretched ~= src_sub then free_grid(stretched) end
					if full_c ~= raw and full_c ~= src_sub then free_grid(full_c) end
					return false
				end
				TerrainCreaseAudit(repaired and "DESTINATION_REPAIRED"
					or "DESTINATION_SKIPPED", report, map)
				merge_step_report(report)
				LoadingEnd(repair_token)
			end
			if scale_values then ZDumpHeightGrid(map, "finish-post", stretched) end
			-- FULL 3D STRETCH (config STRETCH_SCALE_HEIGHTS): scale the HEIGHT VALUES by the same
			-- full/source factor as X/Y, making the stretch a true similarity transform -- vanilla
			-- slope steepness and object seating geometry are preserved (XY-only stretching made
			-- slopes 25% shallower while object meshes scaled x1.333 in all axes; big formations
			-- sculpted into relief ended up floating). Height grid only -- type/colour/biome are
			-- CATEGORICAL values and must never be scaled.
			--
			-- HEIGHT BUDGET (version 738 mode): start with the same Z scale as X/Y. Shift the
			-- source minimum to a one-metre floor, then, only when that full-scale source span
			-- would exceed the ceiling, normalize the entire map with one affine transform:
			--
			--   h' = floor((h - min) * (cap - floor) / (max - min)) + floor
			--
			-- This makes the highest terrain point land exactly on the ceiling and applies the
			-- same scale to every height, rather than compressing only overflowing mountains.
			-- Both endpoints come from the source grid, matching version 738 and keeping the
			-- height transform consistent with the source-domain object and range consumers.
			-- Underground terrain keeps the full similarity transform because buried wonders and
			-- their sculpted openings require its Z ratio to remain identical to X/Y.
			if scale_values and cfg_bool("STRETCH_SCALE_HEIGHTS", true) then
				local height_transform_token=LoadingBegin("height value transform and bounds",map)
				local grid_muldivadd = Global("GridMulDivAdd")
				local grid_minmax = Global("GridMinMax")
				if type(grid_muldivadd) == "function" then
					-- Exact version 738 behavior: measure the complete source grid before resampling.
					local min0, max0
					if type(grid_minmax) == "function" then
						local ok_mm, a, b = pcall(grid_minmax, src_sub)
						if ok_mm then min0, max0 = a, b end
					end
					local cap
					local const_tbl = Global("const")
					if type(const_tbl) == "table" and type(const_tbl.MaxTerrainHeight) == "number"
						and type(const_tbl.TerrainHeightScale) == "number" and const_tbl.TerrainHeightScale > 0 then
						cap = math.floor(const_tbl.MaxTerrainHeight / const_tbl.TerrainHeightScale)
					end
					local environment = type(map.mapdata) == "table"
						and Engine.MapDataEnvironment(map.mapdata) or nil
					local uniform_underground = environment == "Underground"
					local zmul, zdiv, zadd = full_tw, sw_tiles, 0
					local normalized = false
					local projected_max
					-- Height patch (sbm_height_patch.lua): the expanded surface stores world * 3/4
					-- and reads stored * 4/3, so a uniform stretch fits under a 4/3 higher ceiling.
					-- The patch is bound before the heights are written; the transform below then
					-- works in stored units and the stamps keep the world transform.
					local height_patch = SuperBigMap.HeightPatch
					local patched = false
					local patch_reason
					if not uniform_underground and cap and type(height_patch) == "table" then
						local wanted, why = height_patch.ForNewSurface(map)
						if wanted then
							patched, why = height_patch.Enable(map, "new expanded surface")
						end
						patch_reason = why
						if not patched and height_patch.OptionOn() and height_patch.Visible() then
							height_patch.ReportGenerationFailure(why, map)
						end
					end
					map[height_patch and height_patch.MAP_FLAG or "SuperBigMapHeightPatch"] = patched == true
					if patched then
						local function gcd(a, b) while b ~= 0 do a, b = b, a % b end return a end
						local g = gcd(full_tw * height_patch.WORLD_DIV, sw_tiles * height_patch.WORLD_MUL)
						zmul, zdiv = full_tw * height_patch.WORLD_DIV // g, sw_tiles * height_patch.WORLD_MUL // g
					end
					if patched and type(min0) == "number" and type(max0) == "number" and max0 > min0 then
						-- Stored units throughout: floor, ceiling and offset.
						local floor_z = height_patch.ToStored(Z_FLOOR_WU)
						local span_at_full_scale = (max0 - min0) * zmul / zdiv + floor_z
						projected_max = height_patch.ToWorld(math.floor(span_at_full_scale))
						if cfg_bool("STRETCH_SHIFT_HEIGHTS_DOWN", true)
							and cfg_bool("STRETCH_ADAPTIVE_Z_SCALE", true)
							and span_at_full_scale > cap then
							zmul, zdiv = cap - floor_z, max0 - min0
							normalized = true
						end
						if cfg_bool("STRETCH_SHIFT_HEIGHTS_DOWN", true) then
							zadd = floor_z - math.floor((min0 * zmul + 0.0) / zdiv)
						end
					elseif type(min0) == "number" and type(max0) == "number" and max0 > min0 and cap then
						local shift = cfg_bool("STRETCH_SHIFT_HEIGHTS_DOWN", true)
						-- Underground stretching is anchored to its original floor. The surface's
						-- low-datum normalization buys headroom for tall mountains; applying it
						-- underground needlessly lowered every cave and its decoration by 90 m.
						local floor_z = uniform_underground and min0 or Z_FLOOR_WU
						local span_at_full_scale = (max0 - min0) * zmul / zdiv + floor_z
						projected_max = math.floor(span_at_full_scale)
						if not uniform_underground and shift
							and cfg_bool("STRETCH_ADAPTIVE_Z_SCALE", true)
							and span_at_full_scale > cap then
							zmul, zdiv = cap - Z_FLOOR_WU, max0 - min0
							normalized = true
						end
						if uniform_underground and span_at_full_scale > cap then
							error("uniform underground height stretch exceeds the terrain height budget")
						end
						if shift then
							zadd = floor_z - math.floor((min0 * zmul + 0.0) / zdiv)
						end
					end
					pcall(grid_muldivadd, stretched, zmul, zdiv, zadd)
					-- Stamp the applied Z transform for consumers (height ranges, relief dz), in
					-- world units: a patched surface reads its stored values times 4/3.
					if patched then
						map.SuperBigMapZScaleMul = zmul * height_patch.WORLD_MUL
						map.SuperBigMapZScaleDiv = zdiv * height_patch.WORLD_DIV
						map.SuperBigMapZScaleAdd = math.floor((zadd * height_patch.WORLD_MUL + 0.0) / height_patch.WORLD_DIV)
					else
						map.SuperBigMapZScaleMul = zmul
						map.SuperBigMapZScaleDiv = zdiv
						map.SuperBigMapZScaleAdd = zadd
					end
					map.SuperBigMapZScaleUniform = uniform_underground == true
					map.SuperBigMapZCompressionZones = nil
					local min1, max1
					if type(grid_minmax) == "function" then
						local ok_mm2, a2, b2 = pcall(grid_minmax, stretched)
						if ok_mm2 then min1, max1 = a2, b2 end
					end
					-- Clamp belt-and-braces: the border-ring resample undershoot can go negative
					-- after the shift, and a hair of overshoot can exceed the cap at the rim.
					if cap and ((type(max1) == "number" and max1 > cap) or (type(min1) == "number" and min1 < 0)) then
						local grid_clamp = Global("GridClamp")
						if type(grid_clamp) == "function" then
							pcall(grid_clamp, stretched, 0, cap)
						end
					end
					local measured_max = max1
					if patched and type(max1) == "number" then measured_max = height_patch.ToWorld(math.min(max1, cap)) end
					map.SuperBigMapZMeasuredMaxHeight = normalized and measured_max or nil
					LoadingStep("terrain height similarity transform", {
						environment = tostring(environment),
						xy_scale_mul = full_tw,
						xy_scale_div = sw_tiles,
						z_scale_mul = zmul,
						z_scale_div = zdiv,
						z_scale_add = zadd,
						uniform_required = tostring(uniform_underground),
						uniform_applied = tostring(map.SuperBigMapZScaleMul * sw_tiles
							== map.SuperBigMapZScaleDiv * full_tw),
						whole_map_normalized = tostring(normalized),
						height_patch = tostring(patched),
						height_patch_reason = tostring(patch_reason),
						source_min = tostring(min0),
						terrain_max = tostring(max0),
						projected_max = tostring(projected_max),
						final_min = tostring(min1),
						final_max = tostring(max1),
					}, map)
				end
				LoadingEnd(height_transform_token)
			end
			NotifyDeterminismCaptureForTest("post_z_transform", map, {
				grid = stretched,
				grid_kind = scale_values and "surface_height" or "surface_terrain",
			})
			if scale_values then ZDumpHeightGrid(map, "post", stretched) end
			-- Keep the v738 transform above byte-for-byte auditable. Natural foothill aprons are an
			-- explicit, localized post-transform terrain operation and therefore run only after the
			-- pure-transform capture/dump, but before this grid is committed and rebuilt for gameplay.
			if scale_values and environment ~= "Underground" then
				local apron_token=LoadingBegin("height mountain apron generation",map)
				local _, apron_report = CreateNaturalMountainBaseBuildableAprons(map, stretched)
				LoadingEnd(apron_token)
				if apron_report and apron_report.error and apron_report.error ~= "" then
					-- The private result must never be published after a failed native operation.
					free_grid(src_sub)
					if stretched ~= src_sub then free_grid(stretched) end
					if full_c ~= raw and full_c ~= src_sub then free_grid(full_c) end
					return false
				end
			end
			local setter_token=LoadingBegin("terrain destination setter: "..tostring(label),map)
			local ok_set = pcall(set_fn, map, stretched)
			if type(invalidate_fn) == "function" then pcall(invalidate_fn, map) end
			LoadingEnd(setter_token)
			free_grid(src_sub)
			if stretched ~= src_sub then free_grid(stretched) end
			if full_c ~= raw and full_c ~= src_sub then free_grid(full_c) end
			return ok_set == true
		end)
		local success = ok_all and res == true
		LoadingEnd(grid_token, {
			full_cells = tostring(measured_fw) .. "x" .. tostring(measured_fh),
			extraction_path = extraction_path,
			internal_step_repair = internal_step_repair and internal_step_repair.reason or "not requested",
			internal_step_rows = internal_step_repair and internal_step_repair.rows or 0,
			internal_step_modified = internal_step_repair and internal_step_repair.modified or 0,
			error = ok_all and "" or tostring(res),
		}, success)
		return success
	end

	local done = 0
	local terrain_already_stretched = not direct_source
		and map.SuperBigMapDirectSourceTerrainStretched == true
	if terrain_already_stretched then
		done = 2
		LoadingStep("terrain grids already stretched directly from temporary source", {
			height = true, terrain_type = true,
		}, map)
	elseif stretch_one("height", terrain_api.GetHeightGrid, terrain_api.SetHeightGrid,
		terrain_api.InvalidateHeight, true, true) then
		done = done + 1
		-- Height VALUES just transformed (h*zmul/zdiv + zadd, stamped by stretch_one) -> the
		-- declared buildable/playable height ranges must follow the SAME affine transform
		-- before any buildable rebuild.
		ScaleHeightRanges(map,
			map.SuperBigMapZScaleMul or full_tw,
			map.SuperBigMapZScaleDiv or sw_tiles,
			map.SuperBigMapZScaleAdd or 0,
			map.SuperBigMapZMeasuredMaxHeight)
	end
	if not terrain_already_stretched and stretch_one("type", terrain_api.GetTypeGrid,
		terrain_api.SetTypeGrid, terrain_api.InvalidateType, false) then
		done = done + 1
	end
	-- Optional colour/biome grids must never make a partial height/type stretch
	-- look successful. Keep this gate before consuming a deferred forced mask.
	if done ~= 2 then
		error("terrain stretch did not complete both height and type grids")
		return false, done
	end
	-- 1.1 introduced a separate forced-impassability raster. It is not rebuilt
	-- from height/type and must follow the SAME XY transform as cave terrain and
	-- entrances. Leaving the source-sized mask in place seals the moved entrances.
	local forced_source = (source_map or map).SuperBigMapForcedImpassSource
	if (source_map or map).SuperBigMapForcedImpassDeferred == true and type(forced_source) ~= "string" then
		error("deferred forced impassability source is missing")
		return false, done
	end
	if type(forced_source) == "string" then
		local source, stretched
		local forced_token = LoadingBegin("terrain forced impassability stretch", map)
		local forced_ok, forced_result, forced_error = pcall(function()
			local read_error
			source, read_error = Global("GridReadStr")(forced_source)
			if not source then return false, "forced impassability decode: " .. tostring(read_error) end
			local w, h = source:size()
			local fw, fh = w * full_tw / sw_tiles, h * full_th / sh_tiles
			if fw % 1 ~= 0 or fh % 1 ~= 0 then return false, "non-integral forced impassability size" end
			stretched = GridResample(source, fw, fh, false)
			if not stretched then return false, "forced impassability resample failed" end
			-- SetForcedImpassFromMask only ADDS set bits; zeros do not clear the
			-- previous source mask. Replace the generation-owned terrain mask as a
			-- whole before applying its transformed version. Object obstacles and
			-- terrain slope passability are rebuilt separately and remain intact.
			local tile = (Global("const") or {}).HeightTileSize or 100
			terrain_api.SetForcedImpassableBox(map, box_fn(0, 0, full_tw * tile, full_th * tile), false)
			local err = terrain_api.SetForcedImpassFromMask(map, stretched)
			if err then return false, "forced impassability write: " .. tostring(err) end
			return true
		end)
		if stretched and stretched ~= source then free_grid(stretched) end
		free_grid(source)
		forced_error = not forced_ok and forced_result or forced_error
		forced_ok = forced_ok and forced_result == true
		LoadingEnd(forced_token, {error=forced_ok and "" or tostring(forced_error)}, forced_ok)
		if not forced_ok then error(forced_error); return false, done end
		(source_map or map).SuperBigMapForcedImpassSource = false
		(source_map or map).SuperBigMapForcedImpassDeferred = false
	end
	local clutter_ok, clutter_changed = stretch_clutter()
	if terrain_only == true then
		LoadingStep("direct source terrain grid suite complete", {
			completed_grids = done,
			clutter = tostring(clutter_ok == true),
			source_tiles = tostring(sw_tiles) .. "x" .. tostring(sh_tiles),
			destination_tiles = tostring(full_tw) .. "x" .. tostring(full_th),
		}, map)
		return done > 0, done
	end
	if clutter_ok ~= true then
		map.SuperBigMapClutterGridStretchUnavailable = true
		LoadingStep("terrain clutter grid unavailable; continuing diagnostic generation", {
			source_tiles = tostring(sw_tiles) .. "x" .. tostring(sh_tiles),
			destination_tiles = tostring(full_tw) .. "x" .. tostring(full_th),
			direct_source = tostring(direct_source == true),
		}, map)
	end
	if clutter_changed then done = done + 1 end
	-- Colour and biome are compute-backed editor MapGrids. Clutter was handled through its native
	-- terrain grid above; Relaunched has no standalone grass-density grid.
	do
		local const_tbl = Global("const")
		local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
		local box_fn = Global("box")
		if type(box_fn) == "function" then
			local src_box = box_fn(0, 0, sw_tiles * hts, sh_tiles * hts)
			local full_box = box_fn(0, 0, full_tw * hts, full_th * hts)
			local map_grids = {
				{ name = "colorize",        interp = false },
				{ name = "BiomeGrid",       interp = false },
			}
			for _, mg in ipairs(map_grids) do
				local grid_token = LoadingBegin("terrain map grid stretch: " .. mg.name, map,
					{ interpolate = tostring(mg.interp == true) })
				local grid_ok, grid_error = ResampleMapGrid(map, mg.name, src_box, full_box, mg.interp)
				LoadingEnd(grid_token, nil, grid_ok)
				if grid_error then
					error(grid_error)
					return false, done
				end
				if grid_ok then done = done + 1 end
			end
		end
	end
	local mapdata = map and map.mapdata
	local defer_intermediate_rebuild = cfg_bool("OPTIMIZE_STRETCH_DEFERRED_REBUILDS", true)
		and cfg_bool("EXPANSION_STEP_11_REBUILD_GAMEPLAY_GRIDS", true)
		and type(mapdata) == "table" and Engine.MapDataEnvironment(mapdata) == "Underground"
		and map.SuperBigMapUndergroundStretchPending == true
		and map.SuperBigMapStretchPipelinePending == true
	local invalidate_token = LoadingBegin("invalidate expanded terrain", map)
	local invalidate_ok = ReinvalidateExpandedTerrain(map, defer_intermediate_rebuild)
	map.SuperBigMapDeferredIntermediateTerrainRebuild = defer_intermediate_rebuild or nil
	LoadingEnd(invalidate_token, {
		deferred_gameplay_rebuild = tostring(defer_intermediate_rebuild == true),
	}, invalidate_ok == true)
	if invalidate_ok ~= true then
		error("expanded terrain revalidation failed")
		return false, done
	end
	LoadingStep("terrain stretch grid suite complete", {
		completed_grids = done,
		source_tiles = tostring(sw_tiles) .. "x" .. tostring(sh_tiles),
		destination_tiles = tostring(full_tw) .. "x" .. tostring(full_th),
	}, map)
	return done > 0, done
end

-- RELIEF ANNOTATIONS (config STRETCH_RELIEF_AWARE_DECOR): captured BEFORE the terrain stretch,
-- per map: for every root object with an explicit Z in the source region, its relationship to
-- the ground -- dz = obj_z - terrain_height(xy). After the terrain stretches in X/Y/Z, the
-- correct placement is new_z = stretched_terrain_height(new_xy) + dz * (full/source): anchored
-- to the ACTUAL stretched ground (absorbing resample smoothing) while preserving the scaled
-- embedding (half-buried stays proportionally half-buried; the SetTerrainZ hard-snap destroyed
-- intentional embedding). Weak keys: entries vanish with their objects; table dropped per map
-- after the stretch branch (never savegame-persisted).
local decor_relief_by_map = setmetatable({}, { __mode = "k" })
local decor_objects_by_map = setmetatable({}, { __mode = "k" })
local decor_eligible_objects_by_map = setmetatable({}, { __mode = "k" })
local decor_relief_stats_by_map = setmetatable({}, { __mode = "k" })
local decor_position_audit_by_map = setmetatable({}, { __mode = "k" })
local cave_in_transform_capture_by_map = setmetatable({}, { __mode = "k" })
local cave_in_scaled_shape_cache = setmetatable({}, { __mode = "k" })
local underground_wonder_scaled_shape_cache = setmetatable({}, { __mode = "k" })

local CAVE_IN_SHAPE_PATCH_VERSION = 2
local UNDERGROUND_WONDER_SHAPE_PATCH_VERSION = 1
local BOTTOMLESS_PIT_SPAWN_PATCH_VERSION = 1

local function RoundSigned(value)
	if value >= 0 then return math.floor(value + 0.5) end
	return math.ceil(value - 0.5)
end

-- Rasterize a vanilla rubble wall's axial-hex footprint through the same world-space transform
-- used by the terrain. Mapping destination hex centers back into the source shape fills the
-- additional cells introduced by the 4/3 expansion instead of merely spreading the original
-- cells apart.
local function ScaleCaveInHexShape(source_shape, scale_x, scale_y)
	if type(source_shape) ~= "table" or #source_shape == 0
		or type(scale_x) ~= "number" or type(scale_y) ~= "number"
		or scale_x <= 1 or scale_y <= 1 then
		return source_shape
	end
	local point_fn = Global("point")
	local world_to_hex = Global("WorldToHex")
	local hex_to_world = Global("HexToWorld")
	if type(point_fn) ~= "function" or type(world_to_hex) ~= "function"
		or type(hex_to_world) ~= "function" then return source_shape end

	local source_set = {}
	local min_q, max_q, min_r, max_r
	for _, shape_point in ipairs(source_shape) do
		local q, r = PointXY(shape_point)
		if type(q) == "number" and type(r) == "number" then
			source_set[tostring(q) .. ":" .. tostring(r)] = true
			local ok_world, wx, wy = pcall(hex_to_world, q, r)
			if ok_world and type(wx) == "number" and type(wy) == "number" then
				local target_point = point_fn(RoundSigned(wx * scale_x), RoundSigned(wy * scale_y))
				local ok_hex, tq, tr = pcall(world_to_hex, target_point)
				if ok_hex and type(tq) == "number" and type(tr) == "number" then
					min_q = min_q and math.min(min_q, tq) or tq
					max_q = max_q and math.max(max_q, tq) or tq
					min_r = min_r and math.min(min_r, tr) or tr
					max_r = max_r and math.max(max_r, tr) or tr
				end
			end
		end
	end
	if not min_q then return source_shape end

	-- Three cells of padding covers the largest supported terrain ratio while keeping this tiny:
	-- Both supported rubble entities have compact local footprints, and this runs only for generated
	-- underground walls.
	min_q, max_q, min_r, max_r = min_q - 3, max_q + 3, min_r - 3, max_r + 3
	local scaled = {}
	for target_q = min_q, max_q do
		for target_r = min_r, max_r do
			local ok_world, target_x, target_y = pcall(hex_to_world, target_q, target_r)
			if ok_world and type(target_x) == "number" and type(target_y) == "number" then
				local source_point = point_fn(
					RoundSigned(target_x / scale_x), RoundSigned(target_y / scale_y))
				local ok_hex, source_q, source_r = pcall(world_to_hex, source_point)
				if ok_hex and source_set[tostring(source_q) .. ":" .. tostring(source_r)] then
					scaled[#scaled + 1] = point_fn(target_q, target_r)
				end
			end
		end
	end
	return #scaled > 0 and scaled or source_shape
end

local function CaveInShapeScale(obj)
	local x_mul = tonumber(obj and obj.SuperBigMapCaveInShapeScaleXMul)
	local x_div = tonumber(obj and obj.SuperBigMapCaveInShapeScaleXDiv)
	local y_mul = tonumber(obj and obj.SuperBigMapCaveInShapeScaleYMul)
	local y_div = tonumber(obj and obj.SuperBigMapCaveInShapeScaleYDiv)
	if not x_mul or not x_div or x_div <= 0 or not y_mul or not y_div or y_div <= 0 then
		return nil
	end
	return (x_mul + 0.0) / x_div, (y_mul + 0.0) / y_div
end

local function CaveInShapePointCount(obj)
	if not obj or type(obj.GetShapePoints) ~= "function" then return nil end
	local shape = SafeCall(obj.GetShapePoints, obj)
	return type(shape) == "table" and #shape or nil
end

-- Both rubble-wall classes inherit GridObject:GetShapePoints, whose entity outline is unaffected
-- by CObject:SetScale. Keep vanilla behavior for every unstamped object; only source blockers that
-- this mod stretches carry the ratio fields consumed by these transparent class wrappers. The
-- current entity is part of the cache key because TunnelBlockerRubble changes entity as clearing
-- progresses and each clearing phase must continue to use its own expanded vanilla outline.
local CAVE_IN_SHAPE_PATCHES = {
	{
		class = "CaveInRubble",
		original_key = "original_cave_in_shape_points",
		wrapper_key = "cave_in_shape_points_wrapper",
	},
	{
		class = "TunnelBlockerRubble",
		original_key = "original_tunnel_blocker_shape_points",
		wrapper_key = "tunnel_blocker_shape_points_wrapper",
	},
}

local function PatchCaveInShapeClass(State, spec, force_reinstall)
	local cls = Engine.ClassTable and Engine.ClassTable(spec.class)
	if type(cls) ~= "table" then return false end
	local current = cls.GetShapePoints
	local previous_wrapper = State[spec.wrapper_key]
	local previous_original = State[spec.original_key]
	if current == previous_wrapper and not force_reinstall then return true end
	if current == previous_wrapper and type(previous_original) == "function" then
		current = previous_original
		cls.GetShapePoints = current
	end
	if type(current) ~= "function" then
		local grid_object = Engine.ClassTable and Engine.ClassTable("GridObject")
		current = type(grid_object) == "table" and grid_object.GetShapePoints or nil
	end
	if type(current) ~= "function" then return false end
	local original = current
	local wrapper = function(obj, ...)
		local source_shape = original(obj, ...)
		local scale_x, scale_y = CaveInShapeScale(obj)
		if not scale_x or scale_x <= 1 or not scale_y or scale_y <= 1 then
			return source_shape
		end
		local entity = type(obj.GetEntity) == "function" and SafeCall(obj.GetEntity, obj)
			or obj.entity
		local cached = cave_in_scaled_shape_cache[obj]
		if type(cached) == "table" and cached.source_shape == source_shape
			and cached.entity == entity and cached.scale_x == scale_x
			and cached.scale_y == scale_y then
			return cached.shape
		end
		local shape = ScaleCaveInHexShape(source_shape, scale_x, scale_y)
		cave_in_scaled_shape_cache[obj] = {
			source_shape = source_shape,
			entity = entity,
			scale_x = scale_x,
			scale_y = scale_y,
			shape = shape,
		}
		return shape
	end
	State[spec.original_key] = original
	State[spec.wrapper_key] = wrapper
	cls.GetShapePoints = wrapper
	return true
end

local function PatchCaveInShapePoints()
	local State = SuperBigMap.State or {}
	SuperBigMap.State = State
	local force_reinstall = State.cave_in_shape_patch_version ~= CAVE_IN_SHAPE_PATCH_VERSION
	local all_patched = true
	for _, spec in ipairs(CAVE_IN_SHAPE_PATCHES) do
		if not PatchCaveInShapeClass(State, spec, force_reinstall) then all_patched = false end
	end
	State.cave_in_shape_patch_version = all_patched and CAVE_IN_SHAPE_PATCH_VERSION or nil
	return all_patched
end

local function RestoreCaveInShapePointsPatch()
	local State = SuperBigMap.State or {}
	for _, spec in ipairs(CAVE_IN_SHAPE_PATCHES) do
		local cls = Engine.ClassTable and Engine.ClassTable(spec.class)
		local wrapper = State[spec.wrapper_key]
		local original = State[spec.original_key]
		if type(cls) == "table" and cls.GetShapePoints == wrapper
			and type(original) == "function" then
			cls.GetShapePoints = original
		end
		State[spec.original_key] = nil
		State[spec.wrapper_key] = nil
	end
	State.cave_in_shape_patch_version = nil
	cave_in_scaled_shape_cache = setmetatable({}, { __mode = "k" })
end

local function UndergroundWonderShapeScale(obj)
	local x_mul = tonumber(obj and obj.SuperBigMapWonderShapeScaleXMul)
	local x_div = tonumber(obj and obj.SuperBigMapWonderShapeScaleXDiv)
	local y_mul = tonumber(obj and obj.SuperBigMapWonderShapeScaleYMul)
	local y_div = tonumber(obj and obj.SuperBigMapWonderShapeScaleYDiv)
	if not x_mul or not x_div or x_div <= 0 or not y_mul or not y_div or y_div <= 0 then
		return nil
	end
	return (x_mul + 0.0) / x_div, (y_mul + 0.0) / y_div
end

local function PatchBottomlessPitSpawnStartPos(State)
	local cls = Engine.ClassTable and Engine.ClassTable("BottomlessPit")
	if type(cls) ~= "table" then return false end
	local force_reinstall = State.bottomless_pit_spawn_patch_version
		~= BOTTOMLESS_PIT_SPAWN_PATCH_VERSION
	local previous_wrapper = State.bottomless_pit_spawn_start_wrapper
	local previous_original = State.original_bottomless_pit_spawn_start
	local current = cls.GetSpawnStartPos
	if current == previous_wrapper and not force_reinstall then return true end
	if current == previous_wrapper and type(previous_original) == "function" then
		current = previous_original
		cls.GetSpawnStartPos = current
	end
	if type(current) ~= "function" then return false end
	local original = current
	local wrapper = function(obj, ...)
		local scale_x, scale_y = UndergroundWonderShapeScale(obj)
		if not scale_x or scale_x <= 1 or not scale_y or scale_y <= 1 then
			return original(obj, ...)
		end
		local get_peripheral = Global("GetPeripheralHexShape")
		local for_each_hex = Global("HexShapeForEach")
		local hex_to_world = Global("HexToWorld")
		local terrain_api = Global("terrain")
		local is_obstructed = Global("IsDepositObstructed")
		local point_fn = Global("point")
		local const_tbl = Global("const")
		local table_lib = Global("table") or table
		local guim = tonumber(Global("guim"))
		if type(get_peripheral) ~= "function" or type(for_each_hex) ~= "function"
			or type(hex_to_world) ~= "function" or type(terrain_api) ~= "table"
			or type(terrain_api.GetHeight) ~= "function"
			or type(terrain_api.IsPassable) ~= "function"
			or type(is_obstructed) ~= "function" or type(point_fn) ~= "function"
			or type(const_tbl) ~= "table"
			or type(table_lib.shuffle) ~= "function" or not guim then
			return original(obj, ...)
		end
		local outline = type(obj.GetShapePoints) == "function" and obj:GetShapePoints() or nil
		local peripheral = type(outline) == "table" and get_peripheral(outline) or nil
		if not peripheral then return obj:GetPos() end
		table_lib.shuffle(peripheral)
		local map = obj:GetMap()
		local object_hex_grid = map and map.object_hex_grid
		if not map or not object_hex_grid then return original(obj, ...) end
		local max_z = terrain_api.GetHeight(map, obj:GetPos()) + 5 * guim
		local result_pos
		for_each_hex(peripheral, obj, function(q, r)
			local x, y = hex_to_world(q, r)
			if terrain_api.IsPassable(map, x, y)
				and not is_obstructed(object_hex_grid, x, y,
					const_tbl.DepositObstructMaxRadius)
				and terrain_api.GetHeight(map, x, y) < max_z then
				result_pos = point_fn(x, y)
				return true
			end
		end)
		return result_pos or obj:GetPos()
	end
	State.original_bottomless_pit_spawn_start = original
	State.bottomless_pit_spawn_start_wrapper = wrapper
	State.bottomless_pit_spawn_patch_version = BOTTOMLESS_PIT_SPAWN_PATCH_VERSION
	cls.GetSpawnStartPos = wrapper
	return true
end

-- Deferred buried wonders are Buildings, so the decoration pass deliberately skips them. Their
-- marker centers are transformed separately before construction; this wrapper expands the live
-- wonder's vanilla entity outline through the same world-space ratio. Untagged wonders (including
-- every vanilla-map instance) continue to call the exact original method.
local UNDERGROUND_WONDER_SHAPE_PATCHES = {
	{ class = "AncientArtifact", original_key = "original_ancient_artifact_shape_points",
		wrapper_key = "ancient_artifact_shape_points_wrapper" },
	{ class = "CaveOfWonders", original_key = "original_cave_of_wonders_shape_points",
		wrapper_key = "cave_of_wonders_shape_points_wrapper" },
	{ class = "BottomlessPit", original_key = "original_bottomless_pit_shape_points",
		wrapper_key = "bottomless_pit_shape_points_wrapper" },
	{ class = "JumboCave", original_key = "original_jumbo_cave_shape_points",
		wrapper_key = "jumbo_cave_shape_points_wrapper" },
}

local function PatchUndergroundWonderShapeClass(State, spec, force_reinstall)
	local cls = Engine.ClassTable and Engine.ClassTable(spec.class)
	if type(cls) ~= "table" then return false end
	local previous_wrapper = State[spec.wrapper_key]
	local previous_original = State[spec.original_key]
	local current = cls.GetShapePoints
	if current == previous_wrapper and not force_reinstall then return true end
	if current == previous_wrapper and type(previous_original) == "function" then
		current = previous_original
		cls.GetShapePoints = current
	end
	if type(current) ~= "function" then
		local grid_object = Engine.ClassTable and Engine.ClassTable("GridObject")
		current = type(grid_object) == "table" and grid_object.GetShapePoints or nil
	end
	if type(current) ~= "function" then return false end
	local original = current
	local wrapper = function(obj, ...)
		local source_shape = original(obj, ...)
		local scale_x, scale_y = UndergroundWonderShapeScale(obj)
		if not scale_x or scale_x <= 1 or not scale_y or scale_y <= 1 then
			return source_shape
		end
		local entity = type(obj.GetEntity) == "function" and SafeCall(obj.GetEntity, obj)
			or obj.entity
		local cached = underground_wonder_scaled_shape_cache[obj]
		if type(cached) == "table" and cached.source_shape == source_shape
			and cached.entity == entity and cached.scale_x == scale_x
			and cached.scale_y == scale_y then
			return cached.shape
		end
		local shape = ScaleCaveInHexShape(source_shape, scale_x, scale_y)
		underground_wonder_scaled_shape_cache[obj] = {
			source_shape = source_shape,
			entity = entity,
			scale_x = scale_x,
			scale_y = scale_y,
			shape = shape,
		}
		return shape
	end
	State[spec.original_key] = original
	State[spec.wrapper_key] = wrapper
	cls.GetShapePoints = wrapper
	return true
end

local function PatchUndergroundWonderShapePoints()
	local State = SuperBigMap.State or {}
	SuperBigMap.State = State
	local force_reinstall = State.underground_wonder_shape_patch_version
		~= UNDERGROUND_WONDER_SHAPE_PATCH_VERSION
	local all_patched = true
	for _, spec in ipairs(UNDERGROUND_WONDER_SHAPE_PATCHES) do
		if not PatchUndergroundWonderShapeClass(State, spec, force_reinstall) then
			all_patched = false
		end
	end
	if not PatchBottomlessPitSpawnStartPos(State) then all_patched = false end
	State.underground_wonder_shape_patch_version = all_patched
		and UNDERGROUND_WONDER_SHAPE_PATCH_VERSION or nil
	return all_patched
end

local function RestoreUndergroundWonderShapePointsPatch()
	local State = SuperBigMap.State or {}
	for _, spec in ipairs(UNDERGROUND_WONDER_SHAPE_PATCHES) do
		local cls = Engine.ClassTable and Engine.ClassTable(spec.class)
		local wrapper = State[spec.wrapper_key]
		local original = State[spec.original_key]
		if type(cls) == "table" and cls.GetShapePoints == wrapper
			and type(original) == "function" then
			cls.GetShapePoints = original
		end
		State[spec.original_key] = nil
		State[spec.wrapper_key] = nil
	end
	State.underground_wonder_shape_patch_version = nil
	local pit_cls = Engine.ClassTable and Engine.ClassTable("BottomlessPit")
	local pit_wrapper = State.bottomless_pit_spawn_start_wrapper
	local pit_original = State.original_bottomless_pit_spawn_start
	if type(pit_cls) == "table" and pit_cls.GetSpawnStartPos == pit_wrapper
		and type(pit_original) == "function" then
		pit_cls.GetSpawnStartPos = pit_original
	end
	State.original_bottomless_pit_spawn_start = nil
	State.bottomless_pit_spawn_start_wrapper = nil
	State.bottomless_pit_spawn_patch_version = nil
	underground_wonder_scaled_shape_cache = setmetatable({}, { __mode = "k" })
end

-- A terrain-glued CObject still returns a numeric z component: const.InvalidZ
-- (2147483647). Treating "numeric" as "explicit Z" converts that sentinel into a
-- gigantic relief offset and leaves rocks floating after the stretch. Match vanilla's
-- RandomMapGenerator exactly: CObject:IsValidZ is authoritative, with point:IsValidZ
-- and the sentinel comparison retained only as compatibility fallbacks.
local function ObjectHasExplicitZ(obj, pos)
	if obj and type(obj.IsValidZ) == "function" then
		local ok, valid = pcall(obj.IsValidZ, obj)
		if ok then return valid == true end
	end
	if pos and type(pos.IsValidZ) == "function" then
		local ok, valid = pcall(pos.IsValidZ, pos)
		if ok then return valid == true end
	end
	local pz
	pcall(function() pz = pos and pos:z() end)
	if type(pz) ~= "number" then return false end
	local const_tbl = Global("const")
	local invalid_z = type(const_tbl) == "table" and const_tbl.InvalidZ or Global("InvalidZ")
	return type(invalid_z) ~= "number" or pz ~= invalid_z
end

local function ObjectTransformSourceSnapshot(obj, pos)
	local x, y = PointXY(pos)
	local data = { x = x, y = y }
	if type(x) ~= "number" or type(y) ~= "number" then return data end
	local raw_z
	pcall(function() raw_z = pos:z() end)
	local explicit_z = ObjectHasExplicitZ(obj, pos)
	data.raw_z = raw_z
	data.explicit_z = explicit_z
	return data
end

local function DecorationPositionSnapshot(map, obj, pos)
	local data = ObjectTransformSourceSnapshot(obj, pos)
	local x, y = data.x, data.y
	if type(x) ~= "number" or type(y) ~= "number" then return data end
	local raw_z, explicit_z = data.raw_z, data.explicit_z
	local terrain_api = Global("terrain")
	local ground_z
	if type(terrain_api) == "table" and type(terrain_api.GetHeight) == "function" then
		local ok, value = pcall(terrain_api.GetHeight, map, pos)
		if ok and type(value) == "number" then ground_z = value end
	end
	data.ground_z = ground_z
	data.effective_z = explicit_z and raw_z or ground_z
	if type(terrain_api) == "table" then
		if type(terrain_api.IsPointInBounds) == "function" then
			local ok, value = pcall(terrain_api.IsPointInBounds, map, pos)
			if ok then data.in_bounds = value == true end
		end
		if type(terrain_api.IsPassable) == "function" then
			local ok, value = pcall(terrain_api.IsPassable, map, pos)
			if ok then data.passable = value == true end
		end
		if type(terrain_api.GetTerrainType) == "function" then
			local ok, value = pcall(terrain_api.GetTerrainType, map, pos)
			if ok then
				data.terrain_type = value
				local textures = Global("TerrainTextures")
				local preset = type(textures) == "table" and textures[value]
				data.terrain_id = type(preset) == "table" and preset.id or nil
			end
		end
	end
	local world_to_hex = Global("WorldToHex")
	if type(world_to_hex) == "function" then
		local ok, q, r = pcall(world_to_hex, pos)
		if ok and type(q) == "number" and type(r) == "number" then
			data.q, data.r = q, r
			local buildable = map and map.buildable
			if buildable and type(buildable.GetZ) == "function" then
				local ok_b, build_z = pcall(buildable.GetZ, buildable, q, r)
				if ok_b then
					data.buildable_z = build_z
					local get_unbuildable = Global("buildUnbuildableZ")
					local sentinel = type(get_unbuildable) == "function"
						and SafeCall(get_unbuildable) or nil
					data.buildable = build_z ~= nil and build_z ~= sentinel
				end
			end
		end
	end
	return data
end

local function DecorationAuditFields(prefix, snapshot, out)
	out = out or {}
	snapshot = snapshot or {}
	for _, key in ipairs({
		"x", "y", "raw_z", "effective_z", "ground_z", "explicit_z",
		"q", "r", "in_bounds", "passable", "buildable", "buildable_z",
		"terrain_type", "terrain_id",
	}) do
		local value = snapshot[key]
		out[prefix .. key] = value == nil and "nil" or value
	end
	return out
end


-- terrain_source_map is optional. Direct temporary-source stretching installs the final terrain
-- before objects transfer, so its destination objects must be enumerated on map while their
-- pre-stretch ground heights are still sampled from the untouched temporary source.
local function AnnotateDecorRelief(map, terrain_source_map)
	if not map then return 0 end
	if type(map.MapForEach) ~= "function" then return 0 end
	local relief_enabled = cfg_bool("STRETCH_RELIEF_AWARE_DECOR", true)
	local optimize_traversal = cfg_bool("OPTIMIZE_STRETCH_DECOR_TRAVERSAL", true)
	-- The placement loop already rejects invalid wrappers before invoking any C-object method. Keep
	-- the eligible subset on underground maps too: enrichment staging may invalidate a few cached
	-- wrappers, but rescanning class/kind/parent metadata for every one of the ~6,500 surviving
	-- decorations cannot alter which valid objects pass the predicates captured here.
	local cache_eligible_objects = optimize_traversal
	local terrain_api = Global("terrain")
	local box_fn = Global("box")
	local relief_terrain_available = type(terrain_api) == "table"
		and type(terrain_api.GetHeight) == "function"
	local relief_terrain_map = terrain_source_map or map
	local axes = SuperBigMap.AxisScale
	local grounding = not (axes and axes.IndependentDecorationsEnabled()) and SuperBigMap.RockGrounding
	if grounding and grounding.BeginCapture(map, relief_terrain_map)==false then grounding=nil end
	local validation = SuperBigMap.DecorationValidation
	-- Avoid dispatching a disabled diagnostic for every source decoration. The
	-- separate grounding/correction services still run in the release build.
	if not cfg_bool("DECORATION_VALIDATION_ENABLED", true) then validation = nil end
	if validation then validation.Run("BeginCapture", map, relief_terrain_map) end
	if type(box_fn) ~= "function" then return 0 end
	local const_tbl = Global("const")
	local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
	local sw_tiles = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local sh_tiles = map.SuperBigMapSourceHeightTiles or map.SuperBigMapGeneratorHeightTiles
	if type(sw_tiles) ~= "number" or sw_tiles <= 0 then return 0 end
	sh_tiles = (type(sh_tiles) == "number" and sh_tiles > 0) and sh_tiles or sw_tiles
	local src_box = box_fn(0, 0, sw_tiles * hts, sh_tiles * hts)
	local relief = setmetatable({}, { __mode = "k" })
	local objects = {}
	local eligible_objects = {}
	local annotated = 0
	local eligible = 0
	local terrain_glued = 0
	local height_failures = 0
	local max_abs_relief = 0
	local audit_on = UndergroundDecorationAuditEnabled(map)
	local audit_records = audit_on and setmetatable({}, { __mode = "k" }) or nil
	local audit_list = audit_on and {} or nil
	-- CaveInRubble and TunnelBlockerRubble are gameplay blockers, not cosmetic decorations. Keep a
	-- compact transform capture for the dedicated expansion pass; this is required state, not an
	-- audit record.
	local cave_capture = {
		list = {},
	}
	local diagnostics = SuperBigMap.Diagnostics
	local compat = diagnostics and diagnostics.CompatibilityEnabled
		and diagnostics.CompatibilityEnabled() and diagnostics.Compatibility or nil
	local function capture_trace(stage, obj, index)
		if compat then compat("decor capture " .. stage, {
			index = index, class = obj and obj.class,
			source_slot = relief_terrain_map.slot,
		}, map) end
	end
	if compat then capture_trace("begin", nil, 0) end
	local capture_traversal_ok, capture_traversal_err = pcall(
		map.MapForEach, map, src_box, "CObject", function(obj)
		if not obj then return end
		objects[#objects + 1] = obj
		local trace_object = compat and (#objects <= 16 or #objects % 512 == 0)
		if trace_object then capture_trace("object begin", obj, #objects) end
		-- Persist the immutable vanilla transform before any parent, attachment, transfer, or
		-- destination operation can change it. Attached children follow their parent during the
		-- parent's move; deriving their transform later from that already-moved position applies the
		-- expansion twice. These stamps make every object use its one original source coordinate and
		-- source scale, on both the surface and underground paths.
		local source_pos = ObjectPosition(obj)
		if source_pos then
			local source_x, source_y = PointXY(source_pos)
			if type(source_x) == "number" and type(obj.SuperBigMapNativeSourceX) ~= "number" then
				obj.SuperBigMapNativeSourceX = source_x
			end
			if type(source_y) == "number" and type(obj.SuperBigMapNativeSourceY) ~= "number" then
				obj.SuperBigMapNativeSourceY = source_y
			end
			if type(obj.SuperBigMapNativeSourceZ) ~= "number" and type(source_pos.z) == "function" then
				local ok_z, source_z = pcall(source_pos.z, source_pos)
				if ok_z and type(source_z) == "number" then
					obj.SuperBigMapNativeSourceZ = source_z
				end
			end
		end
		if type(obj.SuperBigMapNativeSourceScale) ~= "number"
			and type(obj.GetScale) == "function" then
			local source_scale = SafeCall(obj.GetScale, obj)
			if type(source_scale) == "number" then
				obj.SuperBigMapNativeSourceScale = source_scale
			end
		end
		if type(obj.SuperBigMapNativeSourceAngle) ~= "number"
			and type(obj.GetAngle) == "function" then
			local source_angle = SafeCall(obj.GetAngle, obj)
			if type(source_angle) == "number" then
				obj.SuperBigMapNativeSourceAngle = source_angle
			end
		end
		obj.SuperBigMapNativeSourceClass = obj.SuperBigMapNativeSourceClass
			or tostring(obj.class or "?")
		if trace_object then capture_trace("classification begin", obj, #objects) end
		local skip_object = ShouldSkipObject(obj)
		local important_object = IsImportantSectorObject(obj)
		if validation then validation.Run("Capture", map, obj, skip_object, important_object) end
		if trace_object then capture_trace("classification end", obj, #objects) end
		if cache_eligible_objects and not skip_object and not important_object then
			eligible_objects[#eligible_objects + 1] = obj
		end
		if grounding and not skip_object and not important_object then
			if trace_object then capture_trace("grounding begin", obj, #objects) end
			-- Both shared exclusion predicates just returned false; only
			-- a private-list append intervened. Do not carry this fact past a yield.
			local ground_ok, ground_err = pcall(grounding.Capture, map, obj,
				ShouldSkipObject, IsImportantSectorObject)
			if not ground_ok then grounding.Failure(map, ground_err) end
			if trace_object then capture_trace("grounding end", obj, #objects) end
		end
		if IsCaveInObject(obj) then
			local pos = ObjectPosition(obj)
			if pos then
				local source_scale = type(obj.GetScale) == "function"
					and SafeCall(obj.GetScale, obj) or nil
				local record = {
					index = #cave_capture.list + 1,
					object_ref = obj,
					object = tostring(obj),
					class = tostring(obj.class or "?"),
					source_scale = source_scale,
					source_shape_hexes = CaveInShapePointCount(obj),
					source = ObjectTransformSourceSnapshot(obj, pos),
				}
				-- The source may be a temporary native map; sampling the expanded
				-- backing here (or resampling the destination anchor later) changes
				-- the rubble's authored vertical placement near a height-grid edge.
				if record.class == "CaveInRubble" then
					if record.source.explicit_z then
						record.source.visual_z = record.source.raw_z
					elseif relief_terrain_available then
						record.source.visual_z = terrain_api.GetHeight(relief_terrain_map, pos)
					end
					obj.SuperBigMapNativeRubbleZ = record.source.visual_z
				end
				cave_capture.list[#cave_capture.list + 1] = record
			end
		end
		if audit_on and not skip_object and not important_object then
			local pos = ObjectPosition(obj)
			if pos then
				local parent
				if type(obj.GetParent) == "function" then
					local ok_p, value = pcall(obj.GetParent, obj)
					if ok_p then parent = value end
				end
				local record = {
					index = #audit_list + 1,
					object = tostring(obj),
					class = tostring(obj.class or "?"),
					entity = tostring(type(obj.GetEntity) == "function"
						and SafeCall(obj.GetEntity, obj) or obj.entity or "?"),
					attached = parent ~= nil,
					parent = parent and tostring(parent) or "nil",
					source = DecorationPositionSnapshot(map, obj, pos),
				}
				audit_records[obj] = record
				audit_list[#audit_list + 1] = record
			end
		end
		if not relief_enabled or not relief_terrain_available then return end
		-- Relief is consumed only by the decoration scaling pass. Avoid terrain-height calls for
		-- buildings, markers, units, attached children, and other objects that pass never moves.
		if optimize_traversal
			and (skip_object or important_object) then return end
		if type(obj.GetParent) == "function" then
			local ok_p, parent = pcall(obj.GetParent, obj)
			if ok_p and parent then return end -- attached children follow their parent
		end
		local pos = ObjectPosition(obj)
		if not pos then return end
		eligible = eligible + 1
		if not ObjectHasExplicitZ(obj, pos) then
			terrain_glued = terrain_glued + 1
			return
		end
		local pz
		pcall(function() pz = pos:z() end)
		if type(pz) ~= "number" then return end
		local ok_h, h = pcall(terrain_api.GetHeight, relief_terrain_map, pos)
		if not ok_h or type(h) ~= "number" then
			height_failures = height_failures + 1
			return
		end
		local dz = pz - h
		relief[obj] = dz
		max_abs_relief = math.max(max_abs_relief, math.abs(dz))
		annotated = annotated + 1
	end)
	cave_capture.capture_ok = capture_traversal_ok == true
	if compat then compat("decor capture traversal end", {
		objects = #objects, ok = capture_traversal_ok,
		error = capture_traversal_ok and "" or tostring(capture_traversal_err),
	}, map) end
	cave_capture.capture_error = capture_traversal_ok ~= true
		and tostring(capture_traversal_err) or nil
	if validation then
		if not capture_traversal_ok then validation.Failure(map, "source traversal", capture_traversal_err) end
		validation.Run("FinishCapture", map)
	end
	-- Native generation places a few objects (prefab markers) just BEYOND the source rect, so the
	-- src_box traversal above never sees them and they keep no source stamp. The surface survives
	-- that because TransferGeneratedObjects stamps through an unbounded MapGet before transfer -- it
	-- stamps those objects without moving them. The underground is stretched in place and has no
	-- transfer pass, so its out-of-box objects stayed unstamped and the parity bijection lost them
	-- (b2-10 (584773,619417) and b2-07 (591080,615669), one unstamped/one unclaimed each). Give the
	-- underground the surface's guarantee with a stamp-only sweep over the DESTINATION rect: it fills
	-- missing SuperBigMapNativeSource* only -- no relief, no cave capture, no eligibility, and no
	-- move, so the two scaling passes below keep their src_box scope and the proven floors are
	-- untouched. Anchoring the box at (0,0) keeps the negative-coordinate CameraObj out.
	local out_of_box_stamped = 0
	local out_of_box_despawned = 0
	if cfg_bool("STRETCH_STAMP_OUT_OF_BOX_SOURCES", true) then
		local full_tw = map.SuperBigMapDesiredWidthTiles
		local full_th = map.SuperBigMapDesiredHeightTiles
		if type(full_tw) ~= "number" or full_tw <= 0 then
			local mapdata = map.mapdata
			full_tw = (type(mapdata) == "table" and type(mapdata.Width) == "number") and mapdata.Width or nil
			full_th = (type(mapdata) == "table" and type(mapdata.Height) == "number") and mapdata.Height or full_tw
		end
		if type(full_tw) == "number" and type(full_th) == "number"
			and (full_tw > sw_tiles or full_th > sh_tiles) then
			-- Stamping is right only for the out-of-box objects vanilla itself has. Vanilla's own map
			-- box drops a prefab's spill past the source edge; the expanded run generates its native
			-- source inside the already enlarged map, so that spill survives as content with no
			-- vanilla counterpart, left unmoved by the src_box move passes (sweep-04, see
			-- config.StretchDespawnOutOfBoxContent). Every out-of-box VANILLA row measured across nine
			-- twin pairs on both maps is a PrefabMarker, so keep markers plus the destination's own
			-- enumerated infrastructure and despawn the rest. Collect first: destroying inside
			-- MapForEach would mutate the container being traversed.
			local despawn_out_of_box_content = cfg_bool("STRETCH_DESPAWN_OUT_OF_BOX_CONTENT", true)
			local keep_out_of_box_class = {
				PrefabMarker = true,
				MapSector = true,
				SectorUnexplored = true,
				SectorScanned = true,
				GridObjectList = true,
				CameraObj = true,
				RandomMapGeneratorHolder = true,
			}
			local src_w_wu, src_h_wu = sw_tiles * hts, sh_tiles * hts
			local out_of_box_content = {}
			pcall(map.MapForEach, map, box_fn(0, 0, full_tw * hts, full_th * hts), "CObject",
				function(obj)
				if not obj then return end
				if type(obj.SuperBigMapNativeSourceX) == "number" then return end
				local source_pos = ObjectPosition(obj)
				if not source_pos then return end
				local source_x, source_y = PointXY(source_pos)
				if type(source_x) ~= "number" or type(source_y) ~= "number" then return end
				if despawn_out_of_box_content
					and (source_x >= src_w_wu or source_y >= src_h_wu)
					and not keep_out_of_box_class[tostring(obj.class or "?")]
					and not IsKindOfSafe(obj, "PrefabMarker")
					and not IsKindOfSafe(obj, "MapSector")
					and not IsKindOfSafe(obj, "GridObjectList") then
					out_of_box_content[#out_of_box_content + 1] = obj
					return
				end
				obj.SuperBigMapNativeSourceX = source_x
				obj.SuperBigMapNativeSourceY = source_y
				if type(obj.SuperBigMapNativeSourceZ) ~= "number" and type(source_pos.z) == "function" then
					local ok_z, source_z = pcall(source_pos.z, source_pos)
					if ok_z and type(source_z) == "number" then
						obj.SuperBigMapNativeSourceZ = source_z
					end
				end
				if type(obj.SuperBigMapNativeSourceScale) ~= "number"
					and type(obj.GetScale) == "function" then
					local source_scale = SafeCall(obj.GetScale, obj)
					if type(source_scale) == "number" then
						obj.SuperBigMapNativeSourceScale = source_scale
					end
				end
				if type(obj.SuperBigMapNativeSourceAngle) ~= "number"
					and type(obj.GetAngle) == "function" then
					local source_angle = SafeCall(obj.GetAngle, obj)
					if type(source_angle) == "number" then
						obj.SuperBigMapNativeSourceAngle = source_angle
					end
				end
				obj.SuperBigMapNativeSourceClass = obj.SuperBigMapNativeSourceClass
					or tostring(obj.class or "?")
				out_of_box_stamped = out_of_box_stamped + 1
			end)
			local done_object = Global("DoneObject")
			if #out_of_box_content > 0 and type(done_object) == "function" then
				local is_valid = Global("IsValid")
				for index = 1, #out_of_box_content do
					local obj = out_of_box_content[index]
					local alive = type(is_valid) ~= "function" or SafeCall(is_valid, obj) == true
					if alive and pcall(done_object, obj) then
						out_of_box_despawned = out_of_box_despawned + 1
					end
				end
			end
		end
	end
	decor_relief_by_map[map] = relief
	decor_position_audit_by_map[map] = audit_records
	decor_relief_stats_by_map[map] = {
		scanned = #objects,
		audit_candidates = audit_on and #audit_list or 0,
		eligible = eligible,
		explicit_z = annotated,
		terrain_glued = terrain_glued,
		height_failures = height_failures,
		max_abs_relief = max_abs_relief,
		out_of_box_stamped = out_of_box_stamped,
		out_of_box_despawned = out_of_box_despawned,
		terrain_source_is_destination = relief_terrain_map == map,
	}
	cave_in_transform_capture_by_map[map] = cave_capture
	if optimize_traversal then
		decor_objects_by_map[map] = objects
		if cache_eligible_objects then decor_eligible_objects_by_map[map] = eligible_objects end
	end
	if audit_on then
		UndergroundDecorationAudit("CAPTURE_SUMMARY", {
			candidates = #audit_list,
			scanned = #objects,
			scale_source_width_tiles = sw_tiles,
			scale_source_height_tiles = sh_tiles,
		}, map)
		for _, record in ipairs(audit_list) do
			local data = DecorationAuditFields("source_", record.source, {
				index = record.index,
				object = record.object,
				class = record.class,
				entity = record.entity,
				attached = record.attached,
				parent = record.parent,
			})
			UndergroundDecorationAudit("PRE", data, map)
		end
	end
	LoadingStep("decoration relief capture complete", decor_relief_stats_by_map[map], map)
	local grounding_stats = map.SuperBigMapRockGroundingStats
	if grounding_stats and grounding_stats.failures > 0 then
		OptimizationFailure("native rock contact capture", grounding_stats.first_error, map)
	end
	return annotated
end

local function ClearDecorRelief(map)
	if map then
		if SuperBigMap.RockGrounding then SuperBigMap.RockGrounding.Clear(map) end
		decor_relief_by_map[map] = nil
		decor_objects_by_map[map] = nil
		decor_eligible_objects_by_map[map] = nil
		decor_relief_stats_by_map[map] = nil
		decor_position_audit_by_map[map] = nil
		cave_in_transform_capture_by_map[map] = nil
	end
end

local function CaveInExpandedHeight(map, source)
	local z, mul, div, add = source.visual_z, map.SuperBigMapZScaleMul,
		map.SuperBigMapZScaleDiv, map.SuperBigMapZScaleAdd
	if type(z) ~= "number" or type(mul) ~= "number" or type(div) ~= "number"
		or div <= 0 or type(add) ~= "number" then return nil end
	if z ~= z or mul ~= mul or div ~= div or add ~= add
		or math.abs(z) == math.huge or math.abs(mul) == math.huge
		or math.abs(div) == math.huge or math.abs(add) == math.huge then return nil end
	return math.floor(z * (mul + 0.0) / div + add + 0.5)
end

local function CaveInTerrainGluedPoint(x, y, raw_z, explicit_z)
	local point_fn = Global("point")
	if type(point_fn) ~= "function" then return nil end
	if explicit_z == true and type(raw_z) == "number" then
		return point_fn(x, y, raw_z)
	end
	local pos = point_fn(x, y)
	if type(pos.SetInvalidZ) == "function" then
		local ok, invalid_pos = pcall(pos.SetInvalidZ, pos)
		if ok and invalid_pos then pos = invalid_pos end
	end
	return pos
end

local cave_in_clip_plane
local cave_in_clip_owners = setmetatable({}, { __mode = "k" })
local cave_in_clip_threads = setmetatable({}, { __mode = "k" })
local function CaveInGroundClipPlane()
	if cave_in_clip_plane ~= nil then return cave_in_clip_plane or nil end
	local mesh_data = Global("GetStateLODMeshData")
	local mesh_properties = Global("GetRenderMeshProperties")
	local state_idx = Global("GetStateIdx")
	local lod_count = Global("GetStateLODCount")
	local resources = Global("ResourceManager")
	local encode, point_fn, unit = Global("EncodePlane"), Global("point"), Global("guim")
	if type(mesh_data) ~= "function" or type(mesh_properties) ~= "function"
		or type(state_idx) ~= "function" or type(lod_count) ~= "function"
		or not resources or type(encode) ~= "function" or type(point_fn) ~= "function"
		or type(unit) ~= "number" then return nil end
	local entity = "CaveIn_Buildings"
	local idle = state_idx("idle")
	if lod_count(entity, idle) ~= 1 then return nil end
	local parts = mesh_data(entity, idle, 0)
	if type(parts) ~= "table" or #parts ~= 2
		or parts[1].mesh ~= "Meshes/CaveIn_Buildings_mesh.sub_0.hgrm"
		or parts[2].mesh ~= "Meshes/CaveIn_Buildings_mesh.sub_1.hgrm" then return nil end
	local stray = mesh_properties(resources.GetResourceID(parts[1].mesh))
	local ground = mesh_properties(resources.GetResourceID(parts[2].mesh))
	-- 1.1.0.403908 ships an unskinned 144-vertex fragment at Z493..499m.
	-- Unlike the main skinned rubble it never descends with the falling/idle rig.
	-- Match that defect, not merely a mesh index; leave changed/fixed assets alone.
	if not stray or not ground or stray.MaxBonesPerVertex ~= 0
		or stray.NumVertices ~= 144 or stray.NumIndices ~= 516
		or not stray.Box or stray.Box:min():z() < 490 or stray.Box:max():z() > 500
		or (ground.MaxBonesPerVertex or 0) < 1 then return nil end
	local falling = mesh_data(entity, state_idx("falling"), 0)
	if type(falling) ~= "table" or #falling ~= 2 then return nil end
	for i = 1, 2 do
		if falling[i].mesh ~= parts[i].mesh or falling[i].material ~= parts[i].material then return nil end
	end
	-- Keep the ORIGINAL two-part descriptor and skinning offsets. Removing the
	-- unskinned slot caused intermittent giant triangles in the skinned slot.
	-- Local clipping removes only the proven airborne fragment in the settled pose.
	cave_in_clip_plane = encode(point_fn(0, 0, -4096), point_fn(0, 0, 490 * unit), true)
	return cave_in_clip_plane
end

local InitializeCaveInRendering
local function CaveInStillFalling(obj)
	local state_idx = Global("GetStateIdx")
	if obj:GetState() ~= state_idx("falling") then return false end
	-- Phase uses the unmodified asset duration (unlike object:GetAnimDuration).
	-- Native non-looping animations stop on duration-1, not on duration.
	local duration = Global("GetAnimDuration")(obj:GetEntity(), obj:GetState())
	return duration > 0 and obj:GetAnimPhase(1) < duration - 1
end

InitializeCaveInRendering = function(obj)
	if not obj or obj.class ~= "CaveInRubble" or obj:GetEntity() ~= "CaveIn_Buildings" then return false end
	local map = obj:GetMap()
	if not map or not map.mapdata or Engine.MapDataEnvironment(map.mapdata) ~= "Underground" then return false end
	local mul, div = tonumber(obj.SuperBigMapCaveInShapeScaleXMul), tonumber(obj.SuperBigMapCaveInShapeScaleXDiv)
	if map.SuperBigMapUndergroundPrepared ~= true and not (mul and div and div > 0 and mul > div) then return false end
	local set_lods, native_lods = Global("SetRenderingMeshLods"), Global("GetStateMeshLodsData")
	if type(set_lods) ~= "function" or type(native_lods) ~= "function"
		or type(Global("GetAnimDuration")) ~= "function"
		or type(obj.GetClipPlane) ~= "function" or type(obj.SetClipPlane) ~= "function" then return false end
	local plane = CaveInGroundClipPlane()
	if not plane then return false end
	local previous = obj:GetClipPlane()
	-- Do not replace a clip installed by another mod/system.
	if previous ~= 0 and previous ~= plane and previous ~= cave_in_clip_owners[obj] then return false end
	local lods = native_lods(obj:GetEntity(), obj:GetState())
	if not lods then return false end
	-- Per-object rendering only: retain the original entity, animation, collision,
	-- footprint, clearing work and transforms. No shared asset/resource is edited.
	set_lods(obj, lods)
	if CaveInStillFalling(obj) then
		if previous == plane then obj:SetClipPlane(0) end
		cave_in_clip_owners[obj] = nil
		if not cave_in_clip_threads[obj] and type(obj.CreateGameTimeThread) == "function" then
			cave_in_clip_threads[obj] = obj:CreateGameTimeThread(function()
				local valid, sleep = Global("IsValid"), Global("Sleep")
				while valid(obj) and CaveInStillFalling(obj) do
					-- Respect pause and animation speed; never alter the damage thread.
					sleep(math.max(1, math.min(500, obj:TimeToAnimEnd())))
				end
				cave_in_clip_threads[obj] = nil
				if valid(obj) then InitializeCaveInRendering(obj) end
			end)
		end
		return true
	end
	obj:SetClipPlane(plane)
	cave_in_clip_owners[obj] = plane
	local validation=SuperBigMap.DecorationValidation
	if previous~=plane and validation then validation.Schedule(map,"cave-in settled") end
	return true
end

local function InitializeUndergroundRubbleRendering(map)
	if not map or map ~= Global("CurrentMap") or not map.mapdata
		or Engine.MapDataEnvironment(map.mapdata) ~= "Underground"
		or map.SuperBigMapUndergroundPrepared ~= true then return 0 end
	local count = 0
	map:MapForEach("map", "CaveInRubble", function(obj)
		if InitializeCaveInRendering(obj) then count = count + 1 end
	end)
	return count
end

-- CaveInRubble and TunnelBlockerRubble are Buildings and are intentionally excluded from the
-- cosmetic-decoration loop. Transform them explicitly while their vanilla source coordinates are
-- still captured, updating GridObject registration around each move so every expanded visual wall
-- and gameplay footprint continues to describe the same obstruction.
-- Census of the original decorations the stretch places, per source entity (map field
-- SuperBigMapStretchDecorCensus, created by ScaleDecorationsToFull): every one of them must still be on
-- the expanded map afterwards (checked by the live regression suite). Plain counts; the entity is read
-- before any per-axis variant replaces it. Objects without an entity are not visible decorations.
local function DecorCensusEntity(obj)
	if not obj or type(obj.GetEntity) ~= "function" then return nil end
	local ok, entity = pcall(obj.GetEntity, obj)
	if ok and type(entity) == "string" and entity ~= "" then return entity end
end

local function DecorCensusAdd(census, entity, placed)
	if not census or not entity then return end
	local key = placed and "placed" or "inputs"
	census[key][entity] = (census[key][entity] or 0) + 1
	census[key .. "_total"] = (census[key .. "_total"] or 0) + 1
end

local function ScaleCapturedCaveInsToFull(map, scale_x, scale_y, full_tw, full_th, sw_tiles, sh_tiles)
	local capture = cave_in_transform_capture_by_map[map]
	local stats = {
		captured = type(capture) == "table" and type(capture.list) == "table"
			and #capture.list or 0,
		transformed = 0,
		missing_objects = 0,
		transform_failures = 0,
		grid_remove_failures = 0,
		grid_apply_failures = 0,
		cave_in_rubble = 0,
		tunnel_blocker_rubble = 0,
		source_shape_hexes = 0,
		expanded_shape_hexes = 0,
		scale_x = scale_x,
		scale_y = scale_y,
	}
	if type(capture) ~= "table" or type(capture.list) ~= "table" then
		stats.error = "no underground rubble-wall source capture"
		return false, stats
	end
	if capture.capture_ok ~= true then
		stats.error = "underground rubble-wall source traversal failed: "
			.. tostring(capture.capture_error)
		stats.transform_failures = #capture.list
		return false, stats
	end
	if #capture.list == 0 then
		return true, stats
	end
	if not PatchCaveInShapePoints() then
		stats.error = "underground rubble-wall GetShapePoints patch unavailable"
		stats.transform_failures = #capture.list
		return false, stats
	end

	local is_valid = Global("IsValid")
	local MAX_SCALE = Engine.MaxObjectScale()
	for _, record in ipairs(capture.list) do
		if record.class == "CaveInRubble" then
			stats.cave_in_rubble = stats.cave_in_rubble + 1
		elseif record.class == "TunnelBlockerRubble" then
			stats.tunnel_blocker_rubble = stats.tunnel_blocker_rubble + 1
		end
		local obj = record.object_ref
		local live = obj ~= nil
			and (type(is_valid) ~= "function" or SafeCall(is_valid, obj) == true)
		local census = map.SuperBigMapStretchDecorCensus
		if not live then
			stats.missing_objects = stats.missing_objects + 1
		else
			local census_entity = DecorCensusEntity(obj)
			DecorCensusAdd(census, census_entity, false)
			local source = record.source or {}
			local source_x, source_y = tonumber(source.x), tonumber(source.y)
			local old_scale = tonumber(record.source_scale)
			local had_grids = obj.grids_applied == true
			local transform_ok, transform_err = pcall(function()
				if type(source_x) ~= "number" or type(source_y) ~= "number" then
					error("source position unavailable")
				end
				if had_grids then
					if type(obj.RemoveFromGrids) ~= "function" then
						stats.grid_remove_failures = stats.grid_remove_failures + 1
						error("RemoveFromGrids unavailable")
					end
					obj:RemoveFromGrids()
					if obj.grids_applied == true then
						stats.grid_remove_failures = stats.grid_remove_failures + 1
						error("old underground rubble-wall footprint remained registered")
					end
				end

				-- Integer numerator/denominator fields survive save/load exactly and let the transparent
				-- class wrapper rebuild the expanded outline without serializing a point-array cache.
				obj.SuperBigMapCaveInShapeScaleXMul = full_tw
				obj.SuperBigMapCaveInShapeScaleXDiv = sw_tiles
				obj.SuperBigMapCaveInShapeScaleYMul = full_th
				obj.SuperBigMapCaveInShapeScaleYDiv = sh_tiles
				cave_in_scaled_shape_cache[obj] = nil

				local target_x = math.floor(source_x * scale_x + 0.5)
				local target_y = math.floor(source_y * scale_y + 0.5)
				local target_z
				if record.class == "CaveInRubble" then
					target_z = CaveInExpandedHeight(map, source)
					if target_z == nil then
						error("native cave-in height transform unavailable")
						-- Debug builds may suppress error(); still abort the protected
						-- transaction so its grid/pose rollback cannot be skipped.
						local unavailable;unavailable()
					end
				end
				local target = CaveInTerrainGluedPoint(target_x, target_y, target_z, target_z ~= nil)
				if not target or type(obj.SetPos) ~= "function" then error("SetPos unavailable") end
				obj:SetPos(target)
				if type(old_scale) == "number" and old_scale > 0 then
					if type(obj.SetScale) ~= "function" then error("SetScale unavailable") end
					local target_scale = math.max(1,
						math.min(MAX_SCALE, math.floor(old_scale * scale_x + 0.5)))
					obj:SetScale(target_scale)
				end
				InitializeCaveInRendering(obj)
				record.expanded_shape_hexes = CaveInShapePointCount(obj)
				if type(record.expanded_shape_hexes) ~= "number"
					or record.expanded_shape_hexes <= 0 then error("expanded shape unavailable") end

				if had_grids then
					if type(obj.ApplyToGrids) ~= "function" then
						stats.grid_apply_failures = stats.grid_apply_failures + 1
						error("ApplyToGrids unavailable")
					end
					obj:ApplyToGrids()
					if obj.grids_applied ~= true then
						stats.grid_apply_failures = stats.grid_apply_failures + 1
						error("expanded underground rubble-wall footprint was not registered")
					end
				end
			end)

			if not transform_ok then
				stats.transform_failures = stats.transform_failures + 1
				-- Restore the original object/grid state before aborting the map transaction. This keeps
				-- a protected failure from leaving a ghost blocker registered at either coordinate.
				pcall(function()
					if obj.grids_applied == true and type(obj.RemoveFromGrids) == "function" then
						obj:RemoveFromGrids()
					end
					obj.SuperBigMapCaveInShapeScaleXMul = nil
					obj.SuperBigMapCaveInShapeScaleXDiv = nil
					obj.SuperBigMapCaveInShapeScaleYMul = nil
					obj.SuperBigMapCaveInShapeScaleYDiv = nil
					cave_in_scaled_shape_cache[obj] = nil
					if type(old_scale) == "number" and type(obj.SetScale) == "function" then
						obj:SetScale(old_scale)
					end
					local original_pos = CaveInTerrainGluedPoint(
						source_x, source_y, source.raw_z, source.explicit_z)
					if original_pos and type(obj.SetPos) == "function" then obj:SetPos(original_pos) end
					if had_grids and type(obj.ApplyToGrids) == "function" then obj:ApplyToGrids() end
				end)
				stats.first_error = stats.first_error or (tostring(record.class)
					.. " " .. tostring(record.object) .. ": " .. tostring(transform_err))
			else
				DecorCensusAdd(census, census_entity, true)
				stats.transformed = stats.transformed + 1
				stats.source_shape_hexes = stats.source_shape_hexes
					+ (tonumber(record.source_shape_hexes) or 0)
				stats.expanded_shape_hexes = stats.expanded_shape_hexes
					+ (tonumber(record.expanded_shape_hexes) or 0)
			end
		end
	end
	local ok = stats.missing_objects == 0 and stats.transform_failures == 0
	return ok, stats
end

-- STRETCH step 2 (decorations): the generator placed all its scatter/decor in the SOURCE corner
-- (anchored at world origin); once the terrain is stretched to full size those decorations are
-- clustered in one corner on the wrong ground. Move each decoration to its matching spot on the
-- stretched terrain (position * full/source), snap it onto the new surface (SetTerrainZ), and grow
-- the object itself by the SAME factor so it matches the enlarged terrain features.
--
-- Only cosmetic decor is touched: `not ShouldSkipObject` (skips City/sectors/buildings/units/
-- rockets/mystery/underground) AND `not IsImportantSectorObject` (skips resource-deposit markers).
-- Anomalies/effect markers are already skipped by ShouldSkipObject. The colony/landing objects stay
-- put (ShouldSkipObject); only the scatter moves. Deposits/anomalies are a separate later pass.
-- Returns the number of decorations moved. When pass_edits_already_suspended is true, the
-- caller owns the balanced ResumePassEdits after this pass and any adjacent mass edits.
local function ScaleDecorationsToFull(map, pass_edits_already_suspended)
	local terrain_api_g = Global("terrain") -- for relief-aware Z placement
	if not map then return 0 end
	local const_tbl = Global("const")
	local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
	local box_fn = Global("box")
	local point_fn = Global("point")
	if type(box_fn) ~= "function" or type(point_fn) ~= "function" then
		return 0
	end
	local sw_tiles = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local sh_tiles = map.SuperBigMapSourceHeightTiles or map.SuperBigMapGeneratorHeightTiles
	local full_tw = map.SuperBigMapDesiredWidthTiles
	local full_th = map.SuperBigMapDesiredHeightTiles
	if type(full_tw) ~= "number" or full_tw <= 0 then
		local mapdata = map.mapdata
		full_tw = (type(mapdata) == "table" and type(mapdata.Width) == "number") and mapdata.Width or nil
		full_th = (type(mapdata) == "table" and type(mapdata.Height) == "number") and mapdata.Height or full_tw
	end
	if type(sw_tiles) ~= "number" or type(sh_tiles) ~= "number" or sw_tiles <= 0 or sh_tiles <= 0
		or type(full_tw) ~= "number" or type(full_th) ~= "number" or (full_tw <= sw_tiles and full_th <= sh_tiles) then
		return 0
	end
	-- Terrain was stretched UP by full/source; decorations move the same way AND grow by that factor
	-- (force FLOAT division -- this Lua does integer division on int/int).
	local scale_x = (full_tw + 0.0) / sw_tiles
	local scale_y = (full_th + 0.0) / sh_tiles
	local src_box = box_fn(0, 0, sw_tiles * hts, sh_tiles * hts)
	-- Collect into a Lua list first (inline MapForEach -- avoids a forward reference to the
	-- CollectObjectsInBox helper declared later in this file), so we mutate objects OUTSIDE the
	-- C callback (moving/scaling inside MapForEach is unsafe).
	local optimized_traversal = cfg_bool("OPTIMIZE_STRETCH_DECOR_TRAVERSAL", true)
	local objs = optimized_traversal and decor_eligible_objects_by_map[map] or nil
	local preclassified = type(objs) == "table"
	if not preclassified and optimized_traversal then objs = decor_objects_by_map[map] end
	local reused_collection = type(objs) == "table"
	if not reused_collection then
		objs = {}
	end
	if not reused_collection and type(map.MapForEach) == "function" then
		pcall(map.MapForEach, map, src_box, "CObject", function(o) objs[#objs + 1] = o end)
	end

	local MAX_SCALE = Engine.MaxObjectScale() -- engine object-scale ceiling (percent)
	local full_wu = full_tw * hts
	local full_hu = full_th * hts
	local moved = 0
	local relief_placed = 0
	local terrain_snapped = 0
	local unresolved_z = 0
	local setpos_failures = 0
	local topup_clones = 0
	-- DECOR TOP-UP (config STRETCH_DECOR_TOPUP, OFF by default): the stretch spreads the ORIGINAL
	-- decoration count over area_factor (~1.78x) more area, thinning density. Give each moved
	-- decoration an (area_factor - 1) chance to spawn ONE jittered clone nearby (within ~0.75
	-- sector), restoring per-area density while keeping the generator's local clustering character.
	-- RULE seed-parity: the clone is a MOD-ADDED placement, so its randomness must come from a
	-- private stream derived from the map's own generator seed -- never from the engine's shared
	-- AsyncRand sequence, which is reseeded per session (so the same seed placed different decor
	-- every run) and which would also consume draws at points vanilla never draws at. Lehmer
	-- stream with the constants sbm_deposits uses, tagged so this phase cannot share a sequence
	-- with another phase. No seed means no stream and the top-up stays off rather than falling
	-- back to the engine RNG.
	local topup_seed = tonumber(map.SuperBigMapPlacementSeed)
	if not topup_seed then
		local generator = type(map.RandomMapGenObject) == "table" and map.RandomMapGenObject or nil
		if not generator then
			local get_generator = Global("GetRandomMapGenerator")
			if type(get_generator) == "function" then generator = SafeCall(get_generator, map) end
		end
		topup_seed = tonumber(type(generator) == "table" and generator.Seed or nil)
	end
	local topup_state
	if topup_seed then
		local seed_tag = "SuperBigMapStretchDecorTopUp"
		topup_state = math.abs(math.floor(topup_seed)) % 2147483647
		for tag_index = 1, #seed_tag do
			topup_state = (topup_state * 31 + string.byte(seed_tag, tag_index)) % 2147483647
		end
		if topup_state == 0 then topup_state = 1 end
	end
	local function rand_fn(limit)
		limit = math.floor(tonumber(limit) or 0)
		if limit <= 0 or topup_state == nil then return 0 end
		topup_state = (topup_state * 48271) % 2147483647
		return topup_state % limit
	end
	local topup_on = cfg_bool("STRETCH_DECOR_TOPUP", true) and topup_state ~= nil
		and type(CloneObjectAtOffset) == "function"
	local area_factor_permille = math.floor(scale_x * scale_y * 1000 + 0.5) -- e.g. 1778
	local topup_permille = math.max(0, area_factor_permille - 1000)         -- e.g. 778
	local TOPUP_JITTER = 30000 -- wu (~3/4 sector)
	-- BATCH passability edits around the mass move: without this every SetPos/SetScale runs its
			-- own local passability update; the engine's own mass-spawn code uses this
	-- exact Suspend/Resume idiom to batch the rebuild into ONE pass at Resume. The per-object
	-- bodies are pcall'd, so the loop cannot throw past the Resume below.
	local pass_batch = type(map.SuspendPassEdits) == "function" and type(map.ResumePassEdits) == "function"
	local owns_pass_batch = pass_batch and pass_edits_already_suspended ~= true
	if owns_pass_batch then pcall(map.SuspendPassEdits, map, "SuperBigMapStretchDecor") end
	-- Census of the originals placed here and by the dedicated rubble-wall transform below.
	local census = {inputs = {}, placed = {}, inputs_total = 0, placed_total = 0}
	map.SuperBigMapStretchDecorCensus = census
	local cave_ok, cave_stats = ScaleCapturedCaveInsToFull(
		map, scale_x, scale_y, full_tw, full_th, sw_tiles, sh_tiles)
	if cave_ok ~= true then
		if owns_pass_batch then pcall(map.ResumePassEdits, map, "SuperBigMapStretchDecor") end
		error("dedicated underground rubble-wall transform failed (captured="
			.. tostring(cave_stats and cave_stats.captured or "?")
			.. ", failures=" .. tostring(cave_stats and cave_stats.transform_failures or "?") .. ")")
	end
	local is_valid = Global("IsValid")
	local audit_on = UndergroundDecorationAuditEnabled(map)
	local audit_records = decor_position_audit_by_map[map]
	local relief = decor_relief_by_map[map]
	local terrain_get_height = type(terrain_api_g) == "table" and terrain_api_g.GetHeight or nil
	local z_scale = (type(map.SuperBigMapZScaleMul) == "number"
		and type(map.SuperBigMapZScaleDiv) == "number"
		and map.SuperBigMapZScaleDiv > 0)
		and ((map.SuperBigMapZScaleMul + 0.0) / map.SuperBigMapZScaleDiv) or scale_x
	local axis_scale = SuperBigMap.AxisScale
	map.SuperBigMapRetainNativeDecorationPositions = axis_scale and axis_scale.IndependentDecorationsEnabled() or false
	local stretch = axis_scale and axis_scale.MapStretch(map, scale_x, scale_y)
	map.SuperBigMapDecorationAxisStretch = stretch
	if stretch then z_scale = stretch.z end
	local audit_post_count = 0
	for _, obj in ipairs(objs) do
		if not obj then
			-- nil entry, ignore
		elseif type(is_valid) == "function" and SafeCall(is_valid, obj) ~= true then
			-- The cached pre-stretch traversal includes enrichment markers that staging has since
			-- destroyed. Do not cross into any C object method through their stale Lua wrappers.
		elseif not preclassified and ShouldSkipObject(obj) then
		elseif not preclassified and IsImportantSectorObject(obj) then
		else
			local census_entity = ObjectScalesWithTerrain(obj) and DecorCensusEntity(obj) or nil
			DecorCensusAdd(census, census_entity, false)
			pcall(function()
				-- Passage bootstrap can create a committed final-domain passage before this pass.
				-- Its attached indicator decal already follows that final parent, so transforming
				-- the child independently would apply a second 4/3 move.
				if type(obj.GetParent) == "function" then
					local ok_parent, parent = pcall(obj.GetParent, obj)
					if ok_parent and type(parent) == "table"
						and parent.SuperBigMapCommittedPassageLocked == true then
						return
					end
				end
				local pos = ObjectPosition(obj)
				if not pos then return end
				local audit_record = audit_on and audit_records and audit_records[obj]
				local before_snapshot = audit_on and DecorationPositionSnapshot(map, obj, pos) or nil
				local ox, oy = PointXY(pos)
				if type(ox) ~= "number" or type(oy) ~= "number" then return end
				local source_x = type(obj.SuperBigMapNativeSourceX) == "number"
					and obj.SuperBigMapNativeSourceX or ox
				local source_y = type(obj.SuperBigMapNativeSourceY) == "number"
					and obj.SuperBigMapNativeSourceY or oy
				local nx = math.floor(source_x * scale_x + 0.5)
				local ny = math.floor(source_y * scale_y + 0.5)
				local np = point_fn(nx, ny)
				local z_ok = false
				local z_mode = "snap"
				-- Relief-aware Z: reproduce the object's pre-stretch relationship to the ground
				-- (dz annotated before the terrain stretch), scaled by the same factor, on top of
				-- the ACTUAL stretched terrain height at the destination.
				local dz = relief and relief[obj]
				if type(dz) == "number" and type(terrain_get_height) == "function" then
					local ok_h, h = pcall(terrain_get_height, map, np)
					if ok_h and type(h) == "number" then
						-- dz scales by the Z factor (which the shift+adaptive height transform
						-- may have set below the XY factor; the shift offset cancels in a
						-- difference). Fallback: the XY factor when no stamp (heights unscaled).
						np = point_fn(nx, ny, h + math.floor(dz * z_scale + 0.5))
						z_ok = true
						z_mode = "relief"
						relief_placed = relief_placed + 1
					end
				end
				if not z_ok and type(np.SetTerrainZ) == "function" then
					local ok_z, pz = pcall(np.SetTerrainZ, np, map)
					if ok_z and pz then
						np = pz
						z_ok = true
						terrain_snapped = terrain_snapped + 1
					end
				end
				if not z_ok then unresolved_z = unresolved_z + 1 end
				if type(obj.SetPos) == "function" then
					local ok_set = pcall(obj.SetPos, obj, np)
					if not ok_set then setpos_failures = setpos_failures + 1 end
					moved = moved + 1
					if ok_set then DecorCensusAdd(census, census_entity, true) end
				end
				if audit_on then
					audit_post_count = audit_post_count + 1
					local actual_pos = ObjectPosition(obj)
					local actual = actual_pos and DecorationPositionSnapshot(map, obj, actual_pos) or {}
					local source = audit_record and audit_record.source or {}
					-- The authoritative expected coordinate always derives from the PRE-stretch
					-- snapshot, never from the object's current coordinate. If an attached child
					-- followed its parent before its own loop iteration, attempted_x/y will expose
					-- the second transform while expected_x/y retain the one-transform truth.
					local expected_x = type(source.x) == "number"
						and math.floor(source.x * scale_x + 0.5) or nx
					local expected_y = type(source.y) == "number"
						and math.floor(source.y * scale_y + 0.5) or ny
					local expected = DecorationPositionSnapshot(
						map, nil, point_fn(expected_x, expected_y))
					local expected_z = expected.ground_z
					local source_dz = type(source.effective_z) == "number"
						and type(source.ground_z) == "number"
						and source.explicit_z == true
						and (source.effective_z - source.ground_z) or nil
					if type(source_dz) == "number" and type(expected.ground_z) == "number" then
						expected_z = expected.ground_z + math.floor(source_dz * z_scale + 0.5)
					end
					expected.effective_z = expected_z
					local attached = "uncaptured"
					if audit_record then attached = audit_record.attached end
					local data = {
						index = audit_record and audit_record.index or "uncaptured",
						object = audit_record and audit_record.object or tostring(obj),
						class = audit_record and audit_record.class or tostring(obj.class or "?"),
						entity = audit_record and audit_record.entity or tostring(obj.entity or "?"),
						attached = attached,
						parent = audit_record and audit_record.parent or "uncaptured",
						transform_input_x = ox,
						transform_input_y = oy,
						attempted_x = nx,
						attempted_y = ny,
						expected_x = expected_x,
						expected_y = expected_y,
						expected_z = expected_z or "nil",
						x_error = type(actual.x) == "number" and actual.x - expected_x or "nil",
						y_error = type(actual.y) == "number" and actual.y - expected_y or "nil",
						z_error = type(actual.effective_z) == "number" and type(expected_z) == "number"
							and actual.effective_z - expected_z or "nil",
						z_mode = z_mode,
					}
					DecorationAuditFields("source_", source, data)
					DecorationAuditFields("before_move_", before_snapshot, data)
					DecorationAuditFields("expected_terrain_", expected, data)
					DecorationAuditFields("actual_", actual, data)
					UndergroundDecorationAudit("POST", data, map)
				end
				-- Grow the object to match the enlarged terrain features -- but only if it is
				-- decoration. A functional object's size is gameplay or generation geometry
				-- (scan radius, hex footprint, prefab placement footprint, sound/particle
				-- reach), so it keeps its vanilla scale, exactly as ScaleMarkersToFull already
				-- does for the markers it owns. See ObjectClone.ClassScalesWithTerrain.
				local source_scale, independent
				if type(obj.GetScale) == "function" and type(obj.SetScale) == "function"
					and ObjectScalesWithTerrain(obj) then
					local s = type(obj.SuperBigMapNativeSourceScale) == "number"
						and obj.SuperBigMapNativeSourceScale or SafeCall(obj.GetScale, obj)
					if type(s) == "number" and s > 0 then
						source_scale = s
						if stretch then
							independent = axis_scale.ScaleGenerated(map, obj, s, scale_x, stretch)
						else
							SafeCall(obj.SetScale, obj, math.min(MAX_SCALE, math.max(1, math.floor(s * scale_x + 0.5))))
						end
					end
				end
				-- Recover decorative rock support before the existing authoritative passability rebuild.
				local grounding = not map.SuperBigMapRetainNativeDecorationPositions and SuperBigMap.RockGrounding
				if grounding then
					local ground_ok, lowered, ground_err = pcall(grounding.Apply, map, obj, z_scale, scale_x)
					if not ground_ok or lowered == nil then
						grounding.Failure(map, ground_ok and ground_err or lowered)
					end
				end
				-- Optional legacy clones use their own terrain snap, not the original's correction.
				if topup_on and rand_fn(1000) < topup_permille then
					local jx = rand_fn(2 * TOPUP_JITTER + 1) - TOPUP_JITTER
					local jy = rand_fn(2 * TOPUP_JITTER + 1) - TOPUP_JITTER
					local cx = math.max(0, math.min(full_wu - 1, nx + jx))
					local cy = math.max(0, math.min(full_hu - 1, ny + jy))
					-- obj is already AT np, so the clone offset is just the jitter (clamped).
					local clone = CloneObjectAtOffset(
						map, obj, point_fn(cx - nx, cy - ny), true)
					if clone then
						topup_clones = topup_clones + 1
						if map.SuperBigMapRetainNativeDecorationPositions then clone.SuperBigMapDecorEnginePass = true end
						-- Snap the clone onto the surface at its jittered spot.
						local cp = point_fn(cx, cy)
						if type(cp.SetTerrainZ) == "function" then
							local ok_cz, cpz = pcall(cp.SetTerrainZ, cp, map)
							if ok_cz and cpz then cp = cpz end
						end
						if type(clone.SetPos) == "function" then pcall(clone.SetPos, clone, cp) end
						if stretch and source_scale then
							axis_scale.ScaleTopUpClone(clone, obj, source_scale, stretch, independent)
						end
						if audit_on then
							local clone_pos = ObjectPosition(clone)
							local clone_snapshot = clone_pos
								and DecorationPositionSnapshot(map, clone, clone_pos) or {}
							local clone_data = DecorationAuditFields("actual_", clone_snapshot, {
								source_index = audit_record and audit_record.index or "uncaptured",
								source_object = audit_record and audit_record.object or tostring(obj),
								object = tostring(clone),
								class = tostring(clone.class or "?"),
								entity = tostring(type(clone.GetEntity) == "function"
									and SafeCall(clone.GetEntity, clone) or clone.entity or "?"),
							})
							UndergroundDecorationAudit("POST_TOPUP", clone_data, map)
						end
					end
				end
			end)
		end
	end
	if owns_pass_batch then
		pcall(map.ResumePassEdits, map, "SuperBigMapStretchDecor")
	end
	local capture = decor_relief_stats_by_map[map] or {}
	local grounding_stats = map.SuperBigMapRockGroundingStats
	if grounding_stats then
		LoadingStep("native rock support grounding complete", grounding_stats, map)
		if grounding_stats.failures > 0 then
			OptimizationFailure("native rock support grounding", grounding_stats.first_error, map)
		end
	end
	if audit_on then
		UndergroundDecorationAudit("PLACEMENT_SUMMARY", {
			captured_candidates = capture.audit_candidates or 0,
			post_records = audit_post_count,
			moved = moved,
			topup_clones = topup_clones,
		}, map)
	end
	LoadingStep("decoration stretch placement complete", {
		scanned = capture.scanned or #objs,
		placement_inputs = #objs,
		preclassified = tostring(preclassified),
		reused_collection = tostring(reused_collection),
		moved = moved,
		cave_ins_transformed = cave_stats and cave_stats.transformed or 0,
		rubble_walls_transformed = cave_stats and cave_stats.transformed or 0,
		cave_in_rubble = cave_stats and cave_stats.cave_in_rubble or 0,
		tunnel_blocker_rubble = cave_stats and cave_stats.tunnel_blocker_rubble or 0,
		cave_in_source_shape_hexes = cave_stats and cave_stats.source_shape_hexes or 0,
		cave_in_expanded_shape_hexes = cave_stats and cave_stats.expanded_shape_hexes or 0,
		explicit_z_captured = capture.explicit_z or 0,
		terrain_glued_captured = capture.terrain_glued or 0,
		relief_placed = relief_placed,
		terrain_snapped = terrain_snapped,
		unresolved_z = unresolved_z,
		setpos_failures = setpos_failures,
		topup_clones = topup_clones,
	}, map)
	return moved
end


-- STRETCH step 3 (markers): move the generated DEPOSIT / ANOMALY / EFFECT markers (and any
-- already-spawned deposits/anomalies, e.g. the start sector's revealed ones) to their scaled spot
-- on the stretched terrain -- the same position * (full/source) transform as the decorations.
-- Without this they stay clustered in the source corner. Positions only: marker SIZE is gameplay
-- (scan radius/visuals), so scale is left untouched. Gated on config STRETCH_SCALE_MARKERS.
local function ScaleMarkersToFull(map, _, pass_edits_already_suspended)
	if not map or not cfg_bool("STRETCH_SCALE_MARKERS", true) then return 0 end
	local const_tbl = Global("const")
	local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
	local box_fn = Global("box")
	local point_fn = Global("point")
	local world_to_hex = Global("WorldToHex")
	local hex_to_world = Global("HexToWorld")
	if type(box_fn) ~= "function" or type(point_fn) ~= "function" then return 0 end
	local sw_tiles = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local sh_tiles = map.SuperBigMapSourceHeightTiles or map.SuperBigMapGeneratorHeightTiles
	local full_tw = map.SuperBigMapDesiredWidthTiles
	local full_th = map.SuperBigMapDesiredHeightTiles
	if type(full_tw) ~= "number" or full_tw <= 0 then
		local mapdata = map.mapdata
		full_tw = (type(mapdata) == "table" and type(mapdata.Width) == "number") and mapdata.Width or nil
		full_th = (type(mapdata) == "table" and type(mapdata.Height) == "number") and mapdata.Height or full_tw
	end
	if type(sw_tiles) ~= "number" or type(sh_tiles) ~= "number" or sw_tiles <= 0 or sh_tiles <= 0
		or type(full_tw) ~= "number" or type(full_th) ~= "number" or full_tw <= sw_tiles then
		return 0
	end
	local scale_x = (full_tw + 0.0) / sw_tiles
	local scale_y = (full_th + 0.0) / sh_tiles
	local source_origin_x = tonumber(map.SuperBigMapSourceX) or 0
	local source_origin_y = tonumber(map.SuperBigMapSourceY) or 0
	local mapdata = map.mapdata
	local surface_map = type(mapdata) ~= "table" or Engine.MapDataEnvironment(mapdata) ~= "Underground"
	local hex_size = type(const_tbl) == "table" and tonumber(const_tbl.HexSize) or 1000
	hex_size = type(hex_size) == "number" and hex_size > 0 and hex_size or 1000
	local extractor_safe_margin = 10 * hex_size
	local full_world_w, full_world_h = full_tw * hts, full_th * hts
	local src_box = box_fn(0, 0, sw_tiles * hts, sh_tiles * hts)
	local marker_class_cache = {}
	local function is_marker(obj)
		local class = obj and obj.class
		if type(class) == "string" and marker_class_cache[class] ~= nil then
			return marker_class_cache[class]
		end
		local result = IsImportantSectorObject(obj) -- resource deposit markers (surface/subsurface/terrain)
			or IsKindOfSafe(obj, "Deposit")
			or IsKindOfSafe(obj, "SubsurfaceAnomaly")
			or IsKindOfSafe(obj, "SubsurfaceAnomalyMarker")
			or IsKindOfSafe(obj, "EffectDepositMarker")
			-- Tunnel/entrance MARKERS move with the stretch on BOTH maps (user-confirmed design):
			-- vanilla generates the surface and underground natural entrances at IDENTICAL native
			-- coordinates, so applying the identical x(full/source) transform to both
			-- sides keeps every entrance pair vertically corresponding AND sitting on the terrain
			-- feature it was generated on. The visible structures follow in
			-- MoveEntranceVisualsToScale (STRETCH_MOVE_ENTRANCE_VISUALS).
			or IsKindOfSafe(obj, "SurfaceUndergroundTunnelMarker")
			-- PlaceArtefacts keeps these markers alive when underground wonders are deferred.
			-- They must receive the identical transform before the assigned wonder is materialized.
			or IsKindOfSafe(obj, "BuriedWonderMarker")
		if type(class) == "string" then marker_class_cache[class] = result == true end
		return result
	end
	local objs = {}
	if type(map.MapForEach) == "function" then
		pcall(map.MapForEach, map, src_box, "CObject", function(o) objs[#objs + 1] = o end)
	end
	local moved = 0
	-- Sector marker REGISTRIES: each MapSector keeps per-sector marker lists (sector.markers.*)
	-- that vanilla Scan reveals from. A moved marker must be re-registered from its old sector to
	-- its new one, or scanning the new sector misses it (and scanning the old one reveals a marker
	-- that is no longer there). Re-register it with the sector containing the final coordinate.
	local city = map.City
	local get_sector = Global("GetMapSectorXY")
	-- Batch passability edits around the mass marker move (same idiom/reason as the decor pass).
	local pass_batch = type(map.SuspendPassEdits) == "function" and type(map.ResumePassEdits) == "function"
	local owns_pass_batch = pass_batch and pass_edits_already_suspended ~= true
	if owns_pass_batch then pcall(map.SuspendPassEdits, map, "SuperBigMapStretchMarkers") end
	for _, obj in ipairs(objs) do
		if obj and is_marker(obj) then
			pcall(function()
				-- Temporary-source enrichments are recreated directly at their final scaled hex after
				-- terrain stretching. Do not apply the proportional transform a second time; the same
				-- pass must still move entrance markers and any already-spawned live deposits.
				if obj.SuperBigMapNativeRecreatedAtFinal == true then
					return
				end
				-- Passage bootstrap runs against the already expanded surface and commits the surface
				-- anchor before this marker pass. Its tunnel marker and attached decal are therefore
				-- already in final-domain coordinates; scaling that marker again moves both visuals by
				-- a second 4/3 transform while leaving the committed passage/sign behind.
				if IsKindOfSafe(obj, "SurfaceUndergroundTunnelMarker")
					and type(obj.spawner) == "table"
					and obj.spawner.SuperBigMapCommittedPassageLocked == true then
					return
				end
				local pos = ObjectPosition(obj)
				if not pos then return end
				local ox, oy = PointXY(pos)
				if type(ox) ~= "number" or type(oy) ~= "number" then return end
				local capture_owner = obj
				if type(capture_owner.SuperBigMapNativeSourceX) ~= "number"
					and type(obj.marker) == "table"
					and type(obj.marker.SuperBigMapNativeSourceX) == "number" then
					capture_owner = obj.marker
				end
				local source_x = type(capture_owner.SuperBigMapNativeSourceX) == "number"
					and capture_owner.SuperBigMapNativeSourceX or ox
				local source_y = type(capture_owner.SuperBigMapNativeSourceY) == "number"
					and capture_owner.SuperBigMapNativeSourceY or oy
				local oz = type(capture_owner.SuperBigMapNativeSourceZ) == "number"
					and capture_owner.SuperBigMapNativeSourceZ or nil
				if oz == nil then pcall(function() oz = pos:z() end) end
				-- Buried wonders are materialized only after this pass. Preserve their authoritative
				-- native center so their large authored meshes can use the exact world-space affine
				-- transform. Unlike deposits, a buried-wonder anchor must NOT be moved to the nearest
				-- destination hex: a source hex center multiplied by 4/3 normally falls between hex
				-- centers, and that generic snap visibly separates Jumbo Cave's contact edge from the
				-- stretched wall (and shifts Cave of Wonders relative to its opening).
				local is_buried_wonder_marker = IsKindOfSafe(obj, "BuriedWonderMarker")
				if is_buried_wonder_marker then
					capture_owner.SuperBigMapNativeSourceX = source_x
					capture_owner.SuperBigMapNativeSourceY = source_y
					if type(oz) == "number" then capture_owner.SuperBigMapNativeSourceZ = oz end
				end
				local raw_nx = math.floor(source_origin_x
					+ (source_x - source_origin_x) * scale_x + 0.5)
				local raw_ny = math.floor(source_origin_y
					+ (source_y - source_origin_y) * scale_y + 0.5)
				local nx, ny = raw_nx, raw_ny
				local extractor_marker = surface_map and (IsKindOfSafe(obj, "SubsurfaceDepositMarker")
					or IsKindOfSafe(obj, "TerrainDepositMarker"))
				if extractor_marker then
					-- Native extractor markers can originate within a few source hexes of an edge.
					-- Stretching preserves that relative position, but their live building footprint then
					-- crosses the immutable physical boundary. Move only those centers minimally inward;
					-- they remain in the outermost sector and can now receive a complete buildable pad.
					nx = math.max(extractor_safe_margin,
						math.min(full_world_w - extractor_safe_margin, nx))
					ny = math.max(extractor_safe_margin,
						math.min(full_world_h - extractor_safe_margin, ny))
				end
				local captured_native = type(capture_owner.SuperBigMapNativeSourceX) == "number"
					and type(capture_owner.SuperBigMapNativeSourceY) == "number"
				if captured_native and not is_buried_wonder_marker
					and type(world_to_hex) == "function"
					and type(hex_to_world) == "function" then
					local ok_h, q, r = pcall(world_to_hex, point_fn(raw_nx, raw_ny))
					if ok_h and type(q) == "number" and type(r) == "number" then
						local ok_w, aligned_x, aligned_y = pcall(hex_to_world, q, r)
						if ok_w and type(aligned_x) == "number" and type(aligned_y) == "number" then
							nx, ny = aligned_x, aligned_y
						end
					end
				end
				if captured_native then
					capture_owner.SuperBigMapRawStretchedX = raw_nx
					capture_owner.SuperBigMapRawStretchedY = raw_ny
					capture_owner.SuperBigMapExpectedStretchedX = nx
					capture_owner.SuperBigMapExpectedStretchedY = ny
					capture_owner.SuperBigMapXYTransformMode = is_buried_wonder_marker
						and "exact_world_affine" or "nearest_destination_hex"
				end
				local np = type(oz) == "number" and point_fn(nx, ny, oz) or point_fn(nx, ny)
				if cfg_bool("EXPANSION_STEP_09_RESNAP_ENRICHMENT_Z", true)
					and type(np.SetTerrainZ) == "function" then
					local ok_z, pz = pcall(np.SetTerrainZ, np, map)
					if ok_z and pz then np = pz end
				end
				if type(obj.SetPos) == "function" then
					pcall(obj.SetPos, obj, np)
					moved = moved + 1
					if city and type(get_sector) == "function" and IsKindOfSafe(obj, "DepositMarker") then
						local nx2, ny2 = PointXY(np)
						if type(nx2) == "number" then
							local ok_o, old_sec = pcall(get_sector, city, ox, oy)
							local ok_n, new_sec = pcall(get_sector, city, nx2, ny2)
							if ok_o and ok_n and old_sec and new_sec and old_sec ~= new_sec then
								if type(old_sec.UnregisterDeposit) == "function" then pcall(old_sec.UnregisterDeposit, old_sec, obj) end
								if type(new_sec.RegisterDeposit) == "function" then pcall(new_sec.RegisterDeposit, new_sec, obj) end
							end
						end
					end
				end
			end)
		end
	end
	if owns_pass_batch then
		pcall(map.ResumePassEdits, map, "SuperBigMapStretchMarkers")
	end
	return moved
end

-- STRETCH step 3b (entrance visuals): the decoration pass deliberately skips live
-- underground-access objects, so this pass applies the same proportional transform separately.
--
-- DEFERRED ELEVATOR MIGRATION:
-- A surface Elevator can be instant-completed before deferred underground expansion while its
-- underground half is still a ConstructionSite. Completion destroys the surface site, leaving
-- the underground site's linked_obj as a stale Lua table; moving that site later also carries
-- stale construction/build-grid state. Snapshot those pairs, remove ONLY the pending underground
-- site with DoneObject (never Cancel/RestoreTerrain), then rebuild a finished underground half
-- after terrain + buildability are final. The correctly placed surface Elevator is untouched.
-- The rebuilt half must also receive the tail of ConstructionSite:Complete's vanilla lifecycle;
-- merely calling PlaceBuildingIn creates a Building object but omits QuickBuildSetup and the
-- ConstructionComplete message, which can leave the two halves at observably different stages.
local function IsLiveGameObject(obj)
	if not obj then return false end
	local is_valid = Global("IsValid")
	if type(is_valid) == "function" then
		return SafeCall(is_valid, obj) == true
	end
	return type(obj.GetPos) == "function"
end

local function IsElevatorConstructionSite(obj)
	if not IsLiveGameObject(obj) or not IsKindOfSafe(obj, "ConstructionSite") then return false end
	local class_name = obj.building_class or obj.template_name
	if type(obj.GetBuildingClass) == "function" then
		local value = SafeCall(obj.GetBuildingClass, obj)
		if type(value) == "string" then class_name = value end
	end
	return class_name == "Elevator" or IsKindOfSafe(obj.building_class_proto, "ElevatorBase")
end

local function ElevatorTerrainFingerprint(map, cx, cy)
	local terrain_api = Global("terrain")
	local point_fn = Global("point")
	if type(terrain_api) ~= "table" or type(terrain_api.GetHeight) ~= "function"
		or type(point_fn) ~= "function" then return nil end
	local values, checksum, lo, hi = {}, 0, nil, nil
	for gy = -2, 2 do
		for gx = -2, 2 do
			local z = SafeCall(terrain_api.GetHeight, map, point_fn(cx + gx * 512, cy + gy * 512))
			if type(z) ~= "number" then return nil end
			values[#values + 1] = z
			checksum = checksum + z * (#values + 11)
			lo = not lo and z or math.min(lo, z)
			hi = not hi and z or math.max(hi, z)
		end
	end
	return { values = values, checksum = checksum, min_z = lo, max_z = hi }
end

local function SameElevatorTerrainFingerprint(a, b)
	if type(a) ~= "table" or type(b) ~= "table" or #a.values ~= #b.values then return false end
	for i = 1, #a.values do
		if a.values[i] ~= b.values[i] then return false end
	end
	return true
end

local function BeginDeferredElevatorMigration(map)
	local records = {}
	if not map or not map.mapdata or Engine.MapDataEnvironment(map.mapdata) ~= "Underground"
		or type(map.MapForEach) ~= "function" or type(map.MapFindNearest) ~= "function" then
		return records
	end
	local sites = {}
	pcall(map.MapForEach, map, "map", "ConstructionSite", function(site)
		if IsElevatorConstructionSite(site) then sites[#sites + 1] = site end
	end)
	local done_object = Global("DoneObject")
	if #sites > 0 and type(done_object) ~= "function" then
		error("deferred Elevator migration cannot remove pending underground sites")
	end
	for _, site in ipairs(sites) do
		local site_pos = ObjectPosition(site)
		local passage = site_pos and SafeCall(map.MapFindNearest, map, site_pos, "map",
			"SurfacePassageBase", "UndergroundPassageBase") or nil
		local surface_passage = IsLiveGameObject(passage) and passage.other or nil
		local surface_elevator = IsLiveGameObject(surface_passage) and surface_passage.elevator or nil
		if IsLiveGameObject(surface_elevator) and IsKindOfSafe(surface_elevator, "ElevatorBase") then
			local surface_pos = ObjectPosition(surface_elevator)
			local sx, sy = PointXY(surface_pos)
			if type(sx) == "number" and type(sy) == "number" then
				local angle = type(site.GetAngle) == "function" and SafeCall(site.GetAngle, site) or 0
				local palette
				if type(surface_elevator.GetColorizationMaterials) == "function" then
					local ok_colors, c1, c2, c3, c4 = pcall(surface_elevator.GetColorizationMaterials, surface_elevator)
					if ok_colors then palette = { c1, c2, c3, c4 } end
				end
				local record = {
					surface_elevator = surface_elevator,
					surface_passage = surface_passage,
					underground_passage = passage,
					surface_x = sx,
					surface_y = sy,
					angle = angle or 0,
					name = surface_elevator.name,
					palette = palette,
					user_include_in_lrt = surface_elevator.user_include_in_lrt,
					old_site = site,
					restored = false,
				}
				records[#records + 1] = record
				-- Clear passage occupancy first. The old linked_obj is deliberately never dereferenced:
				-- it may be the destroyed surface ConstructionSite that caused HGE::l_GetPos.
				if passage.elevator_construction == site or not IsLiveGameObject(passage.elevator_construction) then
					passage.elevator_construction = false
				end
				if surface_passage.elevator_construction == site
					or not IsLiveGameObject(surface_passage.elevator_construction) then
					surface_passage.elevator_construction = false
				end
				site.linked_obj = false
				local ok_done, done_err = pcall(done_object, site)
				if not ok_done or IsLiveGameObject(site) then
					error("failed to remove pending underground Elevator site: " .. tostring(done_err))
				end
			end
		else
			local surface_site = IsLiveGameObject(surface_passage)
				and surface_passage.elevator_construction or nil
			-- Preserve the authoritative underground snap target across the stretch. Once the
			-- passage has moved, a nearest search from this site's old coordinates can select the
			-- wrong entrance, while linked_obj points to the intentionally offset surface site.
			if IsElevatorConstructionSite(surface_site) then
				site.SuperBigMapDeferredElevatorPassage = passage
			end
		end
	end
	return records
end

local function CheckElevatorRestoreTransaction(transaction_guard, stage, map, bld, record, index)
	if type(transaction_guard) ~= "function" then return true end
	local ok, allowed, why = pcall(transaction_guard, stage, map, bld, record, index)
	if not ok then
		error("underground Elevator transaction guard failed at " .. tostring(stage)
			.. ": " .. tostring(allowed))
	end
	if allowed ~= true then
		error("underground Elevator transaction rejected at " .. tostring(stage)
			.. ": " .. tostring(why or allowed))
	end
	return true
end

local function RestoreDeferredElevatorMigration(map, records, reason, transaction_guard)
	if type(records) ~= "table" or #records == 0 then return 0 end
	local point_fn = Global("point")
	local place_building = Global("PlaceBuildingIn")
	local msg = Global("Msg")
	if type(point_fn) ~= "function" or type(place_building) ~= "function"
		or type(msg) ~= "function" then
		error("deferred Elevator migration cannot rebuild finished underground counterparts")
	end
	local restored = 0
	for i, record in ipairs(records) do
		if not record.restored then
			CheckElevatorRestoreTransaction(transaction_guard, "before-record", map, nil, record, i)
			-- Vanilla constructs the underground half on its linked underground passage/imprint.
			-- The surface entrance may have been shifted to nearby buildable terrain, so its XY is
			-- deliberately not authoritative for underground placement.
			local passage = record.underground_passage
			local passage_pos = IsLiveGameObject(passage) and ObjectPosition(passage) or nil
			local passage_x, passage_y = PointXY(passage_pos)
			if type(passage_x) ~= "number" or type(passage_y) ~= "number" then
				error("deferred Elevator migration lost underground passage " .. tostring(i))
			end
			local terrain_before = ElevatorTerrainFingerprint(map, passage_x, passage_y)
			local target = point_fn(passage_x, passage_y)
			if type(target.SetTerrainZ) == "function" then
				local snapped = SafeCall(target.SetTerrainZ, target, map)
				if snapped then target = snapped end
			end
			local instance = {
				city = map.City,
				name = record.name,
			}
			-- Seed the generation token into the object instance before PlaceObject/PlaceBuildingIn.
			-- GameInit is normally deferred, but this closes the lifecycle boundary even if a future
			-- engine build initializes supply elements during construction.
			CheckElevatorRestoreTransaction(transaction_guard, "before-create", map,
				instance, record, i)
			local params = {
				alternative_entity_t = {
					entity = "ElevatorUnderground",
					palette = record.palette,
				},
			}
			local bld = SafeCall(place_building, "Elevator", map, instance, params)
			if not IsLiveGameObject(bld) then
				error("failed to rebuild underground Elevator counterpart " .. tostring(i))
			end
			CheckElevatorRestoreTransaction(transaction_guard, "after-create", map, bld, record, i)
			local passage_angle = type(passage.GetAngle) == "function"
				and SafeCall(passage.GetAngle, passage) or record.angle or 0
			if type(bld.SetAngle) == "function" then SafeCall(bld.SetAngle, bld, passage_angle) end
			if type(bld.SetPos) == "function" then SafeCall(bld.SetPos, bld, target) end
			CheckElevatorRestoreTransaction(transaction_guard, "after-position", map, bld, record, i)
			CheckElevatorRestoreTransaction(transaction_guard, "before-apply-grids", map, bld, record, i)
			if type(bld.ApplyToGrids) == "function" then SafeCall(bld.ApplyToGrids, bld) end
			if record.user_include_in_lrt ~= nil then bld.user_include_in_lrt = record.user_include_in_lrt end

			-- Match the final steps of ConstructionSite:Complete("quick_build"). PlaceBuildingIn
			-- already performed the vanilla object creation above; these are the completion steps
			-- that distinguish a fully quick-built building from a directly spawned one.
			local quick_build_setup = false
			if type(bld.HasMember) == "function"
				and SafeCall(bld.HasMember, bld, "QuickBuildSetup") == true
				and type(bld.Notify) == "function" then
				local ok_notify, notify_err = pcall(bld.Notify, bld, "QuickBuildSetup")
				if not ok_notify then
					error("underground Elevator QuickBuildSetup failed: " .. tostring(notify_err))
				end
				quick_build_setup = true
			end
			CheckElevatorRestoreTransaction(transaction_guard, "before-construction-complete",
				map, bld, record, i)
			local ok_complete, complete_err = pcall(msg, "ConstructionComplete", bld, false)
			if not ok_complete then
				error("underground Elevator ConstructionComplete failed: " .. tostring(complete_err))
			end
			CheckElevatorRestoreTransaction(transaction_guard, "after-construction-complete",
				map, bld, record, i)
			local terrain_after = ElevatorTerrainFingerprint(map, passage_x, passage_y)
			local terrain_unchanged = SameElevatorTerrainFingerprint(terrain_before, terrain_after)
			if not terrain_unchanged then
				error("rebuilding underground Elevator counterpart changed terrain at "
					.. tostring(passage_x) .. "," .. tostring(passage_y))
			end
			passage.elevator_construction = false
			record.rebuilt_elevator = bld
			record.restored = true
			restored = restored + 1
		end
	end
	return restored
end

-- Only surface-side entrance markers need the badge-position wrapper. Underground
-- SurfaceTunnelMarker/SignUnderground objects remain entirely under vanilla's reveal and placement
-- lifecycle, and the shared sign SetPos wrapper explicitly bypasses them.
local ENTRANCE_BADGE_POSITION_PATCH_VERSION = 6
local ENTRANCE_BADGE_MARKER_CLASSES = {
	"SurfaceUndergroundTunnelMarker", "UndergroundTunnelMarker",
}

local function PositionXYZ(pos)
	local x, y = PointXY(pos)
	local z
	if pos and type(pos.z) == "function" then z = SafeCall(pos.z, pos) end
	return x, y, z
end

local function WriteEntranceBadgeAnchor(obj, x, y, z)
	if not obj then return end
	obj.SuperBigMapEntranceBadgeAnchorX = x
	obj.SuperBigMapEntranceBadgeAnchorY = y
	obj.SuperBigMapEntranceBadgeAnchorZ = z
	obj.SuperBigMapEntranceBadgeAnchorFinal = true
end

local function EntranceBadgeAnchor(marker, sign)
	local passage = marker and marker.spawner
	local objects = { [1] = marker, [2] = passage, [3] = sign }
	for i = 1, 3 do
		local obj = objects[i]
		if obj and obj.SuperBigMapEntranceBadgeAnchorFinal == true
			and type(obj.SuperBigMapEntranceBadgeAnchorX) == "number"
			and type(obj.SuperBigMapEntranceBadgeAnchorY) == "number" then
			return obj.SuperBigMapEntranceBadgeAnchorX, obj.SuperBigMapEntranceBadgeAnchorY,
				obj.SuperBigMapEntranceBadgeAnchorZ, obj
		end
	end
	return nil
end

local function EntranceBadgeMap(marker, sign)
	local objects = { [1] = sign, [2] = marker, [3] = marker and marker.spawner }
	for i = 1, 3 do
		local obj = objects[i]
		if obj and type(obj.GetMap) == "function" then
			local map = SafeCall(obj.GetMap, obj)
			if map then return map end
		end
	end
	return nil
end

local function IsUndergroundExitMarker(marker, sign)
	if not marker or not IsKindOfSafe(marker, "SurfaceTunnelMarker") then return false end
	local map = EntranceBadgeMap(marker, sign)
	return map and map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Underground"
end

local function EntranceBadgeTerrainZ(marker, sign, x, y)
	if type(x) ~= "number" or type(y) ~= "number" then return nil end
	local map = EntranceBadgeMap(marker, sign)
	local terrain_api = Global("terrain")
	local point_fn = Global("point")
	if not map or type(terrain_api) ~= "table" or type(terrain_api.GetHeight) ~= "function"
		or type(point_fn) ~= "function" then
		return nil
	end
	local ok, z = pcall(terrain_api.GetHeight, map, point_fn(x, y))
	if ok and type(z) == "number" then return z end
	return nil
end

local function CaptureEntranceBadgePosition(marker, sign, reason)
	if not marker or not sign then return false end
	local pos = ObjectPosition(sign)
	local x, y, z = PositionXYZ(pos)
	if type(x) ~= "number" or type(y) ~= "number" then return false end
	local terrain_z = EntranceBadgeTerrainZ(marker, sign, x, y)
	if type(terrain_z) == "number" then z = terrain_z end
	WriteEntranceBadgeAnchor(marker, x, y, z)
	WriteEntranceBadgeAnchor(marker.spawner, x, y, z)
	WriteEntranceBadgeAnchor(sign, x, y, z)
	local point_fn = Global("point")
	if type(z) == "number" and type(point_fn) == "function" and type(sign.SetPos) == "function" then
		pcall(sign.SetPos, sign, point_fn(x, y, z))
	end
	return true
end

local function RestoreEntranceBadgePosition(marker, sign, reason)
	if not marker or not sign or type(sign.SetPos) ~= "function" then return false end
	if IsUndergroundExitMarker(marker, sign) then return false end
	local x, y, z = EntranceBadgeAnchor(marker, sign)
	if type(x) ~= "number" or type(y) ~= "number" then return false end
	local point_fn = Global("point")
	if type(point_fn) ~= "function" then return false end
	local terrain_z = EntranceBadgeTerrainZ(marker, sign, x, y)
	if type(terrain_z) == "number" then z = terrain_z end
	-- Update the carriers first: the SetPos lock wrapper reads this anchor while applying target.
	WriteEntranceBadgeAnchor(marker, x, y, z)
	WriteEntranceBadgeAnchor(marker.spawner, x, y, z)
	WriteEntranceBadgeAnchor(sign, x, y, z)
	local target = type(z) == "number" and point_fn(x, y, z) or point_fn(x, y)
	local ok = pcall(sign.SetPos, sign, target)
	return ok
end

local function RestoreEntranceBadgePositions(map, reason)
	if not map or type(map.MapForEach) ~= "function" then return 0 end
	local restored = 0
	pcall(map.MapForEach, map, "map", "SurfaceUndergroundTunnelSign", function(sign)
		local marker = sign and sign.tunnel_marker
		if RestoreEntranceBadgePosition(marker, sign, reason) then restored = restored + 1 end
	end)
	return restored
end

local function PatchEntranceBadgePosition()
	if not cfg_bool("EXPANSION_STEP_08_SCALE_NATIVE_ENRICHMENT_XY", false) then return false end
	local State = SuperBigMap.State or {}
	SuperBigMap.State = State
	State.entrance_badge_place_sign_originals = State.entrance_badge_place_sign_originals or {}
	State.entrance_badge_place_sign_wrappers = State.entrance_badge_place_sign_wrappers or {}
	local originals = State.entrance_badge_place_sign_originals
	local wrappers = State.entrance_badge_place_sign_wrappers
	-- A pre-cleanup hot reload may still have the old no-op wrapper on the vanilla underground
	-- marker class. Peel it off once before installing the surface-only patch set.
	local underground_marker_class = Engine.ClassTable and Engine.ClassTable("SurfaceTunnelMarker")
	if type(underground_marker_class) == "table"
		and underground_marker_class.PlaceSign == wrappers.SurfaceTunnelMarker
		and type(originals.SurfaceTunnelMarker) == "function" then
		underground_marker_class.PlaceSign = originals.SurfaceTunnelMarker
	end
	originals.SurfaceTunnelMarker = nil
	wrappers.SurfaceTunnelMarker = nil
	local targets = {}
	for _, class_name in ipairs(ENTRANCE_BADGE_MARKER_CLASSES) do
		local cls = Engine.ClassTable and Engine.ClassTable(class_name)
		local current = type(cls) == "table" and cls.PlaceSign or nil
		if current == wrappers[class_name] and type(originals[class_name]) == "function" then
			-- Peel off the previous hot-reload wrapper before installing the current code.
			current = originals[class_name]
		end
		if type(cls) == "table" and type(current) == "function" then
			targets[#targets + 1] = { name = class_name, cls = cls, original = current }
		end
	end
	local installed = 0
	for _, target in ipairs(targets) do
		local class_name, cls, original = target.name, target.cls, target.original
		local wrapper = function(marker, ...)
			local result = original(marker, ...)
			local sign = marker and marker.tunnel_sign
			if sign and not IsUndergroundExitMarker(marker, sign) then
					local x = EntranceBadgeAnchor(marker, sign)
					if type(x) == "number" then
						RestoreEntranceBadgePosition(marker, sign, "PlaceSign:" .. class_name)
					else
						local map = type(marker.GetMap) == "function" and SafeCall(marker.GetMap, marker) or nil
						if map and map.SuperBigMapExpanded == true then
							CaptureEntranceBadgePosition(marker, sign,
								"first post-expansion PlaceSign:" .. class_name)
						end
				end
			end
			return result
		end
		originals[class_name] = original
		wrappers[class_name] = wrapper
		cls.PlaceSign = wrapper
		installed = installed + 1
	end

	-- DepositMarker:PlaceDeposit unconditionally calls placed_obj:SetPos(x, y, InvalidZ) after
	-- SpawnDeposit returns. For the surface entrance sign, that base-class write can move the sign
	-- away from its final side anchor. Once the surface sign has a final anchor, preserve its exact
	-- XYZ. Underground SurfaceTunnelMarker signs bypass this wrapper unchanged.
	local sign_class = Engine.ClassTable and Engine.ClassTable("SurfaceUndergroundTunnelSign")
	local current_set_pos = type(sign_class) == "table" and sign_class.SetPos or nil
	local previous_set_pos_wrapper = State.entrance_badge_set_pos_wrapper
	local previous_set_pos_original = State.entrance_badge_set_pos_original
	if current_set_pos == previous_set_pos_wrapper and type(previous_set_pos_original) == "function" then
		-- Peel off the previous hot-reload wrapper before installing the current code.
		current_set_pos = previous_set_pos_original
	end
	if type(sign_class) == "table" and type(current_set_pos) == "function" then
		local set_pos_wrapper = function(sign, ...)
			local marker = sign and sign.tunnel_marker
			if IsUndergroundExitMarker(marker, sign) then
				return current_set_pos(sign, ...)
			end
			local x, y, z = EntranceBadgeAnchor(marker, sign)
			if type(x) == "number" and type(y) == "number" then
				local point_fn = Global("point")
				if type(point_fn) == "function" then
					local terrain_z = EntranceBadgeTerrainZ(marker, sign, x, y)
					if type(terrain_z) == "number" then z = terrain_z end
					WriteEntranceBadgeAnchor(marker, x, y, z)
					WriteEntranceBadgeAnchor(marker and marker.spawner, x, y, z)
					WriteEntranceBadgeAnchor(sign, x, y, z)
					local target = type(z) == "number" and point_fn(x, y, z) or point_fn(x, y)
					return current_set_pos(sign, target)
				end
			end
			return current_set_pos(sign, ...)
		end
		State.entrance_badge_set_pos_original = current_set_pos
		State.entrance_badge_set_pos_wrapper = set_pos_wrapper
		sign_class.SetPos = set_pos_wrapper
		installed = installed + 1
	end
	State.entrance_badge_position_patch_version = ENTRANCE_BADGE_POSITION_PATCH_VERSION
	return installed > 0
end

local function RestoreEntranceBadgePositionPatch()
	local State = SuperBigMap.State or {}
	local originals = State.entrance_badge_place_sign_originals or {}
	local wrappers = State.entrance_badge_place_sign_wrappers or {}
	for _, class_name in ipairs(ENTRANCE_BADGE_MARKER_CLASSES) do
		local cls = Engine.ClassTable and Engine.ClassTable(class_name)
		if type(cls) == "table" and cls.PlaceSign == wrappers[class_name]
			and type(originals[class_name]) == "function" then
			cls.PlaceSign = originals[class_name]
		end
	end
	local sign_class = Engine.ClassTable and Engine.ClassTable("SurfaceUndergroundTunnelSign")
	local set_pos_wrapper = State.entrance_badge_set_pos_wrapper
	local set_pos_original = State.entrance_badge_set_pos_original
	if type(sign_class) == "table" and sign_class.SetPos == set_pos_wrapper
		and type(set_pos_original) == "function" then
		sign_class.SetPos = set_pos_original
	end
	State.entrance_badge_place_sign_originals = nil
	State.entrance_badge_place_sign_wrappers = nil
	State.entrance_badge_set_pos_original = nil
	State.entrance_badge_set_pos_wrapper = nil
	State.entrance_badge_position_patch_version = nil
end

-- Continue STRETCH step 3b: move everything matching IsUndergroundAccessObject or a
-- SpawnsOnCityInit tunnel spawner, EXCEPT the tunnel
-- markers themselves (already moved by ScaleMarkersToFull; moving twice would double-scale).
-- Runs on both maps, so entrance pairs stay vertically corresponding. Gated on
-- STRETCH_MOVE_ENTRANCE_VISUALS and applied once per map.
local function MoveEntranceVisualsToScale(map)
	if not cfg_bool("STRETCH_MOVE_ENTRANCE_VISUALS", true) then return 0 end
	if not map or map.SuperBigMapEntranceVisualsMoved == true then return 0 end
	local object_clone = SuperBigMap.ObjectClone
	local is_access = object_clone and object_clone.IsUndergroundAccessObject
	local point_fn = Global("point")
	if type(is_access) ~= "function" or type(point_fn) ~= "function"
		or type(map.MapForEach) ~= "function" then
		return 0
	end
	local sw_tiles = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local full_tw = map.SuperBigMapDesiredWidthTiles or (map.mapdata and map.mapdata.Width)
	if not (type(sw_tiles) == "number" and type(full_tw) == "number" and sw_tiles > 0 and full_tw > sw_tiles) then
		return 0
	end
	local const_tbl = Global("const")
	local hts = (type(const_tbl) == "table" and type(const_tbl.HeightTileSize) == "number") and const_tbl.HeightTileSize or 1
	local scale = (full_tw + 0.0) / sw_tiles
	local src_w = sw_tiles * hts
	map.SuperBigMapEntranceVisualsMoved = true
	local terrain_api = Global("terrain")
	local moved, seen_objs = 0, {}
	local function is_elevator_or_site(obj)
		if IsKindOfSafe(obj, "ElevatorBase") then return true, "elevator" end
		if not IsKindOfSafe(obj, "ConstructionSite") then return false end
		local class_name = obj.building_class or obj.template_name
		if type(obj.GetBuildingClass) == "function" then
			local ok, value = pcall(obj.GetBuildingClass, obj)
			if ok and type(value) == "string" then class_name = value end
		end
		if class_name == "Elevator" or IsKindOfSafe(obj.building_class_proto, "ElevatorBase") then
			return true, "elevator_site"
		end
		return false
	end
	local function handle(obj, via)
		if not obj or seen_objs[obj] then return end
		seen_objs[obj] = true
		-- Tunnel markers themselves are moved by ScaleMarkersToFull -- never twice.
		if IsKindOfSafe(obj, "SurfaceUndergroundTunnelMarker") then return end
		-- A naturally revealed underground SurfaceTunnelMarker may already own its vanilla
		-- SignUnderground visual. It is not a surface badge and must bypass this transform too.
		if map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Underground"
			and IsKindOfSafe(obj, "SurfaceUndergroundTunnelSign")
			and IsKindOfSafe(obj.tunnel_marker, "SurfaceTunnelMarker") then
			return
		end
		-- ATTACHED INDICATOR CHILDREN: the passage entity auto-attaches its build-indicator visuals
		-- (ElevatorBuildIndicator_SurfaceDecal on the surface passage,
		-- ElevatorBuildIndicator_UndergroundPassageImprint underground). An attached child's world
		-- position is its committed parent's, so it is ALREADY in the final domain -- and it still
		-- lies inside the source region, so the source-region guard below cannot catch it. Sweep 1
		-- reaches it anyway because IsUndergroundAccessObject matches it through its parent's class,
		-- and transforming it independently applied a SECOND full/source move: measured at
		-- 4/3 x its parent's committed pose (surface decal at (737333,438773) for the parent at
		-- (553000,329080)). Same rule the decoration pass applies (ScaleDecorationsToFull).
		if type(obj.GetParent) == "function" then
			local ok_parent, parent = pcall(obj.GetParent, obj)
			if ok_parent and type(parent) == "table" and parent ~= obj
				and parent.SuperBigMapCommittedPassageLocked == true then
				EntranceAudit("ENTRANCE_VISUAL_ATTACHED_CHILD_SKIPPED", {
					via = via,
					class = tostring(obj.class),
					entity = tostring(obj.entity),
					parent_class = tostring(parent.class),
				}, map)
				return
			end
		end
		local pos = ObjectPosition(obj)
		if not pos then return end
		local ox, oy = PointXY(pos)
		if type(ox) ~= "number" or type(oy) ~= "number" then return end
		-- A linked passage pair records the transformed vanilla underground hex during the
		-- lightweight bootstrap. The underground endpoint always uses it; the surface endpoint
		-- owns a separately committed nearby fallback only when its exact projected footprint is
		-- invalid. Ordinary access objects keep the proportional transform below.
		local committed_x = tonumber(obj.SuperBigMapCommittedPassageX)
		local committed_y = tonumber(obj.SuperBigMapCommittedPassageY)
		local committed = obj.SuperBigMapCommittedPassageLocked == true
			and type(committed_x) == "number" and type(committed_y) == "number"
		-- Only uncommitted objects still inside the source region need moving; an already
		-- transformed ordinary object lies beyond it on at least one axis.
		if not committed and (ox >= src_w or oy >= src_w) then return end
		local nx = committed and committed_x or math.floor(ox * scale + 0.5)
		local ny = committed and committed_y or math.floor(oy * scale + 0.5)
		local elevator_kind = is_elevator_or_site(obj)
		if elevator_kind then
			local underground = map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Underground"
			local anchor
			if underground then
				-- On the underground map, vanilla's passage/imprint is authoritative. The linked
				-- surface half can be offset because the exact corresponding surface hex was not
				-- buildable. Never pull the underground site/building away from its imprint.
				anchor = IsKindOfSafe(obj, "ElevatorBase") and obj.passage
					or obj.SuperBigMapDeferredElevatorPassage
			else
				anchor = IsKindOfSafe(obj, "ElevatorBase") and obj.other or obj.linked_obj
			end
			-- A destroyed construction site remains a Lua table with GetPos but is no longer a
			-- luaGameObject. Never cross the engine boundary unless IsValid confirms it is live.
			if IsLiveGameObject(anchor) and type(anchor.GetPos) == "function" then
				local ok_lp, linked_pos = pcall(anchor.GetPos, anchor)
				local lx, ly
				if ok_lp then lx, ly = PointXY(linked_pos) end
				if type(lx) == "number" and type(ly) == "number" then
					-- Use the selected live anchor's exact final coordinate instead of independently
					-- scaling the Elevator and allowing it to drift away from its passage/counterpart.
					nx, ny = lx, ly
				end
			end
		end
		local np = point_fn(nx, ny)
		-- Relief-aware Z (same scheme as the decor pass): reproduce the annotated pre-stretch
		-- ground relationship, scaled, on the actual stretched terrain; fall back to a snap.
		local placed_z = false
		local relief = decor_relief_by_map[map]
		local dz = relief and relief[obj]
		if type(dz) == "number" and type(terrain_api) == "table"
			and type(terrain_api.GetHeight) == "function" then
			local ok_h, h = pcall(terrain_api.GetHeight, map, np)
			if ok_h and type(h) == "number" then
				-- dz scales by the Z factor stamped by the height transform (may be below the
				-- XY factor under adaptive z-scale; the shift offset cancels in a difference).
				local zs = (type(map.SuperBigMapZScaleMul) == "number"
					and type(map.SuperBigMapZScaleDiv) == "number"
					and map.SuperBigMapZScaleDiv > 0)
					and ((map.SuperBigMapZScaleMul + 0.0) / map.SuperBigMapZScaleDiv) or scale
				np = point_fn(nx, ny, h + math.floor(dz * zs + 0.5))
				placed_z = true
			end
		end
		if not placed_z and type(np.SetTerrainZ) == "function" then
			local ok_z, pz = pcall(np.SetTerrainZ, np, map)
			if ok_z and pz then np = pz end
		end
		-- ENTRANCE SIGN: use the live terrain directly under the badge. Nearby relief must not
		-- lift it; no-depth-test visibility handles camera occlusion without floating the visual.
		if IsKindOfSafe(obj, "SurfaceUndergroundTunnelSign")
			and type(terrain_api) == "table" and type(terrain_api.GetHeight) == "function" then
			local ok_h2, ground_z = pcall(terrain_api.GetHeight, map, point_fn(nx, ny))
			if ok_h2 and type(ground_z) == "number" then
				np = point_fn(nx, ny, ground_z)
				placed_z = true
			end
		end
		local ok_set = false
		local rehexed = false
		if type(obj.SetPos) == "function" then
			-- BUILDINGS (e.g. the natural UndergroundPassage) occupy object_hex_grid slots at
			-- their placement position; a bare SetPos moves the visuals but LEAVES THE HEX
			-- REGISTRATION BEHIND -- construction snapping (the Elevator's ElevatorPassage search
			-- goes through HexGridShapeGetObjectList) then finds nothing at the visible spot.
			-- Re-register the hex shape across the move.
			local hex_grid = map.object_hex_grid
			local hex_remove = Global("HexGridShapeRemoveObject")
			local hex_add = Global("HexGridShapeAddObject")
			local shape
			-- Entrance passages plus an Elevator/Elevator construction site created before deferred
			-- underground expansion must carry their occupied hexes to the stretched coordinate.
			-- luaHex.cpp asserts 'handle > 0' (uncatchable C-side) both for handle-less objects
			-- AND when removing an object that is not currently registered in the grid -- some
			-- Some Building-derived entrance indicators have a handle but were never registered
			-- in the object grid, so only the known passage/elevator classes are eligible.
			local is_valid_fn = Global("IsValid")
			if hex_grid and type(hex_remove) == "function" and type(hex_add) == "function"
				and (IsKindOfSafe(obj, "ElevatorPassage") or is_elevator_or_site(obj))
				and (type(is_valid_fn) ~= "function" or is_valid_fn(obj) == true)
				and type(obj.handle) == "number" and obj.handle > 0
				and type(obj.GetShapePoints) == "function" then
				local ok_sh, sh = pcall(obj.GetShapePoints, obj)
				if ok_sh and sh then shape = sh end
			end
			-- REGISTRATION PRE-CHECK: luaHex.cpp asserts 'handle > 0' (uncatchable) when
			-- REMOVING an object that is not currently registered at its cells. Verify via
			-- HexGridShapeGetObjectList that the object really is registered there before
			-- removing; if it is not, skip the remove but still add it after the move.
			local was_registered = false
			if shape then
				local hex_list = Global("HexGridShapeGetObjectList")
				if type(hex_list) == "function" then
					local ok_l, list = pcall(hex_list, hex_grid, obj, shape)
					if ok_l and type(list) == "table" then
						for _, o2 in ipairs(list) do
							if o2 == obj then was_registered = true break end
						end
					end
				end
			end
			if shape and was_registered then pcall(hex_remove, hex_grid, obj, shape) end
			ok_set = pcall(obj.SetPos, obj, np)
			if shape then
				rehexed = pcall(hex_add, hex_grid, obj, shape) == true
			end
		end
		if ok_set then moved = moved + 1 end
		if ok_set and obj.SuperBigMapDeferredElevatorPassage then
			obj.SuperBigMapDeferredElevatorPassage = nil
		end
	end
	-- Sweep 1: everything the skip-list recognizes as an underground-access object.
	pcall(map.MapForEach, map, "map", "CObject", function(obj)
		local ok, matched = pcall(is_access, obj)
		if ok and matched then handle(obj, "access") end
	end)
	-- Sweep 2: the CityInit tunnel SPAWNER prefabs (they can carry the visible structure and are
	-- not underground-access-classified).
	pcall(map.MapForEach, map, "map", "SpawnsTunnelOnCityInit", function(obj)
		handle(obj, "spawner")
	end)
	-- Sweep 3: a player can construct the paired Elevator while the underground is still at its
	-- native size. The underground half (or its linked construction site) is a Building, excluded
	-- from decoration movement and not an entrance-marker class, so move it explicitly now.
	pcall(map.MapForEach, map, "map", "ElevatorBase", function(obj)
		handle(obj, "pre-expansion elevator")
	end)
	pcall(map.MapForEach, map, "map", "ConstructionSite", function(obj)
		local matched = is_elevator_or_site(obj)
		if matched then handle(obj, "pre-expansion elevator site") end
	end)
	-- Vanilla may place the surface entrance marker away from the passage. Keep the gameplay marker
	-- untouched, but place its visible surface badge on the closest safe cell beside the passage
	-- footprint. Underground SignUnderground objects are detected and skipped below.
	local world_to_hex = Global("WorldToHex")
	local hex_to_world = Global("HexToWorld")
	local get_unbuildable = Global("buildUnbuildableZ")
	local shape_for_each = Global("HexShapeForEach")
	local get_elevator_shape = Global("GetExtendedSpawnShape")
	local badge_directions = {
		{ 1, 0 }, { 1, -1 }, { 0, -1 },
		{ -1, 0 }, { -1, 1 }, { 0, 1 },
	}
	local function find_badge_side_position(sign, passage, center_x, center_y)
		local buildable = map.buildable
		local hex_grid = map.object_hex_grid
		local badge_rules = SuperBigMap.DepositRules
		local badge_occupancy = badge_rules and type(badge_rules.BuildBadgeOccupancy) == "function"
			and badge_rules.BuildBadgeOccupancy(map, nil, sign) or nil
		if type(world_to_hex) ~= "function" or type(hex_to_world) ~= "function"
			or not buildable or type(buildable.GetZ) ~= "function"
			or type(get_unbuildable) ~= "function" then
			return nil
		end
		local ok_center, center_q, center_r = pcall(world_to_hex, point_fn(center_x, center_y))
		local ok_sentinel, unbuildable = pcall(get_unbuildable)
		if not ok_center or type(center_q) ~= "number" or not ok_sentinel then
			return nil
		end
		local old_pos = ObjectPosition(sign)
		local old_x, old_y = PointXY(old_pos)
		local function key(q, r)
			return tostring(q) .. ":" .. tostring(r)
		end
		local function candidate_valid(q, r)
			if badge_occupancy and type(badge_rules.BadgeHexOccupied) == "function"
				and badge_rules.BadgeHexOccupied(badge_occupancy, q, r) then
				return nil
			end
			local ok_b, build_z = pcall(buildable.GetZ, buildable, q, r)
			if not ok_b or build_z == nil or build_z == unbuildable then
				return nil
			end
			local ok_w, x, y = pcall(hex_to_world, q, r)
			if not ok_w or type(x) ~= "number" or type(y) ~= "number" then
				return nil
			end
			local pt = point_fn(x, y)
			if type(terrain_api) == "table" and type(terrain_api.IsPassable) == "function" then
				local ok_p, passable = pcall(terrain_api.IsPassable, map, pt)
				if not ok_p or passable ~= true then
					return nil
				end
			end
			if type(terrain_api) == "table" and type(terrain_api.GetTerrainNormal) == "function" then
				local ok_n, normal = pcall(terrain_api.GetTerrainNormal, map, pt)
				local normal_z = ok_n and normal and type(normal.z) == "function"
					and SafeCall(normal.z, normal) or nil
				if type(normal_z) ~= "number" or normal_z < 3700 then
					return nil
				end
			end
			if hex_grid and type(hex_grid.GetBuildObstructions) == "function" then
				local ok_o, obstructions = pcall(hex_grid.GetBuildObstructions, hex_grid, q, r)
				if not ok_o then
					return nil
				end
				if obstructions and #obstructions > 0 then
					return nil
				end
			end
			local direction_score = 0
			if type(old_x) == "number" and type(old_y) == "number" then
				local dx, dy = x - old_x, y - old_y
				direction_score = dx * dx + dy * dy
			end
			local dq, dr = q - center_q, r - center_r
			return {
				x = x, y = y, q = q, r = r, direction_score = direction_score,
				center_distance = (math.abs(dq) + math.abs(dr) + math.abs(dq + dr)) / 2,
			}
		end

		-- Seed the breadth-first search with every occupied passage cell. GetShapePoints is the
		-- closest description of the visible entrance; the Elevator spawn shape is a safe fallback
		-- for passage variants without their own registered shape.
		local footprint, frontier = {}, {}
		local function add_footprint(q, r)
			if type(q) ~= "number" or type(r) ~= "number" then return end
			local cell_key = key(q, r)
			if footprint[cell_key] then return end
			footprint[cell_key] = true
			frontier[#frontier + 1] = { q = q, r = r }
		end
		local shape
		if passage and type(passage.GetShapePoints) == "function" then
			local ok_shape, value = pcall(passage.GetShapePoints, passage)
			if ok_shape and value then shape = value end
		end
		if not shape and type(get_elevator_shape) == "function" then
			local ok_shape, value = pcall(get_elevator_shape, "Elevator")
			if ok_shape and value then shape = value end
		end
		if shape and type(shape_for_each) == "function" and passage then
			pcall(shape_for_each, shape, passage, function(q, r)
				add_footprint(q, r)
			end)
		end
		if #frontier == 0 then add_footprint(center_q, center_r) end

		local visited = {}
		for cell_key in pairs(footprint) do visited[cell_key] = true end
		-- Distance is measured from the footprint edge. The first valid result is therefore the
		-- closest safe badge position regardless of how large or asymmetric the entrance is.
		for edge_distance = 1, 8 do
			local next_frontier, next_seen = {}, {}
			for _, cell in ipairs(frontier) do
				for _, direction in ipairs(badge_directions) do
					local q, r = cell.q + direction[1], cell.r + direction[2]
					local cell_key = key(q, r)
					if not visited[cell_key] and not next_seen[cell_key] then
						next_seen[cell_key] = true
						next_frontier[#next_frontier + 1] = { q = q, r = r }
					end
				end
			end
			local best
			for _, cell in ipairs(next_frontier) do
				local candidate = candidate_valid(cell.q, cell.r)
				if candidate then
					candidate.edge_distance = edge_distance
					if not best or candidate.direction_score < best.direction_score
						or (candidate.direction_score == best.direction_score
							and (candidate.center_distance < best.center_distance
								or (candidate.center_distance == best.center_distance
									and (candidate.q < best.q
										or (candidate.q == best.q and candidate.r < best.r))))) then
						best = candidate
					end
				end
			end
			if best then return best end
			for cell_key in pairs(next_seen) do visited[cell_key] = true end
			frontier = next_frontier
			if #frontier == 0 then break end
		end
		return nil
	end
	pcall(map.MapForEach, map, "map", "SurfaceUndergroundTunnelSign", function(sign)
		local marker = sign and sign.tunnel_marker
		local passage = marker and marker.spawner
		local is_underground_exit = map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Underground"
			and IsKindOfSafe(marker, "SurfaceTunnelMarker")
		local passage_pos = IsLiveGameObject(passage) and ObjectPosition(passage) or nil
		local px, py = PointXY(passage_pos)
		if not sign or type(sign.SetPos) ~= "function"
			or type(px) ~= "number" or type(py) ~= "number" then
			if marker and sign and not is_underground_exit then
				CaptureEntranceBadgePosition(marker, sign, "initial position; passage anchor unresolved")
			end
			return
		end
		if is_underground_exit then
			-- This is vanilla's exploration-created SignUnderground object, not a surface
			-- entrance badge. Its lifecycle and position remain untouched.
			return
		end
		local side = find_badge_side_position(sign, passage, px, py)
		if not side then
			CaptureEntranceBadgePosition(marker, sign, "initial position; no safe side hex")
			return
		end
		local badge_x, badge_y = side.x, side.y
		local anchor = point_fn(badge_x, badge_y)
		local terrain_z
		if type(terrain_api) == "table" and type(terrain_api.GetHeight) == "function" then
			local ok_h, height = pcall(terrain_api.GetHeight, map, point_fn(badge_x, badge_y))
			if ok_h and type(height) == "number" then terrain_z = height end
		end
		if type(terrain_z) == "number" then
			anchor = point_fn(badge_x, badge_y, terrain_z)
		elseif type(anchor.SetTerrainZ) == "function" then
			local ok_z, snapped = pcall(anchor.SetTerrainZ, anchor, map)
			if ok_z and snapped then anchor = snapped end
		end
		local ok_set = pcall(sign.SetPos, sign, anchor)
		if ok_set then
			CaptureEntranceBadgePosition(marker, sign, "initial post-expansion passage anchor")
			EntranceAudit("ENTRANCE_BADGE_ANCHORED", {
				passage_x = px, passage_y = py,
				badge_x = badge_x, badge_y = badge_y,
				badge_q = side.q, badge_r = side.r,
				edge_distance = side.edge_distance,
				center_distance = side.center_distance,
			}, map)
		else
			CaptureEntranceBadgePosition(marker, sign, "initial position; anchor SetPos failed")
		end
	end)
	return moved
end

-- A bootstrap lock records a provisional coordinate, NOT a validated final surface pad.
-- Check every pair before deferred work can clear/move/flatten anything. Object fields survive
-- saves, unlike the original transient map-level completion flag, so this also covers old saves.
local function ValidateSurfacePassageCommitment(underground_map, validate_terrain)
	local surface = Global("MainMap")
	if not underground_map or not surface or type(underground_map.MapForEach) ~= "function" then
		return false, "passage maps unavailable"
	end
	local count, failure = 0, nil
	local ok, err = pcall(underground_map.MapForEach, underground_map, "map", "ElevatorPassage", function(anchor)
		if not IsLiveGameObject(anchor) then return end
		local other = anchor.other
		if not IsLiveGameObject(other) or other.other ~= anchor
			or type(other.GetMap) ~= "function" then
			failure = failure or "linked surface passage unavailable"
			return
		end
		if other:GetMap() ~= surface then
			-- Second Colony owns a separate, unexpanded surface endpoint. This
			-- planner only commits the main surface (the alignment pass uses the
			-- same scope); keep checking malformed links and expanded destinations.
			local target = other:GetMap()
			local grid = SuperBigMap.SectorGrid
			if target and target.mapdata and Engine.MapDataEnvironment(target.mapdata) == "Surface"
				and grid and type(grid.IsModMap) == "function" and not grid.IsModMap(target) then return end
			failure = failure or "linked surface passage belongs to an unsupported map"
			return
		end
		count = count + 1
		if anchor.SuperBigMapCommittedPassageLocked ~= true
			or other.SuperBigMapCommittedPassageLocked ~= true
			or other.SuperBigMapPassagePadPrepared ~= true then
			failure = failure or "final surface passage pad was not committed"
			return
		end
		local x, y = PointXY(ObjectPosition(other))
		if type(x) ~= "number" or type(y) ~= "number"
			or x ~= other.SuperBigMapCommittedPassageX or y ~= other.SuperBigMapCommittedPassageY then
			failure = failure or "surface passage moved from its final commitment"
		end
		-- Only generation's last grid boundary uses this terrain check. A later player-built
		-- Elevator legitimately occupies this footprint, so access/load checks use its commitment.
		if validate_terrain then
			local templates = Global("BuildingTemplates")
			local elevator = type(templates) == "table" and templates.Elevator
			local flat = Global("IsTerrainFlatForPlacement")
			local outline = Global("GetEntityOutlineShape")
			if not elevator or type(elevator.GetBuildShape) ~= "function"
				or type(flat) ~= "function" or type(outline) ~= "function"
				or not flat(surface.buildable, elevator:GetBuildShape(), ObjectPosition(other), other:GetAngle())
				or not flat(surface.buildable, outline(other.entity), ObjectPosition(other), other:GetAngle()) then
				failure = failure or "surface Elevator footprint invalid after final grid rebuild"
			end
		end
	end)
	if not ok then return false, "passage commitment query failed: " .. tostring(err) end
	if failure then return false, failure end
	if count == 0 then return false, "no linked ElevatorPassage pairs found" end
	return true, count
end

-- Passage correspondence has three phases. The lightweight underground bootstrap records the
-- vanilla underground anchor as the authoritative source coordinate. After the surface stretch,
-- its proportional underground destination is projected onto the surface: the exact hex is used
-- when valid, otherwise only the surface entrance moves to the nearest valid surface footprint.
-- That surface choice is immutable from the first visible frame. Deferred underground expansion
-- later restores the underground anchor to its authoritative transformed coordinate and may clear
-- or prepare that footprint, but it is never allowed to move the surface entrance or Elevator.
local function AlignPassagePairsToSharedHex(underground_map, options)
	options = type(options) == "table" and options or {}
	local source_bootstrap = options.source_bootstrap == true
	local surface_map = Global("MainMap")
	if not underground_map or not surface_map or underground_map == surface_map then
		return false, { error = "surface/underground maps unavailable", pairs = 0 }
	end
	if not source_bootstrap then
		local ready, reason = ValidateSurfacePassageCommitment(underground_map)
		if not ready then return false, { error = reason, pairs = 0 } end
	end
	local point_fn = Global("point")
	local world_to_hex = Global("WorldToHex")
	local hex_to_world = Global("HexToWorld")
	local get_unbuildable = Global("buildUnbuildableZ")
	local validate_shape = Global("ValidateEachShapeHexPos")
	local get_shape = Global("GetExtendedSpawnShape")
	local get_outline = Global("GetEntityOutlineShape")
	local is_terrain_flat = Global("IsTerrainFlatForPlacement")
	local flatten_build_shape = Global("FlattenTerrainInBuildShape")
	local terrain_api = Global("terrain")
	if type(point_fn) ~= "function" or type(world_to_hex) ~= "function"
		or type(hex_to_world) ~= "function" or type(get_unbuildable) ~= "function" then
		return false, { error = "point/hex/buildability APIs unavailable", pairs = 0 }
	end
	local ok_sentinel, unbuildable_z = pcall(get_unbuildable)
	if not ok_sentinel then
		return false, { error = "unbuildable sentinel unavailable", pairs = 0 }
	end
	local elevator_shape
	if type(get_shape) == "function" then
		local ok_shape, value = pcall(get_shape, "Elevator")
		if ok_shape and type(value) == "table" then elevator_shape = value end
	end
	-- The native spawn shape adds THREE clearance rings to the building. Those rings are useful
	-- for authored underground cleanup, but are not an Elevator construction requirement. Using
	-- them to choose the surface position can reject a perfectly buildable, closer entrance.
	local templates = Global("BuildingTemplates")
	local elevator = type(templates) == "table" and templates.Elevator
	local elevator_build_shape = elevator and type(elevator.GetBuildShape) == "function"
		and SafeCall(elevator.GetBuildShape, elevator)
	local surface_pad_shape = elevator and type(elevator.GetFlattenShape) == "function"
		and SafeCall(elevator.GetFlattenShape, elevator)
	if not elevator_shape or #elevator_shape == 0 or type(validate_shape) ~= "function"
		or type(get_outline) ~= "function" or type(is_terrain_flat) ~= "function"
		or type(elevator_build_shape) ~= "table" or #elevator_build_shape == 0
		or type(surface_pad_shape) ~= "table" or #surface_pad_shape == 0 then
		return false, { error = "complete Elevator placement APIs unavailable", pairs = 0 }
	end
	local surface_w, surface_h = TerrainSize(surface_map)
	local underground_w, underground_h = TerrainSize(underground_map)

	local function map_of(obj)
		if not obj or type(obj.GetMap) ~= "function" then return nil end
		local ok, value = pcall(obj.GetMap, obj)
		return ok and value or nil
	end

	local function compatible_occupant(obstruction, anchor, map)
		if obstruction == anchor or (obstruction and (obstruction.passage == anchor
			or obstruction.other == anchor or obstruction.linked_obj == anchor
			or obstruction.SuperBigMapDeferredElevatorPassage == anchor
			or obstruction.spawner == anchor)) then return true end
		-- Disasters run while first underground access is deferred. Their rubble
		-- is deliberately preserved by the stretch and native ClearObstructions
		-- does not remove Buildings. Seating an already committed pad beneath it
		-- must not become a new-building placement check: leave its obstruction,
		-- shrouding and clearing requests intact for normal gameplay. Bootstrap,
		-- surface placement, tunnel walls and every other Building remain strict.
		return not source_bootstrap and map == underground_map
			and IsKindOfSafe(obstruction, "CaveInRubble") and map_of(obstruction) == map
	end

	local function map_point_in_bounds(map, x, y)
		local w, h = map == surface_map and surface_w or underground_w,
			map == surface_map and surface_h or underground_h
		return type(x) == "number" and type(y) == "number"
			and type(w) == "number" and type(h) == "number"
			and x >= 0 and y >= 0 and x < w and y < h
	end

	-- No terrain-normal threshold here on purpose. TOPUP_MINIMUM_TERRAIN_NORMAL_Z governs top-up
	-- placement; an entrance may only leave its twin's image when the Elevator footprint does not
	-- fit (uneven or unbuildable Z, impassable, obstructed), which is what the checks below and
	-- vanilla's own IsTerrainFlatForPlacement decide. Borrowing the top-up slope threshold pushed a
	-- pair 8 rings off a footprint vanilla accepts (see the glue report of iter 003).
	local function footprint_buildable(map, q, r, angle, anchor, requested_shape)
		local buildable = map and map.buildable
		if not buildable or type(buildable.GetZ) ~= "function" then
			return false, "buildable grid unavailable"
		end
		local ok_world, x, y = pcall(hex_to_world, q, r)
		if not ok_world or not map_point_in_bounds(map, x, y) then
			return false, "center outside map"
		end
		local center = point_fn(x, y)
		if map == surface_map and options.surface_clearance then
			local clear, reason = options.surface_clearance(anchor, x, y)
			if not clear then return false, reason end
		end
		local anchor_at_candidate = false
		local anchor_pos = anchor and ObjectPosition(anchor)
		if anchor_pos then
			local ok_anchor_hex, anchor_q, anchor_r = pcall(world_to_hex, anchor_pos)
			anchor_at_candidate = ok_anchor_hex and anchor_q == q and anchor_r == r
		end
		-- SurfacePassageBase:IsValidPlacement uses this exact vanilla predicate. Check it at
		-- every candidate before considering the Elevator's own construction footprint.
		if type(is_terrain_flat) == "function" and type(get_outline) == "function"
			and anchor and anchor.entity then
			local ok_outline, outline = pcall(get_outline, anchor.entity)
			if not ok_outline or not outline then return false, "entity outline unavailable" end
			local ok_flat, flat = pcall(is_terrain_flat, buildable, outline, center, angle or 0)
			if not ok_flat or flat ~= true then return false, "vanilla terrain-flat test failed" end
		end
		local level
		local failure_reason
		local function valid_hex(hq, hr)
			local ok_xy, hx, hy = pcall(hex_to_world, hq, hr)
			if not ok_xy or not map_point_in_bounds(map, hx, hy) then
				failure_reason = "footprint outside map"
				return false
			end
			local ok_z, z = pcall(buildable.GetZ, buildable, hq, hr)
			if not ok_z or z == nil or z == unbuildable_z then
				failure_reason = "unbuildable footprint hex"
				return false
			end
			if level == nil then
				level = z
			elseif z ~= level then
				failure_reason = "uneven buildable footprint"
				return false
			end
			local hex_point = point_fn(hx, hy)
			-- A live passage can make its own occupied footprint non-passable. When validating
			-- the coordinate it already occupies, buildability/flatness/normal plus the obstruction
			-- query (which ignores only that anchor) describe the underlying terrain without
			-- mistaking the passage itself for a terrain defect.
			if not anchor_at_candidate and type(terrain_api) == "table"
				and type(terrain_api.IsPassable) == "function" then
				local ok_passable, passable = pcall(terrain_api.IsPassable, map, hex_point)
				if not ok_passable or passable ~= true then
					failure_reason = "impassable footprint hex"
					return false
				end
			end
			local object_grid = map.object_hex_grid
			if object_grid and type(object_grid.GetBuildObstructions) == "function" then
				local ok_obstructions, obstructions = pcall(
					object_grid.GetBuildObstructions, object_grid, hq, hr)
				if not ok_obstructions then
					failure_reason = "obstruction query failed"
					return false
				end
				if type(obstructions) == "table" then
					for i = 1, #obstructions do
						local obstruction = obstructions[i]
						local follows_anchor = compatible_occupant(obstruction, anchor, map)
						if not follows_anchor then
							failure_reason = "blocked footprint hex"
							return false
						end
					end
				end
			end
			return true
		end
		local placement_shape = requested_shape
			or (map == surface_map and elevator_build_shape or elevator_shape)
		if placement_shape and type(validate_shape) == "function" then
			local ok, valid = pcall(validate_shape, placement_shape, center, angle or 0, valid_hex)
			if not ok then return false, "Elevator shape validation failed" end
			if valid ~= true then return false, failure_reason or "invalid Elevator footprint" end
			return true
		end
		local valid = valid_hex(q, r)
		return valid, valid and nil or failure_reason
	end

	-- Diagnostics only, never a placement input: footprint_buildable stops at the FIRST hex that
	-- refuses a candidate, which names the rule but not the shape of the defect. This walks the
	-- same Elevator footprint without early exit and reports every hex's decision inputs, so a
	-- refused exact transform image can be attributed to terrain (unbuildable/uneven/slope) or to
	-- a clearable object. Only called when the gated Elevator channel is on.
	local function describe_footprint(map, q, r, angle, anchor)
		local buildable = map and map.buildable
		local ok_world, x, y = pcall(hex_to_world, q, r)
		if not buildable or type(buildable.GetZ) ~= "function" or not ok_world then
			return "footprint description unavailable"
		end
		local parts = {}
		local function describe_hex(hq, hr)
			local entry = tostring(hq) .. ":" .. tostring(hr)
			local ok_xy, hx, hy = pcall(hex_to_world, hq, hr)
			if not ok_xy or not map_point_in_bounds(map, hx, hy) then
				parts[#parts + 1] = entry .. "=outside"
				return true
			end
			local ok_z, z = pcall(buildable.GetZ, buildable, hq, hr)
			local z_text = "?"
			if ok_z and z ~= nil then
				z_text = z == unbuildable_z and "UNBUILDABLE" or tostring(z)
			end
			local hex_point = point_fn(hx, hy)
			local passable_text = "?"
			if type(terrain_api) == "table" and type(terrain_api.IsPassable) == "function" then
				local ok_passable, passable = pcall(terrain_api.IsPassable, map, hex_point)
				if ok_passable then passable_text = tostring(passable) end
			end
			local normal_text = "?"
			if type(terrain_api) == "table" and type(terrain_api.GetTerrainNormal) == "function" then
				local ok_normal, normal = pcall(terrain_api.GetTerrainNormal, map, hex_point)
				local normal_z = ok_normal and normal and type(normal.z) == "function"
					and SafeCall(normal.z, normal) or nil
				if type(normal_z) == "number" then normal_text = tostring(normal_z) end
			end
			local blockers, first_blocker = 0, nil
			local object_grid = map.object_hex_grid
			if object_grid and type(object_grid.GetBuildObstructions) == "function" then
				local ok_obstructions, obstructions = pcall(
					object_grid.GetBuildObstructions, object_grid, hq, hr)
				if ok_obstructions and type(obstructions) == "table" then
					for oi = 1, #obstructions do
						local obstruction = obstructions[oi]
						local follows_anchor = compatible_occupant(obstruction, anchor, map)
						if not follows_anchor then
							blockers = blockers + 1
							first_blocker = first_blocker or tostring(obstruction and obstruction.class)
						end
					end
				end
			end
			parts[#parts + 1] = entry .. "=z" .. z_text .. ",pass" .. passable_text
				.. ",nz" .. normal_text .. ",blk" .. tostring(blockers)
				.. (first_blocker and ("(" .. first_blocker .. ")") or "")
			return true
		end
		local placement_shape = map == surface_map and elevator_build_shape or elevator_shape
		if placement_shape and type(validate_shape) == "function" then
			pcall(validate_shape, placement_shape, point_fn(x, y), angle or 0, describe_hex)
		else
			describe_hex(q, r)
		end
		return table.concat(parts, " ")
	end

	local function registered_shape(obj, map)
		local is_valid = Global("IsValid")
		if not obj or not map or not map.object_hex_grid
			or (type(is_valid) == "function" and is_valid(obj) ~= true)
			or type(obj.handle) ~= "number" or obj.handle <= 0
			or type(obj.GetShapePoints) ~= "function" then return nil, false end
		local ok_shape, shape = pcall(obj.GetShapePoints, obj)
		if not ok_shape or not shape then return nil, false end
		local get_list = Global("HexGridShapeGetObjectList")
		if type(get_list) ~= "function" then return shape, nil end
		local ok_list, list = pcall(get_list, map.object_hex_grid, obj, shape)
		if not ok_list or type(list) ~= "table" then return shape, nil end
		for i = 1, #list do
			if list[i] == obj then return shape, true end
		end
		return shape, false
	end

	-- A standalone action-FX carrier is a FREE map object: an ActionFXParticles preset without
	-- `Attach` (the stock `Revealed` FX Particles_1LtXWp8i is one) places its ParSystem at
	-- `actor pose + preset offset` with the actor's angle and never parents it to the actor, so
	-- nothing carries it when that actor is moved afterwards. Vanilla never moves an actor after
	-- its reveal FX is played; this planner does, which left two expanded surface carriers stranded
	-- ~8000 wu from entrance #1 while the entrance kept none (iteration 029 evidence:
	-- _ralph/runs/full-object-parity/artifacts/run_iter029_parsystem/parsystem_verdict.md).
	--
	-- Carry them with the object they sit on. Eligibility is deliberately narrow so nothing else
	-- can be displaced: a live PARENTLESS ParSystem with no source record in EITHER namespace (the
	-- mod's own stretched copies always carry one) sitting on exactly that object's pre-move XY.
	-- Collect into a Lua list first -- moving objects inside MapForEach is unsafe.
	local fx_carriers_moved = 0
	local fx_carrier_index_by_map = {}
	local function fx_carrier_key(x, y)
		return tostring(x) .. "," .. tostring(y)
	end
	local function finite_z(value)
		if type(value) ~= "number" then return nil end
		-- The engine's invalid-Z sentinel is max_int; only a real height may be offset.
		if value <= -1000000000 or value >= 1000000000 then return nil end
		return value
	end
	local function fx_carrier_bucket(by_xy, x, y)
		local key = fx_carrier_key(x, y)
		local list = by_xy[key]
		if not list then
			list = {}
			by_xy[key] = list
		end
		return list
	end
	local function build_fx_carrier_index(map)
		local by_xy = {}
		fx_carrier_index_by_map[map] = by_xy
		if not map or type(map.MapForEach) ~= "function" then return by_xy end
		local carriers = {}
		pcall(map.MapForEach, map, "map", "ParSystem", function(obj)
			carriers[#carriers + 1] = obj
		end)
		for i = 1, #carriers do
			local obj = carriers[i]
			if IsLiveGameObject(obj)
				and type(obj.SuperBigMapNativeSourceX) ~= "number"
				and type(obj.SuperBigMapProvenanceX) ~= "number"
				and (type(obj.GetParent) ~= "function" or SafeCall(obj.GetParent, obj) == nil) then
				local cx, cy = PointXY(ObjectPosition(obj))
				if type(cx) == "number" and type(cy) == "number" then
					local list = fx_carrier_bucket(by_xy, cx, cy)
					list[#list + 1] = obj
				end
			end
		end
		return by_xy
	end
	local function carry_fx_carriers(map, old_x, old_y, old_z, new_x, new_y, new_z)
		local by_xy = fx_carrier_index_by_map[map] or build_fx_carrier_index(map)
		local key = fx_carrier_key(old_x, old_y)
		local list = by_xy[key]
		if not list then return 0 end
		by_xy[key] = nil
		local moved = 0
		for i = 1, #list do
			local obj = list[i]
			local cx, cy, cz
			if IsLiveGameObject(obj) and type(obj.SetPos) == "function" then
				local pos = ObjectPosition(obj)
				cx, cy = PointXY(pos)
				cz = (pos and type(pos.z) == "function") and finite_z(SafeCall(pos.z, pos)) or nil
			end
			if type(cx) == "number" and type(cy) == "number" then
				local tx, ty = cx + (new_x - old_x), cy + (new_y - old_y)
				local destination
				if cz and old_z and new_z then
					-- Keep the preset's own vertical offset above the actor on the new terrain.
					destination = point_fn(tx, ty, new_z + (cz - old_z))
				else
					destination = point_fn(tx, ty)
					if type(destination.SetTerrainZ) == "function" then
						local ok_z, snapped = pcall(destination.SetTerrainZ, destination, map)
						if ok_z and snapped then destination = snapped end
					end
				end
				if pcall(obj.SetPos, obj, destination) then
					moved = moved + 1
					local dest = fx_carrier_bucket(by_xy, tx, ty)
					dest[#dest + 1] = obj
				end
			end
		end
		fx_carriers_moved = fx_carriers_moved + moved
		return moved
	end

	local function move_object(obj, map, x, y)
		if not IsLiveGameObject(obj) or type(obj.SetPos) ~= "function" then return false end
		local before_pos = ObjectPosition(obj)
		local before_x, before_y = PointXY(before_pos)
		local before_z = (before_pos and type(before_pos.z) == "function")
			and finite_z(SafeCall(before_pos.z, before_pos)) or nil
		local destination = point_fn(x, y)
		if type(destination.SetTerrainZ) == "function" then
			local ok_z, snapped = pcall(destination.SetTerrainZ, destination, map)
			if ok_z and snapped then destination = snapped end
		end
		local shape, registered = registered_shape(obj, map)
		if shape and registered == nil then return false end
		local remove_shape = Global("HexGridShapeRemoveObject")
		local add_shape = Global("HexGridShapeAddObject")
		if shape and (type(add_shape) ~= "function"
			or (registered and type(remove_shape) ~= "function")) then
			return false
		end
		local remove_ok = true
		if shape and registered and type(remove_shape) == "function" then
			remove_ok = pcall(remove_shape, map.object_hex_grid, obj, shape)
		end
		local ok_set = pcall(obj.SetPos, obj, destination)
		local add_ok = true
		-- The list check makes removal safe. A shaped object that was absent from the grid still needs
		-- one registration at its final position so Elevator snapping sees the visible anchor.
		if shape and type(add_shape) == "function" then
			add_ok = pcall(add_shape, map.object_hex_grid, obj, shape)
		end
		if ok_set and type(before_x) == "number" and type(before_y) == "number" then
			local after_pos = ObjectPosition(obj)
			local after_x, after_y = PointXY(after_pos)
			local after_z = (after_pos and type(after_pos.z) == "function")
				and finite_z(SafeCall(after_pos.z, after_pos)) or nil
			if type(after_x) == "number" and type(after_y) == "number"
				and (after_x ~= before_x or after_y ~= before_y) then
				carry_fx_carriers(map, before_x, before_y, before_z, after_x, after_y, after_z)
			end
		end
		return remove_ok and ok_set and add_ok
	end

	-- Reserve a naturally valid surface footprint without rewriting its terrain. Re-flattening an
	-- already buildable site can change its surrounding buildable-zone boundaries on the final
	-- native rebuild (notably at cliff edges). Actual Elevator construction owns its flattening.
	-- Underground still needs the native spawn-pad preparation at its authoritative destination.
	-- This is deliberately not a placement fallback: footprint_buildable must accept the untouched
	-- terrain first, and a failed native preparation aborts the transaction.
	local function prepare_passage_pad(anchor, map, x, y)
		local pad_shape = map == surface_map and surface_pad_shape or elevator_shape
		if not pad_shape or type(flatten_build_shape) ~= "function" then
			return false, "vanilla passage-pad preparation unavailable"
		end
		if map_of(anchor) ~= map then return false, "passage anchor belongs to another map" end
		local ok_hex, q, r = pcall(world_to_hex, point_fn(x, y))
		if not ok_hex then return false, "passage pad hex unavailable" end
		local angle = type(anchor.GetAngle) == "function" and SafeCall(anchor.GetAngle, anchor) or 0
		local valid, reason = footprint_buildable(map, q, r, angle, anchor, pad_shape)
		if not valid then
			return false, "refusing to flatten invalid Elevator footprint: " .. tostring(reason)
		end
		if map == surface_map then
			anchor.SuperBigMapPassagePadPrepared = true
			return true
		end
		local ok_flatten, flatten_result = pcall(
			flatten_build_shape, pad_shape, anchor, "flatten unbuildable")
		if not ok_flatten then
			return false, "vanilla passage-pad preparation failed: " .. tostring(flatten_result)
		end
		-- FlattenTerrainInBuildShape changes the ground, not the object's stored Z. Re-snap and
		-- re-register the passage at the same committed hex so visuals, collision, and the object
		-- grid all observe the prepared terrain from the first frame.
		if not move_object(anchor, map, x, y) then
			return false, "prepared passage could not be re-snapped"
		end
		anchor.SuperBigMapPassagePadPrepared = true
		return true
	end

	local function clear_passage_obstructions(anchor, map, x, y)
		local clear = Global("ClearObstructions")
		if type(clear) ~= "function" or not elevator_shape then
			return false, "vanilla passage obstruction clearance unavailable"
		end
		local pos = point_fn(x, y)
		if type(pos.SetTerrainZ) == "function" then
			local ok_z, snapped = pcall(pos.SetTerrainZ, pos, map)
			if ok_z and snapped then pos = snapped end
		end
		local angle = type(anchor.GetAngle) == "function" and SafeCall(anchor.GetAngle, anchor) or 0
		local ok, result = pcall(clear, map, pos, angle, map.obj_prefab_marker, nil, elevator_shape)
		return ok, ok and nil or tostring(result)
	end

	local function is_elevator_site(obj)
		if not IsKindOfSafe(obj, "ConstructionSite") then return false end
		local class_name = obj.building_class or obj.template_name
		if type(obj.GetBuildingClass) == "function" then
			local ok, value = pcall(obj.GetBuildingClass, obj)
			if ok and type(value) == "string" then class_name = value end
		end
		return class_name == "Elevator" or IsKindOfSafe(obj.building_class_proto, "ElevatorBase")
	end

	-- Passage planning used to perform a complete CObject traversal for every endpoint of every
	-- linked pair. On an expanded surface that means four full object scans merely to discover the
	-- handful of indicator/site objects attached to two passages. Build one dependency index per map
	-- and retain the exact same per-pair move order. This changes neither the dependency predicates
	-- nor their destination coordinates; it only removes repeated enumeration.
	local dependency_anchors_by_map = {}
	local dependant_index_by_map = {}
	local dependant_scan_stats = { scans = 0, objects = 0, matches = 0 }
	local function build_dependant_index(map)
		local by_anchor = {}
		local anchors = dependency_anchors_by_map[map] or {}
		for i = 1, #anchors do by_anchor[anchors[i]] = {} end
		if map and type(map.MapForEach) == "function" and #anchors > 0 then
			dependant_scan_stats.scans = dependant_scan_stats.scans + 1
			pcall(map.MapForEach, map, "map", "CObject", function(obj)
				if not obj then return end
				dependant_scan_stats.objects = dependant_scan_stats.objects + 1
				for i = 1, #anchors do
					local anchor = anchors[i]
					if obj ~= anchor then
						local exact = (IsKindOfSafe(obj, "ElevatorBase") or is_elevator_site(obj))
							and (obj.passage == anchor or obj.other == anchor
								or obj.linked_obj == anchor
								or obj.SuperBigMapDeferredElevatorPassage == anchor)
						local relative = obj.spawner == anchor or obj.passage == anchor
							or (obj.tunnel_marker and obj.tunnel_marker.spawner == anchor)
						if exact or relative then
							local list = by_anchor[anchor]
							list[#list + 1] = { object = obj, exact = exact == true }
							dependant_scan_stats.matches = dependant_scan_stats.matches + 1
						end
					end
				end
			end)
		end
		dependant_index_by_map[map] = by_anchor
		return by_anchor
	end
	local function move_dependants(map, anchor, old_x, old_y, new_x, new_y)
		local moved = 0
		if not map or not anchor then return moved end
		local by_anchor = dependant_index_by_map[map] or build_dependant_index(map)
		local dependants = by_anchor and by_anchor[anchor] or nil
		for i = 1, #(dependants or {}) do
			local entry = dependants[i]
			local obj = entry.object
			local x, y = new_x, new_y
			if not entry.exact then
				local pos = ObjectPosition(obj)
				local ox, oy = PointXY(pos)
				if type(ox) == "number" and type(oy) == "number" then
					x, y = ox + (new_x - old_x), oy + (new_y - old_y)
				else
					obj = nil
				end
			end
			if obj and move_object(obj, map, x, y) then moved = moved + 1 end
		end
		return moved
	end

	local stats = {
		pairs = 0, exact = 0, fallback = 0, moved_dependants = 0, checked = 0,
		mode = source_bootstrap and "source bootstrap" or "deferred final validation",
		locked = 0, surface_moves = 0,
	}
	local seen = {}
	local linked_pairs = {}
	if type(underground_map.MapForEach) == "function" then
		pcall(underground_map.MapForEach, underground_map, "map", "ElevatorPassage", function(anchor)
			local surface_anchor = anchor and anchor.other
			if IsLiveGameObject(anchor) and IsLiveGameObject(surface_anchor)
				and surface_anchor.other == anchor and map_of(surface_anchor) == surface_map
				and (options.only_unprepared_surface ~= true or surface_anchor.SuperBigMapPassagePadPrepared ~= true)
				and not seen[anchor] then
				seen[anchor], seen[surface_anchor] = true, true
				linked_pairs[#linked_pairs + 1] = { underground = anchor, surface = surface_anchor }
			end
		end)
	end
	if #linked_pairs == 0 then
		return false, { error = "no linked ElevatorPassage pairs found", pairs = 0 }
	end
	for i = 1, #linked_pairs do
		local pair = linked_pairs[i]
		local underground_list = dependency_anchors_by_map[underground_map]
		if not underground_list then
			underground_list = {}
			dependency_anchors_by_map[underground_map] = underground_list
		end
		underground_list[#underground_list + 1] = pair.underground
		local surface_list = dependency_anchors_by_map[surface_map]
		if not surface_list then
			surface_list = {}
			dependency_anchors_by_map[surface_map] = surface_list
		end
		surface_list[#surface_list + 1] = pair.surface
	end

	local source_width_tiles = tonumber(underground_map.SuperBigMapGeneratorWidthTiles)
		or tonumber(underground_map.SuperBigMapSourceWidthTiles)
	local source_height_tiles = tonumber(underground_map.SuperBigMapGeneratorHeightTiles)
		or tonumber(underground_map.SuperBigMapSourceHeightTiles)
	local desired_width_tiles = tonumber(underground_map.SuperBigMapDesiredWidthTiles)
	local desired_height_tiles = tonumber(underground_map.SuperBigMapDesiredHeightTiles)
	local function expansion_ratio(final_extent, source_extent)
		final_extent, source_extent = tonumber(final_extent), tonumber(source_extent)
		if final_extent and source_extent and source_extent > 0 and final_extent > source_extent then
			-- The engine Lua runtime preserves integer division when both operands are integers
			-- (8192 / 6144 becomes 1). Promote the numerator exactly as the terrain stretch does.
			return (final_extent + 0.0) / source_extent
		end
		return nil
	end
	local scale_x = expansion_ratio(desired_width_tiles, source_width_tiles)
	local scale_y = expansion_ratio(desired_height_tiles, source_height_tiles)
	local scale_x_source = scale_x and "underground tile metadata" or nil
	local scale_y_source = scale_y and "underground tile metadata" or nil
	-- The passage bootstrap runs inside the deliberately source-sized underground view. Some
	-- engine builds replace per-map generation markers during Proc_ResolveBuildable even though
	-- the backing markers and MainMap metadata remain authoritative. Resolve each axis from any
	-- exact live representation of the same geometry; no constant or scenario value is involved.
	if not scale_x then
		scale_x = expansion_ratio(surface_map.SuperBigMapDesiredWidthTiles,
			surface_map.SuperBigMapGeneratorWidthTiles or surface_map.SuperBigMapSourceWidthTiles)
		scale_x_source = scale_x and "surface tile metadata" or nil
	end
	if not scale_y then
		scale_y = expansion_ratio(surface_map.SuperBigMapDesiredHeightTiles,
			surface_map.SuperBigMapGeneratorHeightTiles or surface_map.SuperBigMapSourceHeightTiles)
		scale_y_source = scale_y and "surface tile metadata" or nil
	end
	if not scale_x then
		scale_x = expansion_ratio(underground_map.SuperBigMapExpandedWorldWidth,
			underground_map.Width or underground_map.SuperBigMapGeneratorWidth)
		scale_x_source = scale_x and "underground live backing/source world extents" or nil
	end
	if not scale_y then
		scale_y = expansion_ratio(underground_map.SuperBigMapExpandedWorldHeight,
			underground_map.Height or underground_map.SuperBigMapGeneratorHeight)
		scale_y_source = scale_y and "underground live backing/source world extents" or nil
	end
	EntranceAudit("PASSAGE_PLAN_SCALE_RESOLVED", {
		mode = source_bootstrap and "source bootstrap" or "deferred final validation",
		scale_x = scale_x, scale_y = scale_y,
		scale_x_source = scale_x_source, scale_y_source = scale_y_source,
		underground_generator_tiles = tostring(underground_map.SuperBigMapGeneratorWidthTiles)
			.. "x" .. tostring(underground_map.SuperBigMapGeneratorHeightTiles),
		underground_source_tiles = tostring(underground_map.SuperBigMapSourceWidthTiles)
			.. "x" .. tostring(underground_map.SuperBigMapSourceHeightTiles),
		underground_desired_tiles = tostring(underground_map.SuperBigMapDesiredWidthTiles)
			.. "x" .. tostring(underground_map.SuperBigMapDesiredHeightTiles),
		underground_live_world = tostring(underground_map.Width)
			.. "x" .. tostring(underground_map.Height),
		underground_expanded_world = tostring(underground_map.SuperBigMapExpandedWorldWidth)
			.. "x" .. tostring(underground_map.SuperBigMapExpandedWorldHeight),
	}, underground_map)
	if source_bootstrap and (not scale_x or not scale_y or scale_x <= 1 or scale_y <= 1) then
		return false, {
			error = "source/final passage scale unavailable",
			pairs = 0, scale_x = scale_x, scale_y = scale_y,
		}
	end

	local function scaled_final_hex(source_q, source_r)
		local ok_source, source_x, source_y = pcall(hex_to_world, source_q, source_r)
		if not ok_source or type(source_x) ~= "number" or type(source_y) ~= "number" then
			return nil
		end
		local raw_x = math.floor(source_x * scale_x + 0.5)
		local raw_y = math.floor(source_y * scale_y + 0.5)
		local ok_hex, final_q, final_r = pcall(world_to_hex, point_fn(raw_x, raw_y))
		if not ok_hex or type(final_q) ~= "number" or type(final_r) ~= "number" then
			return nil
		end
		local ok_final, final_x, final_y = pcall(hex_to_world, final_q, final_r)
		if not ok_final or type(final_x) ~= "number" or type(final_y) ~= "number" then
			return nil
		end
		return {
			source_q = source_q, source_r = source_r, source_x = source_x, source_y = source_y,
			final_q = final_q, final_r = final_r, final_x = final_x, final_y = final_y,
		}
	end

	-- Inverse of `scaled_final_hex`, for validity queries only: which SOURCE hex does a final hex come
	-- from. The final surface commitment runs while the underground map still presents its UN-STRETCHED
	-- source content on the resized canvas (the underground stretch is a later pipeline step), so a
	-- candidate hex's underground validity has to be asked of its source pre-image. The stretch is a
	-- similarity transform, so the same hex-count Elevator footprint covers 1/scale LESS real area after
	-- the stretch than the pre-image query inspects: asking on the source grid is the conservative side.
	local function source_preimage_hex(final_q, final_r)
		if not scale_x or not scale_y or scale_x <= 0 or scale_y <= 0 then return nil end
		local ok_world, final_x, final_y = pcall(hex_to_world, final_q, final_r)
		if not ok_world or type(final_x) ~= "number" or type(final_y) ~= "number" then return nil end
		local ok_hex, source_q, source_r = pcall(world_to_hex, point_fn(
			math.floor(final_x / scale_x + 0.5), math.floor(final_y / scale_y + 0.5)))
		if not ok_hex or type(source_q) ~= "number" or type(source_r) ~= "number" then return nil end
		return source_q, source_r
	end

	local function stamp_plan(anchor, plan, endpoint_q, endpoint_r, endpoint_x, endpoint_y)
		anchor.SuperBigMapCommittedPassageLocked = true
		anchor.SuperBigMapCommittedPassageSourceQ = plan.source_q
		anchor.SuperBigMapCommittedPassageSourceR = plan.source_r
		anchor.SuperBigMapCommittedPassageSourceX = plan.source_x
		anchor.SuperBigMapCommittedPassageSourceY = plan.source_y
		-- The stretched image of the underground twin's authored hex: the pair's glue anchor, and the
		-- destination the underground endpoint's deferred final alignment moves to. BOTH endpoints
		-- record it, so the surface endpoint's own committed coordinate below states its ring distance
		-- from the anchor -- zero whenever the anchor hex itself takes the Elevator footprint.
		anchor.SuperBigMapTrueUndergroundPassageQ = plan.final_q
		anchor.SuperBigMapTrueUndergroundPassageR = plan.final_r
		anchor.SuperBigMapTrueUndergroundPassageX = plan.final_x
		anchor.SuperBigMapTrueUndergroundPassageY = plan.final_y
		anchor.SuperBigMapCommittedPassageQ = endpoint_q or plan.final_q
		anchor.SuperBigMapCommittedPassageR = endpoint_r or plan.final_r
		anchor.SuperBigMapCommittedPassageX = endpoint_x or plan.final_x
		anchor.SuperBigMapCommittedPassageY = endpoint_y or plan.final_y
	end

	local directions = {
		{ 1, 0 }, { 1, -1 }, { 0, -1 },
		{ -1, 0 }, { -1, 1 }, { 0, 1 },
	}
	local function nearest_on_hex_rings(center_q, center_r, predicate, first_radius, max_radius)
		for radius = first_radius or 0, max_radius or 0 do
			if radius == 0 then
				if predicate(center_q, center_r) then return center_q, center_r, 0 end
			else
				local candidate_q, candidate_r = center_q - radius, center_r + radius
				for side = 1, 6 do
					local direction = directions[side]
					for _ = 1, radius do
						if predicate(candidate_q, candidate_r) then
							return candidate_q, candidate_r, radius
						end
						candidate_q = candidate_q + direction[1]
						candidate_r = candidate_r + direction[2]
					end
				end
			end
		end
		return nil
	end

	for i = 1, #linked_pairs do
		local pair = linked_pairs[i]
		local underground_anchor, surface_anchor = pair.underground, pair.surface
		local underground_pos, surface_pos = ObjectPosition(underground_anchor), ObjectPosition(surface_anchor)
		local ux, uy = PointXY(underground_pos)
		local sx, sy = PointXY(surface_pos)
		if type(ux) ~= "number" or type(uy) ~= "number"
			or type(sx) ~= "number" or type(sy) ~= "number" then
			return false, { error = "linked passage position unavailable", pairs = stats.pairs }
		end
		local ok_hex, origin_q, origin_r = pcall(world_to_hex, point_fn(ux, uy))
		if not ok_hex or type(origin_q) ~= "number" or type(origin_r) ~= "number" then
			return false, { error = "underground passage hex unavailable", pairs = stats.pairs }
		end
		local underground_angle = type(underground_anchor.GetAngle) == "function"
			and SafeCall(underground_anchor.GetAngle, underground_anchor) or 0
		local surface_angle = type(surface_anchor.GetAngle) == "function"
			and SafeCall(surface_anchor.GetAngle, surface_anchor) or 0
		if (tonumber(surface_map.hex_width) or 0) <= 0
			or (tonumber(underground_map.hex_width) or 0) <= 0 then
			return false, { error = "map hex dimensions unavailable", pairs = stats.pairs }
		end
		local surface_final_commit = source_bootstrap and options.prepare_surface_pad == true
		local committed = underground_anchor.SuperBigMapCommittedPassageLocked == true
			and surface_anchor.SuperBigMapCommittedPassageLocked == true
		-- CO-LOCATION INPUT: this pair's own vanilla SURFACE coordinate. The lightweight bootstrap is
		-- the only moment the surface endpoint still stands exactly where vanilla put it (it is
		-- committed into the expanded domain further down), so record its source hex once here and
		-- never overwrite it; the final surface commitment transforms it into the pair's natural hex.
		if source_bootstrap and not surface_final_commit
			and tonumber(surface_anchor.SuperBigMapPassageSurfaceSourceQ) == nil then
			local ok_surface_hex, vanilla_surface_q, vanilla_surface_r =
				pcall(world_to_hex, point_fn(sx, sy))
			if not ok_surface_hex or type(vanilla_surface_q) ~= "number"
				or type(vanilla_surface_r) ~= "number" then
				return false, { error = "vanilla surface passage hex unavailable", pairs = stats.pairs }
			end
			surface_anchor.SuperBigMapPassageSurfaceSourceQ = vanilla_surface_q
			surface_anchor.SuperBigMapPassageSurfaceSourceR = vanilla_surface_r
			surface_anchor.SuperBigMapPassageSurfaceSourceX = sx
			surface_anchor.SuperBigMapPassageSurfaceSourceY = sy
		end
		local plan
		if source_bootstrap then
			local source_q = surface_final_commit
				and tonumber(underground_anchor.SuperBigMapCommittedPassageSourceQ) or origin_q
			local source_r = surface_final_commit
				and tonumber(underground_anchor.SuperBigMapCommittedPassageSourceR) or origin_r
			if type(source_q) ~= "number" or type(source_r) ~= "number" then
				return false, { error = "true underground source hex unavailable", pairs = stats.pairs }
			end
			plan = scaled_final_hex(source_q, source_r)
		else
			if not committed then
				return false, { error = "final underground alignment has no committed plan", pairs = stats.pairs }
			end
			plan = {
				source_q = tonumber(underground_anchor.SuperBigMapCommittedPassageSourceQ),
				source_r = tonumber(underground_anchor.SuperBigMapCommittedPassageSourceR),
				source_x = tonumber(underground_anchor.SuperBigMapCommittedPassageSourceX),
				source_y = tonumber(underground_anchor.SuperBigMapCommittedPassageSourceY),
				final_q = tonumber(underground_anchor.SuperBigMapTrueUndergroundPassageQ)
					or tonumber(underground_anchor.SuperBigMapCommittedPassageQ),
				final_r = tonumber(underground_anchor.SuperBigMapTrueUndergroundPassageR)
					or tonumber(underground_anchor.SuperBigMapCommittedPassageR),
				final_x = tonumber(underground_anchor.SuperBigMapTrueUndergroundPassageX)
					or tonumber(underground_anchor.SuperBigMapCommittedPassageX),
				final_y = tonumber(underground_anchor.SuperBigMapTrueUndergroundPassageY)
					or tonumber(underground_anchor.SuperBigMapCommittedPassageY),
			}
		end
		if not plan or type(plan.final_q) ~= "number" or type(plan.final_r) ~= "number"
			or type(plan.final_x) ~= "number" or type(plan.final_y) ~= "number" then
			return false, { error = "true underground passage transform unavailable", pairs = stats.pairs }
		end

		local surface_q, surface_r, surface_x, surface_y = plan.final_q, plan.final_r,
			plan.final_x, plan.final_y
		local surface_radius = 0
		local search_algorithm = "exact transformed underground hex"
		if surface_final_commit then
			-- GLUE RULE (task gate `entrances-glued`): the surface endpoint belongs on the STRETCHED
			-- IMAGE OF ITS UNDERGROUND TWIN -- `plan.final_*`, computed above from the twin's own
			-- authored `SurfacePassageMarker` hex. Vanilla's surface coordinate is never a placement
			-- input here: FindPassageSpawnPos rejects candidates and after 12 attempts falls back to
			-- GetRandomPassableAroundOnMap / GetRandomPassable, which can drop the surface endpoint
			-- anywhere on the map (measured at 14N134W: 170,000 wu from its twin). When the twin's
			-- image cannot take the complete Elevator footprint, the surface endpoint -- and only it --
			-- walks outward hex ring by hex ring to the nearest hex that can; the underground endpoint
			-- keeps the image of its own authored marker, which is the anchor this rule glues to.
			local anchor_q, anchor_r = plan.final_q, plan.final_r
			local anchor_x, anchor_y = plan.final_x, plan.final_y
			local surface_rejections = {}
			local anchor_surface_reason
			-- Each candidate gets its own footprint_buildable call, so its reference Z is established
			-- from the candidate's own first footprint hex instead of the first hex ever probed.
			local function surface_candidate(q, r)
				stats.checked = stats.checked + 1
				local surface_valid, surface_reason = footprint_buildable(
					surface_map, q, r, surface_angle, surface_anchor)
				if not surface_valid then
					local key = "surface " .. tostring(surface_reason)
					surface_rejections[key] = (surface_rejections[key] or 0) + 1
					if q == anchor_q and r == anchor_r then
						anchor_surface_reason = tostring(surface_reason)
					end
					return false
				end
				return true
			end
			-- Audit only, never a placement input. The underground endpoint does not move with the
			-- surface any more, so its validity cannot veto a surface candidate; it is recorded through
			-- the candidate's source pre-image because the underground map still presents un-stretched
			-- content while this commitment runs.
			local function underground_verdict(q, r)
				local pre_q, pre_r = source_preimage_hex(q, r)
				if pre_q == nil then return nil, "underground pre-image hex unavailable" end
				local valid, reason = footprint_buildable(
					underground_map, pre_q, pre_r, underground_angle, underground_anchor)
				return valid == true, reason, pre_q, pre_r
			end
			-- Audit only: where vanilla's own surface endpoint would have landed, so each run's record
			-- still shows how far this rule moved the endpoint away from the vanilla fallback.
			local vanilla_surface_q = tonumber(surface_anchor.SuperBigMapPassageSurfaceSourceQ)
			local vanilla_surface_r = tonumber(surface_anchor.SuperBigMapPassageSurfaceSourceR)
			local vanilla_image = type(vanilla_surface_q) == "number"
				and type(vanilla_surface_r) == "number"
				and scaled_final_hex(vanilla_surface_q, vanilla_surface_r) or nil
			local function rejection_histogram()
				local summary = {}
				for reason, count in pairs(surface_rejections) do
					summary[#summary + 1] = reason .. " x" .. tostring(count)
				end
				table.sort(summary)
				return table.concat(summary, "; ")
			end
			local anchor_underground_valid, anchor_underground_reason,
				anchor_preimage_q, anchor_preimage_r = underground_verdict(anchor_q, anchor_r)
			surface_q, surface_r = anchor_q, anchor_r
			surface_x, surface_y = anchor_x, anchor_y
			search_algorithm = "stretched image of the underground twin hex"
			if not surface_candidate(surface_q, surface_r) then
				-- Nearest-first ring walk: the FIRST hex whose complete surface footprint is accepted
				-- is by construction the minimum-distance relocation around the twin's image.
				surface_q, surface_r, surface_radius = nearest_on_hex_rings(
					anchor_q, anchor_r, surface_candidate, 1,
					math.max(tonumber(surface_map.hex_width) or 0,
						tonumber(surface_map.hex_height) or 0))
				if surface_q == nil then
					return false, { error = "no valid surface hex near the stretched underground image",
						pairs = stats.pairs, checked = stats.checked }
				end
				local ok_surface_world
				ok_surface_world, surface_x, surface_y = pcall(hex_to_world, surface_q, surface_r)
				if not ok_surface_world then
					return false, { error = "relocated surface hex world coordinate unavailable",
						pairs = stats.pairs }
				end
				search_algorithm = "nearest fitting surface hex by outward ring walk from the twin image"
				EntranceAudit("PASSAGE_PLAN_SURFACE_EXACT_REJECTED", {
					pair = i,
					exact_q = anchor_q, exact_r = anchor_r,
					exact_x = anchor_x, exact_y = anchor_y,
					exact_reason = anchor_surface_reason,
					exact_surface_reason = anchor_surface_reason,
					committed_q = surface_q, committed_r = surface_r,
					committed_x = surface_x, committed_y = surface_y,
					committed_radius = surface_radius,
					delta_x = surface_x - anchor_x, delta_y = surface_y - anchor_y,
					surface_angle = surface_angle,
					candidates_rejected = rejection_histogram(),
					exact_footprint = EntranceAuditEnabled()
						and describe_footprint(surface_map, anchor_q, anchor_r,
							surface_angle, surface_anchor) or nil,
					committed_footprint = EntranceAuditEnabled()
						and describe_footprint(surface_map, surface_q, surface_r,
							surface_angle, surface_anchor) or nil,
					exact_underground_footprint = EntranceAuditEnabled() and anchor_preimage_q
						and describe_footprint(underground_map, anchor_preimage_q, anchor_preimage_r,
							underground_angle, underground_anchor) or nil,
				}, underground_map)
			end
			local drift_x, drift_y = surface_x - anchor_x, surface_y - anchor_y
			local drift_dq, drift_dr = surface_q - anchor_q, surface_r - anchor_r
			EntranceAudit("PASSAGE_PLAN_GLUED", {
				pair = i,
				algorithm = search_algorithm,
				radius = surface_radius,
				vanilla_surface_q = vanilla_surface_q, vanilla_surface_r = vanilla_surface_r,
				vanilla_surface_image_q = vanilla_image and vanilla_image.final_q,
				vanilla_surface_image_r = vanilla_image and vanilla_image.final_r,
				vanilla_underground_x = plan.source_x, vanilla_underground_y = plan.source_y,
				twin_image_q = anchor_q, twin_image_r = anchor_r,
				twin_image_x = anchor_x, twin_image_y = anchor_y,
				twin_image_surface_reason = anchor_surface_reason,
				twin_image_underground_valid = anchor_underground_valid,
				twin_image_underground_reason = anchor_underground_reason,
				twin_preimage_q = anchor_preimage_q, twin_preimage_r = anchor_preimage_r,
				surface_q = surface_q, surface_r = surface_r,
				surface_x = surface_x, surface_y = surface_y,
				drift_x = drift_x, drift_y = drift_y,
				drift_wu = math.floor(math.sqrt(drift_x * drift_x + drift_y * drift_y) + 0.5),
				drift_hexes = math.max(math.abs(drift_dq), math.abs(drift_dr),
					math.abs(drift_dq + drift_dr)),
				candidates_checked = stats.checked,
			}, underground_map)
			-- The glue rule allows a nonzero ring distance only with a recorded validity reason, so
			-- the reason must survive the run whether or not the gated Elevator audit channel is on.
			-- Keep it on the surface map beside the other generation reports; the footprint
			-- descriptions cost at most two extra walks per pair and only when the anchor is refused.
			local glue_report = surface_map.SuperBigMapPassageGlueReport
			if type(glue_report) ~= "table" or i == 1 then
				glue_report = {}
				surface_map.SuperBigMapPassageGlueReport = glue_report
			end
			glue_report[#glue_report + 1] = {
				pair = i,
				algorithm = search_algorithm,
				ring_distance = surface_radius,
				glued = surface_radius == 0,
				twin_image_q = anchor_q, twin_image_r = anchor_r,
				twin_image_x = anchor_x, twin_image_y = anchor_y,
				twin_preimage_q = anchor_preimage_q, twin_preimage_r = anchor_preimage_r,
				twin_image_surface_reason = anchor_surface_reason or "accepted",
				twin_image_underground_valid = anchor_underground_valid,
				twin_image_underground_reason = anchor_underground_reason,
				surface_q = surface_q, surface_r = surface_r,
				surface_x = surface_x, surface_y = surface_y,
				surface_angle = surface_angle,
				vanilla_surface_q = vanilla_surface_q, vanilla_surface_r = vanilla_surface_r,
				vanilla_surface_image_q = vanilla_image and vanilla_image.final_q,
				vanilla_surface_image_r = vanilla_image and vanilla_image.final_r,
				drift_wu = math.floor(math.sqrt(drift_x * drift_x + drift_y * drift_y) + 0.5),
				candidates_checked = stats.checked,
				candidates_rejected = rejection_histogram(),
				twin_image_footprint = EntranceAuditEnabled() and anchor_surface_reason
					and describe_footprint(surface_map, anchor_q, anchor_r,
						surface_angle, surface_anchor) or nil,
				committed_footprint = EntranceAuditEnabled() and anchor_surface_reason
					and describe_footprint(surface_map, surface_q, surface_r,
						surface_angle, surface_anchor) or nil,
			}
			-- `plan.final_*` is deliberately NOT overwritten with the surface hex: the underground
			-- endpoint's deferred final alignment must still move it to the image of its authored
			-- marker, so a relocated surface endpoint records a ring distance instead of dragging
			-- its twin off that marker.
		elseif not source_bootstrap then
			surface_q = tonumber(surface_anchor.SuperBigMapCommittedPassageQ)
			surface_r = tonumber(surface_anchor.SuperBigMapCommittedPassageR)
			surface_x = tonumber(surface_anchor.SuperBigMapCommittedPassageX)
			surface_y = tonumber(surface_anchor.SuperBigMapCommittedPassageY)
			if type(surface_q) ~= "number" or type(surface_r) ~= "number"
				or type(surface_x) ~= "number" or type(surface_y) ~= "number" then
				return false, { error = "committed surface endpoint unavailable", pairs = stats.pairs }
			end
			search_algorithm = "immutable surface commitment and true underground hex"
			surface_radius = math.max(math.abs(surface_q - plan.final_q),
				math.abs(surface_r - plan.final_r),
				math.abs(surface_q + surface_r - plan.final_q - plan.final_r))
		end

		local expected_ux, expected_uy
		local post_underground_q, post_underground_r
		if source_bootstrap then
			expected_ux, expected_uy = plan.source_x, plan.source_y
			post_underground_q, post_underground_r = plan.source_q, plan.source_r
			local underground_valid, underground_reason = footprint_buildable(
				underground_map, plan.source_q, plan.source_r, underground_angle, underground_anchor)
			if not underground_valid then
				return false, { error = "vanilla underground true position is invalid",
					pairs = stats.pairs, reason = underground_reason }
			end
			if not surface_final_commit and (ux ~= expected_ux or uy ~= expected_uy)
				and not move_object(underground_anchor, underground_map, expected_ux, expected_uy) then
				return false, { error = "true underground source position restore failed", pairs = stats.pairs }
			end
			if sx ~= surface_x or sy ~= surface_y then
				if not move_object(surface_anchor, surface_map, surface_x, surface_y) then
					return false, { error = "surface entrance commitment move failed", pairs = stats.pairs }
				end
				stats.surface_moves = stats.surface_moves + 1
			end
			stamp_plan(underground_anchor, plan)
			stamp_plan(surface_anchor, plan, surface_q, surface_r, surface_x, surface_y)
		else
			expected_ux, expected_uy = plan.final_x, plan.final_y
			post_underground_q, post_underground_r = plan.final_q, plan.final_r
			if sx ~= surface_x or sy ~= surface_y then
				return false, {
					error = "visible surface entrance drifted from its immutable commitment",
					pairs = stats.pairs,
					surface = tostring(sx) .. "," .. tostring(sy),
					committed = tostring(surface_x) .. "," .. tostring(surface_y),
				}
			end
			-- Inspect and clear the authoritative destination while the passage still occupies its
			-- source coordinate. ClearObstructions removes objects in the supplied shape; moving the
			-- passage first could therefore make the passage itself part of the cleanup query.
			local pre_valid, pre_reason = footprint_buildable(underground_map,
				plan.final_q, plan.final_r, underground_angle, underground_anchor)
			if not pre_valid then
				EntranceAudit("PASSAGE_PLAN_COMMITTED_INVALID", {
					pair = i, committed_q = plan.final_q, committed_r = plan.final_r,
					committed_x = plan.final_x, committed_y = plan.final_y,
					underground_valid = false, underground_reason = pre_reason,
					action = "clear and prepare immutable true underground position",
				}, underground_map)
			end
			local cleared, clear_reason = clear_passage_obstructions(underground_anchor,
				underground_map, expected_ux, expected_uy)
			if not cleared then
				return false, { error = "true underground passage obstruction clearance failed",
					pairs = stats.pairs, reason = clear_reason }
			end
			if ux ~= expected_ux or uy ~= expected_uy then
				if not move_object(underground_anchor, underground_map, expected_ux, expected_uy) then
					return false, { error = "true underground final move failed", pairs = stats.pairs }
				end
			end
		end
		local verify_ux, verify_uy = PointXY(ObjectPosition(underground_anchor))
		local verify_sx, verify_sy = PointXY(ObjectPosition(surface_anchor))
		if verify_ux ~= expected_ux or verify_uy ~= expected_uy
			or verify_sx ~= surface_x or verify_sy ~= surface_y then
			return false, {
				error = "linked passage post-move coordinate verification failed",
				pairs = stats.pairs,
				underground = tostring(verify_ux) .. "," .. tostring(verify_uy),
				surface = tostring(verify_sx) .. "," .. tostring(verify_sy),
				expected_underground = tostring(expected_ux) .. "," .. tostring(expected_uy),
				expected_surface = tostring(surface_x) .. "," .. tostring(surface_y),
			}
		end
		-- Re-run the complete validator after the anchors occupy their selected coordinates. This
		-- is map-explicit and therefore remains authoritative inside the source-view transaction,
		-- unlike SurfacePassageBase:IsValidPlacement -> GetBuildableGrid(self), whose private
		-- ambient lookup can observe the expanded backing instead of the presented source view.
		local underground_post_valid, underground_post_reason = footprint_buildable(
			underground_map, post_underground_q, post_underground_r,
			underground_angle, underground_anchor)
		local surface_post_valid, surface_post_reason
		if source_bootstrap and not surface_final_commit then
			-- This is only the provisional pre-stretch coordinate. The final surface terrain does
			-- not exist yet, so validating it here would make the underground truth depend on the
			-- unrelated pre-stretch surface found under the future coordinate.
			surface_post_valid = true
			surface_post_reason = "deferred until final surface stretch"
		elseif not source_bootstrap then
			-- The final surface endpoint was already selected, moved, validated, and prepared by the
			-- surface-final commitment pass. Deferred underground construction neither moves nor edits
			-- that terrain (the coordinate checks above still reject drift). Re-running a placement
			-- validator now can only add false blockers from the live Elevator and its companion objects
			-- that legitimately occupy the committed footprint.
			surface_post_valid = true
			surface_post_reason = "immutable final surface commitment already validated"
		else
			surface_post_valid, surface_post_reason = footprint_buildable(
				surface_map, surface_q, surface_r, surface_angle, surface_anchor)
		end
		EntranceAudit("PASSAGE_PLAN_POST_MOVE_VALIDATION", {
			pair = i, mode = source_bootstrap and "source bootstrap" or "deferred final validation",
			underground_valid = underground_post_valid,
			underground_reason = underground_post_reason,
			surface_valid = surface_post_valid, surface_reason = surface_post_reason,
			underground_q = post_underground_q, underground_r = post_underground_r,
			surface_q = surface_q, surface_r = surface_r,
		}, underground_map)
		local underground_must_already_be_valid = source_bootstrap
		if (underground_must_already_be_valid and not underground_post_valid)
			or not surface_post_valid then
			return false, {
				error = "linked passage post-move terrain validation failed",
				pairs = stats.pairs,
				underground_reason = underground_post_reason,
				surface_reason = surface_post_reason,
			}
		end

		-- Initial bootstrap runs before the surface stretch, so its provisional surface coordinate
		-- must not sculpt terrain that is about to be replaced. A second source-view planning pass
		-- after the final surface buildable-grid rebuild opts in here. Deferred underground final
		-- alignment prepares only the underground endpoint. A provisional/unprepared surface must
		-- never be treated as final or repaired here, after it may already be visible to the player.
		local prepare_surface = surface_final_commit
		local prepare_underground = not source_bootstrap
			and options.prepare_underground_pad ~= false
		if prepare_surface then
			local prepared, reason = prepare_passage_pad(surface_anchor, surface_map, surface_x, surface_y)
			if not prepared then
				return false, { error = "surface passage pad preparation failed", pairs = stats.pairs,
					reason = reason }
			end
		end
		if prepare_underground then
			local prepared, reason = prepare_passage_pad(
				underground_anchor, underground_map, expected_ux, expected_uy)
			if not prepared then
				return false, { error = "underground passage pad preparation failed", pairs = stats.pairs,
					reason = reason }
			end
		end
		if prepare_surface or prepare_underground then
			local prepared_underground_valid, prepared_underground_reason = footprint_buildable(
				underground_map, post_underground_q, post_underground_r,
				underground_angle, underground_anchor)
			local prepared_surface_valid, prepared_surface_reason
			if prepare_surface then
				prepared_surface_valid, prepared_surface_reason = footprint_buildable(
					surface_map, surface_q, surface_r, surface_angle, surface_anchor)
			else
				-- Preparing only the underground endpoint cannot invalidate the already-committed
				-- surface terrain. Its live Elevator occupancy is not a placement failure.
				prepared_surface_valid = true
				prepared_surface_reason = "immutable final surface commitment unchanged"
			end
			EntranceAudit("PASSAGE_PLAN_PAD_PREPARED", {
				pair = i,
				mode = source_bootstrap and "surface final commitment" or "deferred final validation",
				surface_prepared = prepare_surface,
				underground_prepared = prepare_underground,
				surface_valid = prepared_surface_valid,
				surface_reason = prepared_surface_reason,
				underground_valid = prepared_underground_valid,
				underground_reason = prepared_underground_reason,
				underground_q = plan.final_q, underground_r = plan.final_r,
				surface_q = surface_q, surface_r = surface_r,
			}, underground_map)
			if not prepared_underground_valid or not prepared_surface_valid then
				return false, {
					error = "linked passage post-preparation terrain validation failed",
					pairs = stats.pairs,
					underground_reason = prepared_underground_reason,
					surface_reason = prepared_surface_reason,
				}
			end
		end
		stats.moved_dependants = stats.moved_dependants
			+ move_dependants(underground_map, underground_anchor, ux, uy, expected_ux, expected_uy)
		if source_bootstrap then
			stats.moved_dependants = stats.moved_dependants
				+ move_dependants(surface_map, surface_anchor, sx, sy, surface_x, surface_y)
		end
		stats.pairs = stats.pairs + 1
		if surface_radius == 0 then stats.exact = stats.exact + 1
		else stats.fallback = stats.fallback + 1 end
		EntranceAudit(source_bootstrap and "PASSAGE_PLAN_COMMITTED" or "PASSAGE_PLAN_VALIDATED", {
			pair = i,
			algorithm = search_algorithm,
			radius = surface_radius,
			source_x = plan.source_x, source_y = plan.source_y,
			final_x = plan.final_x, final_y = plan.final_y,
			final_q = plan.final_q, final_r = plan.final_r,
			surface_x = surface_x, surface_y = surface_y,
			surface_q = surface_q, surface_r = surface_r,
			surface_before_x = sx, surface_before_y = sy,
			underground_before_x = ux, underground_before_y = uy,
			surface_moved_during_deferred_final = false,
			committed_relocated = false,
		}, underground_map)
	end
	stats.dependant_map_scans = dependant_scan_stats.scans
	stats.dependant_objects_scanned = dependant_scan_stats.objects
	stats.dependant_matches = dependant_scan_stats.matches
	stats.moved_fx_carriers = fx_carriers_moved
	return true, stats
end

-- STRETCH step 5: relocate the INITIAL revealed sector(s). Vanilla picks the start sector by its
-- expected resources BEFORE the stretch moves everything x(full/source), so the scanned sector
-- (e.g. K11) no longer matches where its content went. For each scanned sector: find the sector
-- containing its SCALED center; if different, move any landed rocket in it to its scaled spot,
-- un-scan the old sector (status + persisted revealed_obj + decal) and vanilla-Scan the target
-- (spawns deposits from the re-registered marker lists, updates decal/notifications). Keeps the
-- start sector "as close as possible to the corresponding original sector" on the expanded map.
-- Must run AFTER ScaleMarkersToFull (re-registered lists) and BEFORE EnforceScanGateAfterStretch
-- (which then hides anything revealed that spilled outside the new scanned sector). Gated on
-- config STRETCH_RELOCATE_START_SECTOR.
local function StretchRelocateStartSector(map)
	if not map or not cfg_bool("STRETCH_RELOCATE_START_SECTOR", true) then return 0 end
	local city = map.City
	local get_sector = Global("GetMapSectorXY")
	local DoneObject = Global("DoneObject")
	local IsValid = Global("IsValid")
	local point_fn = Global("point")
	if not city or type(get_sector) ~= "function" or type(point_fn) ~= "function" then
		return 0
	end
	local sw = map.SuperBigMapSourceWidthTiles or map.SuperBigMapGeneratorWidthTiles
	local full = map.SuperBigMapDesiredWidthTiles or (map.mapdata and map.mapdata.Width)
	if not (type(sw) == "number" and type(full) == "number" and sw > 0 and full > sw) then
		return 0
	end
	local scale = (full + 0.0) / sw
	-- Collect the currently scanned sectors (at this point in the load: the 1-2 initial ones).
	local scanned = {}
	if type(city.MapSectors) == "table" then
		for _, sector_col in pairs(city.MapSectors) do
			if type(sector_col) == "table" then
				for _, sec in pairs(sector_col) do
					if type(sec) == "table" and sec.status and sec.status ~= "unexplored" then
						scanned[#scanned + 1] = sec
					end
				end
			end
		end
	end
	local relocated = 0
	for _, old in ipairs(scanned) do
		pcall(function()
			if not old.area then return end
			local ctr = old.area:Center()
			local cx, cy = PointXY(ctr)
			if type(cx) ~= "number" then return end
			local ok_t, target = pcall(get_sector, city, math.floor(cx * scale + 0.5), math.floor(cy * scale + 0.5))
			if not ok_t or not target or target == old then
				return
			end
			local status = old.status
			-- Move any landed rocket in the old sector to its scaled position (Z-snapped).
			if type(map.MapForEach) == "function" then
				pcall(map.MapForEach, map, old.area, "RocketBase", function(r)
					local rp = ObjectPosition(r)
					if not rp then return end
					local rx, ry = PointXY(rp)
					if type(rx) ~= "number" then return end
					local np = point_fn(math.floor(rx * scale + 0.5), math.floor(ry * scale + 0.5))
					if type(np.SetTerrainZ) == "function" then
						local ok_z, pz = pcall(np.SetTerrainZ, np, map)
						if ok_z and pz then np = pz end
					end
					if type(r.SetPos) == "function" then
						pcall(r.SetPos, r, np)
					end
				end)
			end
			-- Un-scan the old sector: reset live status, delete the PERSISTED reveal marker (a
			-- RevealedMapSector object that would re-apply the scan on save/load), refresh decal.
			old.status = "unexplored"
			if old.revealed_obj then
				if type(IsValid) == "function" and IsValid(old.revealed_obj) and type(DoneObject) == "function" then
					pcall(DoneObject, old.revealed_obj)
				end
				old.revealed_obj = nil
			end
			old.revealed_surf = nil
			old.revealed_deep = nil
			if type(old.UpdateDecal) == "function" then pcall(old.UpdateDecal, old) end
			-- Vanilla-scan the target with the old status (spawns deposits, decal, notifications).
			if type(target.Scan) == "function" then pcall(target.Scan, target, status) end
			-- Keep the exploration bookkeeping consistent (overview exit_to, profile fallbacks).
			if city.InitialSector == old then city.InitialSector = target end
			relocated = relocated + 1
		end)
	end
	return relocated
end

-- Public API consumed by the stretch-only map-generation pipeline.
local TerrainCopy = {
	ReinvalidateExpandedTerrain = ReinvalidateExpandedTerrain,
	SectorWorldRect = SectorWorldRect,
	FindSectorByName = FindSectorByName,
	SectorBoundary = SectorBoundary,
	StretchSourceToFull = StretchSourceToFull,
	StretchBiomeReady = StretchBiomeReady,
	ScaleDecorationsToFull = ScaleDecorationsToFull,
	ScaleMarkersToFull = ScaleMarkersToFull,
	StretchRelocateStartSector = StretchRelocateStartSector,
	MoveEntranceVisualsToScale = MoveEntranceVisualsToScale,
	AlignPassagePairsToSharedHex = AlignPassagePairsToSharedHex,
	ValidateSurfacePassageCommitment = ValidateSurfacePassageCommitment,
	PatchEntranceBadgePosition = PatchEntranceBadgePosition,
	RestoreEntranceBadgePositionPatch = RestoreEntranceBadgePositionPatch,
	RestoreEntranceBadgePositions = RestoreEntranceBadgePositions,
	PatchCaveInShapePoints = PatchCaveInShapePoints,
	RestoreCaveInShapePointsPatch = RestoreCaveInShapePointsPatch,
	InitializeCaveInRendering = InitializeCaveInRendering,
	InitializeUndergroundRubbleRendering = InitializeUndergroundRubbleRendering,
	PatchUndergroundWonderShapePoints = PatchUndergroundWonderShapePoints,
	RestoreUndergroundWonderShapePointsPatch = RestoreUndergroundWonderShapePointsPatch,
	ScaleHexShapeForExpansion = ScaleCaveInHexShape,
	BeginDeferredElevatorMigration = BeginDeferredElevatorMigration,
	RestoreDeferredElevatorMigration = RestoreDeferredElevatorMigration,
	AnnotateDecorRelief = AnnotateDecorRelief,
	ClearDecorRelief = ClearDecorRelief,
	AuditNaturalMountainBaseBuildableAprons = AuditNaturalMountainBaseBuildableAprons,
	PrepareOuterResourceTerrain = PrepareOuterResourceTerrain,
	RebuildOuterResourceTerrainRegions = RebuildOuterResourceTerrainRegions,
	AuditOuterResourceTerrain = AuditOuterResourceTerrain,
}
SuperBigMap.TerrainCopy = TerrainCopy

-- Bootstrap anchors exist to pair the maps, but their provisional footprints
-- are not part of the finished decoration scene. Track only actual ownership:
-- no entity-name guesses and no exclusion of unrelated nearby rocks.
function TerrainCopy.PendingSurfaceEntranceObjects(map)
	local scene = { objects = {}, anchors = {} }
	map:MapForEach("map", "ElevatorPassage", function(anchor)
		if IsLiveGameObject(anchor) and anchor.SuperBigMapCommittedPassageLocked == true
			and anchor.SuperBigMapPassagePadPrepared ~= true then
			if not IsLiveGameObject(anchor.other) then error("pending entrance has no linked passage") end
			scene.anchors[anchor] = true
		end
	end)
	local function include(obj, anchor)
		if not IsLiveGameObject(obj) or scene.objects[obj] then return end
		scene.objects[obj] = anchor
		if type(obj.GetAttaches) == "function" then
			for _, child in ipairs(obj:GetAttaches() or {}) do include(child, anchor) end
		end
	end
	for anchor in pairs(scene.anchors) do include(anchor, anchor) end
	map:MapForEach("map", "CObject", function(obj)
		if not IsLiveGameObject(obj) then return end
		for anchor in pairs(scene.anchors) do
			if obj.spawner == anchor or obj.passage == anchor or obj.SuperBigMapDeferredElevatorPassage == anchor
				or (obj.tunnel_marker and obj.tunnel_marker.spawner == anchor) then
				include(obj, anchor)
			end
		end
	end)
	return scene
end

-- Build once after seating, then test cheap local bounds at each candidate.
-- The conservative XY envelope includes the entrance's attached artwork and
-- actual terrain-cut faces. Cosmetic rocks may be absent from object_hex_grid;
-- reserving their complete bounds prevents an entrance from cutting their ground.
-- Only the entrance moves. The final unrestricted support census remains required.
function TerrainCopy.BuildSurfaceEntranceClearance(map, scene)
	local validator, grounding = SuperBigMap.DecorationValidation, SuperBigMap.RockGrounding
	if not validator or not validator.Index or not grounding or not grounding.Eligible then
		error("surface entrance decoration clearance unavailable")
	end
	local index = validator.Index(6400)
	local function bounds(obj)
		local b = obj:GetObjectBBox()
		return { b:minx(), b:miny(), -1e12, b:maxx(), b:maxy(), 1e12 }
	end
	map:MapForEach("map", "CObject", function(obj)
		if IsLiveGameObject(obj) and not scene.objects[obj] and grounding.Eligible(obj) then
			index:Add({ bounds = bounds(obj) })
		end
	end)
	local envelopes = {}
	local hole_flag = (Global("EntitySurfaces") or {}).TerrainHole
	local has_surfaces, for_each = Global("HasAnySurfaces"), Global("ForEachSurface")
	for anchor in pairs(scene.anchors) do
		local ax, ay = PointXY(ObjectPosition(anchor))
		local envelope = { math.huge, math.huge, -1e12, -math.huge, -math.huge, 1e12 }
		local function include(x, y)
			envelope[1], envelope[2] = math.min(envelope[1], x-ax), math.min(envelope[2], y-ay)
			envelope[4], envelope[5] = math.max(envelope[4], x-ax), math.max(envelope[5], y-ay)
		end
		for obj, owner in pairs(scene.objects) do if owner == anchor then
			local b = bounds(obj); include(b[1], b[2]); include(b[4], b[5])
			if not hole_flag or type(has_surfaces) ~= "function" then
				error("surface entrance terrain-cut API unavailable")
			end
			if has_surfaces(obj, hole_flag, true) then
				if type(for_each) ~= "function" then error("surface entrance cut geometry unavailable") end
				local count = 0
				for_each(obj, hole_flag, function(a, b, c)
					include(a:xy()); include(b:xy()); include(c:xy())
					count = count + 1
				end)
				if count == 0 then error("surface entrance cut geometry is empty") end
			end
		end end
		envelopes[anchor] = envelope
	end
	return function(anchor, x, y)
		local b = envelopes[anchor]
		if not b then return false, "surface entrance has no pending footprint" end
		local target = { b[1]+x, b[2]+y, b[3], b[4]+x, b[5]+y, b[6] }
		if #index:Query(target, 2) > 0 then return false, "entrance overlaps settled decoration" end
		return true
	end
end

-- The reference must still hold the native heights it was checked against when surface seating
-- starts; a freed or overwritten grid reads as flat ground and would accept every vanilla float.
function TerrainCopy.VerifyNativeHeightReference(map)
	local references = SuperBigMap.NativeHeightReferences
	local reference = references and references[map]
	if not reference or not reference.grid or type(reference.samples) ~= "table" or #reference.samples == 0 then
		return false, "native height reference unavailable"
	end
	for _, sample in ipairs(reference.samples) do
		local ok, value = pcall(reference.grid.get, reference.grid, sample[1], sample[2])
		if not ok or value ~= sample[3] then return false, "native height reference changed since the stretch" end
	end
	return true
end

-- Surface seating has compared its rocks with vanilla once this is called; later validations
-- read the per-rock native evidence stored on each object, never this grid.
function TerrainCopy.ReleaseNativeHeightReference(map)
	local references = SuperBigMap.NativeHeightReferences
	local reference = references and references[map]
	if not reference then return end
	references[map] = nil
	if reference.grid and type(reference.grid.free) == "function" then pcall(reference.grid.free, reference.grid) end
end
