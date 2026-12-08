-- In an expanded game: open the in-game menu and walk to Options / Mods / Super Big Map as a player
-- does. Read Options / Display first (Max Zoom Level was there up to 1214 and must be gone), then
-- the page (Max Zoom Level first, with this savegame's value), then for each percent in
-- P.sequence drag the slider there and press APPLY, recording the stored value and the live camera
-- far-zoom distance after each. Leaves the menu closed. Screenshots are taken by the runner at the
-- "shot_*" stages. Results are in SBM_DUAL_OPTIONS_INGAME.
-- P: sequence (percents, may be empty), shot (screenshot name for the page, or false).
local r = {stage = "starting", steps = {}}
rawset(_G, "SBM_DUAL_OPTIONS_INGAME", r)
local function text_of(value, context)
	if type(value) == "string" then return value end
	if value == nil or value == false then return false end
	local ok, text = pcall(_InternalTranslate, value, context)
	return ok and text or tostring(value)
end
local function find(win, pred)
	if pred(win) then return win end
	for i = 1, #win do
		local found = find(win[i], pred)
		if found then return found end
	end
end
local function content_list()
	return find(terminal.desktop, function(w)
		return w.Id == "idList" and w.window_state ~= "destroying" and GetParentOfKind(w, "OptionsContentWindow")
	end)
end
local function rows(list)
	local out = {}
	for _, row in ipairs(list or {}) do
		if IsKindOf(row, "XWindow") then out[#out + 1] = row end
	end
	return out
end
local function wait_mode(mode, param)
	local deadline = GetPreciseTicks() + 15000
	while GetPreciseTicks() < deadline do
		Sleep(200)
		local list = content_list()
		local host = list and GetDialog(list)
		if host and host.Mode == mode and (param == nil or host.mode_param == param) then
			Sleep(600)
			return content_list(), host
		end
	end
	error("the Options dialog did not reach mode " .. mode)
end
local function shot(name)
	r.stage = "shot_" .. name
	while r.stage == "shot_" .. name do Sleep(100) end
end
-- The far-zoom distance of the normal (selection) camera. ZoomPlus multiplies
-- const.DefaultCameraRTS.LookatDistZoomOut, so vanilla is the value it captured before doing so
-- (the constant itself only while ZoomPlus has never been on). Overview has its own camera.
local function camera()
	local props = cameraRTS.GetProperties(1)
	local env = sbm_env()
	local zoom_plus = env and rawget(env, "SuperBigMapZoomPlus") or rawget(_G, "SuperBigMapZoomPlus")
	local default = const.DefaultCameraRTS and const.DefaultCameraRTS.LookatDistZoomOut or false
	return {mode = tostring(GetInGameInterfaceMode()), zoom_out = props and props.LookatDistZoomOut or false,
		default_zoom_out = default,
		vanilla_zoom_out = type(zoom_plus) == "table" and zoom_plus.original_default_zoom_out or default,
		zoom_plus = type(zoom_plus) == "table" and type(zoom_plus.IsEnabled) == "function" and zoom_plus.IsEnabled() or false}
end
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local M, Z = S.ModOptions, S.ZoomOption
		if not (MainMap and S.SectorGrid.IsModMap(MainMap)) then return "no expanded game is loaded" end
		r.session_value = g_SessionOptions and g_SessionOptions[Z.OPTION_ID] or false
		r.percent = Z.GetPercent()
		SetGameSpeed("pause")
		-- As a player would: dismiss the colony's opening messages and leave any build or overview
		-- mode, then press the menu key (the engine opens the menu only from the selection mode).
		r.before_menu = {mode = tostring(GetInGameInterfaceMode()), popups = 0}
		local deadline = GetPreciseTicks() + 20000
		while not GetDialog("IGMainMenu") and GetPreciseTicks() < deadline do
			while GetDialog("PopupNotification") do
				CloseDialog("PopupNotification")
				r.before_menu.popups = r.before_menu.popups + 1
				Sleep(200)
			end
			if GetInGameInterfaceMode() ~= "selection" then SetInGameInterfaceMode("selection") Sleep(300) end
			if not GameState.IGMainMenu then OpenIngameMainMenu() end
			Sleep(1000)
		end
		local menu = GetDialog("IGMainMenu")
		if not menu then return "the in-game menu did not open" end
		r.camera = camera() -- the selection camera, as the player left it
		Sleep(500)
		menu:SetMode("Options")
		local list = wait_mode("options")
		-- Options / Display, as a player opens it: no Max Zoom Level there.
		local display_row
		for _, row in ipairs(rows(list)) do
			if type(row.context) == "table" and row.context.id == "Display" then display_row = row end
		end
		if not display_row then return "no Display row in the in-game Options" end
		display_row:OnPress()
		local display_list, display_host = wait_mode("properties", display_row.context)
		r.display = {}
		for _, row in ipairs(rows(display_list)) do
			if row.prop_meta then r.display[#r.display + 1] = row.prop_meta.id end
		end
		-- Every Max Zoom Level property the options object lists, with its category.
		r.zoom_categories = {}
		for _, prop in ipairs(ResolvePropObj(display_host.context):GetProperties()) do
			if prop.id == Z.OPTION_ID then r.zoom_categories[#r.zoom_categories + 1] = tostring(prop.category) end
		end
		SetBackDialogMode(display_list) -- what BACK does (its OnActionEffect is "back")
		list = wait_mode("options")
		local category = M.Category()
		local mods_row
		for _, row in ipairs(rows(list)) do if row.context == category then mods_row = row end end
		if not mods_row then return "no Mods row in the in-game Options" end
		local function open_page()
			local _, host = wait_mode(category.id == "ModOptions" and "mod_choice" or "properties", category)
			local mods_list = content_list()
			local entry = mods_list:ResolveId(M.ROW_ID)
			if not entry then error("no Super Big Map entry in Mods") end
			entry:OnPress()
			local page_list, page_host = wait_mode("properties", M.Page)
			local page = {rows = {}}
			local zoom
			for _, row in ipairs(rows(page_list)) do
				if row.prop_meta then
					local slider = row:ResolveId("idSlider")
					page.rows[#page.rows + 1] = {id = row.prop_meta.id, name = text_of(row.prop_meta.name),
						enabled = row:GetEnabled() and true or false, slider = slider and slider:GetScroll() or false,
						value = ResolvePropObj(row.context):GetProperty(row.prop_meta.id)}
					if row.prop_meta.id == Z.OPTION_ID then zoom = row end
				end
			end
			return page, zoom, page_host
		end
		mods_row:OnPress()
		local page, zoom, host = open_page()
		r.page = page
		if P.shot then shot(P.shot) end
		for _, target in ipairs(P.sequence or {}) do
			if not zoom then return "no Max Zoom Level row on the page" end
			local step = {target = target}
			r.steps[#r.steps + 1] = step
			-- Drag the slider as a player does; the slider writes the bound option.
			local slider = zoom:ResolveId("idSlider")
			slider:ScrollTo(target)
			Sleep(200)
			step.slider = slider:GetScroll()
			step.edited = ResolvePropObj(zoom.context):GetProperty(Z.OPTION_ID)
			-- Press APPLY (the page's own action), which saves the option and sends OptionsApply.
			local apply = host:ActionById("applyOptions")
			if not apply then return "the page has no APPLY action" end
			apply:OnAction(host, "mouse")
			deadline = GetPreciseTicks() + 15000
			while IsValidThread(rawget(_G, "g_ApplyOptionsThread")) and GetPreciseTicks() < deadline do Sleep(100) end
			Sleep(500)
			step.session_value = g_SessionOptions and g_SessionOptions[Z.OPTION_ID] or false
			step.percent = Z.GetPercent()
			step.camera = camera()
			-- APPLY returns to the Mods list; open the page again for the next value.
			page, zoom, host = open_page()
			step.page_value = false
			for _, row in ipairs(page.rows) do
				if row.id == Z.OPTION_ID then step.page_value = row.value end
			end
		end
		CloseIngameMainMenu()
		Sleep(500)
		r.closed = GetDialog("IGMainMenu") == nil and content_list() == nil
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
