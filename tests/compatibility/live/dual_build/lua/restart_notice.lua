-- Main menu only. Show the fresh-restart notice the way the mod does after a reload, read its
-- buttons and text, and close it through the harmless choice: OK where the sandbox hides quit
-- (NDA), Cancel where it exposes it (405907). It never quits the game and never writes profile
-- storage; if the profile already hides the notice it records that and stops.
-- Results are in SBM_DUAL_NOTICE.
local r = {stage = "starting"}
rawset(_G, "SBM_DUAL_NOTICE", r)
local function text_of(value)
	if type(value) == "string" then return value end
	if value == nil then return false end
	local ok, text = pcall(_InternalTranslate, value)
	return ok and text or tostring(value)
end
local function find_notice(win)
	local context = win.context
	if type(context) == "table" and context.title and text_of(context.title) == "Super Big Map"
		and win.actions then
		return win
	end
	for i = 1, #win do
		local found = find_notice(win[i])
		if found then return found end
	end
end
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local State = S.State
		local hidden, _, where = S.GetFreshRestartNoticeSuppressed()
		r.hidden_before, r.hidden_where = hidden and true or false, where or false
		if hidden then r.skipped = "the profile hides the notice" return end
		r.can_quit = type(S.Engine.Global("quit")) == "function"
		if find_notice(terminal.desktop) then return "a notice was already open" end
		-- The mod keeps its once-per-process marker in its own environment (env._G == env).
		local env = sbm_env()
		local shown_before = rawget(env, "SuperBigMapRestartNoticeShown")
		local saved_active, saved_session = State.active, State.expansion_session_active
		rawset(env, "SuperBigMapRestartNoticeShown", nil)
		-- The notice only shows for an active expanded session; hold that for its own check.
		State.active, State.expansion_session_active = true, true
		S.ShowFreshRestartNotice()
		local dialog
		local deadline = GetPreciseTicks() + 15000
		while not dialog and GetPreciseTicks() < deadline do
			Sleep(100)
			dialog = find_notice(terminal.desktop)
		end
		State.active, State.expansion_session_active = saved_active, saved_session
		if not dialog then
			rawset(env, "SuperBigMapRestartNoticeShown", shown_before)
			return "the notice did not open"
		end
		r.text = text_of(dialog.context.text)
		-- The player's choices are the ChoiceN actions; the dialog also has scrolling actions.
		r.buttons = {}
		for _, action in ipairs(dialog.actions) do
			local n = tonumber(string.match(tostring(action.ActionId), "^Choice(%d+)$"))
			if n then r.buttons[n] = {id = action.ActionId, name = text_of(action.ActionName)} end
		end
		local safe = r.can_quit and "Cancel" or "OK"
		for n, button in ipairs(r.buttons) do
			if button.name == safe then r.closed_with = n end
		end
		if not r.closed_with then return "no " .. safe .. " button" end
		dialog:Close(r.closed_with)
		Sleep(500)
		r.closed = find_notice(terminal.desktop) == nil
		r.shown_marker = rawget(env, "SuperBigMapRestartNoticeShown") == true
		r.hidden_after = S.GetFreshRestartNoticeSuppressed() and true or false
		rawset(env, "SuperBigMapRestartNoticeShown", shown_before)
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
