-- Use on an expanded save made by the published mod, before and after upgrading.
-- Compare sorted rows so different object enumeration order cannot mask a change.
local map = MainMap
local mod = table.find_value(ModsLoaded, "id", "SuperBigMap").env.SuperBigMap
if not map or not map.City or not mod.SectorGrid.IsModMap(map) or map.SuperBigMapSurfaceStretchFailed then
	error("expanded colony is unavailable")
end
if next(map.SBMAxisScaleEdits or {}) or map.SuperBigMapDecorationAxisStretch then
	error("loading the published colony added a decoration stretch")
end

local sectors, rocks, deposits = {}, {}, {}
for x, column in ipairs(map.City.MapSectors) do
	for y, sector in ipairs(column) do
		sectors[#sectors + 1] = table.concat({x, y, sector.status}, "|")
	end
end
if mod.AxisScale and mod.AxisScale.IndependentDecorationsEnabled() then
	error("independent decoration scaling is enabled for a published colony")
end
map:MapForEach("map", "CObject", function(obj)
	if mod.RockGrounding.Eligible(obj) then
		rocks[#rocks + 1] = table.concat({obj.class, obj:GetEntity(), tostring(obj:GetPos()),
			tostring(obj:GetAxis()), obj:GetAngle(), obj:GetScale(), tostring(obj:GetMirrored()),
			tostring(obj:GetSurfacesBBox(EntitySurfaces.Collision))}, "|")
	elseif IsKindOf(obj, "SubsurfaceDepositMarker") or IsKindOf(obj, "TerrainDepositMarker")
		or IsKindOf(obj, "SurfaceDepositMarker") then
		deposits[#deposits + 1] = table.concat({obj.class, tostring(obj:GetPos()),
			tostring(obj.resource), tostring(obj.amount)}, "|")
	end
end)
if #sectors ~= 400 or #rocks == 0 or #deposits == 0 then error("missing published map content") end
local function digest(rows)
	table.sort(rows)
	return tostring(xxhash(table.concat(rows, "\n")))
end
rawset(_G, "SBMPublishedSaveSnapshot", {sectors = #sectors, sector_hash = digest(sectors),
	rocks = #rocks, rock_hash = digest(rocks), deposits = #deposits, deposit_hash = digest(deposits)})
local expected = rawget(_G, "SBMPublishedSaveExpected")
if expected then
	for key, value in pairs(rawget(_G, "SBMPublishedSaveSnapshot")) do
		if expected[key] ~= value then
			error(string.format("published save changed %s (expected %s, got %s)",
				key, tostring(expected[key]), tostring(value)))
		end
	end
end
