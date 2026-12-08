-- Super Big Map -- "Max Zoom Level" in-game option (Options / Mods / Super Big Map).
--
-- Adds a slider to the mod's page under Options / Mods (sbm_mod_options.lua) that controls how
-- far the camera can zoom out. The value is PER-SAVEGAME: it is stored with storage =
-- "session", which the engine keeps in GameVar("g_SessionOptions") -- a table
-- serialized into the savegame and restored on load (confirmed in the local game
-- files: CommonLua/OptionsObject.lua L13 declares the GameVar; MergeOptionsFromTables
-- L253 reads session values; SaveToTables L280 writes them). So each save remembers
-- its own max zoom, a new game starts at the default, and the setting never leaks to
-- other games/scenarios -- exactly the requested scope.
--
-- The base game itself appends to OptionsObject.properties from Lua (OptionsObject.lua
-- L142-146 adds the "Limit UI Aspect Ratio" option that way), so this module appends
-- the slider the same supported way. The control matches the existing Display sliders
-- (UIScale/Brightness: editor = "number", slider = true; L135-138).
--
-- The value is a PERCENT of vanilla max zoom: 100% = exactly vanilla (ZoomPlus off),
-- up to 1200%. It drives the camera through the mod's ZoomPlus far-zoom override
-- (sbm_zoomplus_integration). The lifecycle installs both only for a game explicitly
-- started with EXPAND MAP, so vanilla sessions never gain this property or camera patch.
--
-- Outside an expanded colony (main menu, vanilla games) the same page shows the account's
-- Max Zoom Level instead (ACCOUNT_OPTION_ID, sbm_mod_options.lua): the zoom a NEW expanded
-- colony starts with. StartExpandedColony copies it into the new colony's g_SessionOptions at
-- START; from then on the savegame's own value always wins. A savegame that never stored a
-- value (an older colony left at the default) keeps 900%, as before.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall

local OPTION_ID = "SuperBigMapMaxZoom"
-- Stored with the account: the zoom new expanded colonies start with.
local ACCOUNT_OPTION_ID = "SuperBigMapMaxZoomNewColonies"

local function cfg()
	return SuperBigMap.Config or {}
end

local function ZoomAudit(event, data)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.Zoom) == "function" then
		return diagnostics.Zoom(event, data or {}, Global("CurrentMap"))
	end
	return false
end

local function Enabled()
	return cfg().ENABLE_MAX_ZOOM_OPTION ~= false
end

local function ExpansionSessionActive()
	local lifecycle = SuperBigMap.Lifecycle
	return lifecycle and type(lifecycle.IsActive) == "function"
		and SafeCall(lifecycle.IsActive) == true
end

local function DefaultPercent()
	local v = cfg().MAX_ZOOM_OPTION_DEFAULT_PERCENT
	return (type(v) == "number" and v >= 100) and math.floor(v) or 900
end

local function MinPercent()
	local v = cfg().MAX_ZOOM_OPTION_MIN_PERCENT
	return (type(v) == "number" and v >= 100) and math.floor(v) or 100
end

local function MaxPercent()
	local v = cfg().MAX_ZOOM_OPTION_MAX_PERCENT
	return (type(v) == "number" and v > MinPercent()) and math.floor(v) or 1200
end

local function StepPercent()
	local v = cfg().MAX_ZOOM_OPTION_STEP_PERCENT
	return (type(v) == "number" and v > 0) and math.floor(v) or 25
end

local ZoomOption = {}

function ZoomOption.IsInstalled()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return false end
	for i = 1, #opt.properties do
		local property = opt.properties[i]
		if type(property) == "table" and property.id == OPTION_ID then return true end
	end
	return false
end

ZoomOption.OPTION_ID = OPTION_ID
ZoomOption.ACCOUNT_OPTION_ID = ACCOUNT_OPTION_ID

-- Slider range and default, in percent: min, max, step, default.
function ZoomOption.Range()
	return MinPercent(), MaxPercent(), StepPercent(), DefaultPercent()
end

local function Clamp(v)
	local lo, hi = MinPercent(), MaxPercent()
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

-- The per-save percent from g_SessionOptions (serialized in the savegame), clamped to
-- the slider range. Falls back to the default when unset (a colony that never stored one).
function ZoomOption.GetPercent()
	local g = Global("g_SessionOptions")
	local v = type(g) == "table" and g[OPTION_ID] or nil
	if type(v) ~= "number" then
		return DefaultPercent()
	end
	return Clamp(v)
end

-- The account's Max Zoom Level for new expanded colonies, clamped; the default when unset.
-- Mod code cannot see AccountStorage, so it is read through the engine's accessor.
function ZoomOption.AccountPercent()
	local mod_options = SuperBigMap.ModOptions
	local v
	if type(mod_options) == "table" and type(mod_options.AccountValue) == "function" then
		v = mod_options.AccountValue(ACCOUNT_OPTION_ID)
	end
	if type(v) ~= "number" then return DefaultPercent() end
	return Clamp(math.floor(v + 0.5))
end

-- START of a new expanded colony: it begins at the account's Max Zoom Level. Written into
-- the new colony's session options (saved with it), so later changes stay per-savegame.
function ZoomOption.StartExpandedColony()
	if not Enabled() then return end
	local options = Global("g_SessionOptions")
	if type(options) == "table" then options[OPTION_ID] = ZoomOption.AccountPercent() end
end

-- The account row is shown wherever the per-save row is not (main menu, vanilla games).
function ZoomOption.AccountRowHidden()
	return not Enabled() or ZoomOption.IsInstalled()
end

-- Camera far-zoom multiplier (>= 1.0). 100% -> 1.0 (vanilla; ZoomPlus stays off).
function ZoomOption.GetMultiplier()
	-- Force real division: this runtime otherwise truncates integer division, which
	-- would make 925%, 950%, and 975% all behave like 900%.
	return ZoomOption.GetPercent() / 100.0
end

local function as_text(s)
	local Untranslated = Global("Untranslated")
	return (type(Untranslated) == "function") and Untranslated(s) or s
end

-- Rollover help text, with the CURRENT value baked in so the right-side rollover box
-- shows where the bar is. Re-evaluated live as the slider moves (see the rollover
-- watcher below), so the number tracks the drag in real time.
-- scope "account": the main-menu row, whose value new expanded colonies start with.
function ZoomOption.BuildHelpText(pct, scope)
	pct = (type(pct) == "number") and math.floor(pct + 0.5) or DefaultPercent()
	local L = SuperBigMap.Localization
	local function line(key, english, value)
		if type(L) == "table" and type(L.Text) == "function" then return L.Text(key, { value = value }) end
		return value and string.format(english, value) or english
	end
	return as_text(table.concat({
		line("zoom_current", "Current zoom level: %d%%", pct),
		line("zoom_default", "Default Zoom Level (10x10 grid): %d%%", MinPercent()),
		line("zoom_recommended", "Recommended Zoom level for a 20x20 grid: %d%%", DefaultPercent()),
		scope == "account"
			and line("zoom_new_colonies", "New expanded colonies start at this zoom level. A savegame always keeps its own.")
			or line("zoom_saved", "Zoom settings are saved separately for each savegame."),
	}, string.rep(string.char(10), 2)))
end

-- The engine keeps options objects outside the Options dialog (OptionsObj from
-- GetObjectDetailsName or the new-game hints toggle), and OptionsObject:GetProperties caches
-- each instance's property list in props_cache. The in-game Options dialog reuses OptionsObj,
-- so after the row is added or removed every live object must rebuild that list and hold this
-- savegame's value, or the page shows a stale list. Like OptionsCreateAndLoad, an unset value
-- is the default: with none the slider sits at its minimum and an edit to 100% writes nothing.
local function RefreshOptionsObjects(present)
	local value = nil
	if present then value = ZoomOption.GetPercent() end
	for _, name in ipairs({ "OptionsObj", "OptionsObjOriginal" }) do
		local obj = Global(name)
		if type(obj) == "table" then
			rawset(obj, "props_cache", false)
			rawset(obj, OPTION_ID, value)
		end
	end
end
ZoomOption.RefreshOptionsObjects = RefreshOptionsObjects

-- Append the slider to the mod's Options / Mods page. Idempotent (skips if an
-- option with this id is already present, e.g. after a mod hot-reload).
function ZoomOption.AppendOption()
	if not Enabled() then return false end
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then
		return false
	end
	for i = 1, #opt.properties do
		local p = opt.properties[i]
		if type(p) == "table" and p.id == OPTION_ID then
			-- Already added (a mod hot-reload, or a savegame loaded over another expanded one):
			-- still give the live options objects this savegame's value.
			RefreshOptionsObjects(true)
			return true
		end
	end

	local Untranslated = Global("Untranslated")
	local function label(text)
		return (type(Untranslated) == "function") and Untranslated(text) or text
	end

	local L = SuperBigMap.Localization
	local mod_options = SuperBigMap.ModOptions
	opt.properties[#opt.properties + 1] = {
		name = type(L) == "table" and L.T("max_zoom") or label("Max Zoom Level"),
		id = OPTION_ID,
		-- Options / Mods / Super Big Map (sbm_mod_options.lua).
		category = type(mod_options) == "table" and mod_options.PAGE_ID or "SuperBigMap",
		storage = "session",          -- per-savegame (GameVar g_SessionOptions), NOT global
		editor = "number",
		slider = true,
		min = MinPercent(),
		max = MaxPercent(),
		step = StepPercent(),
		snap_offset = StepPercent(),
		default = DefaultPercent(),
		SortKey = 10,                 -- first on the mod's page, above the scaling checkbox
		-- Per-save setting: only meaningful inside a game, so hide it with no game loaded
		-- (the same guard the engine uses for in-game game-rule options).
		no_edit = function() return not rawget(_G, "Game") end,
		-- A FUNCTION so SetupOptionRollover (prop_eval) bakes the CURRENT value into the
		-- rollover each time it builds; the watcher below keeps it live during a drag.
		help_text = function(_option, options_obj)
			local pct
			if options_obj and type(options_obj.GetProperty) == "function" then
				local ok, v = pcall(options_obj.GetProperty, options_obj, OPTION_ID)
				if ok and type(v) == "number" then pct = v end
			end
			return ZoomOption.BuildHelpText(pct)
		end,
	}
	RefreshOptionsObjects(true)
	return true
end

-- Re-apply the saved zoom to the live camera via the ZoomPlus integration (which now
-- reads ZoomOption.GetMultiplier()). Safe to call any time; no-op without a camera.
function ZoomOption.Apply(source)
	source = tostring(source or "unspecified")
	local enabled = Enabled()
	local active = ExpansionSessionActive()
	local session_options = Global("g_SessionOptions")
	local raw_percent = type(session_options) == "table" and session_options[OPTION_ID] or nil
	local percent = ZoomOption.GetPercent()
	ZoomAudit("OPTION_APPLY_BEGIN", {
		source = source,
		enabled = tostring(enabled),
		expansion_active = tostring(active),
		raw_saved_percent = tostring(raw_percent),
		effective_percent = tostring(percent),
		effective_multiplier = tostring(percent / 100.0),
		session_options = tostring(session_options),
	})
	if not enabled or not active then
		ZoomAudit("OPTION_APPLY_SKIPPED", {
			source = source,
			reason = not enabled and "option_disabled" or "expansion_inactive",
		})
		return
	end
	local zi = SuperBigMap.ZoomPlusIntegration
	if zi and type(zi.ApplyNormalZoom) == "function" then
		local result = SafeCall(zi.ApplyNormalZoom, "ZoomOption:" .. source)
		ZoomAudit("OPTION_APPLY_END", { source = source, result = tostring(result) })
	else
		ZoomAudit("OPTION_APPLY_SKIPPED", { source = source, reason = "integration_missing" })
	end
end

function ZoomOption.ApplyModBehavior()
	local appended = ZoomOption.AppendOption()
	ZoomAudit("OPTION_INSTALL", {
		appended = tostring(appended),
		raw_saved_percent = tostring(type(Global("g_SessionOptions")) == "table"
			and Global("g_SessionOptions")[OPTION_ID] or nil),
		effective_percent = tostring(ZoomOption.GetPercent()),
	})
end

function ZoomOption.RestoreVanillaBehavior()
	local opt = Global("OptionsObject")
	if type(opt) ~= "table" or type(opt.properties) ~= "table" then return end
	local removed = false
	for i = #opt.properties, 1, -1 do
		local p = opt.properties[i]
		if type(p) == "table" and p.id == OPTION_ID then
			table.remove(opt.properties, i)
			removed = true
		end
	end
	if removed then RefreshOptionsObjects(false) end
end

-- ---------------------------------------------------------------------------------------
-- Live rollover value: keep the right-side rollover box showing the CURRENT slider value
-- while the user drags. SetupOptionRollover bakes the value in once when the rollover is
-- built; this watcher re-sets the control's rollover text and refreshes the open rollover
-- (MarsRollover idContent:OnContextUpdate re-reads control:GetRolloverText) as the bound
-- value changes -- updated in place, no flicker. Triggered by the engine's
-- "CreateRolloverWindow" message so it only runs while OUR row's rollover is open.
-- ---------------------------------------------------------------------------------------

-- The Max Zoom Level row this rollover control belongs to: OPTION_ID (the savegame's) or
-- ACCOUNT_OPTION_ID (new colonies'), or nil.
local function ZoomRolloverId(control)
	if type(control) ~= "table" or type(control.GetContext) ~= "function" then
		return nil
	end
	local ok, ctx = pcall(control.GetContext, control)
	if not ok or type(ctx) ~= "table" then return nil end
	local pm = ctx.prop_meta
	local id = type(pm) == "table" and pm.id
	if id == OPTION_ID or id == ACCOUNT_OPTION_ID then return id end
end

-- The value currently bound to the row (the live drag value, before Apply): read from the
-- row's property object, falling back to the edited OptionsObj, then the stored value.
local function LiveEditedPercent(control, id)
	local resolve = Global("ResolvePropObj")
	local obj
	if type(resolve) == "function" and type(control.GetContext) == "function" then
		local ok, ctx = pcall(control.GetContext, control)
		if ok and ctx then
			local ok2, o = pcall(resolve, ctx)
			if ok2 then obj = o end
		end
	end
	obj = obj or Global("OptionsObj")
	if obj and type(obj.GetProperty) == "function" then
		local ok, v = pcall(obj.GetProperty, obj, id)
		if ok and type(v) == "number" then return v end
	end
	if id == ACCOUNT_OPTION_ID then return ZoomOption.AccountPercent() end
	return ZoomOption.GetPercent()
end

function ZoomOption.StartRolloverWatcher(win, control)
	local id = Enabled() and ZoomRolloverId(control)
	if not id or id == OPTION_ID and not ExpansionSessionActive() then return end
	local scope = id == ACCOUNT_OPTION_ID and "account" or nil
	local create_thread = Global("CreateRealTimeThread")
	local sleep = Global("Sleep")
	if type(create_thread) ~= "function" or type(sleep) ~= "function" then return end
	create_thread(function()
		local last
		local update_rollover = Global("XUpdateRolloverWindow")
		while true do
			-- Stop as soon as this rollover is no longer the active one (mouse left the row).
			if Global("RolloverWin") ~= win or Global("RolloverControl") ~= control then break end
			if type(win) ~= "table" or win.window_state == "destroying" then break end
			local pct = LiveEditedPercent(control, id)
			if pct ~= last then
				last = pct
				if type(control.SetRolloverText) == "function" then
					pcall(control.SetRolloverText, control, ZoomOption.BuildHelpText(pct, scope))
				end
				if type(update_rollover) == "function" then
					pcall(update_rollover, win)
				end
			end
			sleep(50)
		end
	end)
end

SuperBigMap.ZoomOption = ZoomOption

-- Message observers stay registered so an expanded session can apply its per-save value, but
-- they delegate to the live module and are strictly session-gated. They never add the option;
-- only Lifecycle.Enable -> ApplyModBehavior does that after EXPAND MAP is committed.
local State = SuperBigMap.State or {}
SuperBigMap.State = State
if State.zoom_option_messages_registered ~= true then
	State.zoom_option_messages_registered = true
	Engine.ChainOnMsg("OptionsApply", function()
		local live = SuperBigMap.ZoomOption
		if live and type(live.Apply) == "function" then live.Apply("OptionsApply") end
	end)
	Engine.ChainOnMsg("LoadGame", function()
		local live = SuperBigMap.ZoomOption
		if live and type(live.Apply) == "function" then live.Apply("LoadGame") end
	end)
	Engine.ChainOnMsg("PostLoadGame", function()
		local live = SuperBigMap.ZoomOption
		if live and type(live.Apply) == "function" then live.Apply("PostLoadGame") end
	end)
	Engine.ChainOnMsg("CreateRolloverWindow", function(win, control)
		local live = SuperBigMap.ZoomOption
		if live and type(live.StartRolloverWatcher) == "function" then
			live.StartRolloverWatcher(win, control)
		end
	end)
end
