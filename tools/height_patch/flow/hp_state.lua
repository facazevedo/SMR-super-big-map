-- The patch's state and heights on the surface and underground. Results in SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running"}
SBM_HP_FLOW[P.label] = r
CreateRealTimeThread(function()
	local ok, problem = pcall(function()
		local S = sbm()
		local HP = S.HeightPatch
		r.status = HP.Status()
		r.current_slot = CurrentMap and CurrentMap.slot
		r.main_slot = MainMap and MainMap.slot
		r.flag = MainMap and MainMap[HP.MAP_FLAG]
		r.zmul, r.zdiv, r.zadd = MainMap.SuperBigMapZScaleMul, MainMap.SuperBigMapZScaleDiv, MainMap.SuperBigMapZScaleAdd
		r.bound = HP.Bound(MainMap)
		local done, out = HP.RunHelper("status")
		r.helper = out
		local tile = const.HeightTileSize
		local function sample(map, label)
			if not map then return end
			local grid = terrain.GetHeightGrid(map)
			local rows = {}
			for _, v in ipairs({{2000, 2000}, {4100, 3000}, {6000, 6000}, {1234, 5678}, {7000, 1500}}) do
				local stored = grid:get(v[1], v[2])
				local world = terrain.GetHeight(map, v[1] * tile, v[2] * tile)
				rows[#rows + 1] = {x = v[1], y = v[2], stored = stored, world = world}
			end
			if grid.free then grid:free() end
			r[label] = rows
		end
		sample(MainMap, "surface")
		sample(rawget(_G, "UndergroundMap"), "underground")
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
