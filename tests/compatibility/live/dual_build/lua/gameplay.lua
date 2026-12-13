-- On an expanded colony at T1, play the way a player does and record what the mod changes:
--   landing    the waiting rocket's pin, a landing spot picked with the construction cursor and
--              placed through the UI path (rocket lands, the ground under the pad is untouched)
--   building   a Fuel Factory placed through the UI path and completed (vanilla flattens its pad)
--   elevator   an Elevator placed on the surface passage and completed (both ends untouched,
--              the underground unlocked)
--   underground  the HUD's underground button pressed (first access prepared, complete darkness),
--              then the HUD's surface button
-- Popups that pause the game are answered with their first choice. Results are in SBM_DUAL_GAMEPLAY.
local r = {stage = "starting", steps = {}}
rawset(_G, "SBM_DUAL_GAMEPLAY", r)

local function find(win, test, depth)
	depth = depth or 0
	if not win or depth > 40 then return end
	if test(win) then return win end
	for _, child in ipairs(win) do
		local found = find(child, test, depth + 1)
		if found then return found end
	end
end

local function answer_popups()
	for _ = 1, 10 do
		local dlg = GetDialog("PopupNotification")
		if not dlg then return end
		local choice = find(dlg, function(w) return w.Id == "ididChoice1" end)
		if choice then choice:OnPress() else CloseDialog("PopupNotification") end
		Sleep(200)
	end
end

-- The player's play button: normal speed, the UI pause lifted.
local function play()
	answer_popups()
	if GetTimeFactor() == 0 or (PauseReasons or empty_table).UI then SetGameSpeed(1) end
end

-- Waits in real time, answering popups and keeping the game running; returns cond()'s value.
local function wait_until(cond, limit)
	local start = GetPreciseTicks()
	while GetPreciseTicks() - start < limit do
		local value = cond()
		if value then return value end
		play()
		Sleep(250)
	end
	return cond()
end

-- Construction completion runs in game time, as the cheat menu's does.
local function in_game_time(fn)
	local done, err = false, false
	CreateGameTimeThread(function()
		local ok, problem = pcall(fn)
		err = not ok and tostring(problem) or false
		done = true
	end)
	wait_until(function() return done end, 60000)
	return done and not err, err or (not done and "timed out") or false
end

-- What the cheat menu's "complete constructions" does to one site (a local function on 1.1.1).
local function complete_site(site)
	if not GameInitThreads[site] and (not site.construction_group or site.construction_group[1] == site) then
		site:Complete("quick_build")
	end
end

local function pause_reasons()
	local list = {}
	for reason in pairs(PauseReasons or empty_table) do
		list[#list + 1] = type(reason) == "table" and tostring(reason.class) .. "/" .. tostring(reason.Id) or tostring(reason)
	end
	return list
end

local function heights(map, center, radius, step)
	local t = {}
	for dy = -radius, radius, step do
		for dx = -radius, radius, step do
			t[#t + 1] = map:GetHeight(center + point(dx, dy))
		end
	end
	return t
end

local function changes(a, b)
	local n, most = 0, 0
	for i = 1, #a do
		local d = math.abs(a[i] - b[i])
		if d > 0 then n = n + 1 end
		if d > most then most = d end
	end
	return {changed = n, max = most, samples = #a}
end

local function statuses_ok(c)
	if c:IsObstructed() then return false end
	for _, s in ipairs(c.construction_statuses or {}) do
		if s.type == "error" then return false end
	end
	return true
end

-- The first spot on rings around center where the open construction cursor has no error.
local function find_spot(c, center, first_ring, last_ring, step)
	for ring = first_ring, last_ring do
		for k = 0, 11 do
			local q = center + Rotate(point(ring * step, 0), k * 30 * 60)
			q = q:SetZ(MainMap:GetHeight(q))
			c:UpdateCursor(q, true)
			if statuses_ok(c) then return q end
		end
	end
end

local function surface_passage()
	local passage
	MainMap:MapForEach("map", "UndergroundPassage", function(o) passage = passage or o end)
	return passage
end

local function hud_button(map)
	return find(terminal.desktop, function(w)
		return IsKindOf(w, "HUDButtonMapSwitch") and w[1] and w[1].Map == map
	end)
end

local function landing()
	local step = {}
	r.steps.landing = step
	-- The colony's first rocket reaches orbit some time after T1.
	local rocket = wait_until(function()
		for _, o in ipairs(MainCity.labels.AllRockets or empty_table) do
			if o.command == "CmdWaitInOrbit" then return o end
		end
	end, 240000)
	if not rocket then
		local commands = {}
		for _, o in ipairs(MainCity.labels.AllRockets or empty_table) do commands[#commands + 1] = tostring(o.command) end
		step.error = "no rocket waiting in orbit (" .. table.concat(commands, ", ") .. ")"
		return
	end
	step.rocket = rocket.class
	rocket:OnPinClicked(false)
	local c = GetConstructionController("construction")
	if GetInGameInterfaceMode() ~= "construction" or not c or c.template ~= rocket.landing_site_class then
		step.error = "the rocket's pin did not open landing placement" return
	end
	local spot = find_spot(c, surface_passage():GetPos(), 4, 40, 2000)
	if not spot then step.error = "no landing spot without errors" return end
	step.spot = tostring(spot)
	local before = heights(MainMap, spot, 4000, 400)
	step.placed = c:Place(nil, nil, nil, nil, true, true) and true or false
	local game_start = GameTime()
	step.after_place = changes(before, heights(MainMap, spot, 4000, 400))
	step.landed = wait_until(function()
		return IsValidPos(rocket) and rocket.command ~= "CmdLand" and rocket.command ~= "CmdWaitInOrbit"
	end, 180000) and true or false
	step.command = tostring(rocket.command)
	step.game_ms = GameTime() - game_start
	step.time_factor = GetTimeFactor()
	step.pause_reasons = pause_reasons()
	step.after_landing = changes(before, heights(MainMap, spot, 4000, 400))
	if step.landed then
		step.rocket_above_ground = rocket:GetPos():z() - MainMap:GetHeight(rocket:GetPos())
	end
	return spot
end

local function building(near)
	local step = {}
	r.steps.building = step
	UnlockBuilding("FuelFactory")
	GetInGameInterface():SetMode("construction", {template = "FuelFactory"})
	local c = GetConstructionController("construction")
	if GetInGameInterfaceMode() ~= "construction" or not c or c.template ~= "FuelFactory" then
		step.error = "Fuel Factory construction did not open" return
	end
	local spot = find_spot(c, near, 5, 40, 1500)
	if not spot then step.error = "no Fuel Factory spot without errors" return end
	step.spot = tostring(spot)
	local before = heights(MainMap, spot, 3000, 300)
	step.placed = c:Place(nil, nil, nil, nil, false, true) and true or false
	GetInGameInterface():SetMode("selection")
	step.completion, step.completion_error = in_game_time(function()
		MainMap:MapForEach("map", "ConstructionSite", function(site)
			if site.building_class == "FuelFactory" then complete_site(site) end
		end)
	end)
	local factory = wait_until(function()
		local found
		MainMap:MapForEach("map", "FuelFactory", function(o) found = found or o end)
		return found
	end, 30000)
	step.completed = factory and true or false
	step.ground = changes(before, heights(MainMap, spot, 3000, 300))
	if factory then
		local pad = heights(MainMap, factory:GetPos(), 600, 300)
		local low, high = pad[1], pad[1]
		for _, h in ipairs(pad) do low, high = Min(low, h), Max(high, h) end
		step.pad_spread = high - low
	end
end

local function elevator()
	local step = {}
	r.steps.elevator = step
	local passage = surface_passage()
	local other = passage and passage.other
	if not other then step.error = "no linked surface passage" return end
	local other_map = other:GetMap()
	local surface_before = heights(MainMap, passage:GetPos(), 3000, 300)
	local under_before = heights(other_map, other:GetPos(), 3000, 300)
	UnlockBuilding("Elevator")
	GetInGameInterface():SetMode("construction", {template = "Elevator"})
	local c = GetConstructionController("construction")
	if GetInGameInterfaceMode() ~= "construction" or not c or c.template ~= "Elevator" then
		step.error = "Elevator construction did not open" return
	end
	c:UpdateCursor(passage:GetPos(), true)
	step.cursor_ok = statuses_ok(c)
	step.placed = c:Place(nil, nil, nil, nil, false, true) and true or false
	GetInGameInterface():SetMode("selection")
	step.completion, step.completion_error = in_game_time(function()
		for _, map in ipairs(Maps) do
			map:MapForEach("map", "ConstructionSite", function(site)
				if site.building_class == "Elevator" then complete_site(site) end
			end)
		end
	end)
	step.unlocked = wait_until(function() return UIColony.underground_map_unlocked end, 30000) and true or false
	local ends = {}
	for _, map in ipairs(Maps) do
		map:MapForEach("map", "ElevatorBase", function() ends[#ends + 1] = map.slot end)
	end
	table.sort(ends)
	step.elevator_maps = ends
	step.surface = changes(surface_before, heights(MainMap, passage:GetPos(), 3000, 300))
	step.underground = changes(under_before, heights(other_map, other:GetPos(), 3000, 300))
end

local function underground()
	local step = {}
	r.steps.underground = step
	local map = UndergroundMap
	local button = wait_until(function() return hud_button(map) end, 15000)
	if not button then step.error = "no underground button on the HUD" return end
	step.prepared_before = map.SuperBigMapUndergroundPrepared and true or false
	local start = GetPreciseTicks()
	button[1]:OnPress(false)
	step.current = wait_until(function()
		return CurrentMap == map and map.SuperBigMapUndergroundPrepared and true
			or map.SuperBigMapUndergroundPreparationFailed and true
	end, 300000) and CurrentMap == map or false
	step.prepared = map.SuperBigMapUndergroundPrepared and true or false
	step.failed = map.SuperBigMapUndergroundPreparationFailed or map.SuperBigMapUndergroundStretchFailed or false
	step.ms = GetPreciseTicks() - start
	Sleep(3000)
	step.darkness = darkness_state(sbm(), map)
	local back = hud_button(MainMap)
	if not back then step.error = "no surface button on the HUD" return end
	back[1]:OnPress(false)
	step.back = wait_until(function() return CurrentMap == MainMap end, 120000) and true or false
end

CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		if not sbm() then return "Super Big Map is not loaded" end
		play()
		r.stage = "landing"
		local spot = landing()
		r.stage = "building"
		building(spot or surface_passage():GetPos())
		r.stage = "elevator"
		elevator()
		r.stage = "underground"
		underground()
		SetGameSpeed("pause")
		answer_popups()
		r.boxes = GetDialog("PopupNotification") and true or false
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
