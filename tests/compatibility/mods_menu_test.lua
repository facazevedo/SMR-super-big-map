-- Options -> Mods -> Super Big Map: the mod's options (Max Zoom Level) live on their own page in
-- the shared Mods list. The module keeps the shared category visible while an expanded game is
-- loaded, labels it MODS in the player's language, adds one row that opens the vanilla options
-- page for the mod's category, and puts every change back on restore (keeping other mods' edits).
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

-- Minimal XWindow doubles.
local Win = {}
Win.__index = Win
local function new_win(props, parent)
	local w = setmetatable(props or {}, Win)
	w.window_state = "open"
	if parent then parent[#parent + 1] = w; w.parent = parent end
	return w
end
function Win:SetText(t) self.Text = t end
function Win:SetVisible(v) self.Visible = v end
function Win:SetDock(d) self.Dock = d end
function Win:Open() self.opened = true end
function Win:InvalidateMeasure() end
function Win:InvalidateLayout() end
function Win:SortChildren() self.sorted = (self.sorted or 0) + 1 end
function Win:ResolveId(id)
	for _, c in ipairs(self) do if c.Id == id then return c end end
	return self.children and self.children[id]
end
function Win:delete()
	self.window_state = "destroying"
	local p = self.parent
	if p then for i, c in ipairs(p) do if c == self then table.remove(p, i) break end end end
end

local function setup(opts)
	opts = opts or {}
	local native = { id = "ModOptions", display_name = "Mod Options", caps_name = "MOD OPTIONS",
		no_edit = function() return true end } -- vanilla: hidden when no mod has native options
	local categories = { { id = "Display", display_name = "Display" }, native }
	if opts.shared then table.insert(categories, 2, opts.shared) end
	local props = { { id = "SuperBigMapMaxZoom", category = "SuperBigMap", name = "x" } }
	local modes = {}
	local globals = {
		OptionsCategories = categories,
		OptionsObject = { properties = props },
		Game = (not opts.no_game) and {} or nil,
		GetLanguage = function() return opts.language or "English" end,
		Untranslated = function(s) return s end,
		TTranslate = function(t) return t end,
		GetParentOfKind = function(win, kind) return kind == "OptionsContentWindow" and win.in_options end,
		GetDialog = function(win) return win.host end,
		SetDialogMode = function(win, mode, param) modes[#modes + 1] = { mode = mode, param = param } end,
		box = function(...) return { ... } end,
		Mods = { SuperBigMap = { id = "SuperBigMap" } },
		MenuEntrySmall = { new = function(_, p, parent, context) local w = new_win(p, parent); w.context = context; return w end },
	}
	local handlers = {}
	local SuperBigMap = {
		Engine = {
			Global = function(name) return globals[name] end,
			SafeCall = function(fn, ...) return pcall(fn, ...) end,
			ChainOnMsg = function(name, fn) handlers[name] = fn end,
		},
		Config = { ENABLE_MODS_MENU = opts.enabled },
		State = {},
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap, CurrentModId = "SuperBigMap" }, { __index = _G })
	env._G = env
	local files = { "Code/sbm_localization.lua", "Code/sbm_zoom_option.lua", "Code/sbm_mods_menu.lua" }
	if opts.background then table.insert(files, 3, "Code/sbm_background_option.lua") end
	if opts.no_zoom_option then props[1] = nil end
	for _, path in ipairs(files) do
		assert(loadfile(path, "t", env))()
	end
	return SuperBigMap, globals, native, modes, handlers
end

local function options_dialog(mode, param)
	local host = new_win({ Mode = mode, mode_param = param, children = {} })
	local title = new_win({ Id = "idTitle", children = {} })
	local subtitle = new_win({ Id = "idSubtitle", Text = "MOD OPTIONS" })
	title.children.idSubtitle = subtitle
	host.children.idTitle = title
	local list = new_win({ Id = "idList", in_options = true, host = host })
	local placeholder = new_win({ Id = "idNoModsText", Visible = true }, list)
	return host, list, subtitle, placeholder
end

local sbm, G, native, modes, handlers = setup()
local M = sbm.ModsMenu
check(sbm.ZoomOption.CATEGORY_ID == "SuperBigMap", "the option page's category id")
check(handlers.DialogSetMode and handlers.XWindowRecreated and handlers.TranslationChanged, "hooks registered")

-- 1. The shared category: one presented as MODS wins over the game's own.
check(M.FindCategory(G.OptionsCategories) == native, "no shared category: the game's ModOptions")
local shared = { id = "mods", display_name = "MODS", caps_name = "MODS" }
check(M.FindCategory({ native, shared }) == shared, "another mod's MODS category is shared")

-- 2. Visibility: shown while the page is available, otherwise the game's own rule.
check(M.Apply("test") and native.no_edit() == false, "expanded game with the option: category visible")
G.Game = nil
check(native.no_edit() == true, "no game: the game's own visibility")
G.Game = {}
local props = G.OptionsObject.properties
table.remove(props, 1)
check(native.no_edit() == true and M.PageAvailable() == false, "no option (vanilla game): the game's own visibility")
props[1] = { id = "SuperBigMapMaxZoom", category = "SuperBigMap" }

-- 2b. The main menu (owner 2026-11-07: "I don't see the Mods options in [the main menu's Options]",
-- "it should work similarly to mute notifications"): opening Options there adds Background (an
-- account option) and shows Mods -> Super Big Map; Max Zoom Level is per savegame and needs a game;
-- a game that is not expanded shows nothing of the mod.
do
	local s3, G3, native3, modes3, handlers3 = setup({ background = true, no_game = true, no_zoom_option = true })
	local M3, B3 = s3.ModsMenu, s3.BackgroundOption
	check(M3.InMainMenu() == true and M3.PageAvailable() == false, "main menu before Options opens: nothing yet")
	local dlg = { ResolveId = function(_, id) return id == "idOriginalModOptions" and {} or nil end }
	handlers3.DialogSetMode(dlg, "options")
	check(B3.IsInstalled() and M3.PageAvailable() == true, "Options opened in the main menu: Background on the page")
	check(native3.no_edit() == false, "the Mods category shows in the main menu")
	local host, list = options_dialog("mod_choice")
	M3.ContentRecreated(list)
	local row
	for _, r in ipairs(list) do if r.Id == M3.ROW_ID then row = r end end
	check(row and row.Text == "Super Big Map", "Mods -> Super Big Map in the main menu")
	check(M3.Page().id == "SuperBigMap", "the page lists the mod's category")
	G3.GameState = { gameplay = true }
	G3.Game = {}
	check(M3.InMainMenu() == false and M3.PageAvailable() == false, "a game that is not expanded: no page (Max Zoom Level absent)")
	check(native3.no_edit() == true, "and the game's own visibility")
	G3.GameState, G3.Game = nil, nil
	local s4, G4, native4, _, handlers4 = setup({ background = true, no_game = true, no_zoom_option = true, enabled = false })
	handlers4.DialogSetMode(dlg, "options")
	check(not s4.BackgroundOption.IsInstalled() and s4.ModsMenu.PageAvailable() == false, "Mods menu switched off: nothing in the main menu")
	local src = read("Code/sbm_mods_menu.lua"):gsub("\r\n", "\n")
	check(src:find("if Enabled() and Menu.InMainMenu() and background and type(background.AppendOption) == \"function\" then", 1, true),
		"Options opening in the main menu adds Background")
end

-- 3. The options list: the category's entry reads MODS.
do
	local host, list = options_dialog("options")
	local row = new_win({ context = native, Text = "MOD OPTIONS" }, list)
	M.ContentRecreated(list)
	check(row.Text == "MODS", "the Mods entry is labelled MODS")
end

-- 4. The Mods list: one Super Big Map row that opens the mod's page; placeholder hidden.
local host, list, subtitle, placeholder = options_dialog("mod_choice", native)
M.ContentRecreated(list)
local row = list:ResolveId(M.ROW_ID)
check(row and row.Text == "Super Big Map" and row.opened, "the Super Big Map row")
check(row.TextStyle == "ListItem3R", "styled like the native mod rows")
check(placeholder.Visible == false and placeholder.Dock == "ignore", "the no-mods placeholder is hidden")
check(subtitle.Text == " / MODS", "the subtitle reads MODS")
M.ContentRecreated(list)
local count = 0
for _, c in ipairs(list) do if c.Id == M.ROW_ID then count = count + 1 end end
check(count == 1, "a rebuilt list never gets a second row")
row:OnPress()
local m = modes[#modes]
check(m.mode == "properties" and m.param.id == "SuperBigMap" and m.param.caps_name == "SUPER BIG MAP", "the row opens the mod's page")
check(M.Page() == m.param, "the page object is stable (the dialog compares mode params)")
-- Other dialogs and lists are untouched.
do
	local other_host, other_list = options_dialog("properties", { id = "Display" })
	M.ContentRecreated(other_list)
	check(not other_list:ResolveId(M.ROW_ID), "other option pages are untouched")
	local stray = new_win({ Id = "idList", in_options = false, host = host })
	M.ContentRecreated(stray)
	check(not stray:ResolveId(M.ROW_ID), "lists outside the options window are untouched")
end

-- 5. Language change: the row, the labels and the option's name follow.
G.GetLanguage = function() return "Russian" end
handlers.TranslationChanged()
check(subtitle.Text == " / МОДЫ", "the subtitle follows the language")
check(row.Text == "Super Big Map", "the mod's name is not translated")
sbm.ZoomOption.RestoreVanillaBehavior()
sbm.ZoomOption.AppendOption()
local option
for _, p in ipairs(G.OptionsObject.properties) do if p.id == "SuperBigMapMaxZoom" then option = p end end
check(option and option.category == "SuperBigMap", "Max Zoom Level is on the mod's page, not Display")
check(option.name == "Максимальный уровень масштаба", "the option's name is in the player's language")
check(option.help_text(option, nil):find("Текущий уровень масштаба", 1, true), "its help text too")
G.GetLanguage = function() return "Turkish" end
handlers.TranslationChanged()
check(option.name == "Maksimum Yakınlaştırma Seviyesi", "a language change renames the option")
G.GetLanguage = function() return "English" end
handlers.TranslationChanged()

-- 5b. Options objects alive before the option existed (the game creates OptionsObj outside the
-- dialog): their cached property list is dropped and they get this save's value; new instances
-- inherit the default through a class field (measured live: page empty and slider at nil).
do
	sbm.ZoomOption.RestoreVanillaBehavior()
	check(rawget(G.OptionsObject, "SuperBigMapMaxZoom") == nil, "removing the option removes its class default")
	local live = { props_cache = { "stale" } }
	G.OptionsObj = live
	G.g_SessionOptions = { SuperBigMapMaxZoom = 600 }
	sbm.ZoomOption.AppendOption()
	check(live.props_cache == false, "a live options object rebuilds its property list")
	check(live.SuperBigMapMaxZoom == 600, "and shows this save's value")
	check(rawget(G.OptionsObject, "SuperBigMapMaxZoom") == 900, "new instances inherit the 900% default")
	sbm.ZoomOption.RestoreVanillaBehavior()
	check(live.props_cache == false and live.SuperBigMapMaxZoom == nil, "restore clears it from the live object too")
	sbm.ZoomOption.AppendOption()
	G.OptionsObj, G.g_SessionOptions = nil, nil
end

-- 6. Restore: our row and labels go, the category's own visibility comes back; another mod's
-- later change to a decorated window is kept.
subtitle.Text = " / OTHER MOD"
check(M.Restore("test"), "restore")
check(not list:ResolveId(M.ROW_ID), "row removed")
check(placeholder.Visible == true and placeholder.Dock == nil, "placeholder restored")
check(subtitle.Text == " / OTHER MOD", "another mod's later text is kept")
check(native.no_edit() == true, "the game's own visibility is back")
do
	-- A later mod wrapped the callback after us: restore leaves its wrapper alone.
	M.Apply("again")
	local ours = native.no_edit
	local theirs = function() return ours() end
	native.no_edit = theirs
	M.Restore("again")
	check(native.no_edit == theirs, "a later wrapper is never removed")
end

-- 7. Configuration off: nothing shown.
do
	local s2, G2, native2 = setup({ enabled = false })
	check(s2.ModsMenu.PageAvailable() == false, "configuration off: no page")
	s2.ModsMenu.Apply("off")
	check(native2.no_edit() == true, "configuration off: category untouched")
end

-- 8. Wiring.
local lifecycle = read("Code/sbm_lifecycle.lua"):gsub("\r\n", "\n")
local apply = lifecycle:match("local APPLY_ORDER = (%b{})")
local restore = lifecycle:match("local RESTORE_ORDER = (%b{})")
-- The page lists Max Zoom Level and Background: the menu comes after both, and goes before them.
local function at(list, name) return list:find('"' .. name .. '",', 1, true) end
check(at(apply, "ZoomOption") < at(apply, "ModsMenu") and at(apply, "BackgroundOption") < at(apply, "ModsMenu"),
	"applied after the page's options")
check(at(restore, "ModsMenu") < at(restore, "ZoomOption") and at(restore, "ModsMenu") < at(restore, "BackgroundOption"),
	"restored before them")
check(lifecycle:find('SafeCall(mods_menu.Restore, "mod unloaded")', 1, true), "unloading removes the entry")
-- Max Zoom Level is removed on every non-expanded map (also the transient ones on the way into a
-- game); the expanded map's per-map apply must put it back, or the page stays empty (measured live
-- after a new game and after a load).
local apply_fn = lifecycle:match("function Lifecycle%.Apply%(map, rebuild, skip_buildable_rebuild%)(.-)\nend\n")
check(apply_fn, "Lifecycle.Apply found")
local gate = apply_fn:find('return false, "not a mod map"', 1, true)
local readd = apply_fn:find("SafeCall(zoom_option.ApplyModBehavior)", 1, true)
check(gate and readd and gate < readd, "an expanded map re-adds Max Zoom Level")
check(apply_fn:find('SafeCall(mods_menu.Apply, "Lifecycle.Apply")', 1, true), "and keeps the Mods entry applied")
local metadata = read("metadata.lua")
local z, bg, mm = metadata:find('"Code/sbm_zoom_option.lua"', 1, true), metadata:find('"Code/sbm_background_option.lua"', 1, true),
	metadata:find('"Code/sbm_mods_menu.lua"', 1, true)
check(z and bg and mm and z < mm and bg < mm, "loads after the page's options")
local config = read("Code/sbm_config.lua")
check(config:find("config.EnableModsMenu = true", 1, true) and config:find("C.ENABLE_MODS_MENU = as_bool(config.EnableModsMenu)", 1, true), "config key")

print("mods menu: " .. checks .. " checks passed")
