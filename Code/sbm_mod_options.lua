-- Super Big Map -- the "Super Big Map" page under Options / Mods.
--
-- Follows Copy & Paste's options page (Copy-&-Paste/Code/cp_options.lua): the mod adds its own
-- entry to the Mods category's list, and that entry opens a properties page whose rows are
-- OptionsObject properties with category PAGE_ID. The engine stores and applies them like any
-- other option. A page-level Info entry opens a guide.
--
-- Sharing the Mods category. Another mod may already have created it (Copy & Paste, or any mod
-- following the same convention), or the engine's own category ("ModOptions") may exist; this
-- module then only adds its entry. Only when no Mods category exists does it create one, and on
-- uninstall it removes that category only while it is still the sole owner of its visibility.
-- Whichever category is shared, the player sees it as MODS: its row in Options and the subtitle
-- of the mod list (the engine names its own category "Mod Options" and the list "MOD OPTIONS").
-- Every mod following the convention writes the same text, so the order they run in does not
-- matter; a mod that leaves puts back what it replaced only while its own text is still shown.
-- The entries are kept in alphabetical order; equal names keep their order, so several mods
-- sorting the same list agree.
--
-- The page holds:
--   Info                                          the guide (every session);
--   Background                                    what surrounds the map in the overview: Classic,
--                                                 Rotating Mars or Static Mars (the default), stored
--                                                 with the account (sbm_background_option.lua);
--   Planet Zoom                                   On (default) / Off: zooming out past the overview
--                                                 shows Mars on its own (sbm_planet_zoom_option.lua,
--                                                 sbm_admire_mars.lua), stored with the account;
--   Max Zoom Level                                always. In an expanded colony it is that
--                                                 savegame's own value (sbm_zoom_option.lua);
--                                                 anywhere else it is the account's value that new
--                                                 expanded colonies start with (ZOOM_OPTION);
--   Independent X, Y, Z scaling of decorations    off by default, stored with the account and read
--                                                 when the next expanded colony starts
--                                                 (AxisScale.StartExpandedColony);
--   Apply Height Patch for Uniform Stretching     off by default, stored with the account; PC and
--                                                 Steam 1.2 only, hidden elsewhere
--                                                 (sbm_height_patch.lua).

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global

local ModOptions = {}
SuperBigMap.ModOptions = ModOptions

ModOptions.PAGE_ID = "SuperBigMap"
ModOptions.ROW_ID = "idSuperBigMapModsEntry"
ModOptions.INFO_ENTRY_ID = "idSuperBigMapInfoEntry"
ModOptions.INFO_PANEL_ID = "idSuperBigMapInfoPanel"
ModOptions.CHECKBOX_ID = "idSuperBigMapCheckbox"
ModOptions.SCALING_OPTION = "SuperBigMapIndependentDecorationScale"
ModOptions.HEIGHT_PATCH_OPTION = "SuperBigMapUniformHeightPatch"

-- The height patch row and its guide section exist only where the patch can run (PC, Steam 1.2).
local function height_patch_visible()
	local patch = SuperBigMap.HeightPatch
	return type(patch) == "table" and type(patch.Visible) == "function" and patch.Visible() == true
end
ModOptions.HeightPatchVisible = height_patch_visible

-- The height patch is chosen before a new colony starts; while one runs the row is read-only.
local function height_patch_locked()
	local patch = SuperBigMap.HeightPatch
	return type(patch) == "table" and type(patch.Locked) == "function" and patch.Locked() == true
end

local function untranslated(s)
	local fn = Global("Untranslated")
	return type(fn) == "function" and fn(s) or s
end

-- A translatable text (sbm_localization), or the English where that module is not loaded.
local function loc(key)
	local L = SuperBigMap.Localization
	if type(L) == "table" and type(L.T) == "function" then return L.T(key) end
	return key
end

local function caps(key, fallback)
	local T = Global("T")
	if type(T) == "function" and type(SuperBigMap.Localization) == "table" then
		return T({ "<uppercase(text)>", text = loc(key) })
	end
	return untranslated(fallback)
end

-- The mod's name is a proper name and stays untranslated.
local page = { id = ModOptions.PAGE_ID, display_name = untranslated("Super Big Map"),
	caps_name = untranslated("SUPER BIG MAP") }
local info = { name = caps("info", "INFO"), items = {} }
ModOptions.Page, ModOptions.Info = page, info

-- Localization keys: a section is { title, line, line, ... }.
ModOptions.GUIDE = {
	intro = "guide_intro",
	sections = {
		{ "guide_start_title", "guide_start_toggle", "guide_start_controller", "guide_start_vanilla",
			"guide_start_saves" },
		{ "background", "background_what", "background_classic_help", "background_rotating_help",
			"background_static_help", "saved_all_games" },
		{ "planet_zoom", "planet_zoom_what", "planet_zoom_requires", "saved_all_games" },
		{ "max_zoom", "guide_zoom_range", "guide_zoom_saved" },
		{ "independent_scaling", "independent_off", "independent_on", "independent_applies" },
		{ "height_patch", "height_patch_what", "height_patch_scope", "height_patch_locked",
			"height_patch_requires", visible = height_patch_visible },
		{ "guide_compat_title", "guide_compat_zoom", "guide_compat_restart" },
	},
}

local category, visibility, properties
local lists = setmetatable({}, { __mode = "k" })
local labels = setmetatable({}, { __mode = "k" })
local subtitles = setmetatable({}, { __mode = "k" })
local option_rows = setmetatable({}, { __mode = "k" })
local info_windows = setmetatable({}, { __mode = "k" })
local info_lists = setmetatable({}, { __mode = "k" })
local installed = false

local function valid(window)
	return type(window) == "table" and window.window_state ~= "destroying" and window.window_state ~= "destroyed"
end

-- context: the row's context. The Mods list's rows name their mod through it ("<title>" of the
-- loaded mod), so translating without it gives every mod row the same empty name.
local function translate(t, context)
	if type(t) == "string" then return t end
	local tt = Global("_InternalTranslate") or Global("TTranslate")
	if type(tt) == "function" then
		local ok, s = pcall(tt, t, context)
		if ok and type(s) == "string" then return s end
	end
	return tostring(t)
end

local function native_hidden()
	local has = Global("HasModsWithOptions")
	return not (type(has) == "function" and has())
end

-- Without the mesh loader (Geometry.SeatingRoute "bbox") decorations always scale uniformly.
function ModOptions.ScalingAvailable()
	local geometry = SuperBigMap.DecorationGeometry
	return not (type(geometry) == "table" and type(geometry.MeshSeating) == "function") or geometry.MeshSeating()
end

local function scaling_help()
	local L = SuperBigMap.Localization
	if type(L) ~= "table" then return untranslated("") end
	local keys = ModOptions.ScalingAvailable() and { "independent_off", "independent_on", "independent_applies" }
		or { "independent_unavailable" }
	local lines = {}
	for i, key in ipairs(keys) do lines[i] = L.Text(key) end
	return untranslated(table.concat(lines, string.rep(string.char(10), 2)))
end

-- Help made of catalog lines: groups are separated by a blank line, the lines of a group by a
-- line break.
local function help_lines(groups)
	local L = SuperBigMap.Localization
	if type(L) ~= "table" then return untranslated("") end
	local parts = {}
	for i, group in ipairs(groups) do
		local lines = {}
		for j, key in ipairs(group) do lines[j] = L.Text(key) end
		parts[i] = table.concat(lines, string.char(10))
	end
	return untranslated(table.concat(parts, string.rep(string.char(10), 2)))
end

local function background() return SuperBigMap.BackgroundOption end

local function zoom() return SuperBigMap.ZoomOption end

-- Max Zoom Level outside an expanded colony: the account's zoom for new expanded colonies
-- (sbm_zoom_option.lua). Inside an expanded colony that module's per-save row replaces it.
local function zoom_range()
	local z = zoom()
	if type(z) == "table" and type(z.Range) == "function" then return z.Range() end
	return 100, 1200, 25, 900
end

ModOptions.ZOOM_OPTION = "SuperBigMapMaxZoomNewColonies"
ModOptions.BACKGROUND_OPTION = "SuperBigMapOverviewBackground"
ModOptions.PLANET_ZOOM_OPTION = "SuperBigMapPlanetZoom"

-- The page's own options. Values are resolved at install: default, fields and no_edit may be
-- functions. The per-save Max Zoom Level is appended by sbm_zoom_option.lua for expanded games.
local settings = {
	{ id = ModOptions.BACKGROUND_OPTION, label = "background", editor = "choice", sort = 4, storage = "account",
		default = function()
			local b = background()
			return type(b) == "table" and b.DEFAULT or "mars_static"
		end,
		fields = function()
			return { items = function()
				local b = background()
				return type(b) == "table" and type(b.Items) == "function" and b.Items() or {}
			end }
		end,
		help_text = function()
			return help_lines({ { "background_what" },
				{ "background_classic_help", "background_rotating_help", "background_static_help" },
				{ "saved_all_games" } })
		end },
	{ id = ModOptions.PLANET_ZOOM_OPTION, label = "planet_zoom", default = true, sort = 6, storage = "account",
		help_text = function()
			return help_lines({ { "planet_zoom_what" }, { "planet_zoom_requires", "saved_all_games" } })
		end },
	{ id = ModOptions.ZOOM_OPTION, label = "max_zoom", editor = "number", sort = 10, storage = "account",
		default = function() return select(4, zoom_range()) end,
		fields = function()
			local lo, hi, step = zoom_range()
			return { slider = true, min = lo, max = hi, step = step, snap_offset = step }
		end,
		no_edit = function()
			local z = zoom()
			return type(z) == "table" and type(z.AccountRowHidden) == "function" and z.AccountRowHidden() == true
		end,
		help_text = function(_option, options_obj)
			local pct
			if options_obj and type(options_obj.GetProperty) == "function" then
				local ok, v = pcall(options_obj.GetProperty, options_obj, ModOptions.ZOOM_OPTION)
				if ok and type(v) == "number" then pct = v end
			end
			local z = zoom()
			if type(z) == "table" and type(z.BuildHelpText) == "function" then return z.BuildHelpText(pct, "account") end
			return untranslated("")
		end },
	{ id = ModOptions.SCALING_OPTION, label = "independent_scaling", default = false, sort = 20,
		storage = "account", help_text = function() return scaling_help() end,
		locked = function() return not ModOptions.ScalingAvailable() end },
	{ id = ModOptions.HEIGHT_PATCH_OPTION, label = "height_patch", default = false, sort = 22,
		storage = "account", no_edit = function() return not height_patch_visible() end,
		locked = height_patch_locked, keep_on_reset = true,
		help_text = function()
			return help_lines({ { "height_patch_what" },
				{ "height_patch_scope", "height_patch_locked", "height_patch_requires" } })
		end },
}

local function default_of(setting)
	if type(setting.default) == "function" then return setting.default() end
	return setting.default
end

-- PropBool reads read_only as a plain value (SetEnabled(not read_only)), so it is stored as a
-- boolean and refreshed on every install (opening Options installs). help_text is evaluated with
-- prop_eval. The page's "reset to defaults" (OptionsObject:ResetOptionsByCategory) ignores
-- read_only but skips GameDisabledOptions, so a locked keep_on_reset row is listed there too.
local function refresh_read_only()
	local disabled = Global("GameDisabledOptions")
	for _, setting in ipairs(settings) do
		local prop = properties and properties[setting.id]
		if prop then
			local locked = setting.locked and setting.locked() == true or false
			prop.read_only = locked
			if setting.keep_on_reset and type(disabled) == "table" then
				disabled[setting.id] = locked or nil
			end
		end
	end
end

local function release_category()
	if not visibility then return end
	visibility.enabled = false
	if category.no_edit == visibility.wrapper then
		category.no_edit = visibility.original
		if category.SuperBigMapCreated and native_hidden() then
			local categories = Global("OptionsCategories")
			for i = #categories, 1, -1 do if categories[i] == category then table.remove(categories, i) end end
		end
	end
	category, visibility = nil, nil
end

-- The engine's Mods category, a Mods category another mod created, or a new one.
local function shared_category()
	local categories = Global("OptionsCategories")
	local native
	local own_name = translate(loc("mods")):lower()
	for _, candidate in ipairs(categories) do
		if candidate.id == "ModOptions" then
			native = candidate
		else
			local name = translate(candidate.display_name):lower()
			if tostring(candidate.id):lower() == "mods" or name == "mods" or name == own_name then return candidate end
		end
	end
	if native then return native end
	native = { id = "ModOptions", display_name = loc("mods"), caps_name = caps("mods", "MODS"),
		no_edit = native_hidden, SuperBigMapCreated = true }
	categories[#categories + 1] = native
	return native
end

-- The value the account stores for an option, or nil when none is stored. Mod code cannot see
-- AccountStorage (the game's ModEnvBlacklist hides it), so ask the engine's own accessor, which
-- reads it on the mod's behalf; AccountStorage itself is only read where it is visible.
function ModOptions.AccountValue(id)
	local get = Global("GetAccountStorageOptionValue")
	if type(get) == "function" then
		local ok, value = pcall(get, id)
		if ok then return value end
	end
	local storage = Global("AccountStorage")
	local options = type(storage) == "table" and storage.Options
	if type(options) == "table" then return options[id] end
end

-- Give already created options objects the account value, so an open Options dialog shows it.
local function sync_options_objects()
	for _, setting in ipairs(settings) do
		local value = ModOptions.AccountValue(setting.id)
		if value == nil then value = default_of(setting) end
		if not properties then value = nil end
		for _, name in ipairs({ "OptionsObj", "OptionsObjOriginal" }) do
			local obj = Global(name)
			if type(obj) == "table" then
				rawset(obj, "props_cache", false)
				rawset(obj, setting.id, value)
			end
		end
	end
end

local function install_properties()
	local object = Global("OptionsObject")
	if type(object) ~= "table" or type(object.properties) ~= "table" then return end
	properties = properties or {}
	local added
	for _, setting in ipairs(settings) do
		local prop = properties[setting.id]
		local present = false
		for _, p in ipairs(object.properties) do if p == prop then present = true break end end
		if not prop or not present then
			prop = { id = setting.id, name = loc(setting.label), category = ModOptions.PAGE_ID,
				storage = setting.storage, editor = setting.editor or "bool", default = default_of(setting),
				SortKey = setting.sort, help_text = setting.help_text, read_only = false, no_edit = setting.no_edit }
			for key, value in pairs(setting.fields and setting.fields() or {}) do prop[key] = value end
			properties[setting.id] = prop
			object.properties[#object.properties + 1] = prop
			added = true
		end
	end
	refresh_read_only()
	if added then sync_options_objects() end
end

function ModOptions.Install()
	if type(Global("OptionsCategories")) ~= "table" then return false end
	installed = true
	install_properties()
	local chosen = shared_category()
	if chosen == category then return true end
	release_category()
	category = chosen
	local hook = { enabled = true, original = chosen.no_edit }
	hook.wrapper = function(...)
		if hook.enabled then return false end
		if type(hook.original) == "function" then return hook.original(...) end
		return hook.original
	end
	visibility, chosen.no_edit = hook, hook.wrapper
	return true
end

function ModOptions.Category()
	return category
end

function ModOptions.Properties()
	return properties
end

local function is_mod_list(host)
	return host and category and (host.Mode == "mod_choice"
		or host.Mode == "properties" and host.mode_param == category)
end

-- Alphabetical Mods list. Equal names keep their input order, so a second provider sorting the
-- same list (Copy & Paste) leaves it unchanged.
local function sort_mods(list, original)
	local old = { table.unpack(list) }
	local focused = list[list.focused_item]
	local selected = {}
	for _, index in ipairs(list.selection or {}) do
		if old[index] then selected[old[index]] = true end
	end
	original(list)
	local is_kind = Global("IsKindOf")
	local entries, slots, order = {}, {}, {}
	for index, row in ipairs(list) do
		if is_kind(row, "MenuEntrySmall") and (not row.Dock or row.Dock == "ignore") then
			entries[#entries + 1] = { row = row, key = translate(row.Text, row.context):lower() }
			slots[#slots + 1] = index
		end
	end
	for index = #old, 1, -1 do order[old[index]] = index end
	table.sort(entries, function(a, b)
		if a.key ~= b.key then return a.key < b.key end
		return (order[a.row] or 0) < (order[b.row] or 0)
	end)
	for index, slot in ipairs(slots) do list[slot] = entries[index].row end
	local selection, focus = {}, false
	for index, row in ipairs(list) do
		if selected[row] then selection[#selection + 1] = index end
		if row == focused then focus = index end
	end
	list.selection, list.focused_item = selection, focus
end

local function keep_sorted(list, state)
	if state.sort and list.SortChildren == state.sort.wrapper then return end
	if state.sort then state.sort.enabled = false end
	local hook = { enabled = true, original = list.SortChildren, field = rawget(list, "SortChildren") }
	hook.wrapper = function(self)
		if hook.enabled and is_mod_list(Global("GetDialog")(self)) then return sort_mods(self, hook.original) end
		return hook.original(self)
	end
	state.sort, list.SortChildren = hook, hook.wrapper
end

-- The checkbox look Copy & Paste uses for its on/off rows.
local function add_checkbox(row)
	if option_rows[row] then return end
	option_rows[row] = true
	local const = Global("const") or {}
	local checkbox = Global("XCheckButton"):new({ Id = ModOptions.CHECKBOX_ID, Text = "", HandleMouse = false,
		HandleKeyboard = false, IconColor = const.clrWhite, DisabledIconColor = const.clrGray,
		VAlign = "center" }, row)
	local original = row.OnPropUpdate
	row.OnPropUpdate = function(self, context, meta, value)
		original(self, context, meta, value)
		if self.idOn then self.idOn:SetVisible(false) end
		if self.idOff then self.idOff:SetVisible(false) end
		checkbox:SetCheck(value == true)
		checkbox:SetEnabled(self.enabled)
	end
	local resolve = Global("ResolveValue")
	local value = type(resolve) == "function" and resolve(row.context, row.prop_meta.id)
	row:OnPropUpdate(row.context, row.prop_meta, value)
	checkbox:Open()
end

local function add_info_entry(list)
	if list:ResolveId(ModOptions.INFO_ENTRY_ID) then return end
	local row = Global("MenuEntrySmall"):new({ Id = ModOptions.INFO_ENTRY_ID, Margins = Global("box")(10, 0, 0, 0),
		ZOrder = -1, TextStyle = "ListItem3R",
		OnPress = function(self) Global("SetDialogMode")(self, "items", info) end }, list)
	info_windows[row] = true
	row:SetText(loc("info"))
	row:Open()
	list:SortChildren()
end

local function show_info(list)
	if list:ResolveId(ModOptions.INFO_PANEL_ID) then return end
	if not info_lists[list] then
		local state = { partial = list.ShowPartialItems, uniform = list.UniformRowHeight, step = list.MouseWheelStep }
		info_lists[list] = state
		local scrollbar = list:ResolveId(list.VScroll)
		if valid(scrollbar) then
			state.scrollbar, state.dock, state.padding = scrollbar, scrollbar.Dock, scrollbar:GetPadding()
			local left, top, right, bottom = state.padding:xyxy()
			scrollbar:SetDock("right")
			scrollbar:SetPadding(Global("box")(0, top, left + right, bottom))
		end
	end
	list.ShowPartialItems = true
	list.UniformRowHeight = false
	list.MouseWheelStep = Global("XScrollArea").MouseWheelStep
	local box = Global("box")
	local panel = Global("InfopanelSection"):new({ Id = ModOptions.INFO_PANEL_ID, Title = page.display_name,
		Icon = "", Margins = box(8, 8, 8, 0), MaxWidth = 560, HandleMouse = false, HandleKeyboard = false }, list)
	info_windows[panel] = true
	-- Extend the native frame's transparent top and right edges beyond the scroll viewport.
	for _, layer in ipairs(panel) do
		if layer == panel.idBackground or Global("IsKindOf")(layer, "XSeparatedBlurRect") then
			local left, top, right, bottom = layer:GetMargins():xyxy()
			layer:SetMargins(box(left, top - 8, right - 8, bottom))
		end
	end
	local content = panel.idContent
	content:SetLayoutVSpacing(5)
	local InfopanelText, InfopanelSectionTitle = Global("InfopanelText"), Global("InfopanelSectionTitle")
	InfopanelText:new({ Text = loc(ModOptions.GUIDE.intro) }, content)
	local bullet = Global("TLookupTag")("<bullet>") .. untranslated(" ")
	for _, section in ipairs(ModOptions.GUIDE.sections) do
		if section.visible == nil or section.visible() then
			InfopanelSectionTitle:new({ Text = loc(section[1]), Margins = box(2, 7, 0, 0) }, content)
			for index = 2, #section do
				InfopanelText:new({ Text = bullet .. loc(section[index]) }, content)
			end
		end
	end
	panel:Open()
end

local function restore_info_list(list)
	local saved = info_lists[list]
	if not saved then return end
	if valid(list) then
		list.ShowPartialItems = saved.partial
		list.UniformRowHeight = saved.uniform
		list.MouseWheelStep = saved.step
	end
	if valid(saved.scrollbar) then
		saved.scrollbar:SetDock(saved.dock)
		saved.scrollbar:SetPadding(saved.padding)
	end
	info_lists[list] = nil
end

local function set_label(row)
	local saved = labels[row] or { original = row.Text }
	saved.text = caps("mods", "MODS")
	labels[row] = saved
	row:SetText(saved.text)
end

-- The mod list's title reads "OPTIONS / MODS". The engine writes "OPTIONS / MOD OPTIONS" for its
-- own category (mod_choice mode); a category in properties mode already shows its caps_name.
local function subtitle_text()
	local lookup, sep = Global("TLookupTag"), untranslated(" / ")
	local text = caps("mods", "MODS")
	if type(lookup) ~= "function" then return text end
	return lookup("<GameColorTagF>") .. sep .. lookup("<GameColorCloseTagF>") .. text
end

-- DialogTitleNew:SetSubtitle writes its idSubtitle text; that text is what the player sees.
local function shown_subtitle(title)
	local text = type(title.idSubtitle) == "table" and title.idSubtitle.Text
	if text == nil then return title.Subtitle end
	return text
end

local function set_subtitle(host)
	local title = type(host.ResolveId) == "function" and host:ResolveId("idTitle")
	if not valid(title) or type(title.SetSubtitle) ~= "function" then return end
	local saved = subtitles[title] or { original = shown_subtitle(title) }
	saved.text = subtitle_text()
	subtitles[title] = saved
	title:SetSubtitle(saved.text)
end

-- XWindowRecreated: add the Super Big Map entry to the Mods list, the Info entry and checkboxes
-- to the page, and the guide when Info is open.
function ModOptions.ContentRecreated(list)
	if not installed or not category or not valid(list) or list.Id ~= "idList" then return end
	local get_parent = Global("GetParentOfKind")
	if type(get_parent) ~= "function" or not get_parent(list, "OptionsContentWindow") then return end
	local host = Global("GetDialog")(list)
	if not host then return end
	if host.Mode == "items" and host.mode_param == info then
		show_info(list)
		return
	end
	restore_info_list(list)
	if host.Mode == "options" then
		-- The shared category reads MODS, whoever created it (the engine calls its own "Mod Options").
		for _, row in ipairs(list) do if row.context == category then set_label(row) end end
	elseif is_mod_list(host) then
		if host.Mode == "mod_choice" then set_subtitle(host) end
		local state = lists[list] or {}
		lists[list] = state
		if not valid(state.row) then
			state.row = Global("MenuEntrySmall"):new({ Id = ModOptions.ROW_ID, Margins = Global("box")(10, 0, 0, 0),
				TextStyle = "ListItem3R",
				OnPress = function(self) Global("SetDialogMode")(self, "properties", page) end }, list)
			state.row:SetText(page.display_name)
			state.row:Open()
		end
		local placeholder = list:ResolveId("idNoModsText")
		if valid(placeholder) and state.placeholder ~= placeholder then
			state.placeholder, state.was_visible, state.dock = placeholder, placeholder.Visible, placeholder.Dock
			placeholder:SetVisible(false)
			placeholder:SetDock("ignore")
		end
		keep_sorted(list, state)
		list:SortChildren()
		-- Let other Mods providers finish adding rows and installing their list hooks.
		list:CreateThread("SuperBigMapSortMods", function()
			Global("Sleep")(0)
			if lists[list] ~= state or not valid(list) or not is_mod_list(Global("GetDialog")(list)) then return end
			keep_sorted(list, state)
			list:SortChildren()
			list:InvalidateMeasure()
		end)
		list:InvalidateMeasure()
	elseif host.Mode == "properties" and host.mode_param == page then
		local is_kind = Global("IsKindOf")
		for _, row in ipairs(list) do
			if row.prop_meta and properties and properties[row.prop_meta.id] and is_kind(row, "PropBool") then
				add_checkbox(row)
			end
		end
		add_info_entry(list)
	end
end

function ModOptions.DialogSetMode(dialog, mode)
	if mode == "options" and type(dialog) == "table" and dialog.ResolveId
		and dialog:ResolveId("idOriginalModOptions") then
		ModOptions.Install()
	end
end

function ModOptions.TranslationChanged()
	info.name = caps("info", "INFO")
	if properties then
		for _, setting in ipairs(settings) do properties[setting.id].name = loc(setting.label) end
	end
	for row in pairs(labels) do if valid(row) then set_label(row) end end
	for title, saved in pairs(subtitles) do
		if valid(title) and shown_subtitle(title) == saved.text then
			saved.text = subtitle_text()
			title:SetSubtitle(saved.text)
		end
	end
	for list in pairs(lists) do if valid(list) then list:InvalidateMeasure() end end
end

function ModOptions.Uninstall()
	installed = false
	local disabled = Global("GameDisabledOptions")
	if type(disabled) == "table" then
		for _, setting in ipairs(settings) do
			if setting.keep_on_reset then disabled[setting.id] = nil end
		end
	end
	for list in pairs(info_lists) do restore_info_list(list) end
	for window in pairs(info_windows) do
		if valid(window) then window:delete() end
		info_windows[window] = nil
	end
	for row in pairs(option_rows) do
		if valid(row) then
			local checkbox = row:ResolveId(ModOptions.CHECKBOX_ID)
			if valid(checkbox) then checkbox:delete() end
		end
		option_rows[row] = nil
	end
	for list, state in pairs(lists) do
		local hook = state.sort
		if hook then
			hook.enabled = false
			if list.SortChildren == hook.wrapper then list.SortChildren = hook.field end
		end
		if valid(state.row) then state.row:delete() end
		if valid(list) then
			list:DeleteThread("SuperBigMapSortMods")
			local has_entries = false
			for _, row in ipairs(list) do
				if Global("IsKindOf")(row, "MenuEntrySmall") then has_entries = true break end
			end
			if not has_entries and valid(state.placeholder) then
				state.placeholder:SetVisible(state.was_visible)
				state.placeholder:SetDock(state.dock)
			end
			list:InvalidateMeasure()
		end
		lists[list] = nil
	end
	for row, saved in pairs(labels) do
		if valid(row) and row.Text == saved.text then row:SetText(saved.original) end
		labels[row] = nil
	end
	for title, saved in pairs(subtitles) do
		if valid(title) and shown_subtitle(title) == saved.text then title:SetSubtitle(saved.original) end
		subtitles[title] = nil
	end
	local object = Global("OptionsObject")
	if properties and type(object) == "table" and type(object.properties) == "table" then
		for _, prop in pairs(properties) do
			for i = #object.properties, 1, -1 do
				if object.properties[i] == prop then table.remove(object.properties, i) end
			end
		end
	end
	properties = nil
	sync_options_objects()
	release_category()
end

-- Messages. Registered once per process; each delegates to the live module so a reloaded mod
-- keeps one set of handlers.
local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.mod_options_messages_registered ~= true then
	State.mod_options_messages_registered = true
	local function live() return SuperBigMap.ModOptions end
	Engine.ChainOnMsg("ModsReloaded", function() local m = live(); if m then m.Install() end end)
	Engine.ChainOnMsg("DialogSetMode", function(dialog, mode)
		local m = live(); if m then m.DialogSetMode(dialog, mode) end
	end)
	Engine.ChainOnMsg("XWindowRecreated", function(window)
		local m = live(); if m then m.ContentRecreated(window) end
	end)
	Engine.ChainOnMsg("TranslationChanged", function() local m = live(); if m then m.TranslationChanged() end end)
	Engine.ChainOnMsg("ReloadLua", function() local m = live(); if m then m.Uninstall() end end)
	Engine.ChainOnMsg("ModUnloadLua", function(mod_id)
		local m = live(); if m and mod_id == "SuperBigMap" then m.Uninstall() end
	end)
end

ModOptions.Install()
