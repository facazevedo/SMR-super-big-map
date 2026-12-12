-- Answers the questions a load can ask, if one is showing, and records any other question on the
-- load's result (SBM_DUAL_LOAD.question), so a load that waits on an unanswered dialog fails with
-- its text instead of timing out:
--   * the Steam build's older-save confirmation: "Load anyway";
--   * with P.older_game: Steam 1.2's refusal of a save from an older game version ("This savegame
--     is from an older version ..."), answered with OK.
local r = rawget(_G, "SBM_DUAL_LOAD")
local dlg = terminal.desktop:GetModalWindow()
local function find(w, id, depth)
	if depth > 16 then return end
	if w.Id == id then return w end
	for i = 1, #w do
		local found = find(w[i], id, depth + 1)
		if found then return found end
	end
end
local function texts(w, out, depth)
	if depth > 16 then return out end
	if type(w.GetText) == "function" then
		local ok, text = pcall(function() return _InternalTranslate(w:GetText()) end)
		if ok and type(text) == "string" and text ~= "" then out[#out + 1] = text end
	end
	for i = 1, #w do texts(w[i], out, depth + 1) end
	return out
end
local ok_button = dlg and find(dlg, "idOk", 0)
local choice = dlg and find(dlg, "ididChoice1", 0)
if not (ok_button or choice) then
	-- No question is showing (the loading screen is not one).
	if type(r) == "table" then r.question = nil end
	return
end
local text = table.concat(texts(dlg, {}, 0), " | ")
if dlg.class == "PopupNotification" and choice and _InternalTranslate(choice:GetText()) == "Load anyway" then
	choice:OnPress()
	rawset(_G, "SBM_DUAL_LOAD_ANYWAY", true)
	return
end
if P.older_game and dlg.class == "StdMessageDialog" and ok_button and text:find("older version", 1, true) then
	if type(r) == "table" then r.older_game_refused = text end
	ok_button:OnPress()
	return
end
if type(r) == "table" then
	if type(r.question) ~= "table" or r.question.text ~= text then
		r.question = {text = text, class = dlg.class, since = RealTime()}
	end
	r.question.waited = RealTime() - r.question.since
end
