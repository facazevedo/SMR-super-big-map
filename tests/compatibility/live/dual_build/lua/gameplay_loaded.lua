-- After loading the gameplay job's save: the colony the player left. Results are in SBM_DUAL_PLAYED.
local r = {stage = "reading"}
rawset(_G, "SBM_DUAL_PLAYED", r)
local ok, problem = xpcall(function()
	local ends = {}
	for _, map in ipairs(Maps) do
		map:MapForEach("map", "ElevatorBase", function() ends[#ends + 1] = map.slot end)
	end
	table.sort(ends)
	r.elevator_maps = ends
	local factories = 0
	MainMap:MapForEach("map", "FuelFactory", function() factories = factories + 1 end)
	r.factories = factories
	r.unlocked = UIColony.underground_map_unlocked and true or false
	r.underground_prepared = UndergroundMap and UndergroundMap.SuperBigMapUndergroundPrepared and true or false
	r.landed_rockets = 0
	for _, o in ipairs(MainCity.labels.AllRockets or empty_table) do
		if IsValidPos(o) then r.landed_rockets = r.landed_rockets + 1 end
	end
end, debug.traceback)
if not ok then r.error = tostring(problem) end
r.stage = r.error and "error" or "done"
