-- The uploaded mod package must hold only the mod: no local documents (PDFs), developer tools,
-- tests, notes or loop state. metadata.lua's ignore_files decides what the mod uploader leaves out.
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end

local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return s
end

local captured
local env = setmetatable({ PlaceObj = function(_, props) captured = props end }, { __index = _G })
assert(load(read("metadata.lua"), "metadata", "t", env))()
check(type(captured) == "table", "metadata.lua must build a ModDef")

local ignore = {}
for i = 1, #captured, 2 do
	if captured[i] == "ignore_files" then
		for _, pattern in ipairs(captured[i + 1]) do ignore[pattern] = true end
	end
end
for _, pattern in ipairs({ "*.pdf", "*.md", "tools/*", "tests/*", "_ralph/*", ".git/*", ".pytest_cache/*" }) do
	check(ignore[pattern], "ignore_files must exclude " .. pattern)
end
-- The shader payloads and the code must still ship.
for pattern in pairs(ignore) do
	for _, kept in ipairs({ "Code/", "Shaders/", "ShadersNda/", "ShaderCache/", "ShaderCacheNda/", "Images/" }) do
		check(pattern:sub(1, #kept) ~= kept, "ignore_files must not drop " .. kept .. " (" .. pattern .. ")")
	end
end

-- The local deploy script copies the same payload the uploader ships: every top-level folder
-- that ignore_files keeps must be in its PAYLOAD_DIRS, or the installed copy loses it.
local deploy = read("_ralph/tools/deploy.py"):gsub("\r\n", "\n")
local payload_block = deploy:match("\nPAYLOAD_DIRS = (%b())")
check(payload_block, "deploy.py must define PAYLOAD_DIRS")
local payload = {}
for name in payload_block:gmatch('"([^"]+)"') do payload[name] = true end
for _, kept in ipairs({ "Code", "Images", "Localization", "Shaders", "ShadersNda", "ShaderCache", "ShaderCacheNda" }) do
	check(payload[kept], "deploy.py PAYLOAD_DIRS must include " .. kept)
	for pattern in pairs(ignore) do
		check(pattern:sub(1, #kept + 1) ~= kept .. "/", "ignore_files must not drop " .. kept .. "/ (" .. pattern .. ")")
	end
end
for name in pairs(payload) do
	check(not ignore[name .. "/*"], "deploy.py must not ship ignored folder " .. name)
end

-- Git keeps every local PDF out of history as well.
check(read(".gitignore"):find("\n%*%.pdf\n") or read(".gitignore"):find("^%*%.pdf\n")
	or read(".gitignore"):find("\n%*%.pdf$"), ".gitignore must exclude *.pdf")

print("package ignore rules: " .. checks .. " checks passed")
