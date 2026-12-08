-- Set "Independent X, Y, Z scaling of decorations" (Options / Mods / Super Big Map) to P.on the
-- way the page's APPLY stores it: through the options object into account storage, which is then
-- written to disk. Off is the default, so turning it off removes the stored entry.
-- Results are in SBM_DUAL_SCALING_OPTION.
local r = {stage = "running", on = P.on}
rawset(_G, "SBM_DUAL_SCALING_OPTION", r)
local ok, problem = pcall(function()
	local S = sbm()
	local id = S.ModOptions.SCALING_OPTION
	local obj = OptionsCreateAndLoad()
	r.listed = false
	for _, prop in ipairs(obj:GetProperties()) do
		if prop.id == id then r.listed = tostring(prop.category) end
	end
	obj:SetProperty(id, P.on == true)
	ApplyOptionsObj(obj)
	SaveAccountStorage()
	local value = AccountStorage and AccountStorage.Options and AccountStorage.Options[id]
	if value == nil then value = "unset" end
	r.account = value
	r.choice = S.AxisScale.PlayerChoice()
end)
if not ok then r.error = tostring(problem) end
r.stage = r.error and "error" or "done"
