-- The mod's description (metadata.lua) matches the mod (owner 2026-11-07: "the mod's description is
-- out of date"): the settings live in Options -> Mods -> Super Big Map, not Options -> Display; it
-- names the Background choices exactly as the game shows them in English; and it says games started
-- without EXPAND MAP do not need the mod (sbm_save_metadata).
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local metadata = read("metadata.lua")
local desc = metadata:match("'description', \"(.-)\",\n")
check(desc, "a description")
desc = desc:gsub("\\n", "\n"):gsub('\\"', '"')

check(not desc:find("Options -> Display", 1, true), "no longer points to Options -> Display")
check(desc:find("Options -> Mods -> Super Big Map", 1, true), "the settings' place")

-- The English names, as the game shows them (the native catalog's English texts).
local env = setmetatable({ SuperBigMap = { Engine = { Global = function() return nil end } } }, { __index = _G })
env._G = env
assert(loadfile("Code/sbm_localization.lua", "t", env))()
local L = env.SuperBigMap.Localization
for _, key in ipairs({ "background", "background_classic", "background_rotating", "background_static", "planet_zoom",
	"max_zoom", "independent_scaling" }) do
	check(desc:find(L.English(key), 1, true), "names " .. key .. " as the game does: " .. L.English(key))
end
check(desc:find("Static Mars (the default)", 1, true), "says which background is the default")
check(desc:find("saved for all your games", 1, true) and desc:find("saved separately for each savegame", 1, true),
	"how each setting is saved (account / per save)")
check(desc:find("do not depend on this mod", 1, true) and desc:find("Expanded saves need the mod", 1, true),
	"saves without EXPAND MAP load without the mod; expanded ones need it")
check(desc:find("Simplified Chinese", 1, true) and desc:find("Turkish", 1, true), "the nine languages")
check(#L.LANGUAGES == 8, "English and eight translations, as the description says")
for _, language in ipairs(L.LANGUAGES) do
	check(io.open("Localization/sbm_" .. language .. ".csv", "rb"), "a listed language has texts: " .. language)
end

print("mod description: " .. checks .. " checks passed")
