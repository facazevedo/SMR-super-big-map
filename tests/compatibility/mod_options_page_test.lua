-- Options / Mods / Super Big Map (Code/sbm_mod_options.lua):
--   * the Mods category is shared: an existing one (another mod's, or the engine's ModOptions) is
--     reused, and one is created only when none exists, then removed only by its sole owner;
--   * the Mods list shows a "Super Big Map" entry in alphabetical order;
--   * the page holds Info and the "Independent X, Y, Z scaling of decorations" checkbox, off by
--     default, stored with the account, read-only where decorations cannot scale independently;
--   * uninstall removes everything this mod added and nothing else.
local need = assert -- the test's own checks use the host assert
-- The game's assert() raises like Lua's but returns nothing; code must not use its result.
assert = function(ok, message) if not ok then error(message or "assertion failed!", 2) end end
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local function text_of(t)
	if type(t) == "table" then
		if t.kind == "U" then return t.text end
		if t.kind == "T" then
			if t.id == "<uppercase(text)>" then return string.upper(text_of(t.args.text)) end
			local s = t.text
			if s == "<uppercase(text)>" then return string.upper(text_of(t.args.text)) end
			return s
		end
	end
	return tostring(t)
end

-- A small window model: children are the array part, ids resolve among direct children.
local Window = {}
Window.__index = Window
local function new_window(class, props, parent)
	local w = setmetatable(props or {}, Window)
	w.class = class
	w.window_state = "new"
	if parent then parent[#parent + 1] = w; w.parent = parent end
	return w
end
function Window:Open() self.window_state = "open" end
function Window:SetText(t) self.Text = t end
function Window:SetVisible(v) self.Visible = v end
function Window:SetDock(d) self.Dock = d end
function Window:SetCheck(v) self.checked = v end
function Window:SetEnabled(v) self.enabled_state = v end
function Window:InvalidateMeasure() self.measured = (self.measured or 0) + 1 end
function Window:CreateThread(name, fn) self.threads = self.threads or {}; self.threads[name] = fn end
function Window:DeleteThread(name) if self.threads then self.threads[name] = nil end end
function Window:ResolveId(id)
	for _, child in ipairs(self) do if child.Id == id then return child end end
end
function Window:delete()
	self.window_state = "destroyed"
	local parent = self.parent
	if parent then for i = #parent, 1, -1 do if parent[i] == self then table.remove(parent, i) end end end
end
function Window:SortChildren() self.sorted = (self.sorted or 0) + 1 end

local function class_factory(name)
	return { new = function(_, props, parent) return new_window(name, props, parent) end }
end

local messages = {}
local globals
local function reset_globals(opts)
	opts = opts or {}
	globals = {
		OptionsCategories = opts.categories or { { id = "Video", display_name = "Video" } },
		OptionsObject = { properties = { { id = "Brightness" } } },
		HasModsWithOptions = function() return opts.native_mods == true end,
		AccountStorage = { Options = opts.account or {} },
		T = function(id, text)
			if type(id) == "table" then return { kind = "T", id = id[1], text = id[2], args = id } end
			return { kind = "T", id = id, text = text }
		end,
		Untranslated = function(s) return { kind = "U", text = s } end,
		-- "<title>" rows (the engine's mod list) resolve their name from the row's context.
		_InternalTranslate = function(t, context)
			if type(t) == "table" and t.kind == "CTX" then return context and context.title or "" end
			return text_of(t)
		end,
		IsKindOf = function(w, class) return type(w) == "table" and w.class == class end,
		MenuEntrySmall = class_factory("MenuEntrySmall"),
		XCheckButton = class_factory("XCheckButton"),
		InfopanelSection = class_factory("InfopanelSection"),
		box = function(...) return { ... } end,
		const = { clrWhite = 1, clrGray = 2 },
		GetParentOfKind = function(w, kind) return kind == "OptionsContentWindow" and w.in_options end,
		SetDialogMode = function(window, mode, param) globals.last_mode = { window = window, mode = mode, param = param } end,
		ResolveValue = function(context, id) return context and context[id] end,
		Sleep = function() end,
	}
	globals.GetDialog = function(w) return w.host end
	if opts.sandbox then
		-- The game: AccountStorage is on ModEnvBlacklist, so mod code sees nil; the engine's own
		-- accessor (CommonLua/OptionsObject.lua) reads it, falling back to the class value.
		globals.AccountStorage = nil
		local account = opts.account or {}
		globals.GetAccountStorageOptionValue = function(id)
			if account[id] ~= nil then return account[id] end
			return rawget(globals.OptionsObject, id)
		end
	end
end

local function load_module(opts)
	reset_globals(opts)
	SuperBigMap = {
		Engine = {
			Global = function(name) return globals[name] end,
			ChainOnMsg = function(name, fn) messages[name] = messages[name] or {}; table.insert(messages[name], fn) end,
		},
		State = {},
		DecorationGeometry = opts and opts.geometry,
	}
	need(loadfile("Code/sbm_localization.lua"))()
	need(loadfile("Code/sbm_mod_options.lua"))()
	return SuperBigMap.ModOptions
end

local function find_prop(id)
	for _, p in ipairs(globals.OptionsObject.properties) do if p.id == id then return p end end
end

-- 1. No Mods category yet: this mod creates the engine-style one and makes it visible.
local M = load_module()
local categories = globals.OptionsCategories
check(#categories == 2, "a Mods category is created when none exists")
local created = categories[2]
check(created.id == "ModOptions" and created.SuperBigMapCreated, "created like the other mods create it")
check(text_of(created.display_name) == "Mods", "named Mods")
check(text_of(created.caps_name) == "MODS", "caps name MODS")
check(created.no_edit() == false, "visible while this mod is installed")
check(M.Category() == created, "the module tracks its category")
check(messages.ModsReloaded and messages.XWindowRecreated and messages.TranslationChanged
	and messages.ReloadLua and messages.ModUnloadLua and messages.DialogSetMode, "messages registered")

-- The checkbox option: account storage, off by default, on the page, labelled with capital X, Y, Z.
local prop = find_prop(M.SCALING_OPTION)
check(prop, "the scaling option is an OptionsObject property")
check(prop.category == M.PAGE_ID and M.PAGE_ID == "SuperBigMap", "on the Super Big Map page")
check(prop.storage == "account" and prop.editor == "bool", "a boolean account option")
check(prop.default == false, "independent scaling is off by default")
check(text_of(prop.name) == "Independent X, Y, Z scaling of decorations", "label with capital X, Y, Z")
check(prop.read_only == false, "editable when meshes are available (a plain value: PropBool does SetEnabled(not read_only))")
check(text_of(prop.help_text()):find("^Off %(default%)"), "help explains the default")

-- Max Zoom Level outside an expanded colony: the account's zoom for new expanded colonies, a
-- 100-1200% slider (900% default), first on the page.
local zprop = find_prop(M.ZOOM_OPTION)
check(zprop and M.ZOOM_OPTION == "SuperBigMapMaxZoomNewColonies", "the account Max Zoom Level is on the page")
check(zprop.category == M.PAGE_ID and zprop.storage == "account" and zprop.editor == "number", "an account number option")
check(zprop.slider == true and zprop.min == 100 and zprop.max == 1200 and zprop.step == 25 and zprop.default == 900,
	"a 100-1200% slider in 25% steps, 900% by default")
check(text_of(zprop.name) == "Max Zoom Level" and zprop.SortKey < prop.SortKey, "named Max Zoom Level, above the checkbox")
check(zprop.no_edit() == false, "shown without an expanded colony")
SuperBigMap.ZoomOption = { AccountRowHidden = function() return true end,
	BuildHelpText = function(pct, scope) return "help " .. tostring(pct) .. " " .. tostring(scope) end }
check(zprop.no_edit() == true, "hidden while the colony's own Max Zoom Level is on the page")
check(zprop.help_text(nil, { GetProperty = function(_, id) return id == M.ZOOM_OPTION and 650 or nil end })
	== "help 650 account", "the rollover shows the edited value and explains new colonies")
SuperBigMap.ZoomOption = nil

-- Installing twice keeps one property and one category.
check(M.Install() == true, "reinstall")
local n = 0
for _, p in ipairs(globals.OptionsObject.properties) do if p.id == M.SCALING_OPTION then n = n + 1 end end
check(n == 1 and #categories == 2, "install is idempotent")

-- 2. Uninstall: the created category goes away (no native mod options), the property too.
M.Uninstall()
check(#categories == 1, "a created category is removed by its sole owner")
check(find_prop(M.SCALING_OPTION) == nil, "property removed")
check(find_prop("Brightness"), "other options untouched")

-- 3. Another mod's Mods category already exists: reuse it, do not create another, never remove it.
local foreign_hidden = function() return true end
local foreign = { id = "Mods", display_name = "Mods", no_edit = foreign_hidden }
M = load_module({ categories = { { id = "Video", display_name = "Video" }, foreign } })
categories = globals.OptionsCategories
check(#categories == 2 and M.Category() == foreign, "an existing Mods category is reused")
check(foreign.no_edit() == false, "this mod keeps the shared category visible")
M.Uninstall()
check(#categories == 2 and categories[2] == foreign, "another mod's category is never removed")
check(foreign.no_edit == foreign_hidden, "the other mod's visibility rule is restored")

-- 4. The engine's native ModOptions category is reused and kept, and the player sees it as MODS:
-- its Options row and the mod list's subtitle (the engine writes "MOD OPTIONS" there).
local native = { id = "ModOptions", display_name = "Mod Options", no_edit = function() return true end }
M = load_module({ categories = { native } })
check(#globals.OptionsCategories == 1 and M.Category() == native, "the native category is reused")
local function options_list(rows_for)
	local options_host = { Mode = "options" }
	local l = new_window("XList", { Id = "idList", in_options = true, host = options_host })
	local made = {}
	for _, c in ipairs(rows_for) do
		made[#made + 1] = new_window("MenuEntrySmall", { context = c, Text = { kind = "U", text = string.upper(c.display_name) } }, l)
	end
	return l, made
end
local opts_list, opts_rows = options_list({ { id = "Video", display_name = "Video" }, native })
local native_text = opts_rows[2].Text
M.ContentRecreated(opts_list)
check(text_of(opts_rows[2].Text) == "MODS", "the engine's Mod Options row reads MODS: " .. text_of(opts_rows[2].Text))
check(text_of(opts_rows[1].Text) == "VIDEO", "other categories keep their names")
-- DialogTitleNew: SetSubtitle writes the text of its idSubtitle child.
local title = new_window("DialogTitleNew", { Id = "idTitle" })
title.idSubtitle = new_window("XText", { Text = "/ MOD OPTIONS" })
function title:SetSubtitle(t) self.idSubtitle:SetText(t) end
local choice_host = { Mode = "mod_choice", mode_param = native,
	ResolveId = function(_, id) if id == "idTitle" then return title end end }
local choice_list = new_window("XList", { Id = "idList", in_options = true, host = choice_host })
M.ContentRecreated(choice_list)
check(text_of(title.idSubtitle.Text) == "MODS", "the mod list's subtitle reads MODS: " .. text_of(title.idSubtitle.Text))
check(choice_list:ResolveId(M.ROW_ID), "Super Big Map is listed under the engine's category")
M.Uninstall()
check(#globals.OptionsCategories == 1, "the native category stays")
check(opts_rows[2].Text == native_text, "uninstall gives the engine's row its own name back")
check(title.idSubtitle.Text == "/ MOD OPTIONS", "and the subtitle")

-- 4b. Two mods following the convention share the row without undoing each other: each writes
-- MODS, and one leaving restores only while its own text is still shown.
M = load_module({ categories = { native } })
opts_list, opts_rows = options_list({ native })
local other_text = { kind = "U", text = "MODS" } -- what Copy & Paste (or another of the owner's mods) wrote
opts_rows[1].Text = other_text
M.ContentRecreated(opts_list)
check(text_of(opts_rows[1].Text) == "MODS", "still MODS after this mod relabels")
M.Uninstall()
check(opts_rows[1].Text == other_text, "leaving puts back the other mod's MODS, not MOD OPTIONS")
M = load_module({ categories = { native } })
opts_list, opts_rows = options_list({ native })
M.ContentRecreated(opts_list)
local ours_text = opts_rows[1].Text
opts_rows[1].Text = other_text -- the other mod relabels after this one
M.Uninstall()
check(opts_rows[1].Text == other_text, "leaving keeps a later mod's label")
check(text_of(ours_text) == "MODS", "this mod's own label was MODS")

-- 4c. Another mod's "Mods" category: its row reads MODS too, and it keeps its own subtitle
-- (properties mode shows the category's caps_name).
local foreign_mods = { id = "Mods", display_name = "Mods", caps_name = "MODS", no_edit = function() return true end }
M = load_module({ categories = { foreign_mods } })
opts_list, opts_rows = options_list({ foreign_mods })
M.ContentRecreated(opts_list)
check(text_of(opts_rows[1].Text) == "MODS", "another mod's Mods row reads MODS")
title.idSubtitle.Text = "/ MODS (theirs)"
local props_host = { Mode = "properties", mode_param = foreign_mods,
	ResolveId = function(_, id) if id == "idTitle" then return title end end }
M.ContentRecreated(new_window("XList", { Id = "idList", in_options = true, host = props_host }))
check(title.idSubtitle.Text == "/ MODS (theirs)", "a properties-mode category keeps the subtitle the engine gave it")
M.Uninstall()

-- 5. A second mod hooks this mod's created category: uninstall leaves it to that mod.
M = load_module()
categories = globals.OptionsCategories
created = categories[2]
local ours = created.no_edit
local other_enabled = true
created.no_edit = function(...) if other_enabled then return false end return ours(...) end
M.Uninstall()
check(#categories == 2, "a category another mod also uses is not removed")
other_enabled = false
check(created.no_edit() == true, "and falls back to the native rule once nobody shows it")

-- 6. The stored account choice reaches open options objects; uninstall clears it.
M = load_module({ account = { SuperBigMapIndependentDecorationScale = true } })
globals.OptionsObj, globals.OptionsObjOriginal = {}, {}
M.Uninstall()
M.Install()
check(globals.OptionsObj.SuperBigMapIndependentDecorationScale == true, "account value shown")
check(globals.OptionsObj.props_cache == false, "property cache invalidated")
M.Uninstall()
check(globals.OptionsObj.SuperBigMapIndependentDecorationScale == nil, "value cleared on uninstall")
M = load_module()
globals.OptionsObj = {}
M.Uninstall(); M.Install()
check(globals.OptionsObj.SuperBigMapIndependentDecorationScale == false, "default false shown")
M.Uninstall()

-- 6b. The same in the game's mod sandbox, where AccountStorage is hidden: the engine accessor
-- supplies the stored choice. Showing the default instead would make the next APPLY store it.
M = load_module({ sandbox = true, account = { SuperBigMapIndependentDecorationScale = true } })
check(M.AccountValue(M.SCALING_OPTION) == true, "stored choice read through the engine accessor")
globals.OptionsObj = {}
M.Uninstall(); M.Install()
check(globals.OptionsObj.SuperBigMapIndependentDecorationScale == true, "stored choice shown in the sandbox")
M.Uninstall()
M = load_module({ sandbox = true })
check(M.AccountValue(M.SCALING_OPTION) == nil, "nothing stored")
globals.OptionsObj = {}
M.Uninstall(); M.Install()
check(globals.OptionsObj.SuperBigMapIndependentDecorationScale == false, "default shown in the sandbox")
M.Uninstall()
globals.GetAccountStorageOptionValue = function() error("engine accessor failed") end
check(M.AccountValue(M.SCALING_OPTION) == nil, "a failing accessor reads as nothing stored")

-- 7. No mesh loader (consoles): the option is read-only and explains why.
M = load_module({ geometry = { MeshSeating = function() return false end } })
prop = find_prop(M.SCALING_OPTION)
check(M.ScalingAvailable() == false and prop.read_only == true, "read-only without meshes")
check(text_of(prop.help_text()) == "Not available on this platform: decorations always scale uniformly.",
	"unavailable help text")
M.Uninstall()
M = load_module({ geometry = { MeshSeating = function() return true end } })
check(M.ScalingAvailable() == true, "available with meshes")
check(find_prop(M.SCALING_OPTION).read_only == false, "an enabled row with meshes")
M.Uninstall()

-- 8. The Mods list gains "Super Big Map" in alphabetical order; the placeholder hides.
M = load_module()
created = globals.OptionsCategories[2]
local host = { Mode = "properties", mode_param = created }
local list = new_window("XList", { Id = "idList", in_options = true, host = host })
list.SortChildren = function(self) self.base_sorted = (self.base_sorted or 0) + 1 end
new_window("MenuEntrySmall", { Text = "Zoom Plus" }, list)
new_window("MenuEntrySmall", { Text = "Copy and Paste" }, list)
new_window("XText", { Id = "idNoModsText", Visible = true, Dock = "top" }, list)
M.ContentRecreated(list)
local entry = list:ResolveId(M.ROW_ID)
check(entry and text_of(entry.Text) == "Super Big Map", "the Super Big Map entry is added")
local names = {}
for _, row in ipairs(list) do if row.class == "MenuEntrySmall" then names[#names + 1] = text_of(row.Text) end end
check(table.concat(names, "|") == "Copy and Paste|Super Big Map|Zoom Plus", "alphabetical: " .. table.concat(names, "|"))
local placeholder = list:ResolveId("idNoModsText")
check(placeholder.Visible == false, "the no-mods placeholder is hidden")
M.ContentRecreated(list)
local entries = 0
for _, row in ipairs(list) do if row.Id == M.ROW_ID then entries = entries + 1 end end
check(entries == 1, "one entry per list")
entry:OnPress()
check(globals.last_mode.mode == "properties" and globals.last_mode.param == M.Page, "the entry opens the page")
list.threads.SuperBigMapSortMods()
check(list.measured > 0, "the deferred sort re-measures the list")

-- 8b. The engine's mod list (mod_choice) names each mod row through its context ("<title>").
-- Sorting must read those names: Copy & Paste before Super Big Map before Zoom Plus.
do
	local choice = { Mode = "mod_choice", mode_param = M.Category() }
	local mods = new_window("XList", { Id = "idList", in_options = true, host = choice })
	mods.SortChildren = function() end
	new_window("MenuEntrySmall", { Text = { kind = "CTX" }, context = { title = "Zoom Plus" } }, mods)
	new_window("MenuEntrySmall", { Text = { kind = "CTX" }, context = { title = "Copy & Paste" } }, mods)
	M.ContentRecreated(mods)
	local order = {}
	for _, r in ipairs(mods) do
		if r.class == "MenuEntrySmall" then order[#order + 1] = globals._InternalTranslate(r.Text, r.context) end
	end
	check(table.concat(order, "|") == "Copy & Paste|Super Big Map|Zoom Plus",
		"context-named mod rows sort alphabetically: " .. table.concat(order, "|"))
end

-- 9. The page: Info entry and a checkbox on the scaling row.
local page_host = { Mode = "properties", mode_param = M.Page }
local page_list = new_window("XList", { Id = "idList", in_options = true, host = page_host })
local row = new_window("PropBool", { prop_meta = { id = M.SCALING_OPTION }, context = { [M.SCALING_OPTION] = true },
	enabled = true, OnPropUpdate = function() end }, page_list)
M.ContentRecreated(page_list)
local info_entry = page_list:ResolveId(M.INFO_ENTRY_ID)
check(info_entry and text_of(info_entry.Text) == "Info", "Info entry on the page")
local checkbox = row:ResolveId(M.CHECKBOX_ID)
check(checkbox and checkbox.class == "XCheckButton" and checkbox.checked == true, "checkbox reflects the value")
row:OnPropUpdate(row.context, row.prop_meta, false)
check(checkbox.checked == false, "checkbox follows updates")
info_entry:OnPress()
check(globals.last_mode.mode == "items" and globals.last_mode.param == M.Info, "Info opens the guide")
check(text_of(M.Info.name) == "INFO", "Info title")

-- 10. Translation change renames the property; uninstall removes rows, entries and checkboxes.
SuperBigMap.Localization.MESSAGES.independent_scaling[2] = "Escala"
M.TranslationChanged()
check(text_of(find_prop(M.SCALING_OPTION).name) == "Escala", "translation change refreshes the label")
SuperBigMap.Localization.MESSAGES.independent_scaling[2] = "Independent X, Y, Z scaling of decorations"
M.Uninstall()
check(list:ResolveId(M.ROW_ID) == nil, "entry removed")
check(page_list:ResolveId(M.INFO_ENTRY_ID) == nil, "Info entry removed")
check(row:ResolveId(M.CHECKBOX_ID) == nil, "checkbox removed")
check(list:ResolveId("Zoom Plus") == nil and #list == 3, "other mods' rows stay")
check(list.SortChildren ~= nil and list.SortChildren ~= M, "list sort restored")

-- 11. Mod unload messages uninstall only for this mod.
M = load_module()
local before = #globals.OptionsCategories
for _, fn in ipairs(messages.ModUnloadLua) do fn("SomeOtherMod") end
check(#globals.OptionsCategories == before and find_prop(M.SCALING_OPTION), "another mod's unload is ignored")
M.Uninstall()

-- 12. The zoom option joins the same page.
local zoom = io.open("Code/sbm_zoom_option.lua", "rb"):read("*a")
check(zoom:find("mod_options.PAGE_ID", 1, true) and zoom:find('or "SuperBigMap"', 1, true), "Max Zoom Level is on the Super Big Map page")
check(zoom:find('L.T("max_zoom")', 1, true) or zoom:find("max_zoom", 1, true), "Max Zoom Level is localized")

print("mod options page: " .. checks .. " checks passed")
