local map, clone = {}, {}
local colors = {111,222,333}
local source = {class = "Rocks_03", pos = 100, GetAngle = function() return 90 end,
	GetScale = function() return 125 end, GetColorizationPalette = function() return "Mars" end,
	GetColorsAsTable = function() return colors end, GetGameFlags = function() return 4 end}
function clone:CopyProperties(original) assert(original == source) end
for _, field in ipairs({"Pos","Angle","Scale","ColorizationPalette","GameFlags"}) do
	clone["Set"..field] = function(self, value) self[field] = value end
end
function clone:SetColorsFromTable(value) self.colors = value end
local placed = 0
local globals = {PlaceObject = function(class, _, target, _, pos)
	assert(class == source.class and target == map and pos == 113)
	placed = placed + 1
	return clone
end}
local processed = 0
SuperBigMap = {Engine = {Global = function(k) return globals[k] end, TryCall = pcall,
	SafeCall = function(fn, ...) return fn(...) end, ObjectPos = function(obj) return obj.pos end},
	DepositRules = {ProcessClone = function(target, original, copy)
		assert(target == map and original == source and copy == clone)
		processed = processed + 1
	end}}
dofile("Code/sbm_object_clone.lua")
local api = SuperBigMap.ObjectClone
for _, class in ipairs({"Rocks_03","Cliff_01","PrefabFeatureMarker","CaveInRubble","TunnelBlockerRubble"}) do
	assert(api.ObjectScalesWithTerrain({class=class}), class)
end
for _, class in ipairs({"SubsurfaceDepositMarker","MapSector","UndergroundPassage","ElevatorBuildIndicator_SurfaceDecal"}) do
	assert(not api.ObjectScalesWithTerrain(setmetatable({}, {__index={class=class}})), class)
end
assert(api.CloneObjectAtOffset(map, source, 13) == clone)
assert(placed == 1 and processed == 1 and clone.SuperBigMapEnrichmentClone)
assert(clone.Pos == 113 and clone.Angle == 90 and clone.Scale == 125 and clone.GameFlags == 4)
assert(clone.ColorizationPalette == "Mars" and clone.colors == colors)
assert(api.CloneObjectAtOffset(map, source, 13, true) == clone and processed == 1)
globals.PlaceObject = function() error("placement failed") end
assert(api.CloneObjectAtOffset(map, source, 13) == false and processed == 1)
print("decoration scaling eligibility, clone appearance and deposit processing passed")
