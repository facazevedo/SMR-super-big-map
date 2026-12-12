-- The height patch row's lock (version 1262): what opening Options shows, and with P.tamper a
-- reset of the Super Big Map page to defaults, applied. Results are in SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running"}
SBM_HP_FLOW[P.label] = r
CreateRealTimeThread(function()
	local ok, problem = pcall(function()
		local S = sbm()
		local id = S.ModOptions.HEIGHT_PATCH_OPTION
		r.gameplay = GameState.gameplay and true or false
		r.locked = S.HeightPatch.Locked()
		S.ModOptions.Install() -- what opening Options does (DialogSetMode "options")
		for _, prop in ipairs(OptionsObject.properties) do
			if prop.id == id then r.read_only = prop.read_only; r.hidden = prop.no_edit and prop.no_edit() or false end
		end
		r.reset_skips = GameDisabledOptions[id] == true
		r.option = S.HeightPatch.OptionOn()
		r.bound = S.HeightPatch.Status().bound
		if P.tamper then
			local obj = OptionsCreateAndLoad()
			obj:ResetOptionsByCategory(S.ModOptions.PAGE_ID)
			r.value_after_reset = obj:GetProperty(id)
			ApplyOptionsObj(obj)
			SaveAccountStorage()
			Sleep(3000)
			r.option_after_reset = S.HeightPatch.OptionOn()
			r.bound_after_reset = S.HeightPatch.Status().bound
		end
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
