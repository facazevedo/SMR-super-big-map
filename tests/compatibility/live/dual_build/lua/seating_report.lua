-- After T1 on a bounding-box colony (P.layer "surface") or after opening its underground
-- (P.layer "underground"): the route each step used, what RockGrounding corrected, and (surface,
-- PC only, informational) how many rocks the exact mesh census still finds unsupported.
-- Records SBM_DUAL_SEATING.
local r = {stage = "running", layer = P.layer}
rawset(_G, "SBM_DUAL_SEATING", r)
local ok, problem = pcall(function()
	local S = sbm()
	local underground = P.layer == "underground"
	local map = underground and UndergroundMap or MainMap
	r.route = map.SuperBigMapSeatingRoute
	r.process_route = S.DecorationGeometry.SeatingRoute()
	local seating = (underground and map.SuperBigMapUndergroundDecorationSeating
		or map.SuperBigMapDecorationSeating) or {}
	r.surface = {route = seating.route, grounded = seating.grounded, rejected = seating.rejected}
	local grounding = map.SuperBigMapRockGroundingStats or {}
	r.grounding = {lowered = grounding.lowered, failures = grounding.failures, eligible = grounding.eligible,
		strict_final_handoff = grounding.strict_final_handoff, max_lowering = grounding.max_lowering}
	local topup = map.SuperBigMapDecorEnginePassReport or {}
	r.topup = {reason = topup.reason, placed = topup.placed}
	r.independent = g_SessionOptions.SuperBigMapIndependentDecorations
	if underground then return end
	-- The exact census reads CPU meshes, which this PC has; on a console it could not run.
	local V = S.DecorationValidation
	local census_ok, census = pcall(V.WithCorrectionEvidence, map, "Surface", function(owner)
		return V.SurfaceSupportSummary(owner)
	end, {})
	if census_ok and type(census) == "table" then
		r.census = {unresolved = census.unresolved, checked = census.checked or census.total or census.count}
	else
		r.census = {error = tostring(census)}
	end
end)
if not ok then r.error = tostring(problem) end
r.stage = r.error and "error" or "done"
