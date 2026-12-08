-- Boot time (run from the harness's user-config.lua project hook, before the game loads its DLC):
-- start this game with no DLC. The engine calls LoadDlcs() right after AccountStorageLoaded
-- (CommonLua/Core/autorun.lua StartupSequence); there every DLC's pre_load answers "remove", the
-- engine's own way for a DLC to decline loading (CommonLua/Dlc.lua DlcPreLoad), so no DLC code,
-- data or savegame requirement is active. SBM_DUAL_NO_DLC lists the DLC that were removed.
OnMsg.AccountStorageLoaded = function()
	local preload = rawget(_G, "DlcPreLoad")
	if type(preload) ~= "function" or rawget(_G, "SBM_DUAL_NO_DLC") then return end
	local state = {removed = {}}
	rawset(_G, "SBM_DUAL_NO_DLC", state)
	rawset(_G, "DlcPreLoad", function(dlcs)
		for _, dlc in ipairs(dlcs or {}) do
			state.removed[#state.removed + 1] = tostring(dlc.name)
			dlc.pre_load = function() return "remove" end
		end
		return preload(dlcs)
	end)
end
