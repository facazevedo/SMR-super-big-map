-- Building on ground above 655.35 m (version 1266), with the game's own calls: SetHeightCircle raises
-- a plateau to P.z world units, RebuildBuildableGrid makes its hexes buildable there, and a
-- construction flatten (FlattenTerrainInBuildShape with a building's shape) runs on its middle hex.
-- Also reads BuildableGrid.GetZ and HexMaxHeight (surface deposits' z) on it. Results are in
-- SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running"}
SBM_HP_FLOW[P.label] = r
CreateRealTimeThread(function()
	local ok, problem = pcall(function()
		local S = sbm()
		local HP = S.HeightPatch
		local map = MainMap
		r.bound = HP.Bound(map)
		local tile = const.HeightTileSize
		local q, hr = WorldToHex(P.x * tile, P.y * tile)
		local center = point(HexToWorld(q, hr))
		r.hex = {q = q, r = hr}
		local function ring(radii)
			local out = {center = terrain.GetHeight(map, center)}
			local lo, hi = max_int, -max_int
			for _, d in ipairs(radii) do
				for a = 0, 21600 - 1, 2700 do
					local z = terrain.GetHeight(map, RotateRadius(d, a, center))
					if z < lo then lo = z end
					if z > hi then hi = z end
				end
			end
			out.min, out.max = lo, hi
			return out
		end
		r.ground = ring({0})
		terrain.SetHeightCircle(map, center, P.inner, P.outer, P.z)
		r.circle = ring({0, P.inner // 3, P.inner * 2 // 3, P.inner - 100})
		local t0 = GetPreciseTicks()
		RebuildBuildableGrid(map)
		r.rebuild_ms = GetPreciseTicks() - t0
		r.get_z = map.buildable:GetZ(q, hr)
		r.hex_max = HexMaxHeight(map, q, hr)
		local template = rawget(_G, "BuildingTemplates") and BuildingTemplates[P.entity]
		local class = g_Classes[template and template.template_class or P.entity]
		local entity = template and template.entity or class and class.entity or P.entity
		r.entity = entity
		local shape_ok, shape = pcall(GetEntityBuildShape, entity)
		r.shape = shape_ok and type(shape) == "table" and #shape or tostring(shape)
		local obj = PlaceObjectIn("Shapeshifter", map)
		obj:SetPos(center)
		r.bbox = tostring(FlattenTerrainInBuildShape(shape_ok and shape or nil, obj))
		DoneObject(obj)
		r.flatten = ring({0, 300, 600, 900, 1200, 1500})
		r.get_z_after = map.buildable:GetZ(q, hr)
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
