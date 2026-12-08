-- Return to the surface and record the darkness state there. Results in SBM_DUAL_DARKNESS.surface.
local r = rawget(_G, "SBM_DUAL_DARKNESS")
r.stage = "returning"
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		ChangeCurrentMapSlot(MainMap.slot, true)
		WaitChangeMapDone()
		Sleep(1000)
		r.surface = darkness_state(sbm(), MainMap)
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "surface"
end)
