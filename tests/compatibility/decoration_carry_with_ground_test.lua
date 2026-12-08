-- Independent X, Y, Z scaling keeps every original decoration at its stretched pose (the vanilla pose
-- scaled per axis), with no later re-seating. The outer resource pass reshapes ground after that pose
-- is set, so originals in its dirty regions must move with their ground: same height above it as
-- before. A crater at 57S168E floated 5.45 m above its vanilla x 4/3 height without this (2026-12-07).
-- Uniform colonies re-seat their decorations instead, so nothing is captured for them.
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local handle = io.open("Code/sbm_terrain_copy.lua", "rb")
if not handle then error("cannot read Code/sbm_terrain_copy.lua") end
local source = handle:read("a"):gsub("\r\n", "\n")
handle:close()
local block = source:match("(local function CaptureDecorationGround%(.-\nend\n\nlocal function CarryDecorationsWithGround%(.-\nend\n)")
assert(block, "carry helpers not found")

local function point(x, y, z)
	return {x = x, y = y, _z = z, z = function(self) return self._z end}
end
local function make_obj(x, y, z, opts)
	opts = opts or {}
	local o = {pos = {x, y, z}, scales = opts.scales ~= false, engine = opts.engine, valid_z = opts.valid_z ~= false,
		set_calls = 0}
	o.SuperBigMapDecorEnginePass = opts.engine
	function o:IsValidZ() return self.valid_z end
	function o:SetPos(p)
		if opts.fail_set then error("injected SetPos failure") end
		self.set_calls = self.set_calls + 1
		self.pos = {p.x, p.y, p._z}
	end
	return o
end

local heights = {}
local function ground(x, y) return heights[x .. "," .. y] or 1000 end
local terrain_api = {GetHeight = function(_, x, y) return ground(x, y) end}
local area_queries = {}
local function make_map(objects, retain)
	return {
		SuperBigMapRetainNativeDecorationPositions = retain,
		MapForEach = function(self, area, class, fn)
			assert(class == "CObject")
			area_queries[#area_queries + 1] = area
			for _, o in ipairs(objects) do
				local x, y = o.pos[1], o.pos[2]
				if x >= area[1] and x <= area[3] and y >= area[2] and y <= area[4] then fn(o) end
			end
		end,
	}
end

local env = setmetatable({
	Global = function(name)
		if name == "box" then return function(...) return {...} end end
		if name == "point" then return point end
		if name == "IsValid" then return function(o) return not o.deleted end end
	end,
	SafeCall = function(fn, ...) local ok, v = pcall(fn, ...); if ok then return v end end,
	ObjectScalesWithTerrain = function(o) return o.scales end,
	ObjectPosition = function(o) return point(o.pos[1], o.pos[2], o.pos[3]) end,
	PointXY = function(p) return p.x, p.y end,
}, {__index = _G})
local chunk = load(block .. "\nreturn CaptureDecorationGround, CarryDecorationsWithGround", "carry helpers", "t", env)
local Capture, Carry = chunk()

local tile = 100
-- One dirty region: cells 10..20 → world 1000..2000, padded by one tile to 900..2100.
local regions = {{x0 = 10, y0 = 10, x1 = 20, y1 = 20}}
local crater = make_obj(1500, 1500, 1800)            -- explicit Z, 800 above ground 1000
local edge = make_obj(2050, 950, 1300)               -- inside the one-tile padding
local outside = make_obj(5000, 5000, 1300)           -- not in any dirty region
local follower = make_obj(1200, 1200, 1000, {valid_z = false}) -- follows the terrain already
local added = make_obj(1600, 1600, 1500, {engine = true})       -- engine-pass addition, re-seated elsewhere
local building = make_obj(1700, 1700, 1500, {scales = false})   -- not a decoration
local deleted = make_obj(1800, 1800, 1400)
local objects = {crater, edge, outside, follower, added, building, deleted}

-- Enabled path: independent scaling keeps native poses.
local map = make_map(objects, true)
local records = Capture(map, regions, terrain_api, tile)
assert(type(records) == "table", "independent colonies capture the ground")
local captured = {}
for _, r in ipairs(records) do captured[r.obj] = r end
assert(captured[crater] and captured[edge] and captured[deleted], "originals in and next to the reshaped region")
assert(not captured[outside], "only reshaped regions")
assert(not captured[follower], "terrain-following objects already move with the ground")
assert(not captured[added], "engine-pass additions are seated separately")
assert(not captured[building], "only objects that scale with the terrain")
assert(area_queries[1][1] == 900 and area_queries[1][3] == 2100, "regions are height cells padded by one tile")

-- The new ground: lowered 545 under the crater (the 57S168E case), raised 200 at the edge.
heights["1500,1500"] = 1000 - 545
heights["2050,950"] = 1200
deleted.deleted = true
local carried, failures = Carry(map, records, terrain_api)
assert(carried == 2 and failures == 0, "two carried, got " .. carried .. "/" .. failures)
assert(crater.pos[1] == 1500 and crater.pos[2] == 1500 and crater.pos[3] == 1800 - 545,
	"same height above the reshaped ground, same X and Y")
assert(edge.pos[3] == 1500, "raised with its ground")
assert(deleted.set_calls == 0, "objects deleted meanwhile are left alone")
assert(outside.pos[3] == 1300 and follower.set_calls == 0 and added.set_calls == 0 and building.set_calls == 0)

-- Unchanged ground: no write.
local still = make_obj(1300, 1300, 1700)
heights = {}
local still_records = Capture(make_map({still}, true), regions, terrain_api, tile)
assert(#still_records == 1)
assert(select(1, Carry(map, still_records, terrain_api)) == 0 and still.set_calls == 0, "unchanged ground is not rewritten")

-- A failing SetPos is counted, not raised.
local stuck = make_obj(1400, 1400, 1600, {fail_set = true})
local stuck_records = Capture(make_map({stuck}, true), regions, terrain_api, tile)
heights["1400,1400"] = 900
local c2, f2 = Carry(map, stuck_records, terrain_api)
assert(c2 == 0 and f2 == 1, "failures are reported")

-- Disabled path: uniform colonies re-seat their decorations, so nothing is captured or moved.
area_queries = {}
assert(Capture(make_map(objects, false), regions, terrain_api, tile) == nil, "uniform colonies are not carried")
assert(Capture(make_map(objects, nil), regions, terrain_api, tile) == nil, "colonies without the flag are not carried")
assert(#area_queries == 0, "no map query in uniform colonies")
assert(Capture(make_map(objects, true), {}, terrain_api, tile) == nil, "no reshaped region")
assert(select(1, Carry(map, nil, terrain_api)) == 0)

-- Wiring: the ground is captured before the new heights are installed and carried only after they are.
local wiring = source:match("local ground = CaptureDecorationGround%(map, dirty_height_regions, terrain_api, height_tile%)\n"
	.. "%s*set_ok, set_error = pcall%(terrain_api%.SetHeightGrid, map, grid%)\n"
	.. "%s*if set_ok and ground then\n"
	.. "%s*decorations_carried, carry_failures = CarryDecorationsWithGround%(map, ground, terrain_api%)")
assert(wiring, "capture → SetHeightGrid → carry order in PrepareOuterResourceTerrain")
assert(source:find("decorations_carried_with_ground = decorations_carried", 1, true), "reported")
print("decoration carry with ground passed")
