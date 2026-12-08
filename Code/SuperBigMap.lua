-- Super Big Map -- mod entry point.
--
-- By the time this file loads, the foundation (version/config/engine), the
-- domain modules, and the lifecycle have all loaded (see metadata.lua `code` order).
-- This file bootstraps the reversible lifecycle once. Everything else -- patching,
-- per-map apply, and OnMsg wiring -- lives
-- in the domain modules and sbm_lifecycle.lua.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	return
end

if SuperBigMap.Lifecycle and type(SuperBigMap.Lifecycle.Bootstrap) == "function" then
	SuperBigMap.Lifecycle.Bootstrap()
end

-- Record which game build was detected and which build-specific routes are in use.
local build = SuperBigMap.GameBuild
if build and type(build.Status) == "function" then
	local ok, status = pcall(build.Status)
	if ok and SuperBigMap.State then SuperBigMap.State.game_build = status end
	if ok and (SuperBigMap.Config or {}).DEBUG_LOGGING_ENABLED == true then
		local print_fn = rawget(_G, "print")
		if type(print_fn) == "function" then
			print_fn("[SuperBigMap] game build: " .. build.Describe())
		end
	end
end
