-- Use only the mod environment's regular event and rendering interfaces.
local prefix = "SBM_RETAIL_V1 "
local revision = tonumber(LuaRevision) or 0
local function token(value)
	return (tostring(value or "unknown"):gsub("[^%w_.%-]", "_"))
end

print(prefix .. "ready " .. revision)

local request = 0
local function inspect_map(event)
	local map = CurrentMap
	local data = type(map) == "table" and map.mapdata
	if type(data) ~= "table" then return end
	local layer = type(data.GetEnvironment) == "function" and data:GetEnvironment() or data.Environment
	if layer ~= "Surface" and layer ~= "Underground" then return end

	-- Prefer PostLoadGame over a map-change message received during that load.
	request = request + 1
	local pending = request
	CreateRealTimeThread(function()
		WaitNextFrame(2)
		local deadline = GetPreciseTicks() + 300000
		local function view_is_obscured()
			if type(GetRenderMode) == "function" and GetRenderMode() ~= "scene" then return true end
			if type(GetLoadingScreenDialog) == "function" and GetLoadingScreenDialog() then return true end
			-- The engine removes a cover from its loading log before the fade ends.
			return type(GetDialog) == "function" and (GetDialog("XLoadingScreen")
				or GetDialog("XChangeCurrentMapScreen") or GetDialog("PopupNotification"))
		end
		local clear_since
		while pending == request and map == CurrentMap and GetPreciseTicks() < deadline do
			if view_is_obscured() then
				clear_since = nil
			else
				local now = GetPreciseTicks()
				clear_since = clear_since or now
				if now - clear_since >= 2000 then break end
			end
			Sleep(100)
		end
		if pending ~= request or map ~= CurrentMap then return end

		local grid = map.City and map.City.MapSectors
		local sectors = 0
		for _, row in ipairs(grid or {}) do sectors = sectors + #row end
		local name = token(map.name)
		local capture = "unavailable"
		if not clear_since or GetPreciseTicks() - clear_since < 2000 or view_is_obscured() then
			capture = "blocked"
		elseif type(WaitCaptureScreenshot) == "function" then
			-- Capture only after the renderer has presented the clean scene.
			WaitNextFrame(3)
			if pending ~= request or map ~= CurrentMap then return end
			local filename = string.format("SBMRetail-%d-%s-%d-%d.png",
				revision, name, GetPreciseTicks(), pending)
			local ok, err = pcall(WaitCaptureScreenshot, "AppData/" .. filename, {interface = true})
			if pending ~= request or map ~= CurrentMap then return end
			capture = ok and not err and filename or "failed"
		end

		print(string.format("%ssnapshot %d %s %s %s %d %d %d %s", prefix, revision,
			event, name, layer, tonumber(data.Width) or 0, tonumber(data.Height) or 0, sectors, capture))
	end)
end

function OnMsg.CurrentMapChangeDone()
	inspect_map("map_change")
end

function OnMsg.PostLoadGame()
	inspect_map("save_loaded")
end
