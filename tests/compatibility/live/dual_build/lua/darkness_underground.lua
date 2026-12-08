-- On an expanded colony at T1: open the underground through the ordinary map switch, wait for its
-- first preparation, and record the darkness state. Results are in SBM_DUAL_DARKNESS.
local r = {stage = "switching"}
rawset(_G, "SBM_DUAL_DARKNESS", r)
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local map = UndergroundMap
		if not map then return "no underground map" end
		ChangeCurrentMapSlot(map.slot, true)
		local start = GetPreciseTicks()
		while not map.SuperBigMapUndergroundPrepared and not map.SuperBigMapUndergroundPreparationFailed
			and GetPreciseTicks() - start < 300000 do
			Sleep(250)
		end
		if not map.SuperBigMapUndergroundPrepared or map.SuperBigMapUndergroundPreparationFailed then
			return "underground preparation did not finish"
		end
		SetGameSpeed("pause")
		while GetDialog("PopupNotification") do CloseDialog("PopupNotification") Sleep(100) end
		Sleep(3000)
		r.underground = darkness_state(S, map)
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "underground"
end)
