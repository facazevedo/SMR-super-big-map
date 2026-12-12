-- Exercise patched height readers/writers on the current map; result in SBM_HP_EX[P.label].
-- P.label, P.write (do the SetHeightCircle round trip), P.run_ms (unpaused game time to run).
local out = rawget(_G, "SBM_HP_EX") or {}
rawset(_G, "SBM_HP_EX", out)
local r = {stage = "starting", pts = {}}
out[P.label] = r
CreateRealTimeThread(function()
	local ok, err = pcall(function()
		local map = CurrentMap
		local w, h = terrain.GetMapSize(map)
		local tile = const.HeightTileSize or 100
		for iy = 1, 4 do
			for ix = 1, 4 do
				local x, y = w * (2 * ix - 1) // 8, h * (2 * iy - 1) // 8
				local p = point(x, y)
				local e = {x = x, y = y, z = terrain.GetHeight(map, p)}
				local okm, lo, hi = pcall(terrain.GetMinMaxHeight, map, box(x - 2 * tile, y - 2 * tile, x + 2 * tile, y + 2 * tile))
				if okm then e.lo, e.hi = lo, hi else e.minmax_err = tostring(lo) end
				local oka, avg, amin, amax = pcall(terrain.GetAreaHeight, map, p, 5 * tile)
				if oka then e.avg, e.amin, e.amax = avg, amin, amax else e.area_err = tostring(avg) end
				r.pts[#r.pts + 1] = e
			end
		end
		local oka, avg, amin, amax = pcall(terrain.GetAreaHeight, map)
		r.whole = oka and {avg, amin, amax} or tostring(avg)
		if P.write then
			local p = point(w // 2 + 3000, h // 2 + 3000)
			local z0 = terrain.GetHeight(map, p)
			local target = z0 - 300
			terrain.SetHeightCircle(map, p, 6 * tile, 9 * tile, target)
			r.write = {x = p:x(), y = p:y(), z0 = z0, target = target, after = terrain.GetHeight(map, p)}
		end
		if (P.run_ms or 0) > 0 then
			SetGameSpeed(3)
			Sleep(P.run_ms)
			SetGameSpeed("pause")
			r.ran_ms = P.run_ms
			r.game_time = GameTime()
		end
	end)
	r.error = not ok and tostring(err) or nil
	r.stage = ok and "done" or "error"
end)
