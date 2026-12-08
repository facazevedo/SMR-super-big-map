-- Max Zoom Level outside an expanded colony (owner rule 2026-12-08):
--   * the main menu / vanilla row is the account's value, the zoom NEW expanded colonies start with;
--   * START copies it into the new colony's session options (saved with the colony);
--   * a savegame's own value always wins; a colony that never stored one keeps 900%;
--   * the account row hides while an expanded colony's per-save row is on the page.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local account = {}
local active = false
local globals = { OptionsObject = { properties = {} }, g_SessionOptions = {} }
local mod = { Config = {}, Lifecycle = { IsActive = function() return active end },
	ModOptions = { AccountValue = function(id) return account[id] end },
	Engine = { Global = function(k) return globals[k] end, SafeCall = function(f, ...) return f(...) end,
		ChainOnMsg = function() end } }
local env = setmetatable({ SuperBigMap = mod }, { __index = _G }); env._G = env
assert(loadfile("Code/sbm_zoom_option.lua", "t", env))()
local zoom = mod.ZoomOption
check(zoom.ACCOUNT_OPTION_ID == "SuperBigMapMaxZoomNewColonies", "account option id")
check(zoom.ACCOUNT_OPTION_ID ~= zoom.OPTION_ID, "separate from the per-save id")

-- 1. Unset account value: new colonies start at the 900% default.
check(zoom.AccountPercent() == 900, "default 900 when the account has no value")
zoom.StartExpandedColony()
check(globals.g_SessionOptions[zoom.OPTION_ID] == 900, "START writes the default into the new colony")

-- 2. The player's choice outside a map is what a new colony starts with, clamped to the slider.
account[zoom.ACCOUNT_OPTION_ID] = 600
globals.g_SessionOptions = { [zoom.OPTION_ID] = 1100 } -- a previous colony's table the engine kept
zoom.StartExpandedColony()
check(globals.g_SessionOptions[zoom.OPTION_ID] == 600, "a new colony starts at the chosen 600%")
check(zoom.GetPercent() == 600 and zoom.GetMultiplier() == 6, "and that drives its camera")
account[zoom.ACCOUNT_OPTION_ID] = 5000
check(zoom.AccountPercent() == 1200, "clamped to the maximum")
account[zoom.ACCOUNT_OPTION_ID] = 10
check(zoom.AccountPercent() == 100, "clamped to the minimum")
account[zoom.ACCOUNT_OPTION_ID] = "x"
check(zoom.AccountPercent() == 900, "a malformed value reads as the default")

-- 3. The savegame's value has priority: loading a colony never takes the account value.
account[zoom.ACCOUNT_OPTION_ID] = 600
globals.g_SessionOptions = { [zoom.OPTION_ID] = 500 }
check(zoom.GetPercent() == 500, "a saved 500% stays 500% whatever the account holds")
globals.g_SessionOptions = {}
check(zoom.GetPercent() == 900, "a colony that never stored a zoom keeps 900%, as before this option")

-- 4. The disabled option writes nothing.
mod.Config.ENABLE_MAX_ZOOM_OPTION = false
globals.g_SessionOptions = {}
zoom.StartExpandedColony()
check(globals.g_SessionOptions[zoom.OPTION_ID] == nil, "disabled: START writes nothing")
check(zoom.AccountRowHidden() == true, "disabled: no account row")
mod.Config.ENABLE_MAX_ZOOM_OPTION = nil

-- 5. One row at a time: the account row hides while the per-save row is installed.
check(zoom.AccountRowHidden() == false, "main menu / vanilla: the account row shows")
active = true
zoom.ApplyModBehavior()
check(zoom.IsInstalled() and zoom.AccountRowHidden() == true, "expanded colony: only the per-save row")
active = false
zoom.RestoreVanillaBehavior()
check(not zoom.IsInstalled() and zoom.AccountRowHidden() == false, "back outside: the account row again")

-- 6. Help texts: the account row says what it is for.
local account_help = zoom.BuildHelpText(600, "account")
check(account_help:find("Current zoom level: 600%", 1, true), "account help shows the value")
check(account_help:find("New expanded colonies start at this zoom level", 1, true), "account help explains new colonies")
check(not zoom.BuildHelpText(600):find("New expanded colonies", 1, true), "the per-save help is unchanged")

-- 7. START of an expanded colony seeds the zoom (sbm_pregame_toggle.lua SetStartArmed).
local toggle = read("Code/sbm_pregame_toggle.lua")
local armed = toggle:match("local function SetStartArmed.-\nend")
check(armed and armed:find("ZoomOption.StartExpandedColony()", 1, true), "SetStartArmed seeds the new colony's zoom")
check(armed:find("if State.pregame_expand_start_armed and SuperBigMap.ZoomOption", 1, true),
	"only when EXPAND MAP is armed")

print("zoom new colonies: " .. checks .. " checks passed")
