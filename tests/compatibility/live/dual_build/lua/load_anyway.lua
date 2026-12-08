-- Answer the Steam build's older-save confirmation with "Load anyway", if it is showing.
local dlg = terminal.desktop:GetModalWindow()
if dlg and dlg.class == "PopupNotification" then
	local function choose(w)
		if w.Id == "ididChoice1" and _InternalTranslate(w:GetText()) == "Load anyway" then w:OnPress() return true end
		for i = 1, #w do if choose(w[i]) then return true end end
	end
	rawset(_G, "SBM_DUAL_LOAD_ANYWAY", choose(dlg) or false)
end
