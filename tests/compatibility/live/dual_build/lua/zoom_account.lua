-- Set the Max Zoom Level that new expanded colonies start with (Options / Mods / Super Big Map
-- outside an expanded game) to P.percent the way the page's APPLY stores it: through the options
-- object into account storage, which is then written to disk. P.percent false sets the default
-- (900%), which removes the stored entry. Results are in SBM_DUAL_ZOOM_ACCOUNT.
local r = {stage = "running", percent = P.percent}
rawset(_G, "SBM_DUAL_ZOOM_ACCOUNT", r)
local ok, problem = pcall(function()
	local S = sbm()
	local Z = S.ZoomOption
	local id = Z.ACCOUNT_OPTION_ID
	local obj = OptionsCreateAndLoad()
	r.listed = false
	for _, prop in ipairs(obj:GetProperties()) do
		if prop.id == id then r.listed = tostring(prop.category) end
	end
	local _, _, _, default = Z.Range()
	obj:SetProperty(id, P.percent or default)
	ApplyOptionsObj(obj)
	SaveAccountStorage()
	local value = AccountStorage and AccountStorage.Options and AccountStorage.Options[id]
	if value == nil then value = "unset" end
	r.account = value
	r.new_colony = Z.AccountPercent()
end)
if not ok then r.error = tostring(problem) end
r.stage = r.error and "error" or "done"
