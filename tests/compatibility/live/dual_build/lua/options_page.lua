-- Main menu only. Open Options the way a player does and walk to Options / Mods / Super Big Map:
-- the Mods category row, the Super Big Map entry among the mods (alphabetical), the page with Info,
-- the Max Zoom Level that new expanded colonies start with, the "Independent X, Y, Z scaling of
-- decorations" checkbox (unchecked unless the account chose it), and the Info guide. Then show the same page with the French table loaded from the
-- mod's own CSV (restored afterwards), and return to the main menu. Writes no storage.
-- Screenshots are taken by the runner at each "shot_*" stage. Results are in SBM_DUAL_OPTIONS.
local r = {stage = "starting", shots = {}}
rawset(_G, "SBM_DUAL_OPTIONS", r)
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
local function entries(list)
	local out = {}
	for _, row in ipairs(rows(list)) do
		if IsKindOf(row, "MenuEntrySmall") then out[#out + 1] = text_of(row.Text, row.context) or "" end
	end
	return out
end
-- Wait until the content list belongs to the given mode (and mode parameter) and has settled.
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
	r.shots[#r.shots + 1] = name
	r.stage = "shot_" .. name
	while r.stage == "shot_" .. name do Sleep(100) end
end
local function page_state(S)
	local M = S.ModOptions
	local list = wait_mode("properties", M.Page)
	local page = {entries = entries(list), rows = {}}
	for _, row in ipairs(rows(list)) do
		if row.prop_meta then
			local checkbox = row:ResolveId(M.CHECKBOX_ID)
			local slider = row:ResolveId("idSlider")
			page.rows[#page.rows + 1] = {id = row.prop_meta.id, name = text_of(row.prop_meta.name),
				checkbox = checkbox and true or false, checked = checkbox and checkbox:GetCheck() or false,
				enabled = row:GetEnabled() and true or false, slider = slider and slider:GetScroll() or false,
				value = ResolvePropObj(row.context):GetProperty(row.prop_meta.id), row = row}
		end
	end
	page.info_entry = list:ResolveId(M.INFO_ENTRY_ID) and text_of(list:ResolveId(M.INFO_ENTRY_ID).Text) or false
	return page, list
end
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local M = S.ModOptions
		local menu = GetDialog("PGMainMenu")
		if not menu then return "not at the main menu" end
		r.account_value = AccountStorage and AccountStorage.Options
			and AccountStorage.Options[M.SCALING_OPTION]
		if r.account_value == nil then r.account_value = "unset" end
		-- The zoom new expanded colonies start with (account storage; 900% unless the player chose).
		r.new_colony_zoom = S.ZoomOption.AccountPercent()
		local category = M.Category()
		r.category = category and {id = category.id, name = text_of(category.display_name),
			created_by_sbm = category.SuperBigMapCreated == true} or false
		r.categories = {}
		for _, c in ipairs(OptionsCategories) do r.categories[#r.categories + 1] = tostring(c.id) end

		menu:SetMode("Options")
		local list = wait_mode("options")
		r.option_rows = entries(list)
		local mods_row
		for _, row in ipairs(rows(list)) do if row.context == category then mods_row = row end end
		if not mods_row then return "no Mods row in Options" end
		-- What the player reads: the row's own text, not the category's name.
		r.mods_row = text_of(mods_row.Text, mods_row.context) or ""
		shot("options")

		mods_row:OnPress()
		local mods_list, host = wait_mode(category.id == "ModOptions" and "mod_choice" or "properties", category)
		r.mods_mode = host.Mode
		r.mods_entries = entries(mods_list)
		local title = host:ResolveId("idTitle")
		r.mods_subtitle = title and title.idSubtitle and text_of(title.idSubtitle.Text) or false
		shot("mods")

		local entry = mods_list:ResolveId(M.ROW_ID)
		if not entry then return "no Super Big Map entry in Mods" end
		entry:OnPress()
		local page, page_list = page_state(S)
		r.page = page
		-- Click the row twice as a player would: the checkbox follows, and the value ends unchanged.
		local scaling
		for _, row in ipairs(page.rows) do
			if row.id == M.SCALING_OPTION then scaling = row.row end
			row.row = nil
		end
		if scaling then
			local checkbox = scaling:ResolveId(M.CHECKBOX_ID)
			local pos = scaling.box and scaling.box:Center() or point20
			r.clicks = {}
			for i = 1, 2 do
				scaling:OnMouseButtonDown(pos, "L")
				Sleep(100)
				r.clicks[i] = {checked = checkbox and checkbox:GetCheck() or false,
					value = ResolveValue(scaling.context, M.SCALING_OPTION) and true or false}
			end
		end
		shot("page")

		page_list:ResolveId(M.INFO_ENTRY_ID):OnPress()
		local info_list = wait_mode("items", M.Info)
		local panel = info_list:ResolveId(M.INFO_PANEL_ID)
		r.info = {panel = panel and true or false, title = panel and text_of(panel.Title) or false, lines = {}}
		if panel and panel.idContent then
			for _, line in ipairs(panel.idContent) do
				if line.Text then r.info.lines[#r.info.lines + 1] = text_of(line.Text) end
			end
		end
		shot("info")

		-- The same page in French, from the mod's own table.
		local mod = table.find_value(ModsLoaded, "id", "SuperBigMap")
		local french
		for _, loctable in ipairs(mod and mod.loctables or {}) do
			if loctable.language == "French" then french = loctable.filename end
		end
		r.loctables = mod and #(mod.loctables or {}) or 0
		if not french then return "no French table registered" end
		local loaded = {}
		LoadCSV(french, loaded, {[1] = "id", [2] = "text", [3] = "translation"}, "omit_captions")
		r.french_rows = #loaded
		local saved = {}
		for _, row in ipairs(loaded) do
			local id = tonumber(row.id)
			if id then saved[id] = TranslationTable[id] or false; TranslationTable[id] = row.translation end
		end
		-- Debug executables use English text for English; report French while the table is loaded.
		local get_language = GetLanguage
		rawset(_G, "GetLanguage", function() return "French" end)
		Msg("TranslationChanged")
		SetDialogMode(info_list, "properties", M.Page)
		r.french, list = page_state(S)
		r.french.expand_map = S.Localization.Text("expand_map")
		r.french.phase = S.Localization.Phase("Expanding the underground map")
		for _, row in ipairs(r.french.rows) do row.row = nil end
		shot("page_french")
		rawset(_G, "GetLanguage", get_language)
		for id, value in pairs(saved) do TranslationTable[id] = value or nil end
		Msg("TranslationChanged")
		r.restored_expand_map = S.Localization.Text("expand_map")

		menu:SetMode("Main")
		Sleep(500)
		r.closed = content_list() == nil
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
