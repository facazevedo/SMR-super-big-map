-- Put the current expanded underground in P.mode: "vanilla" (the game's own strength, marks off,
-- reflections released), "fallback" (what a platform without the shaders gets: strength 100 with
-- the screen-space reflections off) or "complete" (what Super Big Map applies on every switch to
-- it). Records SBM_DUAL_DARKNESS_SET.
local S = sbm()
local D = S.UndergroundDarkness
if P.mode == "vanilla" then
	D.ReleaseMapState()
	hr.EnableDarknessReveal = D.VANILLA_STRENGTH
elseif P.mode == "fallback" then
	-- The production fallback branch, with the mounted programs treated as unavailable for this
	-- capture. With the flag off they run the game's own code paths, as on a console.
	local State = S.State
	local from_mount = State.underground_darkness_programs_from_mount
	State.underground_darkness_programs_from_mount = false
	D.SetMarking(false)
	hr.EnableDarknessReveal = D.ApplyForMap(CurrentMap, "Underground", S.SectorGrid.IsModMap(CurrentMap))
	State.underground_darkness_programs_from_mount = from_mount
else
	hr.EnableDarknessReveal = D.ApplyForMap(CurrentMap, "Underground", S.SectorGrid.IsModMap(CurrentMap))
end
rawset(_G, "SBM_DUAL_DARKNESS_SET", darkness_state(S, CurrentMap))
