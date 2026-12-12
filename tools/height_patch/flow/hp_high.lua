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
		local box_ok, bavg, bmin, bmax = pcall(terrain.GetBoxAreaHeight, map)
		r.box = box_ok and {avg = bavg, min = bmin, max = bmax} or tostring(bavg)
		local grid = terrain.GetHeightGrid(map)
		local w, h = grid:size()
		local raw_min, raw_max, peak_x, peak_y = max_int, 0, 0, 0
		for y = 0, h - 1, 4 do
			for x = 0, w - 1, 4 do
				local v = grid:get(x, y)
				if v < raw_min then raw_min = v end
				if v > raw_max then raw_max, peak_x, peak_y = v, x, y end
			end
		end
		if grid.free then grid:free() end
		r.raw = {w = w, h = h, min = raw_min, max = raw_max}
		r.expected_max_at_least = MulDivTrunc(raw_max, 4, 3)
		-- The highest buildable hex (world z from the patched BuildableGrid.GetZ).
		local tile = const.HeightTileSize
		local unbuildable = buildUnbuildableZ()
		local best
		for y = tile * 64, (h - 64) * tile, tile * 12 do
			for x = tile * 64, (w - 64) * tile, tile * 12 do
				local q, rr = WorldToHex(x, y)
				local z = map.buildable:GetZ(q, rr)
				if z and z < unbuildable and (not best or z > best.z) then best = {q = q, r = rr, z = z} end
			end
		end
		r.hex = best
		r.peak = {x = peak_x * tile, y = peak_y * tile}
		local function src(f)
			if type(f) ~= "function" then return type(f) end
			local ok, info = pcall(debug.getinfo, f, "S")
			return ok and info and (info.short_src .. ":" .. tostring(info.linedefined)) or "?"
		end
		local inst = map.buildable
		r.getz = {
			class = src(g_Classes.BuildableGrid and g_Classes.BuildableGrid.GetZ),
			global = src(rawget(_G, "BuildableGrid") and BuildableGrid.GetZ),
			instance = src(inst and inst.GetZ),
			same_class = getmetatable(inst) == g_Classes.BuildableGrid,
			mt_is_global = getmetatable(inst) == rawget(_G, "BuildableGrid"),
			stored = HP.StoredBuildable(inst),
		}
		if best then
			local cx0, cy0 = HexToWorld(best.q, best.r)
			r.hex.terrain = terrain.GetHeight(map, point(cx0, cy0))
		end
		-- Construction flattens a hex to its own z; without a buildable hex above 655.35 m, flatten the
		-- highest vertex to its own height with an explicit z (the map generators' form).
		local center, target
		if best and best.z > 65535 + 500 then
			r.mode = "construction"
			center, target = point(HexToWorld(best.q, best.r)), best.z
		else
			r.mode = "explicit z"
			center = point(HexToWorld(WorldToHex(r.peak.x, r.peak.y)))
			target = terrain.GetHeight(map, center)
		end
		r.target = target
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
		if r.mode == "construction" then
			local obj = PlaceObjectIn("Shapeshifter", map)
			obj:SetPos(center)
			r.bbox = tostring(FlattenTerrainInBuildShape(nil, obj))
			DoneObject(obj)
		else
			r.bbox = tostring(FlattenTerrainInShape(empty_table, map, center, 0, map.buildable.z_grid,
				map.object_hex_grid, g_NCF_FlatInner, g_NCF_FlatOuter, -1, target))
		end
		ring("after")
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
