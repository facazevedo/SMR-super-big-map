-- Owner report 2026-11-07 (35N128E, seed DHOVmPSJ): a top-up StonesSlate_02 across a 4 m slope was
-- lowered 0.3 m by the planner, still hovered over every terrain sample, the independent rendered
-- check found no contact witness ("inconclusive"), the correction rolled back to the floating pose
-- and the whole map failed. Measured live: 5 more units gave a confirmed contact. The seating pass now
-- lowers an unconfirmed planned seat in small steps until the check confirms it (bounded, vertical,
-- clear of neighbours). Exercises the real seating service and the real Validator.UpdateSeating.
-- Run from the repository root.
local checks = 0
local function check(cond, what) checks = checks + 1; assert(cond, what) end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"):gsub("\r\n", "\n"); f:close(); return s
end
local function point(x, y, z)
	return { x = x, y = y, z = z, xyz = function(p) return p.x, p.y, p.z end, xy = function(p) return p.x, p.y end }
end
local function ground(x) return 10 * (x - 20000) end

-- opts: confirm_below (the check confirms when z <= this), height (the rock's bbox height),
-- blocked_below (SeatingCurrentPoseClear fails when z < this), vanilla (not a top-up), no_update.
local function run(opts)
	local pos = point(20000, 20000, 20)
	local obj = { SuperBigMapDecorEnginePass = (not opts.vanilla) or nil, GetVisualPos = function() return pos end,
		GetPos = function() return pos end, GetPosXYZ = function() return pos:xyz() end,
		SetPos = function(_, p) pos = p end, GetEntity = function() return "StonesSlate_02" end,
		GetObjectBBox = function()
			local h = opts.height or 100
			return { minz = function() return pos.z end, maxz = function() return pos.z + h end }
		end }
	local vertices = { { 20000.51, 20000, 20 }, { 20000.51, 20001, 30 }, { 20001.51, 20000, 30 } }
	local map = { City = {}, mapdata = {}, GetMapSize = function() return 100000, 100000 end }
	local globals = { point = point, const = { HeightTileSize = 10 }, GetPreciseTicks = function() return 1 end,
		terrain = { GetTerrainType = function() return 1 end, GetHeight = function(_, x)
			return ground(type(x) == "table" and x.x or x)
		end } }
	local sector = { area = { minx = function() return 0 end, miny = function() return 0 end,
		maxx = function() return 100000 end, maxy = function() return 100000 end } }
	globals.GetMapSectorXY = function() return sector end
	SuperBigMap = { Engine = { Global = function(n) return globals[n] end, MapDataEnvironment = function() return "Surface" end } }
	dofile("Code/sbm_decoration_geometry.lua")
	local record = { complete = true, nodes = { { component = { triangles = { { 1, 2, 3 } } }, geometry = { vertices = vertices } } } }
	local verdicts, updates = {}, {}
	local validator = {
		SeatingEvidence = function()
			return { { obj = obj, confirmed = true, bounds = { 20000, 20000, 20, 20002, 20002, 30 },
				components = { { vertices = vertices, height = 10 } } } }
		end,
		SeatingPlacementClear = function() return true end,
		RecordSeating = function(_, _, from, to) obj.SuperBigMapSupportRepair = { version = 1, from = from, to = to }; return true end,
		CancelSeating = function() end,
		VerifyCorrection = function(_, changes, reason)
			local ok = pos.z <= opts.confirm_below
			verdicts[#verdicts + 1] = { reason = reason, z = pos.z, ok = ok }
			obj.SuperBigMapSupportValidation = { current_geometry_status = ok and "valid" or "inconclusive", placement_repaired = ok }
			return {}
		end,
		SurfaceSupportSummary = function()
			local v = obj.SuperBigMapSupportValidation
			local unresolved = (v and v.current_geometry_status == "valid") and 0 or (obj.SuperBigMapSeatingKeptInPlace and 0 or 1)
			return { eligible = 1, unresolved = unresolved }
		end,
	}
	if not opts.no_update then
		validator.UpdateSeating = function(_, o, to)
			updates[#updates + 1] = to[3]
			if not o.SuperBigMapSupportRepair then return false end
			o.SuperBigMapSupportRepair.to = to
			return true
		end
	end
	if opts.blocked_below then
		validator.SeatingCurrentPoseClear = function() return pos.z >= opts.blocked_below end
	end
	local refinement = assert(read("Code/sbm_decoration_validation.lua"):match("function Validator.RefineSeatingComponents.-\nend\n"))
	assert(load(refinement, "production terrain refinement", "t", setmetatable({ Validator = validator,
		contexts = { [map] = { by_object = { [obj] = record } } }, Global = function(n) return globals[n] end,
		Geometry = SuperBigMap.DecorationGeometry, World = function(_, p) return p end }, { __index = _G })))()
	SuperBigMap.DecorationValidation = validator
	SuperBigMap.TerrainCopy = { VerifyNativeHeightReference = function() return true end, ReleaseNativeHeightReference = function() end }
	dofile("Code/sbm_decoration_seating.lua")
	local result = SuperBigMap.DecorationSeating.Run(map)
	return result, { pos = pos, verdicts = verdicts, updates = updates, obj = obj }
end

-- 1. The 35N128E case: the planned seat (z 3) is unconfirmed; 5 units deeper is confirmed.
local r, w = run({ confirm_below = -2 })
check(r.corrected == 1 and r.rejected == 0 and not r.error and r.deeper_seats == 1, "seated by the deeper retry; the map does not fail")
check(w.pos.z == -2 and r.records[1].to[3] == -2 and r.records[1].deeper_seat == 5, "5 units below the planned seat, recorded")
check(w.verdicts[1].z == 3 and not w.verdicts[1].ok and w.verdicts[2].reason == "surface corrected placement (deeper seat)" and w.verdicts[2].ok,
	"the planned seat was checked first; the deeper one confirmed by the same independent check")
check(w.obj.SuperBigMapSupportRepair.to[3] == -2, "the repair annotation follows the deeper pose")

-- 2. Steps until confirmed; the first confirmed depth is kept.
local r2, w2 = run({ confirm_below = 3 - 18 })
check(r2.deeper_seats == 1 and w2.pos.z == 3 - 20 and r2.records[1].deeper_seat == 20, "5, 10, then 20: the first confirmed step")

-- 3. Bounded by a fifth of the rock's height: a 40-unit rock may go 8 deeper, so only the 5 step.
local r3, w3 = run({ confirm_below = 3 - 9, height = 40 })
check(r3.deeper_seats == nil and r3.rejected == 1 and r3.error and w3.pos.z == 20, "never deeper than its limit: rolled back as before, the map fails loudly")
check(#w3.verdicts == 3 and w3.verdicts[2].z == -2, "only the 5-unit step was tried, then the rollback check")

-- 4. Clear of neighbours at every step.
local r4, w4 = run({ confirm_below = -2, blocked_below = 0 })
check(r4.deeper_seats == nil and r4.rejected == 1 and w4.pos.z == 20, "a deeper pose into a neighbour is never verified or kept")

-- 5. Never confirmed: back on the planned pose, then the usual rollback to where it was.
local r5, w5 = run({ confirm_below = -1000 })
check(r5.deeper_seats == nil and w5.pos.z == 20 and w5.updates[#w5.updates] == 3, "every step tried, the planned pose restored, then rolled back")

-- 6. Vanilla rocks get the same retry (seated instead of kept floating in place).
local r6, w6 = run({ confirm_below = -2, vanilla = true })
check(r6.corrected == 1 and r6.kept_in_place == 0 and r6.deeper_seats == 1 and w6.pos.z <= -2
	and w6.pos.z == r6.records[1].to[3] and r6.records[1].deeper_seat > 0, "a vanilla rock is seated by the retry too (not kept floating)")

-- 7. Without the validator support the pass behaves exactly as before.
local r7, w7 = run({ confirm_below = -2, no_update = true })
check(r7.deeper_seats == nil and r7.rejected == 1 and w7.pos.z == 20, "no UpdateSeating: no retry")

-- 8. The real Validator.UpdateSeating.
local src = read("Code/sbm_decoration_validation.lua")
local fn = assert(src:match("function Validator.UpdateSeating%(map,obj,to%).-\n\treturn true\nend\n"), "UpdateSeating source")
local contexts = {}
local env = setmetatable({ Validator = {}, contexts = contexts,
	PersistedPoseKey = function(o) return "pose:" .. o.z end,
	Pose = function(o) return { z = o.z } end,
	BuildNodes = function(moved) moved.nodes = { { component = { bounds = { 0, 0, 0, 1, 1, 1 } } } } end,
	WorldBounds = function(_, b) return b end }, { __index = _G })
assert(load(fn, "Validator.UpdateSeating", "t", env))()
local V = env.Validator
local o = { z = 7 }
local m = {}
contexts[m] = { by_object = { [o] = { asset = "a" } } }
check(V.UpdateSeating(m, o, { 1, 2, 3 }) == false, "no annotation: refused")
o.SuperBigMapSupportRepair = { version = 2, from = { 0, 0, 0 }, to = { 0, 0, 0 } }
check(V.UpdateSeating(m, o, { 1, 2, 3 }) == false, "a foreign annotation: refused")
o.SuperBigMapSupportRepair = { version = 1, from = { 0, 0, 9 }, to = { 0, 0, 5 }, pose = "pose:5" }
check(V.UpdateSeating(m, o, { 0, 0, 3 }) == true and o.SuperBigMapSupportRepair.pose == "pose:7" and o.SuperBigMapSupportRepair.to[3] == 3
	and o.SuperBigMapSupportRepair.from[3] == 9, "this pass's annotation follows the pose (from kept)")
check(contexts[m].seated and contexts[m].seated[o] and contexts[m].seated[o].pose.z == 7, "and the seated pose for later checks")

-- 9. Wiring: only after a successful verification call, never when the check itself failed.
local seat = read("Code/sbm_decoration_seating.lua")
check(seat:find("if check_ok and verification and not verification.error then\n\t\t\tfor transaction in pairs(failed_transactions) do\n\t\t\t\tif Seating.DeeperSeat(map,validator,verify,transaction,point_fn) then", 1, true),
	"the retry runs on transactions the independent check rejected")

print("deeper seat: " .. checks .. " checks passed")
