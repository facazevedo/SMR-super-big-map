-- Set "Apply Height Patch for Uniform Stretching" to P.on the way the page's APPLY stores it.
-- Results are in SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running", on = P.on}
SBM_HP_FLOW[P.label] = r
CreateRealTimeThread(function()
	local ok, problem = pcall(function()
		local S = sbm()
		local id = S.ModOptions.HEIGHT_PATCH_OPTION
		local obj = OptionsCreateAndLoad()
		r.listed = false
		for _, prop in ipairs(obj:GetProperties()) do
			if prop.id == id then r.listed = tostring(prop.category); r.hidden = prop.no_edit and prop.no_edit() or false end
		end
		obj:SetProperty(id, P.on == true)
		ApplyOptionsObj(obj)
		SaveAccountStorage()
		r.account = AccountStorage and AccountStorage.Options and AccountStorage.Options[id]
		if r.account == nil then r.account = "unset" end
		r.option = S.HeightPatch.OptionOn()
		Sleep(3000)
		r.status = S.HeightPatch.Status()
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
