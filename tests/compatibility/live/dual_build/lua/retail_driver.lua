-- Release-executable driver. The release game has no debugger, so this file is loaded at boot
-- through the harness boot hook (SMR_BOOT_MOD_PROJECTS_LUA) in the game's own global environment.
-- It loads the mod projects like any harness game, then at the main menu runs the suite scripts
-- in P.scripts, writes everything to P.result (JSON) and quits.
-- P: loader, result, scripts {fresh | load + load_anyway, underground, vanilla, complete, [save],
-- surface}, shots {...}. With scripts.load the colony comes from a save instead of a fresh START;
-- with scripts.save the colony is saved from the underground after the darkness screenshots.
-- The boot hook runs again on an engine Lua reload; the first driver's state and thread survive.
-- Re-mount the projects so the mod stays loaded, but never restart the driver.
if type(rawget(_G, "SBM_RETAIL")) == "table" then
	local prev = rawget(_G, "SBM_RETAIL")
	prev.reloads = (prev.reloads or 0) + 1
	local fn = loadfile(P.loader)
	if fn then pcall(fn) end
	return
end

local r = {stage = "loaded", reloads = 0}
rawset(_G, "SBM_RETAIL", r)

-- A self-contained JSON encoder. LuaToJSON is unavailable (or returns non-string) on the release
-- executable, so the driver does not depend on it: r holds only nil/boolean/number/string values,
-- arrays, and string-keyed tables, which this covers. Unencodable values become null rather than
-- failing the whole write, so a result always lands.
local json_escapes = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
local function json_string(s)
	return '"' .. tostring(s):gsub('[%c"\\]', function(c)
		return json_escapes[c] or string.format('\\u%04x', string.byte(c))
	end) .. '"'
end
local function json_encode(v)
	local t = type(v)
	if t == "nil" then return "null" end
	if t == "boolean" then return v and "true" or "false" end
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "null" end
		return tostring(v)
	end
	if t == "string" then return json_string(v) end
	if t == "table" then
		local n = 0
		for _ in pairs(v) do n = n + 1 end
		if n > 0 and #v == n then
			local parts = {}
			for i = 1, n do parts[i] = json_encode(v[i]) end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local parts = {}
		for k, val in pairs(v) do
			if type(k) == "string" then parts[#parts + 1] = json_string(k) .. ":" .. json_encode(val) end
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "null"
end

local function write()
	-- AsyncStringToFile may not exist yet at boot-hook load time; a write is best effort, so the file
	-- always reflects the furthest stage reached even if the game later hangs (the release build
	-- buffers stdout until exit, so this JSON is the only live progress signal).
	local to_file = rawget(_G, "AsyncStringToFile")
	if type(to_file) ~= "function" then return false end
	local ok, text = pcall(json_encode, r)
	if not ok or type(text) ~= "string" then
		text = "{" .. json_string("stage") .. ":" .. json_string(tostring(r.stage)) .. "," ..
			json_string("encode_error") .. ":" .. json_string(tostring(text)) .. "}"
	end
	to_file(P.result, text)
	return true
end

-- Record that the driver chunk loaded before anything that can fail, so a later hang still leaves
-- evidence this file ran at all.
r.wrote_loaded = write()

-- Mount the mod projects. On the release build this is the first operation that can fail (a
-- file-mount primitive may be unavailable there), so protect it and record the outcome rather
-- than aborting the whole driver -- an abort here is what leaves no result at all.
do
	local fn, load_err = loadfile(P.loader)
	if not fn then
		r.loader = "loadfile: " .. tostring(load_err)
	else
		local ok, run_err = pcall(fn)
		r.loader = ok and "ok" or ("error: " .. tostring(run_err))
	end
	write()
end

local function run_file(path)
	local chunk, load_err = loadfile(path)
	if not chunk then error("cannot load " .. path .. ": " .. tostring(load_err)) end
	return chunk()
end

local function wait_stage(name, stages, limit)
	local deadline = GetPreciseTicks() + limit
	while GetPreciseTicks() < deadline do
		local t = rawget(_G, name)
		if type(t) == "table" and stages[t.stage] then return t end
		Sleep(250)
	end
	error("timed out waiting for " .. name)
end

local function capture(name)
	Sleep(2500)
	local capture_err = WaitCaptureScreenshot(P.shots[name], {})
	r.shots[name] = capture_err and ("failed: " .. tostring(capture_err)) or P.shots[name]
end

local function main()
	local deadline = GetPreciseTicks() + 300000
	while not GetDialog("PGMainMenu") and GetPreciseTicks() < deadline do Sleep(250) end
	if not GetDialog("PGMainMenu") then error("the main menu did not open") end
	Sleep(3000)
	local S = sbm()
	local mods = {}
	for _, m in ipairs(ModsLoaded or {}) do mods[#mods + 1] = m.id end
	r.boot = {revision = LuaRevision, assets = AssetsRevision, mods = mods, stock = config.MemorySavegameSize,
		platform = {asserts = Platform.asserts or false, cmdline = Platform.cmdline or false, debug = Platform.debug or false,
			developer = Platform.developer or false, goldmaster = Platform.goldmaster or false},
		mod_editor = type(rawget(_G, "ModEditor")) == "table" and type(ModEditor.Open) == "function",
		console_env = type(rawget(_G, "g_ConsoleFENV")),
		mod_errors = rawget(_G, "ModsLoadCodeErrorsMessage") or false,
		dlcs = GetAvailableDlcList(), dlcs_removed = (rawget(_G, "SBM_DUAL_NO_DLC") or {}).removed or false,
		build = S and S.GameBuild.Status() or false, darkness = S and S.UndergroundDarkness.Status() or false}
	r.stage = "menu"
	write()
	if not S then error("Super Big Map did not load") end
	local ready
	if P.scripts.load then
		r.stage = "loading"
		write()
		run_file(P.scripts.load)
		-- The Steam build may ask to confirm an older save; answer "Load anyway" while waiting.
		local deadline = GetPreciseTicks() + 600000
		while GetPreciseTicks() < deadline do
			local t = rawget(_G, "SBM_DUAL_LOAD")
			if type(t) == "table" and (t.stage == "done" or t.stage == "error") then break end
			pcall(run_file, P.scripts.load_anyway)
			Sleep(1000)
		end
		r.loaded = rawget(_G, "SBM_DUAL_LOAD") or {error = "no load result"}
		if r.loaded.stage ~= "done" and r.loaded.stage ~= "error" then r.loaded.error = "timed out loading" end
		ready = not r.loaded.error
	else
		r.stage = "generating"
		write()
		run_file(P.scripts.fresh)
		r.fresh = wait_stage("SBM_DUAL_FRESH", {done = true, error = true}, 1200000)
		ready = r.fresh.t1
	end
	r.after_start = {build = S.GameBuild.Status(), map = CurrentMap and CurrentMap.name or false,
		expanded = MainMap and S.SectorGrid.IsModMap(MainMap) or false, game_running = MainMap ~= nil}
	write()
	if not ready then return end
	r.stage = "underground"
	write()
	run_file(P.scripts.underground)
	local dark = wait_stage("SBM_DUAL_DARKNESS", {underground = true, error = true}, 600000)
	r.underground = dark.underground
	if dark.error then r.underground_error = dark.error return end
	r.shots = {}
	capture("complete")
	run_file(P.scripts.vanilla)
	r.set_vanilla = rawget(_G, "SBM_DUAL_DARKNESS_SET")
	capture("vanilla")
	run_file(P.scripts.complete)
	r.set_restored = rawget(_G, "SBM_DUAL_DARKNESS_SET")
	capture("restored")
	if P.scripts.save then
		r.stage = "saving"
		write()
		run_file(P.scripts.save)
		r.underground_save = wait_stage("SBM_DUAL_SAVE", {done = true, error = true}, 600000)
		write()
	end
	run_file(P.scripts.surface)
	dark = wait_stage("SBM_DUAL_DARKNESS", {surface = true, error = true}, 300000)
	r.surface = dark.surface
	r.surface_error = dark.error or false
end

-- Start the suite thread exactly once. main() blocks on its own wait for the main menu, so it is
-- safe to start as soon as real-time threads exist; it simply waits there until the game is ready.
local function schedule_main(trigger)
	if r.started then return end
	r.started = true
	r.trigger = trigger
	write()
	CreateRealTimeThread(function()
		local ok, problem = xpcall(main, debug.traceback)
		if not ok then r.error = tostring(problem) end
		r.stage = r.error and "error" or "done"
		write()
		Sleep(2000)
		quit()
	end)
end

-- AutorunEnd is the normal trigger on the debugging build. The release build is untested here, so
-- do not depend on it alone: if real-time threads already exist at load time, start a watchdog that
-- launches the suite as soon as the engine is up. Whichever path fires first wins (r.started).
OnMsg.AutorunEnd = function()
	r.autorun_end = true
	schedule_main("AutorunEnd")
end

if type(rawget(_G, "CreateRealTimeThread")) == "function" then
	r.watchdog = true
	CreateRealTimeThread(function()
		local sleep = rawget(_G, "Sleep")
		local deadline = GetPreciseTicks() + 600000
		-- Wait until the engine's Lua is clearly up (menu dialog reachable) or AutorunEnd fired.
		while not r.started and GetPreciseTicks() < deadline do
			if r.autorun_end or (type(rawget(_G, "GetDialog")) == "function" and GetDialog("PGMainMenu")) then
				schedule_main("watchdog")
				return
			end
			if type(sleep) == "function" then sleep(500) else break end
		end
		if not r.started then schedule_main("watchdog_timeout") end
	end)
end
