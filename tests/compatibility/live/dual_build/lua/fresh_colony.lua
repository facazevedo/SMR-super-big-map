-- Start a fresh expanded colony on a retained site and run it to T1. Then, as P asks, create
-- Phobos and save before the moon, from Mars and from Phobos (P.phobos), or save once from Mars
-- (P.save). Progress and results are in SBM_DUAL_FRESH.
-- P: site, lat, lon, seed_text, underground_seed, sponsor, commander, mystery, phobos, save, label,
-- and optionally t1_limit_ms (default 900000) and expand (default true; false starts the same site as a
-- vanilla colony with EXPAND MAP off, the reference for the decoration census).
local r = {stage = "starting", site = P.site, saves = {}}
rawset(_G, "SBM_DUAL_FRESH", r)

-- The buffer a save is written with, sampled every frame while SaveGame runs (registering a
-- message handler at runtime is itself a Lua error in the game).
local function save_with_peak(name)
	local peak, saving = config.MemorySavegameSize, true
	CreateRealTimeThread(function()
		while saving do
			peak = Max(peak, config.MemorySavegameSize)
			WaitNextFrame(1)
		end
	end)
	local err, file = SaveGame(name, {save_as_last = false})
	saving = false
	return err, file, peak
end

local function save(label)
	local result = {}
	r.saves[label] = result
	local deadline = GetPreciseTicks() + 60000
	local allowed, why = CanSaveGame()
	while not allowed and GetPreciseTicks() < deadline do
		if GetDialog("PopupNotification") then
			CloseDialog("PopupNotification")
			result.closed_popup = true
		end
		Sleep(250)
		allowed, why = CanSaveGame()
	end
	if not allowed then
		result.blockers = {}
		for k, v in pairs(why or {}) do result.blockers[tostring(k)] = tostring(v) end
		return "CanSaveGame refused " .. label
	end
	result.snapshot = snapshot()
	result.sol = UIColony.day
	result.before = config.MemorySavegameSize
	local err, file, peak = save_with_peak(P.label .. " " .. label .. " " .. GetPreciseTicks())
	result.at_write = peak
	result.event = {error = err or false}
	result.error = err or false
	result.file = file
	result.after = config.MemorySavegameSize
	return err
end

CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		-- Published releases (fixture saves) predate the Phobos and build detection.
		r.phobos_detected = S.ModCompat and S.ModCompat.PhobosDetected and S.ModCompat.PhobosDetected() or false
		DoneGame()
		NewGame({ seed_text = P.seed_text })
		InitNewGameMissionParams()
		SetNewGameDefaultSettings("regular", { Hunger = true, RoughTerrain = true })
		Game.idMissionSponsor = P.sponsor
		Game.idCommanderProfile = P.commander
		Game.idMystery = P.mystery
		local pinned, why = S.MapGeneration.SetTwinUndergroundSeedForTest(P.underground_seed, "dual build")
		if not pinned then error(tostring(why)) end
		r.stage = "generating"
		ChangeMap("PreGame")
		g_CurrentMapParams.map = ""
		GetOverlayValues(P.lat, P.lon)
		g_CurrentMapParams.rocket_name, g_CurrentMapParams.rocket_name_base = GenerateRocketName(true)
		local expand = P.expand ~= false
		r.expand = expand
		if expand then
			g_CurrentMapParams.SuperBigMapExpandMap = true
			S.PregameToggle.SetStartArmed(true, "dual build")
			S.Lifecycle.BeginExpandedSession("dual build")
		end
		local started = GetPreciseTicks()
		WaitWarnAboutSkippedMods()
		LoadingScreenOpen("idLoadingScreen", "StartGame")
		TelemetryRestartSession()
		MarkNameAsUsed("Rocket", g_CurrentMapParams.rocket_name_base)
		WaitPlanetCamera("PlanetMars", "close")
		GenerateCurrentRandomMap()
		LoadingScreenClose("idLoadingScreen", "StartGame")
		if not expand then
			WaitChangeMapDone()
			r.elapsed_ms = GetPreciseTicks() - started
			r.vanilla = MainMap and UIColony and not S.SectorGrid.IsModMap(MainMap) or false
			if not r.vanilla then return "the vanilla colony did not start" end
			SetGameSpeed("pause")
			return
		end
		while MainMap and not MainMap.SuperBigMapSurfacePostPipelineRevalidationComplete
			and not MainMap.SuperBigMapSurfaceStretchFailed and GetPreciseTicks() - started < (P.t1_limit_ms or 900000) do
			Sleep(200)
		end
		-- Functional evidence only: harness runs in parallel are not valid timings.
		r.elapsed_ms = GetPreciseTicks() - started
		r.t1 = MainMap and MainMap.SuperBigMapSurfacePostPipelineRevalidationComplete == true or false
		r.surface_error = MainMap and MainMap.SuperBigMapSurfaceStretchFailed or false
		r.expanded = S.SectorGrid.IsModMap(MainMap)
		r.rocks_seated = rawget(_G, "SuperBigMapSurfaceDecorationCorrectionComplete")
			or (MainMap and MainMap.SuperBigMapSurfaceDecorationCorrectionComplete) or false
		local sectors = 0
		for _, row in ipairs(MainMap and MainMap.City and MainMap.City.MapSectors or {}) do sectors = sectors + #row end
		r.sectors = sectors
		r.build = S.GameBuild and S.GameBuild.Status() or false
		-- The colony's own Independent X, Y, Z scaling choice and how many decorations it scaled.
		r.independent = g_SessionOptions.SuperBigMapIndependentDecorations == true
		local axis_edits = 0
		for _ in pairs(MainMap and MainMap.SBMAxisScaleEdits or {}) do axis_edits = axis_edits + 1 end
		r.axis_edits = axis_edits
		-- Heights scale like X and Y unless tall mountains had to be compressed under the height cap;
		-- only then does the surface stretch differ per axis (and independent scaling has work to do).
		r.z_compressed = MainMap and MainMap.SuperBigMapZMeasuredMaxHeight ~= nil or false
		r.z_scale = MainMap and MainMap.SuperBigMapZScaleMul and {MainMap.SuperBigMapZScaleMul, MainMap.SuperBigMapZScaleDiv} or false
		r.axis_stretch = MainMap and type(MainMap.SuperBigMapDecorationAxisStretch) == "table" or false
		if not r.t1 then return "surface did not reach T1" end
		SetGameSpeed("pause")
		if P.phobos then
			r.stage = "saving before Phobos"
			local pre = save("before Phobos")
			if pre then return "Pre-moon save: " .. tostring(pre) end
			r.stage = "creating Phobos"
			Fobos_CrearYa()
			local deadline = GetPreciseTicks() + 240000
			while not (Fobos_Ficha and Fobos_Ficha.map and Fobos_Ficha.available) and GetPreciseTicks() < deadline do
				Sleep(350)
			end
			local moon = Fobos_Ficha and Fobos_Ficha.map
			if not moon or not Fobos_Ficha.available or Maps[moon.slot] ~= moon then return "Missing loaded Phobos map" end
			r.moon = moon.slot
			r.stage = "saving from Mars"
			local mars = save("Mars")
			if mars then return "Mars save: " .. tostring(mars) end
			r.stage = "saving from Phobos"
			ChangeCurrentMapSlot(moon.slot, true)
			WaitChangeMapDone()
			if CurrentMap ~= moon then return "Failed to switch to Phobos" end
			local from_moon = save("Phobos")
			if from_moon then return "Phobos save: " .. tostring(from_moon) end
		elseif P.save then
			r.moon = moon_slot()
			r.stage = "saving"
			local mars = save("Mars")
			if mars then return "Mars save: " .. tostring(mars) end
		end
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
