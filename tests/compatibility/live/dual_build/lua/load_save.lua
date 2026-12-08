-- Load a save in this process and record the colony (Super Big Map optional). P: file.
-- A modal "Load anyway" confirmation (older save on the Steam build) is answered by
-- load_anyway.lua, which the runner sends while this waits. Results are in SBM_DUAL_LOAD.
local r = {stage = "loading", file = P.file}
rawset(_G, "SBM_DUAL_LOAD", r)
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		r.phobos_detected = S and S.ModCompat and S.ModCompat.PhobosDetected and S.ModCompat.PhobosDetected() or false
		-- Not silent: a silent load refuses an older save ("old version") instead of asking.
		local err = LoadGame(P.file, {save_as_last = false})
		if err then return "LoadGame: " .. tostring(err) end
		WaitChangeMapDone()
		if not MainMap or not CurrentMap or not UIColony then return "Colony not ready" end
		SetGameSpeed("pause")
		r.expanded = S and S.SectorGrid.IsModMap(MainMap) or false
		r.sol = UIColony.day
		r.moon = moon_slot()
		r.active_slot = CurrentMap.slot
		r.snapshot = snapshot()
		r.build = S and S.GameBuild and S.GameBuild.Status() or false
		r.buffer = config.MemorySavegameSize
		r.underground_deferred = UndergroundMap and not UndergroundMap.SuperBigMapUndergroundPrepared or false
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
