-- Control without Super Big Map: start a normal-size colony on the same retained site, create
-- Phobos and save from Mars and from Phobos, so other mods' errors can be told apart from Super
-- Big Map's. P: site, lat, lon, seed_text, sponsor, commander, mystery, label.
local r = {stage = "starting", site = P.site, saves = {}}
rawset(_G, "SBM_DUAL_VANILLA", r)
local function save(label)
	local deadline = GetPreciseTicks() + 60000
	while not CanSaveGame() and GetPreciseTicks() < deadline do
		if GetDialog("PopupNotification") then CloseDialog("PopupNotification") end
		Sleep(250)
	end
	local err, file = SaveGame(P.label .. " " .. label .. " " .. GetPreciseTicks(), {save_as_last = false})
	r.saves[label] = {error = err or false, file = file, snapshot = snapshot(), sol = UIColony.day}
	return err
end
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		if sbm() then return "Super Big Map must not be loaded in the control" end
		DoneGame()
		NewGame({ seed_text = P.seed_text })
		InitNewGameMissionParams()
		SetNewGameDefaultSettings("regular", { Hunger = true, RoughTerrain = true })
		Game.idMissionSponsor = P.sponsor
		Game.idCommanderProfile = P.commander
		Game.idMystery = P.mystery
		r.stage = "generating"
		ChangeMap("PreGame")
		g_CurrentMapParams.map = ""
		GetOverlayValues(P.lat, P.lon)
		g_CurrentMapParams.rocket_name, g_CurrentMapParams.rocket_name_base = GenerateRocketName(true)
		WaitWarnAboutSkippedMods()
		LoadingScreenOpen("idLoadingScreen", "StartGame")
		TelemetryRestartSession()
		MarkNameAsUsed("Rocket", g_CurrentMapParams.rocket_name_base)
		WaitPlanetCamera("PlanetMars", "close")
		GenerateCurrentRandomMap()
		LoadingScreenClose("idLoadingScreen", "StartGame")
		WaitChangeMapDone()
		if not MainMap or not UIColony then return "colony not ready" end
		SetGameSpeed("pause")
		r.stage = "creating Phobos"
		Fobos_CrearYa()
		local deadline = GetPreciseTicks() + 240000
		while not (Fobos_Ficha and Fobos_Ficha.map and Fobos_Ficha.available) and GetPreciseTicks() < deadline do
			Sleep(350)
		end
		local moon = Fobos_Ficha and Fobos_Ficha.map
		if not moon or not Fobos_Ficha.available or Maps[moon.slot] ~= moon then return "Missing loaded Phobos map" end
		r.moon = moon.slot
		r.stage = "saving"
		local mars = save("Mars")
		if mars then return "Mars save: " .. tostring(mars) end
		ChangeCurrentMapSlot(moon.slot, true)
		WaitChangeMapDone()
		local from_moon = save("Phobos")
		if from_moon then return "Phobos save: " .. tostring(from_moon) end
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
