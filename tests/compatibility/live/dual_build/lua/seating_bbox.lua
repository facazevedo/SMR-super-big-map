-- Generate as a platform without the mesh loader does (a console build may lack it): force the
-- bounding-box seating route for this process. The new-game flow reloads Lua between the landing
-- screen and generation, so a real-time watchdog re-applies the switch to every new mod
-- environment. Records SBM_DUAL_BBOX.
local state = rawget(_G, "SBM_DUAL_BBOX") or {applied = 0}
rawset(_G, "SBM_DUAL_BBOX", state)
local function apply()
	local S = sbm()
	if S and S.Config and S.Config.ROCK_SEATING_MESHES ~= false then
		S.Config.ROCK_SEATING_MESHES = false
		state.applied = state.applied + 1
	end
end
apply()
if not state.thread then
	state.thread = CreateRealTimeThread(function()
		while true do
			pcall(apply)
			Sleep(20)
		end
	end)
end
state.stage = "armed"
