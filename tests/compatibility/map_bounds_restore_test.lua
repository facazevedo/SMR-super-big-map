local expanded = {mapdata = {}}
local vanilla = {mapdata = {PassBorder = 300}}
local cfg = {FULL_MAP_PLAYABLE = true}
local globals = {CurrentMap = expanded, const = {MapPatchSize = 400, HeightTileSize = 100}}
SuperBigMap = {
	Config = cfg, SectorGrid = {IsModMap = function(map) return map == expanded end},
	Engine = {Global = function(k) return globals[k] end, IsLiveMap = function(map) return map ~= nil end},
}
dofile("Code/sbm_map_bounds.lua")
local bounds = SuperBigMap.MapBounds
for _, fields in ipairs({{}, {PassBorder=0, PassBorderTiles=0}, {PassBorder=900, PassBorderTiles=9},
	{PassBorderTiles=2}, {PassBorder=250}}) do
	local data = expanded.mapdata
	data.PassBorder, data.PassBorderTiles = fields.PassBorder, fields.PassBorderTiles
	cfg.EXPANDED_MAP_EDGE_BORDER = 401
	bounds.ResetMapDataBounds(expanded)
	assert(data.PassBorder == 800 and data.PassBorderTiles == 8, "round positive edges up to a map patch")
	cfg.EXPANDED_MAP_EDGE_BORDER = 0
	bounds.ResetMapDataBounds(expanded)
	assert(data.PassBorder == 0 and data.PassBorderTiles == 0, "allow access to the whole map")
	bounds.RestoreVanillaBehavior()
	assert(data.PassBorder == fields.PassBorder and data.PassBorderTiles == fields.PassBorderTiles)
	assert(data.SuperBigMapOriginalPassBorderCaptured == nil, "a later activation needs a fresh baseline")
end
bounds.ResetMapDataBounds(vanilla)
assert(vanilla.mapdata.PassBorder == 300 and vanilla.mapdata.SuperBigMapOriginalPassBorderCaptured == nil)
cfg.FULL_MAP_PLAYABLE = false
bounds.ResetMapDataBounds(expanded)
assert(expanded.mapdata.PassBorder == 250 and expanded.mapdata.SuperBigMapOriginalPassBorderCaptured == nil)
print("expanded map edge alignment, full access, vanilla gating and border restoration passed")
