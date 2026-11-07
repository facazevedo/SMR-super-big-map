-- Super Big Map -- Options -> Mods -> Super Big Map.
--
-- The mod's options (today: Max Zoom Level, sbm_zoom_option) live on their own page reached from
-- the shared Mods list, the way Mute Notifications and Flood present theirs. The page is the
-- vanilla options "properties" page for ZoomOption.CATEGORY_ID: it lists every OptionsObject
-- property of that category, and its Apply/Back/Default act on that category only
-- (CommonLua/OptionsObject.lua ApplyOptions/CancelOptions use the page's id), so the option keeps
-- its per-savegame storage. The page is not a top-level Options category.
--
-- The Mods list is the category another mod already shares as "MODS" or, failing that, the game's
-- own ModOptions category (Lua/XDef/OptionsContentWindow: "mod_choice" mode lists mods with native
-- options). While an expanded game is loaded the category is kept visible (the game hides it when
-- no mod has native options), its entry reads MODS in the player's language, and a "Super Big Map"
-- row opens the page. Every changed window property is remembered with its original and put back
-- only if nobody changed it since; the category's no_edit callback is wrapped, never replaced, and
-- restored only while it is still ours. Hooks: DialogSetMode, XWindowRecreated (the options list
-- rebuilds through XContentTemplate), TranslationChanged.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall

local Menu = {}
SuperBigMap.ModsMenu = Menu

Menu.ROW_ID = "idSuperBigMapModsEntry"

local category_state = false
local rows = setmetatable({}, { __mode = "k" })
local decorations = setmetatable({}, { __mode = "k" })
local page = false

local function Loc() return SuperBigMap.Loc end

local function Enabled()
	return (SuperBigMap.Config or {}).ENABLE_MODS_MENU ~= false
end

-- The main menu, no game running (owner 2026-11-07: "I don't see the Mods options in [the main
-- menu's Options]", "it should work similarly to mute notifications").
function Menu.InMainMenu()
	local game_state = Global("GameState")
	if type(game_state) == "table" and game_state.gameplay then return false end
	return not Global("Game")
end

-- Something to show: in an expanded game, its options (Background, Max Zoom Level); in the main menu,
-- Background (an account option; Max Zoom Level is stored per savegame and needs a game). A game that
-- is not expanded shows nothing of the mod (the lifecycle removes both options there).
function Menu.PageAvailable()
	if not Enabled() then return false end
	if Menu.InMainMenu() then
		local background = SuperBigMap.BackgroundOption
		return background and type(background.IsInstalled) == "function" and background.IsInstalled() == true or false
	end
	local zoom = SuperBigMap.ZoomOption
	return zoom and type(zoom.IsInstalled) == "function" and zoom.IsInstalled() == true
		and Global("Game") and true or false
end

-- The page's category object (the dialog's mode parameter while the page is open).
function Menu.Page()
	local loc = Loc()
	page = page or {}
	page.id = SuperBigMap.ZoomOption and SuperBigMap.ZoomOption.CATEGORY_ID or "SuperBigMap"
	page.display_name = loc.UI(loc.MOD_NAME)
	page.caps_name = loc.UI(loc.MOD_NAME_CAPS)
	return page
end

local function Valid(win)
	return type(win) == "table" and win.window_state ~= "destroying" and win.window_state ~= "destroyed"
end

local function Decorate(win, key, value, setter)
	local fields = decorations[win]
	if not fields then fields = {}; decorations[win] = fields end
	local state = fields[key]
	if state and win[key] ~= state.value then fields[key] = nil; state = nil end
	if not state then state = { original = win[key], setter = setter }; fields[key] = state end
	win[setter](win, value)
	state.value = win[key]
end

local function Translate(text)
	local translate = Global("TTranslate")
	if type(text) == "string" then return text end
	if type(translate) == "function" then
		local ok, s = pcall(translate, text)
		if ok and type(s) == "string" then return s end
	end
	return tostring(text or "")
end

-- The shared Mods category: one another mod already presents as MODS, else the game's own.
function Menu.FindCategory(categories)
	local shared, native
	local mods_label = string.upper(Loc().Text("mods"))
	for _, category in ipairs(categories or {}) do
		if category.id == "ModOptions" then native = category end
		local label = string.upper(Translate(category.display_name))
		if string.lower(category.id or "") == "mods" or label == "MODS" or label == mods_label then
			shared = category
			break
		end
	end
	return shared or native
end

local function RestoreCategory()
	local state = category_state
	if not state then return end
	if state.category.no_edit == state.no_edit then state.category.no_edit = state.original end
	category_state = false
end

-- Wrap the shared category's visibility so it shows while the page is available.
function Menu.Apply(reason)
	if not Enabled() then return Menu.Restore(reason) end
	local categories = Global("OptionsCategories")
	if type(categories) ~= "table" then return false end
	local chosen = Menu.FindCategory(categories)
	if not chosen then return false end
	if category_state and category_state.category == chosen and chosen.no_edit == category_state.no_edit then
		return true
	end
	RestoreCategory()
	local original = chosen.no_edit
	local no_edit = function(...)
		if Menu.PageAvailable() then return false end
		if type(original) == "function" then return original(...) end
		return original
	end
	category_state = { category = chosen, original = original, no_edit = no_edit }
	chosen.no_edit = no_edit
	return true
end

local function IsModsList(host, category)
	return host.Mode == "mod_choice" and category.id == "ModOptions"
		or host.Mode == "properties" and host.mode_param == category
end

function Menu.ContentRecreated(list)
	if not Menu.PageAvailable() or not Valid(list) or list.Id ~= "idList" or not category_state then return end
	local get_parent, get_dialog = Global("GetParentOfKind"), Global("GetDialog")
	if type(get_parent) ~= "function" or type(get_dialog) ~= "function"
		or not get_parent(list, "OptionsContentWindow") then return end
	local host = get_dialog(list)
	if not host then return end
	local loc = Loc()
	local category = category_state.category
	if host.Mode == "options" then
		for _, row in ipairs(list) do
			if row.context == category then Decorate(row, "Text", loc.UI(loc.Text("mods")), "SetText") end
		end
		return
	end
	if not IsModsList(host, category) then return end
	for _, row in ipairs(list) do
		if rows[row] then return end
	end
	local entry_class, set_mode, box_fn = Global("MenuEntrySmall"), Global("SetDialogMode"), Global("box")
	if not entry_class or type(set_mode) ~= "function" or type(box_fn) ~= "function" then return end
	local mods = Global("Mods")
	local mod = type(mods) == "table" and mods[rawget(_G, "CurrentModId") or "SuperBigMap"] or nil
	local row = entry_class:new({
		Id = Menu.ROW_ID,
		Margins = box_fn(10, 0, 0, 0),
		TextStyle = "ListItem3R",
		OnPress = function(self) set_mode(self, "properties", Menu.Page()) end,
	}, list, mod)
	rows[row] = true
	row:SetText(loc.UI(loc.MOD_NAME))
	row:Open()
	local placeholder = list:ResolveId("idNoModsText")
	if Valid(placeholder) then
		Decorate(placeholder, "Visible", false, "SetVisible")
		Decorate(placeholder, "Dock", "ignore", "SetDock")
	end
	local title = host:ResolveId("idTitle")
	local subtitle = Valid(title) and title:ResolveId("idSubtitle")
	if Valid(subtitle) then Decorate(subtitle, "Text", loc.UI(" / " .. loc.Text("mods")), "SetText") end
	if type(list.SortChildren) == "function" then list:SortChildren() end
	list:InvalidateMeasure()
	list:InvalidateLayout()
end

function Menu.DialogModeChanged(dialog, mode)
	if mode == "options" and type(dialog) == "table" and type(dialog.ResolveId) == "function"
		and dialog:ResolveId("idOriginalModOptions") then
		-- The main menu's Options: Background, added here (a game's lifecycle removes it again when
		-- that game is not expanded).
		local background = SuperBigMap.BackgroundOption
		if Enabled() and Menu.InMainMenu() and background and type(background.AppendOption) == "function" then
			SafeCall(background.AppendOption)
		end
		-- Planet Zoom too (an account option like Background).
		local planet_zoom = SuperBigMap.PlanetZoomOption
		if Enabled() and Menu.InMainMenu() and planet_zoom and type(planet_zoom.AppendOption) == "function" then
			SafeCall(planet_zoom.AppendOption)
		end
		Menu.Apply("options_open")
	end
end

function Menu.RefreshLanguage()
	local loc = Loc()
	for row in pairs(rows) do if Valid(row) then row:SetText(loc.UI(loc.MOD_NAME)) end end
	for win, fields in pairs(decorations) do
		local state = fields.Text
		if Valid(win) and state and win.Text == state.value then
			local prefix = win.Id == "idSubtitle" and " / " or ""
			Decorate(win, "Text", loc.UI(prefix .. loc.Text("mods")), "SetText")
		end
	end
	if page then Menu.Page() end
	local zoom = SuperBigMap.ZoomOption
	if zoom and type(zoom.RefreshLanguage) == "function" then zoom.RefreshLanguage() end
end

function Menu.Restore(reason)
	for row in pairs(rows) do
		if Valid(row) then row:delete() end
		rows[row] = nil
	end
	for win, fields in pairs(decorations) do
		if Valid(win) then
			for key, state in pairs(fields) do
				if win[key] == state.value then win[state.setter](win, state.original) end
			end
		end
		decorations[win] = nil
	end
	RestoreCategory()
	return true
end

function Menu.Status()
	local n = 0
	for _ in pairs(rows) do n = n + 1 end
	return { applied = category_state and true or false, rows = n, page_available = Menu.PageAvailable() }
end

-- Lifecycle phases: the category wrapper is harmless outside an expanded game (it then defers to
-- the original), but a vanilla session removes everything.
function Menu.ApplyModBehavior() return Menu.Apply("expanded session") end
function Menu.RestoreVanillaBehavior() return Menu.Restore("vanilla session") end

local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.mods_menu_messages_registered ~= true then
	State.mods_menu_messages_registered = true
	Engine.ChainOnMsg("DialogSetMode", function(dialog, mode)
		local live = SuperBigMap.ModsMenu
		if live then SafeCall(live.DialogModeChanged, dialog, mode) end
	end)
	Engine.ChainOnMsg("XWindowRecreated", function(window)
		local live = SuperBigMap.ModsMenu
		if live then SafeCall(live.ContentRecreated, window) end
	end)
	Engine.ChainOnMsg("TranslationChanged", function()
		local live = SuperBigMap.ModsMenu
		if live then SafeCall(live.RefreshLanguage) end
	end)
end
