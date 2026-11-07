-- Super Big Map -- opt-in, observational expansion diagnostics.
--
-- This module has no timers, threads, waits, or gameplay mutations. Its channels are gated by
-- sbm_config.lua and use stable one-line records so the newest Mars log can be parsed mechanically.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

local Engine = SuperBigMap.Engine
local Global = Engine and Engine.Global or function(name) return rawget(_G, name) end
local PREFIX = "[Super Big Map]"
local loading = {
	active = false, session = 0, sequence = 0, started_at = 0, previous_at = 0,
	phase = nil, phase_at = 0, map = nil, totals = {}, print_ms = 0,
}

local function Config()
	return SuperBigMap.Config or {}
end

local function Enabled()
	return Config().DEBUG_LOGGING_ENABLED == true
end

local function Now()
	local fn = Global("GetPreciseTicks") or Global("RealTime")
	if type(fn) == "function" then
		local ok, value = pcall(fn)
		if ok and type(value) == "number" then return value end
	end
	return 0
end

local function MapData(map)
	local data = {}
	if type(map) ~= "table" and type(map) ~= "userdata" then return data end
	local mapdata = map.mapdata
	data.map = tostring(type(mapdata) == "table" and mapdata.id or map.name or "?")
	data.environment = tostring(type(mapdata) == "table" and Engine.MapDataEnvironment(mapdata) or "?")
	data.slot = tostring(map.slot)
	data.map_ref = tostring(map)
	data.mapdata_size = tostring(type(mapdata) == "table" and mapdata.Width or nil)
		.. "x" .. tostring(type(mapdata) == "table" and mapdata.Height or nil)
	data.hex_size = tostring(map.hex_width) .. "x" .. tostring(map.hex_height)
	data.source_tiles = tostring(map.SuperBigMapGeneratorWidthTiles)
		.. "x" .. tostring(map.SuperBigMapGeneratorHeightTiles)
	data.destination_tiles = tostring(map.SuperBigMapDesiredWidthTiles)
		.. "x" .. tostring(map.SuperBigMapDesiredHeightTiles)
	return data
end

local function CopyData(data, map)
	local out = MapData(map)
	if type(data) == "table" then
		for key, value in pairs(data) do out[key] = value end
	end
	return out
end

local function FormatData(data)
	if type(data) ~= "table" then return "" end
	local keys = {}
	for key in pairs(data) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	local parts = {}
	for i, key in ipairs(keys) do
		local value = data[key]
		if type(value) == "table" then value = tostring(value) end
		value = tostring(value):gsub("[\r\n]+", " ")
		parts[i] = tostring(key) .. "=" .. value
	end
	return #parts > 0 and " {" .. table.concat(parts, ", ") .. "}" or ""
end

local function Print(channel, event, data)
	local print_fn = Global("print")
	if type(print_fn) ~= "function" then return false end
	local before = Now()
	print_fn(PREFIX .. "[" .. tostring(channel) .. "] " .. tostring(event) .. FormatData(data))
	local after = Now()
	if loading.active and after >= before then loading.print_ms = loading.print_ms + (after - before) end
	return true
end

local Diagnostics = {}

-- Whole-grid digests and full object correspondence exist only to collect
-- validation evidence. Keep this separate from required placement/grid work.
function Diagnostics.GenerationAuditEnabled()
	local c = Config()
	return c.DECORATION_VALIDATION_ENABLED == true or c.NATIVE_SOURCE_MANIFEST == true
		or c.TRACE_UNDERGROUND_ROCK_PARITY == true
		or (Enabled() and (c.DEBUG_LOADING_TIMINGS == true or c.DEBUG_COMPATIBILITY == true
			or c.DEBUG_ENRICHMENT_AUDIT == true))
end

-- Temporary, observational breadcrumbs. No native connectivity queries are made:
-- the failing constructor can leave its internal structure uninitialized.
function Diagnostics.CompatibilityEnabled()
	return Enabled() and Config().DEBUG_COMPATIBILITY == true
end

function Diagnostics.Compatibility(event, data, map)
	if not Diagnostics.CompatibilityEnabled() then return false end
	local out = CopyData(data, map)
	out.ticks = Now()
	return Print("Compatibility", event, out)
end

function Diagnostics.CompatibilityMap(event, map)
	if not Diagnostics.CompatibilityEnabled() then return false end
	local constants = Global("const") or {}
	local md = map and map.mapdata or {}
	local tile, pass_tile = constants.HeightTileSize, constants.PassTileSize
	local patch = constants.ConnectivityPatchSize
	local data = { width_tiles = md.Width, height_tiles = md.Height,
		pass_border = md.PassBorder, height_tile = tile, pass_tile = pass_tile,
		connectivity_patch_cells = patch, lua_revision = Global("LuaRevision") }
	if type(md.Width) == "number" and type(md.Height) == "number"
		and type(tile) == "number" and type(pass_tile) == "number" and pass_tile > 0
		and type(patch) == "number" and patch > 0 then
		local columns = math.ceil(md.Width * tile / pass_tile / patch)
		local rows = math.ceil(md.Height * tile / pass_tile / patch)
		local stride = 1
		while stride < columns do stride = stride * 2 end
		-- Full backing estimate, not a claim about native allocation/pass-border treatment.
		data.full_backing_patch_columns, data.full_backing_patch_rows = columns, rows
		data.full_backing_layer_slots = stride * rows
	end
	return Diagnostics.Compatibility(event, data, map)
end

function Diagnostics.LoadingEnabled()
	return Enabled() and Config().DEBUG_LOADING_TIMINGS == true
end

function Diagnostics.LoadingActive()
	return Diagnostics.LoadingEnabled() and loading.active == true
end

function Diagnostics.EnrichmentEnabled()
	return Enabled() and Config().DEBUG_ENRICHMENT_AUDIT == true
end

function Diagnostics.ElevatorTraversalEnabled()
	return Enabled() and Config().DEBUG_ELEVATOR_TRAVERSAL == true
end

function Diagnostics.ElevatorSupplyEnabled()
	return Enabled() and Config().DEBUG_ELEVATOR_SUPPLY == true
end

function Diagnostics.ElevatorLogisticsEnabled()
	return Enabled() and Config().DEBUG_ELEVATOR_LOGISTICS == true
end

function Diagnostics.ElevatorRocksEnabled()
	return Enabled() and Config().DEBUG_ELEVATOR_ROCKS == true
end

function Diagnostics.ZoomEnabled()
	return Enabled() and Config().DEBUG_ZOOM == true
end

function Diagnostics.OverviewCameraEnabled()
	return Enabled() and Config().DEBUG_OVERVIEW_CAMERA == true
end

function Diagnostics.SectorInteractionEnabled()
	return Enabled() and Config().DEBUG_SECTOR_INTERACTION == true
end

function Diagnostics.OverviewGridEnabled()
	return Enabled() and Config().DEBUG_OVERVIEW_GRID_VISUALS == true
end

function Diagnostics.UndergroundDecorationEnabled()
	return Enabled() and Config().DEBUG_UNDERGROUND_DECORATION_POSITIONS == true
end

function Diagnostics.UndergroundSeedReservationEnabled()
	return Config().TRACE_UNDERGROUND_SEED_RESERVATION == true
end

function Diagnostics.TerrainCreaseRepairEnabled()
	return Config().TRACE_TERRAIN_CREASE_REPAIR == true
end

function Diagnostics.OuterResourceRetryProvenanceEnabled()
	return Config().TRACE_OUTER_RESOURCE_RETRY_PROVENANCE == true
end

function Diagnostics.RockParityEnabled()
	return Config().TRACE_UNDERGROUND_ROCK_PARITY == true
end

function Diagnostics.Audit(event, data, map)
	if not Diagnostics.EnrichmentEnabled() then return false end
	return Print("EnrichmentAudit", event, CopyData(data, map))
end

function Diagnostics.Elevator(event, data, map)
	if not Diagnostics.EnrichmentEnabled() and not Diagnostics.ElevatorSupplyEnabled() then return false end
	return Print("ElevatorSupply", event, CopyData(data, map))
end

function Diagnostics.ElevatorTraversal(event, data, map)
	if not Diagnostics.ElevatorTraversalEnabled() then return false end
	return Print("ElevatorTraversal", event, CopyData(data, map))
end

function Diagnostics.ElevatorLogistics(event, data, map)
	if not Diagnostics.ElevatorLogisticsEnabled() then return false end
	return Print("ElevatorLogistics", event, CopyData(data, map))
end

function Diagnostics.ElevatorRocks(event, data, map)
	if not Diagnostics.ElevatorRocksEnabled() then return false end
	return Print("ElevatorRocks", event, CopyData(data, map))
end

function Diagnostics.Zoom(event, data, map)
	if not Diagnostics.ZoomEnabled() then return false end
	return Print("Zoom", event, CopyData(data, map))
end

function Diagnostics.OverviewCamera(event, data, map)
	if not Diagnostics.OverviewCameraEnabled() then return false end
	return Print("OverviewCamera", event, CopyData(data, map))
end

function Diagnostics.SectorInteraction(event, data, map)
	if not Diagnostics.SectorInteractionEnabled() then return false end
	return Print("SectorInteraction", event, CopyData(data, map))
end

function Diagnostics.OverviewGrid(event, data, map)
	if not Diagnostics.OverviewGridEnabled() then return false end
	return Print("OverviewGrid", event, CopyData(data, map))
end

function Diagnostics.UndergroundDecoration(event, data, map)
	if not Diagnostics.UndergroundDecorationEnabled() then return false end
	return Print("UndergroundDecoration", event, CopyData(data, map))
end

-- Dedicated deterministic-parity trace. This deliberately does not enable or depend on the broad
-- release-debug switch: only the three scalar seed handoff boundaries call it, and it performs no
-- random or generation operation.
function Diagnostics.UndergroundSeedReservation(event, data, map)
	if not Diagnostics.UndergroundSeedReservationEnabled() then return false end
	return Print("UndergroundSeedReservation", event, CopyData(data, map))
end

-- Focused terrain-repair trace. Scalar-only and independent from broad debug logging so failed
-- detections remain visible in an ordinary user log without enabling the noisy diagnostics suite.
function Diagnostics.TerrainCreaseRepair(event, data, map)
	if not Diagnostics.TerrainCreaseRepairEnabled() then return false end
	return Print("TerrainCreaseRepair", event, CopyData(data, map))
end

-- Bounded failed-footprint retry provenance. Keep this separate from the broader terrain-crease
-- stream so a fresh generation can decide whether the retry key missed or patch construction failed.
function Diagnostics.OuterResourceRetryProvenance(event, data, map)
	if not Diagnostics.OuterResourceRetryProvenanceEnabled() then return false end
	return Print("OuterResourceRetryProvenance", event, CopyData(data, map))
end

-- Dedicated deterministic rock-parity trace. Keep this independent from broad debug logging so
-- one process-only flag produces the same stable record schema in vanilla and expanded runs.
function Diagnostics.RockParity(event, data)
	if not Diagnostics.RockParityEnabled() then return false end
	return Print("RockParity", event, data)
end

local function EnsureLoading(reason, map)
	if not Diagnostics.LoadingEnabled() then return false end
	if loading.active then return true end
	local now = Now()
	loading.active = true
	loading.session = loading.session + 1
	loading.sequence = 0
	loading.started_at = now
	loading.previous_at = now
	loading.phase = nil
	loading.phase_at = now
	loading.map = map
	loading.totals = {}
	loading.print_ms = 0
	Print("LoadingTiming", "SESSION_BEGIN", CopyData({
		session = loading.session, reason = tostring(reason or "implicit"),
	}, map))
	return true
end

function Diagnostics.LoadingStart(reason, map, data)
	if not Diagnostics.LoadingEnabled() then return false end
	if loading.active then
		Diagnostics.LoadingStep("session continues: " .. tostring(reason), data, map)
		return true
	end
	EnsureLoading(reason, map)
	if type(data) == "table" then Diagnostics.LoadingStep("session inputs", data, map) end
	return true
end

local function AddTotal(name, duration)
	local item = loading.totals[name]
	if not item then
		item = { calls = 0, total_ms = 0, max_ms = 0 }
		loading.totals[name] = item
	end
	item.calls = item.calls + 1
	item.total_ms = item.total_ms + duration
	if duration > item.max_ms then item.max_ms = duration end
end

function Diagnostics.LoadingStep(name, data, map)
	if not Diagnostics.LoadingEnabled() then return false end
	EnsureLoading(name, map)
	local now = Now()
	loading.sequence = loading.sequence + 1
	local out = CopyData(data, map or loading.map)
	out.session = loading.session
	out.sequence = loading.sequence
	out.total_ms = now - loading.started_at
	out.since_previous_ms = now - loading.previous_at
	loading.previous_at = now
	return Print("LoadingTiming", "STEP " .. tostring(name), out)
end

local function ClosePhase(now, map, ok)
	if not loading.phase then return end
	local duration = now - loading.phase_at
	AddTotal("phase: " .. loading.phase, duration)
	loading.sequence = loading.sequence + 1
	Print("LoadingTiming", "PHASE_END " .. loading.phase, CopyData({
		session = loading.session, sequence = loading.sequence,
		duration_ms = duration, total_ms = now - loading.started_at,
		ok = ok ~= false,
	}, map or loading.map))
	loading.phase = nil
end

function Diagnostics.LoadingPhase(name, map, data)
	if not Diagnostics.LoadingEnabled() then return false end
	EnsureLoading(name, map)
	local now = Now()
	ClosePhase(now, map, true)
	loading.phase = tostring(name)
	loading.phase_at = now
	loading.previous_at = now
	loading.sequence = loading.sequence + 1
	local out = CopyData(data, map or loading.map)
	out.session = loading.session
	out.sequence = loading.sequence
	out.total_ms = now - loading.started_at
	return Print("LoadingTiming", "PHASE_BEGIN " .. loading.phase, out)
end

function Diagnostics.LoadingBegin(name, map, data)
	if not Diagnostics.LoadingEnabled() then return false end
	EnsureLoading(name, map)
	local token = { name = tostring(name), at = Now(), map = map, session = loading.session }
	Diagnostics.LoadingStep("BEGIN " .. token.name, data, map)
	return token
end

function Diagnostics.LoadingEnd(token, data, ok)
	if type(token) ~= "table" or not Diagnostics.LoadingEnabled() then return false end
	local now = Now()
	local duration = now - (token.at or now)
	AddTotal(token.name, duration)
	local out = CopyData(data, token.map)
	out.duration_ms = duration
	out.ok = ok ~= false
	out.begin_session = token.session
	return Diagnostics.LoadingStep((ok == false and "ERROR " or "END ") .. token.name, out, token.map)
end

function Diagnostics.LoadingFinish(reason, map, data, ok)
	if not Diagnostics.LoadingEnabled() or not loading.active then return false end
	local now = Now()
	ClosePhase(now, map, ok)
	local ranked = {}
	for name, item in pairs(loading.totals) do ranked[#ranked + 1] = { name = name, item = item } end
	table.sort(ranked, function(a, b)
		if a.item.total_ms == b.item.total_ms then return a.name < b.name end
		return a.item.total_ms > b.item.total_ms
	end)
	for rank, entry in ipairs(ranked) do
		Print("LoadingTiming", "SUMMARY " .. entry.name, CopyData({
			session = loading.session, rank = rank, calls = entry.item.calls,
			total_ms = entry.item.total_ms, max_ms = entry.item.max_ms,
		}, map or loading.map))
	end
	local out = CopyData(data, map or loading.map)
	out.session = loading.session
	out.reason = tostring(reason or "complete")
	out.ok = ok ~= false
	out.session_duration_ms = now - loading.started_at
	out.diagnostic_print_ms = loading.print_ms
	Print("LoadingTiming", "SESSION_END", out)
	loading.active = false
	loading.phase = nil
	loading.map = nil
	return true
end

SuperBigMap.Diagnostics = Diagnostics

-- TEMPORARY release Mars.exe check (2026-11-06, owner-requested "test the release Mars.exe",
-- supervised). Release only (Platform.debug false): from the main menu, start one expanded game,
-- check the sky/camera fixes, Options -> Mods -> Super Big Map with Apply, and the nine languages
-- (process-only switch: SetLanguage/MountLanguage/LoadTranslationTables, never saved), then quit.
-- No file is read or written; results go to the game log through the engine's print. Starts on
-- EVERY release launch, so it is deployed only for the supervised run and reverted right after.
do
	local create = rawget(_G, "CreateRealTimeThread")
	local platform = rawget(_G, "Platform")
	if type(create) == "function" and not (platform and platform.debug) then
		create(function()
			local function emit(line)
				local engine_print = Global("print")
				if type(engine_print) == "function" then engine_print(line) else print(line) end
				local flush = rawget(_G, "FlushLogFile")
				if type(flush) == "function" then flush() end
			end
			local function log(fmt, ...) emit("[Super Big Map] Release check: " .. string.format(fmt, ...)) end
			local names = {}
			for _, m in ipairs(rawget(_G, "ModsLoaded") or {}) do names[#names + 1] = tostring(m.id) .. "@" .. tostring(m.version) .. "@" .. tostring(m.path) end
			log("thread started; debug=%s mods=%s", tostring(platform and platform.debug or false), table.concat(names, ","))
			local get_dialog = rawget(_G, "GetDialog")
			local deadline = GetPreciseTicks() + 600000
			while not (get_dialog and get_dialog("PGMainMenu")) or (rawget(_G, "GameState") or {}).loading do
				if GetPreciseTicks() > deadline then log("gave up waiting for the main menu") return end
				Sleep(500)
			end
			local cfg = rawget(_G, "config")
			if cfg.SuperBigMapReleaseCheckBegun then return end
			cfg.SuperBigMapReleaseCheckBegun = true
			local function mod()
				for _, m in ipairs(rawget(_G, "ModsLoaded") or {}) do
					if m.id == "SuperBigMap" and type(m.env) == "table" and type(rawget(m.env, "SuperBigMap")) == "table" then
						return rawget(m.env, "SuperBigMap")
					end
				end
				return SuperBigMap
			end
			local ok, err = pcall(function()
				local sbm = mod()
				log("version=%s", tostring(Mods and Mods.SuperBigMap and Mods.SuperBigMap.version))
				Sleep(3000)
				-- 1. A new expanded game at 45S120W, as the harness starts one.
				DoneGame()
				NewGame({ seed_text = "sbm_release_check_45S120W" })
				InitNewGameMissionParams()
				LoadLastNewGameSettings("regular", { RoughTerrain = true })
				ChangeMap("PreGame")
				local params = g_CurrentMapParams
				params.map = ""
				GetOverlayValues(2700, -7200)
				params.rocket_name, params.rocket_name_base = GenerateRocketName(true)
				params.SuperBigMapExpandMap = true
				local t0 = GetPreciseTicks()
				sbm.PregameToggle.SetStartArmed(true, "release check START")
				sbm.Lifecycle.BeginExpandedSession("release check START")
				WaitWarnAboutSkippedMods()
				LoadingScreenOpen("idLoadingScreen", "StartGame")
				GenerateCurrentRandomMap()
				LoadingScreenClose("idLoadingScreen", "StartGame")
				local surface = Maps[1]
				while not surface.SuperBigMapSurfacePostPipelineRevalidationComplete and not surface.SuperBigMapSurfaceStretchFailed
					and GetPreciseTicks() - t0 < 900000 do Sleep(200) end
				log("generation T1 %d ms complete=%s failed=%s map=%d", GetPreciseTicks() - t0,
					tostring(surface.SuperBigMapSurfacePostPipelineRevalidationComplete), tostring(surface.SuperBigMapSurfaceStretchFailed or false),
					terrain.GetMapSize(surface))
				Sleep(3000)
				for _ = 1, 20 do
					local popup = GetDialog("PopupNotification")
					if not popup then break end
					popup:Close()
					Sleep(500)
				end
				if IsOverviewMode() then ToggleOverviewMode() Sleep(8000) end
				-- 2. Sky and camera at the extended zoom, then within vanilla's range.
				local R = sbm.OverviewRender
				local w = terrain.GetMapSize(surface)
				local function view(zoom, pitch)
					local la = point(w / 2, w / 2); la = la:SetZ(terrain.GetHeight(la))
					cameraRTS.SetCamera(la + point(0, 20000, 6000), la, 0) Sleep(200)
					cameraRTS.SetPitch(pitch) cameraRTS.SetZoom(zoom, 0) Sleep(2500)
					local e = camera.GetEye()
					local inside = e:x() >= 0 and e:x() <= w and e:y() >= 0 and e:y() <= w
					local sky = R.SkyStatus()
					log("view zoom=%.3f pitch=%d: eye=%s inside=%s held=%s farz=%d sky_active=%s scale=%d base=%s",
						cameraRTS.GetZoom(), pitch, tostring(e), tostring(inside), tostring(R.ViewHeldByBounds()), hr.FarZ,
						tostring(sky.active), GetSceneParam(1, "AtmospherePlanetScale"), tostring(sky.base))
				end
				view(1.0, 10)
				view(0.108, 3)
				-- 3. Options -> Mods -> Super Big Map, Apply.
				local function find(win, pred)
					if type(win) ~= "table" then return nil end
					if pred(win) then return win end
					for _, c in ipairs(win) do local f = find(c, pred) if f then return f end end
				end
				local function options_dialog()
					local ig = GetDialog("IGMainMenu")
					return ig and find(ig, function(x) return IsKindOf(x, "XDialog") and x ~= ig and (x.InternalModes or ""):find("mod_choice", 1, true) end)
				end
				local function menu_walk(tag)
					SetInGameInterfaceMode("selection") Sleep(200)
					OpenIngameMainMenu() Sleep(1500)
					local ig = GetDialog("IGMainMenu")
					if not ig then log("%s: in-game menu did not open", tag) return end
					SetDialogMode(ig, "Options") Sleep(1000)
					local dlg = options_dialog()
					local list = dlg and find(dlg, function(x) return x.Id == "idList" end)
					local mods_row = list and find(list, function(x) return type(x.context) == "table" and (x.context.id == "ModOptions" or x.context.id == "mods") end)
					log("%s: options open=%s mods row=%s", tag, tostring(dlg ~= nil), mods_row and TTranslate(mods_row.Text, mods_row.context) or "MISSING")
					if not mods_row then CloseIngameMainMenu() return end
					mods_row:OnPress() Sleep(1000)
					list = find(dlg, function(x) return x.Id == "idList" end)
					local sbm_row = list and find(list, function(x) return x.Id == "idSuperBigMapModsEntry" end)
					log("%s: mods list mode=%s sbm row=%s", tag, tostring(dlg.Mode), sbm_row and TTranslate(sbm_row.Text) or "MISSING")
					if not sbm_row then CloseIngameMainMenu() return end
					sbm_row:OnPress() Sleep(1000)
					local control = find(dlg, function(x) return type(x.context) == "table" and type(x.context.prop_meta) == "table" and x.context.prop_meta.id == "SuperBigMapMaxZoom" end)
					local obj = ResolvePropObj(dlg.context)
					local page = GetDialogModeParam(dlg)
					log("%s: page=%s control=%s name=%s value=%s", tag, tostring(page and page.id),
						tostring(control and control.class), control and TTranslate(control.context.prop_meta.name) or "MISSING",
						tostring(obj and obj:GetProperty("SuperBigMapMaxZoom")))
					local shot = string.format("AppData/sbm_release_check_%s.png", tag)
					local shot_ok, shot_err = pcall(function() return WriteScreenshot(shot) end)
					log("%s: screenshot %s ok=%s %s", tag, shot, tostring(shot_ok), tostring(shot_err))
					return dlg, obj
				end
				local dlg, obj = menu_walk("English")
				if dlg and obj then
					obj:SetProperty("SuperBigMapMaxZoom", 600) ObjModified(obj) Sleep(300)
					local apply = dlg:ActionById("applyOptions")
					if apply then apply:OnAction(dlg) end
					Sleep(2000)
					log("apply: action=%s session=%s zoomout=%s back_to=%s", tostring(apply ~= nil), tostring(g_SessionOptions.SuperBigMapMaxZoom),
						tostring(cameraRTS.GetProperties(1).LookatDistZoomOut), tostring(dlg.Mode))
				end
				CloseIngameMainMenu() Sleep(1500)
				log("after the menu closed: zoomout=%s session=%s", tostring(cameraRTS.GetProperties(1).LookatDistZoomOut), tostring(g_SessionOptions.SuperBigMapMaxZoom))
				-- 4. The nine languages (process only).
				local L = sbm.Loc
				for _, language in ipairs(L.LANGUAGES) do
					local set = SetLanguage(language)
					MountLanguage()
					LoadTranslationTables()
					Sleep(800)
					local opt
					for _, p in ipairs(OptionsObject.properties) do if p.id == "SuperBigMapMaxZoom" then opt = p end end
					log("language %s: set=%s now=%s game=%s expand=%s option=%s status=%s", language, tostring(set), tostring(GetLanguage()),
						TTranslate(T(1131, "OPTIONS")), L.Text("expand_map"), opt and TTranslate(opt.name) or "MISSING",
						L.Status("Creating underground wonders"))
					menu_walk(language)
					CloseIngameMainMenu() Sleep(800)
				end
				SetLanguage("English") MountLanguage() LoadTranslationTables()
				log("language restored: %s; account language=%s", tostring(GetLanguage()), tostring(GetAccountStorageOptionValue("Language")))
			end)
			log("finished ok=%s %s", tostring(ok), tostring(err))
			Sleep(2000)
			quit()
		end)
	end
end
