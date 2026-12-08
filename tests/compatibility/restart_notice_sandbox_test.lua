-- The fresh-restart notice must work under both mod sandboxes. 1.1.1.405907 exposes quit,
-- LocalStorage and AccountStorage to mods. The Steam nda_server sandbox hides all three
-- (ModEnvBlacklist); both builds provide the mod's own persistent storage table.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

-- build: "legacy" or "nda". answer: a function(buttons) returning what dialog:Wait() returns.
local function run(build, answer, opts)
	opts = opts or {}
	local log = { quit = 0, saves = {}, buttons = nil, text = nil }
	local mod_storage = opts.mod_storage or {}
	local globals = {
		GameState = { pregame_menu = true },
		ModsLoaded = { { id = "SuperBigMap" } },
		CurrentModStorageTable = mod_storage,
		WriteModPersistentStorageTable = function()
			log.saves[#log.saves + 1] = "mod"
			return opts.mod_write_error
		end,
		CreateMultiChoiceQuestionBox = function(_, _, text, _, ...)
			log.buttons, log.text = { ... }, text
			return { Wait = function() return answer(log.buttons) end }
		end,
	}
	for name, value in pairs(opts.extra or {}) do globals[name] = value end
	if build == "legacy" then
		globals.quit = function() log.quit = log.quit + 1 end
		globals.LocalStorage = opts.local_storage or {}
		globals.SaveLocalStorage = function() log.saves[#log.saves + 1] = "local"; return true end
		globals.AccountStorage = opts.account_storage or {}
		globals.SaveAccountStorage = function() log.saves[#log.saves + 1] = "account" end
	end
	local SuperBigMap = {
		Engine = {
			Global = function(name) return globals[name] end,
			SafeCall = function(f, ...) return pcall(f, ...) end,
			Unpack = function(t, i, j) return table.unpack(t, i, j) end,
		},
		Config = {}, State = {},
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_loading_ui.lua", "t", env))()
	SuperBigMap.ShowFreshRestartNotice()
	return log, SuperBigMap, globals, mod_storage
end

local function pick(label)
	return function(buttons)
		for i, b in ipairs(buttons) do if b == label then return i end end
		error("button not offered: " .. label)
	end
end

-- 1. 405907: Restart / Cancel / Don't show again; Restart quits.
local log = run("legacy", pick("Restart"))
check(table.concat(log.buttons, "|") == "Restart|Cancel|Don't show again", "legacy buttons")
check(log.quit == 1, "legacy Restart must quit")
check(not log.text:find("Quit and start the game again", 1, true), "legacy text must not ask for a manual restart")

-- 2. 405907: Don't show again persists in mod storage and the legacy copies.
local local_storage, account_storage = {}, {}
local mod_storage
log, _, _, mod_storage = run("legacy", pick("Don't show again"),
	{ local_storage = local_storage, account_storage = account_storage })
check(log.quit == 0, "suppressing must not quit")
check(mod_storage.HideFreshRestartNotice == true, "legacy mod storage flag")
check(local_storage.SuperBigMap.HideFreshRestartNotice == true, "legacy LocalStorage copy")
check(account_storage.SuperBigMap.HideFreshRestartNotice == true, "legacy AccountStorage copy")
check(table.concat(log.saves, ",") == "mod,local,account", "every legacy store is written")

-- 3. A flag saved by an older release in LocalStorage still suppresses the notice.
log = run("legacy", function() error("notice must stay hidden") end,
	{ local_storage = { SuperBigMap = { HideFreshRestartNotice = true } } })
check(log.buttons == nil, "an existing LocalStorage flag keeps the notice hidden")

-- 4. NDA: no quit, so no Restart button; the text asks for a manual restart.
log = run("nda", pick("OK"))
check(table.concat(log.buttons, "|") == "OK|Don't show again", "NDA buttons: " .. table.concat(log.buttons, "|"))
check(log.text:find("Quit and start the game again", 1, true), "NDA text asks the player to restart")
check(log.quit == 0, "nothing to quit on NDA")

-- 5. NDA: Don't show again persists through the mod's own storage table.
log, _, _, mod_storage = run("nda", pick("Don't show again"))
check(mod_storage.HideFreshRestartNotice == true and table.concat(log.saves, ",") == "mod",
	"NDA suppression is saved in mod storage")
log = run("nda", function() error("notice must stay hidden") end, { mod_storage = mod_storage })
check(log.buttons == nil, "NDA suppression holds on the next launch")

-- 6. Numeric and named answers map to the offered buttons on each build.
for _, case in ipairs({
	{ "legacy", 2, 0, nil }, { "legacy", "choice1", 1, nil }, { "legacy", "Don't show again", 0, true },
	{ "nda", 2, 0, true }, { "nda", "choice1", 0, nil }, { "nda", "ok", 0, nil }, { "nda", 3, 0, nil },
}) do
	local build, answer, quits, suppressed = case[1], case[2], case[3], case[4]
	log, _, _, mod_storage = run(build, function() return answer end)
	check(log.quit == quits and mod_storage.HideFreshRestartNotice == suppressed,
		build .. " answer " .. tostring(answer))
end

-- 7. Public helpers report and reset the stored flag on NDA.
local _, sbm, _, storage = run("nda", pick("Don't show again"))
check(sbm.GetFreshRestartNoticeSuppressed() == true, "NDA getter sees the flag")
check(sbm.ResetFreshRestartNotice() == true and storage.HideFreshRestartNotice == nil, "NDA reset clears the flag")
_, sbm = run("nda", pick("OK"), { mod_write_error = "disk full" })
local ok, why = sbm.SetFreshRestartNoticeSuppressed(true)
check(ok == false and why == "disk full", "a failed write is reported, not hidden")

-- 8. The multi-choice box treats its choices as localized texts and does not wrap them (unlike
-- WaitQuestion); debug builds assert on plain strings there. Every button must be Untranslated.
local UNTRANSLATED = {}
local function untranslated(s) return setmetatable({ text = s }, UNTRANSLATED) end
for _, build in ipairs({ "legacy", "nda" }) do
	local labels = {}
	run(build, function(buttons)
		for i, b in ipairs(buttons) do
			check(getmetatable(b) == UNTRANSLATED, build .. " button " .. i .. " must be Untranslated")
			labels[i] = b.text
		end
		return 1
	end, { extra = { Untranslated = untranslated } })
	check(table.concat(labels, "|") == (build == "nda" and "OK|Don't show again" or "Restart|Cancel|Don't show again"),
		build .. " wrapped labels")
end
print("restart notice sandbox: " .. checks .. " checks passed")
