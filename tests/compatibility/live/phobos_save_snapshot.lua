-- Run on a paused copy of the Sol 101 colony before saving and after cold reload.
local maps = {}
for _, map in ipairs(LoadedMaps) do
	local heights = terrain.GetHeightGrid(map)
	local width, height = heights:size()
	local buildings, units = 0, 0
	map:MapForEach("map", "Building", function() buildings = buildings + 1 end)
	map:MapForEach("map", "Unit", function() units = units + 1 end)
	maps[#maps + 1] = {
		slot = map.slot, name = map.name, width = width, height = height,
		heights = tostring(xxhash(heights)), types = tostring(xxhash(terrain.GetTypeGrid(map))),
		buildings = buildings, units = units,
	}
end
SBMPhobosSaveSnapshot = {maps = maps, current = GetMapName(), buffer = config.MemorySavegameSize}
