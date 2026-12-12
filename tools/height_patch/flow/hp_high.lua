-- Heights above 655.35 m on the patched surface (version 1264): the whole-map elevation reading
-- (terrain.GetAreaHeight) against the raw grid, and a construction flatten (FlattenTerrainInBuildShape,
-- one hex) on the highest buildable hex, whose target height is above 65535. Results are in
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
		r.names = {}
		for k in pairs(terrain) do
			if type(k) == "string" and k:find("AreaHeight") then r.names[#r.names + 1] = k end
		end
		table.sort(r.names)
		-- Whole-map reading against the raw (stored) grid: world = floor(stored * 4 / 3).
		local avg, min_z, max_z = terrain.GetAreaHeight(map)
		r.area = {avg = avg, min = min_z, max = max_z}
		local grid = terrain.GetHeightGrid(map)
		local w, h = grid:size()
		local raw_min, raw_max, sum, count = max_int, 0, 0, 0
		for y = 0, h - 1, 4 do
			for x = 0, w - 1, 4 do
				local v = grid:get(x, y)
				if v < raw_min then raw_min = v end
				if v > raw_max then raw_max = v end
			end
		end
		if grid.free then grid:free() end
		r.raw = {w = w, h = h, min = raw_min, max = raw_max}
		r.expected_max_at_least = MulDivTrunc(raw_max, 4, 3)
		-- The highest buildable hex (world z from the patched BuildableGrid.GetZ).
		local tile = const.HeightTileSize
		local best
		for y = tile * 64, (h - 64) * tile, tile * 48 do
			for x = tile * 64, (w - 64) * tile, tile * 48 do
				local q, rr = WorldToHex(x, y)
				local z = map.buildable:GetZ(q, rr)
				if z < UnbuildableZ and (not best or z > best.z) then best = {q = q, r = rr, z = z} end
			end
		end
		r.hex = best
		if not best then return end
		local cx, cy = HexToWorld(best.q, best.r)
		local center = point(cx, cy)
		local function ring(label)
			local out = {center = terrain.GetHeight(map, center)}
			local lo, hi = max_int, -max_int
			for _, d in ipairs({0, 300, 600, 900, 1200, 1500}) do
				for a = 0, 21600 - 1, 2700 do
					local p = RotateRadius(d, a, center)
					local z = terrain.GetHeight(map, p)
					if z < lo then lo = z end
					if z > hi then hi = z end
				end
			end
			out.min, out.max = lo, hi
			r[label] = out
		end
		ring("before")
		local obj = PlaceObjectIn("Shapeshifter", map)
		obj:SetPos(center)
		r.bbox = tostring(FlattenTerrainInBuildShape(nil, obj))
		DoneObject(obj)
		ring("after")
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
