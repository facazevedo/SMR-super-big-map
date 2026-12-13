-- Leave the colony for the main menu the way the in-game menu's exit does, and record the menu.
-- Results are in SBM_DUAL_MENU.
local r = {stage = "leaving"}
rawset(_G, "SBM_DUAL_MENU", r)
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		OpenPreGameMainMenu()
		local start = GetPreciseTicks()
		while not GetPreGameMainMenu() and GetPreciseTicks() - start < 120000 do Sleep(250) end
		Sleep(2000)
		r.menu = GetPreGameMainMenu() and true or false
		r.gameplay = GameState.gameplay and true or false
		r.maps = 0
		for _ in ipairs(Maps or empty_table) do r.maps = r.maps + 1 end
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
