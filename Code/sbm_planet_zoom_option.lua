-- Super Big Map -- the "Planet Zoom" switch (Options -> Mods -> Super Big Map, after Background).
--
-- Owner request 2026-11-07: "an option called Planet Zoom inside the mods options that can be On or Off
-- that will allow the user do the second planet view or not". On: in the overview with a Mars
-- background, zooming out once more hides the map and shows Mars on its own (sbm_admire_mars); Off:
-- the overview's zoom is the game's. On by default (the feature as first shipped).
--
-- The row itself is one of the page's settings in sbm_mod_options.lua (account storage, so it is
-- remembered for every game and across restarts); this module only reads the stored value.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Global = SuperBigMap.Engine.Global

local PlanetZoomOption = {}
PlanetZoomOption.OPTION_ID = "SuperBigMapPlanetZoom"
PlanetZoomOption.DEFAULT = true

-- The saved choice, or On when unset (mod code cannot see AccountStorage itself: read through the
-- game's own accessor, ModOptions.AccountValue).
function PlanetZoomOption.Get()
	local value
	local options = SuperBigMap.ModOptions
	if type(options) == "table" and type(options.AccountValue) == "function" then
		value = options.AccountValue(PlanetZoomOption.OPTION_ID)
	else
		local get = Global("GetAccountStorageOptionValue")
		if type(get) == "function" then
			local ok, v = pcall(get, PlanetZoomOption.OPTION_ID)
			if ok then value = v end
		end
	end
	if value == false or value == true then return value end
	return PlanetZoomOption.DEFAULT
end

SuperBigMap.PlanetZoomOption = PlanetZoomOption
