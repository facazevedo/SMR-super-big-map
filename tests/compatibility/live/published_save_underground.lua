-- Run after reloading a separate copy of the upgraded 1213 save. Exercise
-- the ordinary first map switch, which prepares the deferred underground.
rawset(_G, "SBMPublishedUndergroundResult", nil)
CreateRealTimeThread(function()
	local ok, reason = xpcall(function()
		local map = UndergroundMap
		local axes = table.find_value(ModsLoaded, "id", "SuperBigMap").env.SuperBigMap.AxisScale
		if not map or map.SuperBigMapUndergroundPrepared then error("requires a deferred underground") end
		if axes.IndependentDecorationsEnabled() then error("legacy colony opted into independent scaling") end
		ChangeCurrentMapSlot(map.slot, true)
		local start = GetPreciseTicks()
		while not map.SuperBigMapUndergroundPrepared and not map.SuperBigMapUndergroundPreparationFailed
			and GetPreciseTicks() - start < 300000 do
			Sleep(250)
		end
		if not map.SuperBigMapUndergroundPrepared or map.SuperBigMapUndergroundPreparationFailed then
			error("first underground preparation did not finish")
		end
		if axes.IndependentDecorationsEnabled() or axes.MapStretch(map, 2, 3)
			or next(map.SBMAxisScaleEdits or {}) then
			error("first underground visit enabled independent decoration scaling")
		end
	end, debug.traceback)
	rawset(_G, "SBMPublishedUndergroundResult", {passed = ok, error = reason})
end)
