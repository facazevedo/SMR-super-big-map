-- Answer the height patch load question with P.answer ("ok" = Apply, "cancel"). Sets SBM_HP_ANSWER.
local answered = false
for box in pairs(rawget(_G, "g_OpenMessageBoxes") or {}) do
	local title = box.context and box.context.title
	local text = title and _InternalTranslate(title) or ""
	if text == "Height Patch" then box:Close(P.answer); answered = true end
end
rawset(_G, "SBM_HP_ANSWER", answered)
