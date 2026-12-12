-- Every decoration on one layer (P.layer "surface" or "underground"), counted per source entity
-- (a per-axis variant counts as the entity it was made from). Decorations are the objects that
-- scale with the terrain (ObjectClone.ObjectScalesWithTerrain). Those the decor pass added
-- (SuperBigMapDecorEnginePass) are counted apart from the originals. Also: decorations outside the
-- map, and the census the stretch recorded of the originals it placed (expanded maps only). Objects with
-- no entity are not visible decorations and are skipped. Buried wonders (entities Wonder*) have their
-- own transform and checks: they are counted apart (wonders) and only checked to be inside the map.
-- Pieces of the overview's Mars globe (OverviewRender.IsGlobePiece) are skipped and counted (globe_pieces).
-- On a vanilla colony (EXPAND MAP off) this is the reference set. With P.records, each original is
-- also listed as {entity, x, y, height above ground, scale on X, Y and Z (percent; a per-axis
-- variant multiplies the object's scale by its recipe), angle, axis x, y, z}, so the runner can
-- match each vanilla decoration to its stretched self; they are kept apart in SBM_DUAL_CENSUS_RECORDS
-- (read once, not with every progress poll). With P.records == "all" the additions are listed too:
-- the addition flag and the stretch's census live only in memory and are not saved, so a save and
-- reload is compared on every decoration (all_by_entity and the "all" records). Results are in
-- SBM_DUAL_CENSUS.
local r = {stage = "running", layer = P.layer}
rawset(_G, "SBM_DUAL_CENSUS", r)
rawset(_G, "SBM_DUAL_CENSUS_RECORDS", false)
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local map = P.layer == "underground" and UndergroundMap or MainMap
		if not map then return "no " .. tostring(P.layer) .. " map" end
		if P.layer == "underground" and CurrentMap ~= map then
			-- Vanilla colonies: open the underground the ordinary way and let it settle.
			ChangeCurrentMapSlot(map.slot, true)
			WaitChangeMapDone()
			SetGameSpeed("pause")
			while GetDialog("PopupNotification") do CloseDialog("PopupNotification") Sleep(100) end
			Sleep(3000)
		end
		local scales = S.ObjectClone.ObjectScalesWithTerrain
		local source_entity = S.AxisScale and S.AxisScale.SourceEntity
		local width, height = map:GetMapSize()
		r.size = {width, height}
		r.expanded = S.SectorGrid.IsModMap(MainMap) or false
		local originals, added, wonders, all = {}, {}, {}, {}
		r.originals, r.added, r.outside, r.outside_samples = 0, 0, 0, {}
		r.max_scale = 0
		local recipes = map.SBMAxisScaleEdits or {}
		local records = P.records and {} or nil
		local globe_piece = S.OverviewRender and S.OverviewRender.IsGlobePiece
		r.globe_pieces = 0
		map:MapForEach("map", "CObject", function(obj)
			if not scales(obj) then return end
			-- The overview's Mars globe sits off the map below it; it is not terrain decoration.
			if globe_piece and globe_piece(obj) then
				r.globe_pieces = r.globe_pieces + 1
				return
			end
			local entity = source_entity and source_entity(obj) or obj:GetEntity()
			if entity == "" then return end
			if entity:find("^Wonder") then
				wonders[entity] = (wonders[entity] or 0) + 1
			elseif obj.SuperBigMapDecorEnginePass == true then
				added[entity] = (added[entity] or 0) + 1
				r.added = r.added + 1
			else
				originals[entity] = (originals[entity] or 0) + 1
				r.originals = r.originals + 1
			end
			local x, y, z = obj:GetVisualPosXYZ()
			local scale = obj:GetScale()
			if scale > r.max_scale then r.max_scale = scale end
			if not entity:find("^Wonder") then all[entity] = (all[entity] or 0) + 1 end
			if records and (P.records == "all" or obj.SuperBigMapDecorEnginePass ~= true)
				and not entity:find("^Wonder") then
				local recipe = recipes[obj]
				local axes = recipe and recipe.scale or {100, 100, 100}
				local ax, ay, az = obj:GetAxis():xyz()
				local ok_ground, ground = pcall(terrain.GetHeight, map, x, y)
				records[#records + 1] = {entity, x, y, ok_ground and (z - ground) or false,
					scale * axes[1] / 100, scale * axes[2] / 100, scale * axes[3] / 100,
					obj:GetAngle(), ax, ay, az}
			end
			if not obj:IsValidPos() or x < 0 or y < 0 or x >= width or y >= height then
				r.outside = r.outside + 1
				if #r.outside_samples < 5 then
					r.outside_samples[#r.outside_samples + 1] = {entity = entity, x = x, y = y}
				end
			end
		end)
		r.by_entity = originals
		if records then
			r.record_count = #records
			rawset(_G, "SBM_DUAL_CENSUS_RECORDS", records)
		end
		r.added_by_entity = added
		r.all_by_entity = all
		r.wonders = wonders
		local census = map.SuperBigMapStretchDecorCensus
		if type(census) == "table" then
			r.stretch = {inputs = census.inputs, placed = census.placed,
				inputs_total = census.inputs_total, placed_total = census.placed_total}
		else
			r.stretch = false
		end
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
