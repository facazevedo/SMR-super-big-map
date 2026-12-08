-- Engine.MaxObjectScale: the stretch clamps decoration scales at the engine's own limit
-- (const.GameObjectMaxScale, 2047 on both supported builds, measured in game on 2026-12-07), not at
-- 500%: vanilla authors decorations up to 600% (craters at 542%), and a 500% clamp left them smaller
-- than in vanilla instead of growing them with the map. const.MaxScale (250) is only the editor's
-- slider range and must not be used.
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local saved_const = rawget(_G, "const")
SuperBigMap = {}
dofile("Code/sbm_engine.lua")
local Engine = SuperBigMap.Engine
rawset(_G, "const", {GameObjectMaxScale = 2047, MaxScale = 250})
assert(Engine.MaxObjectScale() == 2047, "the engine's object scale limit")
rawset(_G, "const", {GameObjectMaxScale = 4000, MaxScale = 250})
assert(Engine.MaxObjectScale() == 4000, "read from the running engine, not hard-coded")
rawset(_G, "const", {MaxScale = 250})
assert(Engine.MaxObjectScale() == 2047, "the measured limit when the constant is missing, never the editor's 250")
rawset(_G, "const", nil)
assert(Engine.MaxObjectScale() == 2047, "no const table")
rawset(_G, "const", saved_const)
-- No 500% clamp is left in the stretch code.
for _, file in ipairs({"Code/sbm_terrain_copy.lua", "Code/sbm_axis_scale.lua", "Code/sbm_decor_topup.lua",
		"Code/sbm_map_generation.lua"}) do
	local handle = io.open(file, "rb")
	if not handle then error("cannot read " .. file) end
	local source = handle:read("a")
	handle:close()
	for line in source:gmatch("[^\n]+") do
		if (line:find("math%.min%(%s*500%s*,") and line:lower():find("scale")) or line:find("MAX_SCALE%s*=%s*500") then
			error(file .. " still clamps object scale at 500%: " .. line)
		end
	end
end
print("engine object scale limit passed")
