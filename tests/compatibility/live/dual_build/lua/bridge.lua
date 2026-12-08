-- Release-executable command bridge. The release Mars.exe has no debugger, so the suite drives it
-- through files instead: this chunk is loaded at boot by the harness's user-config.lua project
-- hook, in the game's own global environment, after lua/no_dlc.lua. It loads the mod projects
-- (P.loader, on the Steam build; 405907 gets its mod folders from the hook before it), then a
-- real-time thread runs P.dir/cmd_<n>.lua or eval_<n>.lua for n = 1, 2, ... in order and writes
-- each chunk's return value, or its error, to P.dir/res_<n>.json. P.dir/ready.json appears at the main menu.
-- The runner writes each command whole under a temporary name and renames it into place.
-- P: dir, loader (or false).
-- The boot hook runs again on an engine Lua reload: keep the first bridge's state and thread, and
-- only re-mount the projects so the mods stay loaded.
if type(rawget(_G, "SBM_BRIDGE")) == "table" then
	local bridge = rawget(_G, "SBM_BRIDGE")
	bridge.reloads = bridge.reloads + 1
	if P.loader then
		local fn = loadfile(P.loader)
		if fn then pcall(fn) end
	end
	return
end
local bridge = {next = 1, reloads = 0, started = false}
rawset(_G, "SBM_BRIDGE", bridge)
if P.loader then
	local fn, err = loadfile(P.loader)
	if fn then
		local ok, run_err = pcall(fn)
		bridge.loader = ok and "ok" or ("error: " .. tostring(run_err))
	else
		bridge.loader = "loadfile: " .. tostring(err)
	end
end

-- LuaToJSON is unavailable on the release executable: a small encoder for plain values, arrays and
-- string-keyed tables. Anything else becomes null rather than losing the whole result.
local escapes = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
local function json_string(s)
	return '"' .. tostring(s):gsub('[%c"\\]', function(c)
		return escapes[c] or string.format('\\u%04x', string.byte(c))
	end) .. '"'
end
local function encode(v, depth)
	local t = type(v)
	if t == "nil" then return "null" end
	if t == "boolean" then return v and "true" or "false" end
	if t == "number" then
		if v ~= v or v == math.huge or v == -math.huge then return "null" end
		if math.type and math.type(v) == "integer" then return string.format("%d", v) end
		return tostring(v)
	end
	if t == "string" then return json_string(v) end
	if t ~= "table" or depth > 40 then return "null" end
	local n = 0
	for _ in pairs(v) do n = n + 1 end
	if n > 0 and #v == n then
		local parts = {}
		for i = 1, n do parts[i] = encode(v[i], depth + 1) end
		return "[" .. table.concat(parts, ",") .. "]"
	end
	local parts = {}
	for k, val in pairs(v) do
		if type(k) == "string" then parts[#parts + 1] = json_string(k) .. ":" .. encode(val, depth + 1) end
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function write(name, value)
	local ok, text = pcall(encode, value, 0)
	if not ok then text = '{"ok":false,"error":' .. json_string("cannot encode the result: " .. tostring(text)) .. '}' end
	AsyncStringToFile(P.dir .. "/" .. name .. ".tmp", text)
	-- The runner reads only the final name: rename the finished file into place.
	local err = AsyncFileRename(P.dir .. "/" .. name .. ".tmp", P.dir .. "/" .. name)
	if err then AsyncStringToFile(P.dir .. "/" .. name, text) end
end

-- State queries (eval_<n>.lua) read globals without the engine's undefined-global error, which
-- would otherwise be logged as a Lua error; script files (cmd_<n>.lua) run in the real _G, as the
-- harness's run-file does on the debugging executable.
local quiet_env = setmetatable({}, {__index = function(_, key) return rawget(_G, key) end})

local function traceback(e)
	local fn = rawget(rawget(_G, "debug") or {}, "traceback")
	return fn and fn(e) or tostring(e)
end

local function serve()
	while true do
		local n = bridge.next
		local eval, file = P.dir .. "/eval_" .. n .. ".lua", P.dir .. "/cmd_" .. n .. ".lua"
		local path = io.exists(eval) and eval or io.exists(file) and file or nil
		if path then
			bridge.next = n + 1
			local chunk, load_err
			if path == eval then chunk, load_err = loadfile(path, "t", quiet_env) else chunk, load_err = loadfile(path) end
			local result
			if not chunk then
				result = {ok = false, error = "cannot load command: " .. tostring(load_err)}
			else
				local ok, value = xpcall(chunk, traceback)
				result = ok and {ok = true, value = value} or {ok = false, error = tostring(value)}
			end
			write("res_" .. n .. ".json", result)
		else
			Sleep(50)
		end
	end
end

local function start(trigger)
	if bridge.started then return end
	bridge.started = trigger
	CreateRealTimeThread(function()
		local deadline = GetPreciseTicks() + 600000
		while not GetDialog("PGMainMenu") and GetPreciseTicks() < deadline do Sleep(250) end
		Sleep(2000)
		write("ready.json", {menu = GetDialog("PGMainMenu") ~= nil, loader = bridge.loader or false,
			trigger = trigger})
		serve()
	end)
end

OnMsg.AutorunEnd = function() start("AutorunEnd") end
if type(rawget(_G, "CreateRealTimeThread")) == "function" then
	-- Real-time threads may already run at load time on the release executable: start there too;
	-- whichever comes first wins.
	CreateRealTimeThread(function()
		local deadline = GetPreciseTicks() + 600000
		while not bridge.started and GetPreciseTicks() < deadline do
			if type(rawget(_G, "GetDialog")) == "function" and GetDialog("PGMainMenu") then
				start("watchdog")
				return
			end
			Sleep(500)
		end
	end)
end
