-- Failed landing pads on the surface: per shape hex its buildable Z and the vertices the native
-- per-hex evaluator reads (world heights), their spread from the hex center. In SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running", pads = {}}
SBM_HP_FLOW[P.label] = r
local ok, problem = pcall(function()
	local map = MainMap
	local mapdata = map.mapdata
	r.visible = mapdata.visible_height_range and {mapdata.visible_height_range.from, mapdata.visible_height_range.to}
	r.playable = mapdata.playable_height_range and {mapdata.playable_height_range.from, mapdata.playable_height_range.to}
	r.ncf = {min_area = rawget(_G, "g_NCF_MinArea"), delta = rawget(_G, "g_NCF_FlatThresholdAreaMinHeightDelta"),
		neighbours = rawget(_G, "g_NCF_MinUnbuildableNeighbours")}
	local unb = buildUnbuildableZ()
	local shape = GetExtendedSpawnShape("RocketLandingSite", 1)
	for _, site in ipairs(map.SuperBigMapOuterResourceRocketPads or {}) do
		if site.verified ~= true then
			local pad = {q = site.q, r = site.r, reason = site.failure_reason, mountain = site.mountain,
				level_boost = site.level_boost, hexes = {}}
			r.pads[#r.pads + 1] = pad
			for _, pt in ipairs(shape) do
				local dq, dr = pt:x(), pt:y()
				local hq, hr = site.q + dq, site.r + dr
				local z = map.buildable:GetZ(hq, hr)
				if z == unb then
					local x, y = HexToWorld(hq, hr)
					local center = terrain.GetHeight(map, x, y)
					local spread, lo, hi, n = 0, 1e9, -1e9, 0
					for vy = (y - 577) // 100, (y + 677) // 100 do
						for vx = (x - 500) // 100, (x + 599) // 100 do
							local v = terrain.GetHeight(map, vx * 100, vy * 100)
							spread = Max(spread, abs(v - center)); lo = Min(lo, v); hi = Max(hi, v); n = n + 1
						end
					end
					pad.hexes[#pad.hexes + 1] = {dq = dq, dr = dr, center = center, spread = spread, lo = lo, hi = hi, n = n,
						passable = terrain.IsPassable(map, point(x, y))}
				end
			end
			pad.unbuildable = #pad.hexes
		end
	end
end)
if not ok then r.error = tostring(problem) end
r.stage = r.error and "error" or "done"
