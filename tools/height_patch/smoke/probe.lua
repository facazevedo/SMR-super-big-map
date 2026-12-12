-- Sample terrain heights on every loaded map at a fixed 8x8 grid; result in SBM_HP_SMOKE[P.label].
local out = rawget(_G, "SBM_HP_SMOKE") or {}
rawset(_G, "SBM_HP_SMOKE", out)
local r = {maps = {}, current = tostring(CurrentMap)}
out[P.label] = r
local ids = {}
if type(rawget(_G, "GameMaps")) == "table" then
	for id in pairs(GameMaps) do ids[#ids + 1] = id end
else
	ids[1] = CurrentMap
end
table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
for _, id in ipairs(ids) do
	local ok, w, h = pcall(terrain.GetMapSize, id)
	local m = {id = tostring(id), w = ok and w or nil, h = ok and h or nil, z = {}}
	if ok and type(w) == "number" then
		for iy = 1, 8 do
			for ix = 1, 8 do
				local x, y = (w * (2 * ix - 1)) // 16, (h * (2 * iy - 1)) // 16
				local okh, z = pcall(terrain.GetHeight, id, point(x, y))
				m.z[#m.z + 1] = okh and z or -1
			end
		end
	end
	r.maps[#r.maps + 1] = m
end
r.stage = "done"
