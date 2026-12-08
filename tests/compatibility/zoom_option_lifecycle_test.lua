-- Found live 2026-12-06 on both release executables: a new expanded colony had no Max Zoom Level on
-- Options / Mods / Super Big Map. Lifecycle.Enable adds it when EXPAND MAP is committed, but every
-- non-expanded map that becomes current during START (the source map) runs
-- NormalizeVanillaRuntimeState, which removes it; nothing put it back for the expanded map. With it
-- put back, the page still lacked it: the reused OptionsObj kept its cached property list.
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close()
	return (s:gsub("\r", "")) -- the checkout may use CRLF line ends
end
local lifecycle = read("Code/sbm_lifecycle.lua")

-- The vanilla normalizer still removes the option (vanilla maps never show it)...
local normalize = assert(lifecycle:match("local function NormalizeVanillaRuntimeState%(map, reason%)(.-)\nend\n"),
	"NormalizeVanillaRuntimeState not found")
assert(normalize:find("zoom_option.RestoreVanillaBehavior()", 1, true), "vanilla maps drop the option")

-- ...and Lifecycle.Apply puts it back for every expanded map, after the vanilla early return.
local apply = assert(lifecycle:match("function Lifecycle%.Apply%(map, rebuild, skip_buildable_rebuild%)(.-)\nend\n"),
	"Lifecycle.Apply not found")
local vanilla_return = assert(apply:find('return false, "not a mod map"', 1, true), "vanilla early return")
local reinstall = assert(apply:find("SafeCall(zoom_option.ApplyModBehavior)", 1, true),
	"Lifecycle.Apply re-adds Max Zoom Level for an expanded map")
assert(reinstall > vanilla_return, "only expanded maps get the option back")

-- Re-adding is idempotent and follows a vanilla removal, with the module itself.
local vanilla = { id = "Brightness" }
-- OptionsObj outlives the Options dialog (GetObjectDetailsName creates it during START) and its
-- GetProperties result is cached in props_cache; the in-game page reuses it.
local live = { props_cache = { vanilla } }
local globals = { OptionsObject = { properties = { vanilla } }, g_SessionOptions = {}, OptionsObj = live }
local mod = { Config = {}, Lifecycle = { IsActive = function() return true end },
	Engine = { Global = function(k) return globals[k] end, SafeCall = function(f, ...) return f(...) end,
		ChainOnMsg = function() end } }
local env = setmetatable({ SuperBigMap = mod }, { __index = _G }); env._G = env
assert(loadfile("Code/sbm_zoom_option.lua", "t", env))()
local zoom = mod.ZoomOption
zoom.ApplyModBehavior()                 -- Lifecycle.Enable at EXPAND MAP
assert(live.props_cache == false, "adding the row drops the live object's cached list")
assert(live[zoom.OPTION_ID] == 900, "no stored value: the live object holds the default, as a new one would")
live.props_cache = { vanilla }          -- the engine caches the list again
zoom.RestoreVanillaBehavior()           -- the source map becomes current during START
assert(not zoom.IsInstalled(), "removed on the vanilla map")
assert(live.props_cache == false, "removing the row drops the live object's cached list")
assert(live[zoom.OPTION_ID] == nil, "a vanilla map keeps no zoom value")
live.props_cache = { vanilla }          -- cached again on the source map, without the row
globals.g_SessionOptions[zoom.OPTION_ID] = 500 -- the expanded colony's own value
zoom.ApplyModBehavior(); zoom.ApplyModBehavior() -- Lifecycle.Apply on the expanded map, twice
assert(live.props_cache == false, "the in-game page lists the row again")
assert(live[zoom.OPTION_ID] == 500, "the live object holds this savegame's value")
live.props_cache = { vanilla }
globals.g_SessionOptions[zoom.OPTION_ID] = 250 -- another expanded savegame loaded over this one
zoom.ApplyModBehavior()
assert(live.props_cache == false and live[zoom.OPTION_ID] == 250, "already present: value follows the savegame")
local count = 0
for _, p in ipairs(globals.OptionsObject.properties) do if p.id == zoom.OPTION_ID then count = count + 1 end end
assert(count == 1, "back exactly once on the expanded map")

-- Only on Options / Mods / Super Big Map: up to 1214 the slider was under Options / Display.
for _, p in ipairs(globals.OptionsObject.properties) do
	if p.id == zoom.OPTION_ID then
		assert(p.category == "SuperBigMap", "Max Zoom Level is on the mod's page, not " .. tostring(p.category))
	end
end
local zoom_source = read("Code/sbm_zoom_option.lua")
assert(not zoom_source:find('category = "Display"', 1, true), "no Max Zoom Level under Options / Display")
print("zoom option lifecycle: removed on vanilla maps, restored once on every expanded map, live options objects refreshed")
