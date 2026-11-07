-- Super Big Map -- reversible lifecycle + the single OnMsg site.
--
-- Owns the master Enable/Disable (idempotent) and the per-map Apply. Enable installs
-- every domain's behavior (ApplyModBehavior) and applies it to the current map;
-- Disable restores vanilla (RestoreVanillaBehavior) in reverse order. ALL OnMsg
-- handlers live here, registered once and gated on IsActive(), each delegating to the
-- domain modules in the order the originals ran (e.g. expand terrain before building
-- sectors on MapGenerated). No engine patching lives here -- only orchestration.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end

SuperBigMap.State = SuperBigMap.State or {}

local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall
local MAIN_MENU_GUARD_VERSION = 8
local InstallRestoreInGameInterfaceGuard
local UninstallRestoreInGameInterfaceGuard
local EnsurePregameToggleInstalled

local function LoadingLifecycle(event, map, data)
	local diagnostics = SuperBigMap.Diagnostics
	if not (diagnostics and type(diagnostics.LoadingStep) == "function") then return end
	local map_type = type(map)
	local expansion_related = (map_type == "table" or map_type == "userdata")
		and (map.SuperBigMapExpansionPending == true
		or map.SuperBigMapExpanded == true or map.SuperBigMapDesiredWidthTiles ~= nil
		or map.SuperBigMapVanillaSourceMigration == true)
	if not expansion_related and SuperBigMap.State.vanilla_source_migration_active ~= true then return end
	if type(diagnostics.CompatibilityMap) == "function" then
		diagnostics.CompatibilityMap("lifecycle: " .. tostring(event), map)
	end
	if event == "ChangingMap after expansion allocation plan"
		and type(diagnostics.LoadingStart) == "function" then
		diagnostics.LoadingStart("expanded map allocation", map, data)
		return
	end
	if type(diagnostics.LoadingActive) == "function" and diagnostics.LoadingActive() ~= true then return end
	diagnostics.LoadingStep("lifecycle: " .. tostring(event), data, map)
end

-- Register once per engine message registry, not once per process. A full Lua reload
-- recreates cthreads.lua's private registry, but the mod environment/State survives.
-- Its OnMsg/Msg sandbox proxies also survive, so neither proxy identifies the registry.
-- GetStaticMsgNames is recreated alongside that registry and is its public epoch token.
-- Re-executing just this module keeps the same token and must not stack callbacks.
local function RegisterOnce(message_name, handler)
	local State = SuperBigMap.State
	local registry = Global("GetStaticMsgNames") or Global("OnMsg")
	if State.registered_msg_registry ~= registry then
		State.registered_msgs = {}
		State.registered_msg_registry = registry
	end
	State.registered_msgs = State.registered_msgs or {}
	State.msg_handlers = State.msg_handlers or {}
	-- Always replace the delegated body, even when the engine-facing wrapper was already
	-- registered by an earlier module execution. Hot reloads then adopt orchestration changes
	-- without stacking ChainOnMsg wrappers.
	State.msg_handlers[message_name] = handler
	if State.registered_msgs[message_name] then
		return
	end
	State.registered_msgs[message_name] = true
	Engine.ChainOnMsg(message_name, function(...)
		local live_handler = (SuperBigMap.State.msg_handlers or {})[message_name]
		if type(live_handler) ~= "function" then return end
		return live_handler(...)
	end)
end

-- Map liveness / terrain size are intentionally NOT in sbm_engine (their resolution
-- order is context-specific); kept local for map resolution and application.
local IsLiveMap = Engine.IsLiveMap

local function ResolveLiveMap(map)
	if IsLiveMap(map) then
		return map
	end

	map = Global("CurrentMap")
	if IsLiveMap(map) then
		return map
	end

	map = Global("MainMap")
	if IsLiveMap(map) then
		return map
	end

	return false
end

-- Authoritative "was this map generated/expanded by the mod?" gate (delegates to
-- SuperBigMap.SectorGrid). All per-map mod work is skipped when this is false, so
-- a vanilla map / an old save started without the mod is left completely untouched.
local function IsModMap(map)
	local grid = SuperBigMap.SectorGrid
	if grid and type(grid.IsModMap) == "function" then
		return grid.IsModMap(map) == true
	end
	return false
end

-- TEMP test aid. hr.EnableDarknessReveal is process-global, so it must be derived from the map
-- environment on every transition. Capturing its live value after CurrentMapChangeDone is unsafe:
-- vanilla has already set it to the underground value (90), and restoring that snapshot on the
-- surface covers the entire terrain with the blue underground darkness mask.
local function ApplyUndergroundDarknessState(map)
	local hr = Global("hr")
	if type(hr) ~= "table" then return false end
	local State = SuperBigMap.State
	local environment = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
	local should_reveal = State.expansion_session_active == true and IsModMap(map)
		and environment == "Underground"
		and ((SuperBigMap.Config or {}).UNDERGROUND_REVEAL_ALL_DARKNESS == true
			or State.switch_to_underground_button_force_reveal == true)
	local before = hr.EnableDarknessReveal
	-- Clear legacy snapshot state left by earlier versions. The correct non-test value is owned by
	-- vanilla UpdateRevealDarkness(map), not by whichever process-global value happened to be live.
	State.original_enable_darkness_reveal = nil
	State.original_enable_darkness_reveal_captured = nil
	-- The sky at the expanded zoom-out (sbm_overview_render): follows the camera on an expanded
	-- surface only; every other map gets the lightmodel's own planet scale back.
	local render = SuperBigMap.OverviewRender
	if render and type(render.ApplySkyForMap) == "function" then
		SafeCall(render.ApplySkyForMap, map, environment,
			State.expansion_session_active == true and IsModMap(map))
	end
	local darkness = SuperBigMap.UndergroundDarkness
	local complete = false
	if should_reveal then
		hr.EnableDarknessReveal = 0
	else
		local update_reveal = Global("UpdateRevealDarkness")
		if map and type(update_reveal) == "function" then
			SafeCall(update_reveal, map)
			-- Expanded undergrounds use the complete strength with the reflection marks on
			-- (sbm_underground_darkness); every other map keeps vanilla's value with the marks off.
			if environment == "Underground" and darkness and type(darkness.ApplyForMap) == "function"
				and tonumber(hr.EnableDarknessReveal) == darkness.VANILLA_STRENGTH then
				local strength = SafeCall(darkness.ApplyForMap, map, environment, IsModMap(map))
				if strength == darkness.COMPLETE_STRENGTH then
					hr.EnableDarknessReveal = strength
					complete = true
				end
			end
		else
			-- No gameplay map means no underground darkness reveal.
			hr.EnableDarknessReveal = 0
		end
	end
	if not complete and darkness and type(darkness.SetMarking) == "function" then
		SafeCall(darkness.SetMarking, false)
	end
	LoadingLifecycle("UndergroundDarknessState", map, {
		environment = tostring(environment), before = tostring(before),
		after = tostring(hr.EnableDarknessReveal), forced_reveal = tostring(should_reveal),
	})
	return should_reveal
end

-- Correct shared state for a non-expanded map without uninstalling the transparent
-- wrappers required by a later opt-in expanded game.
local function NormalizeVanillaRuntimeState(map, reason)
	if map and IsModMap(map) then return false end
	local grid = SuperBigMap.SectorGrid
	if grid and type(grid.NormalizeVanillaSectorCount) == "function" then
		SafeCall(grid.NormalizeVanillaSectorCount, reason or "vanilla runtime")
	end
	local render = SuperBigMap.OverviewRender
	if render and type(render.Apply) == "function" then render.Apply(false) end
	local camera = SuperBigMap.OverviewCamera
	if not map and camera and type(camera.RestoreVanillaBehavior) == "function" then
		camera.RestoreVanillaBehavior()
	elseif camera and type(camera.RestoreOverviewFovVanilla) == "function" then
		camera.RestoreOverviewFovVanilla()
	end
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom and type(zoom.RestoreVanillaBehavior) == "function" then
		zoom.RestoreVanillaBehavior()
	end
	local zoom_option = SuperBigMap.ZoomOption
	if zoom_option and type(zoom_option.RestoreVanillaBehavior) == "function" then
		zoom_option.RestoreVanillaBehavior()
	end
	local background_option = SuperBigMap.BackgroundOption
	if background_option and type(background_option.RestoreVanillaBehavior) == "function" then
		background_option.RestoreVanillaBehavior()
	end
	local planet_zoom_option = SuperBigMap.PlanetZoomOption
	if planet_zoom_option and type(planet_zoom_option.RestoreVanillaBehavior) == "function" then
		planet_zoom_option.RestoreVanillaBehavior()
	end
	local elevator_button = SuperBigMap.PlaceElevatorButton
	if elevator_button and type(elevator_button.Hide) == "function" then
		SafeCall(elevator_button.Hide)
	end
	local terraform_button = SuperBigMap.TerraformButton -- TEMPORARY test button
	if terraform_button and type(terraform_button.Hide) == "function" then SafeCall(terraform_button.Hide) end
	ApplyUndergroundDarknessState(map)
	if type(UninstallRestoreInGameInterfaceGuard) == "function" then
		UninstallRestoreInGameInterfaceGuard()
	end
	return true
end

local TerrainSize = Engine.TerrainSize

-- Re-install the static overview patches (FOV widen, camera override, curtain stubs)
-- and re-apply ZoomPlus. Delegates to the extracted domain modules.
local function ApplyOverviewPatches(source)
	local camera = SuperBigMap.OverviewCamera
	local curtains = SuperBigMap.OverviewCurtains
	local zoom = SuperBigMap.ZoomPlusIntegration

	if camera then
		camera.PatchOverviewFov()
		camera.PatchOverviewCamera()
	end
	if curtains then
		curtains.PatchOverviewCurtains()
	end
	if zoom then
		zoom.ApplyNormalZoom(source or "ApplyOverviewPatches")
	end
end

local function ForceVanillaMainMenuState(reason)
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.LoadingFinish) == "function"
		and type(diagnostics.LoadingActive) == "function"
		and diagnostics.LoadingActive() == true then
		diagnostics.LoadingFinish("main-menu transition", Global("CurrentMap"), {
			reason = tostring(reason or "vanilla_reset"),
		}, false)
	end
	local toggle = SuperBigMap.PregameToggle
	if toggle and type(toggle.ResetForVanillaSession) == "function" then
		SafeCall(toggle.ResetForVanillaSession, tostring(reason or "vanilla_reset"))
	end
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom and type(zoom.RestoreVanillaBehavior) == "function" then
		zoom.RestoreVanillaBehavior()
	end
	local camera = SuperBigMap.OverviewCamera
	if camera and type(camera.RestoreVanillaBehavior) == "function" then
		camera.RestoreVanillaBehavior()
	end
	local render = SuperBigMap.OverviewRender
	if render and type(render.RestoreVanillaBehavior) == "function" then
		render.RestoreVanillaBehavior()
	elseif render and type(render.Apply) == "function" then
		render.Apply(false)
	end
	local curtains = SuperBigMap.OverviewCurtains
	if curtains and type(curtains.RestoreVanillaBehavior) == "function" then
		curtains.RestoreVanillaBehavior()
	end
	if type(SuperBigMap.ExpansionLoadingEnd) == "function" then
		SafeCall(SuperBigMap.ExpansionLoadingEnd, true)
	end
	NormalizeVanillaRuntimeState(nil, tostring(reason or "main menu") .. " pre-disable")
	local generation = SuperBigMap.MapGeneration
	if generation and type(generation.RestorePreparedMapDataForVanillaSession) == "function" then
		SafeCall(generation.RestorePreparedMapDataForVanillaSession, reason or "main menu")
	end

	-- Returning to the main menu reverses every gameplay patch. The pregame EXPAND MAP control is
	-- intentionally retained: it is inert outside the colony-site dialog and must already be
	-- installed when the next scenario constructs that dialog.
	SuperBigMap.State.expansion_session_active = false
	SuperBigMap.State.main_menu_vanilla = true
	local lifecycle = SuperBigMap.Lifecycle
	if lifecycle and type(lifecycle.Disable) == "function" then
		SafeCall(lifecycle.Disable, true)
	end
	ApplyUndergroundDarknessState(nil)
	if type(UninstallRestoreInGameInterfaceGuard) == "function" then
		UninstallRestoreInGameInterfaceGuard()
	end

end

-- The Relaunched game returns to pregame through ResetGameSession.  Guarding only
-- OpenPreGameMainMenu is insufficient because that global can be replaced after the
-- mod loads; ResetGameSession is the lower, authoritative session-destruction boundary.
local function InstallResetGameSessionGuard()
	local State = SuperBigMap.State
	if State.reset_game_session_wrapper
		and rawget(_G, "ResetGameSession") == State.reset_game_session_wrapper
		and State.reset_game_session_version == MAIN_MENU_GUARD_VERSION then
		return true
	end
	local original = rawget(_G, "ResetGameSession")
	if original == State.reset_game_session_wrapper then
		original = State.original_reset_game_session
	end
	if type(original) ~= "function" then return false end
	State.original_reset_game_session = original
	local wrapper = function(...)
		local lifecycle = SuperBigMap.Lifecycle
		if lifecycle and type(lifecycle.ReturnToMainMenuVanilla) == "function" then
			lifecycle.ReturnToMainMenuVanilla("ResetGameSession")
		else
			ForceVanillaMainMenuState("ResetGameSession")
		end
		return State.original_reset_game_session(...)
	end
	State.reset_game_session_wrapper = wrapper
	State.reset_game_session_version = MAIN_MENU_GUARD_VERSION
	rawset(_G, "ResetGameSession", wrapper)
	return true
end

local function InstallPreGameMainMenuResetGuard()
	local State = SuperBigMap.State
	if State.open_pregame_main_menu_reset_wrapper
		and rawget(_G, "OpenPreGameMainMenu") == State.open_pregame_main_menu_reset_wrapper
		and State.open_pregame_main_menu_reset_version == MAIN_MENU_GUARD_VERSION then
		return true
	end
	local original = rawget(_G, "OpenPreGameMainMenu")
	if original == State.open_pregame_main_menu_reset_wrapper then
		original = State.original_open_pregame_main_menu
	end
	if type(original) ~= "function" then
		return false
	end
	State.original_open_pregame_main_menu = original
	local wrapper = function(...)
		local lifecycle = SuperBigMap.Lifecycle
		if lifecycle and type(lifecycle.ReturnToMainMenuVanilla) == "function" then
			lifecycle.ReturnToMainMenuVanilla("OpenPreGameMainMenu")
		else
			ForceVanillaMainMenuState("OpenPreGameMainMenu")
		end
		return State.original_open_pregame_main_menu(...)
	end
	State.open_pregame_main_menu_reset_wrapper = wrapper
	State.open_pregame_main_menu_reset_version = MAIN_MENU_GUARD_VERSION
	rawset(_G, "OpenPreGameMainMenu", wrapper)
	return true
end

-- The menu entry wrappers are lifecycle infrastructure only. They must never activate gameplay
-- patches merely because a vanilla new game, preview generation, or save load started. The sole
-- early activation signal is the START-armed EXPAND MAP flag; expanded saves reactivate later,
-- as soon as their persisted per-map marker is available to the map-load messages.
local function ActivateArmedExpansion(reason)
	local toggle = SuperBigMap.PregameToggle
	local armed = toggle and type(toggle.ShouldExpandNewMap) == "function"
		and SafeCall(toggle.ShouldExpandNewMap) == true
	if not armed then return false end
	local lifecycle = SuperBigMap.Lifecycle
	if lifecycle and type(lifecycle.BeginExpandedSession) == "function" then
		return SafeCall(lifecycle.BeginExpandedSession, tostring(reason or "armed expansion")) == true
	end
	return false
end

local function InstallGameEntryGuard(global_name)
	local State = SuperBigMap.State
	local lower = string.lower(global_name)
	local wrapper_key = "main_menu_" .. lower .. "_wrapper"
	local original_key = "original_main_menu_" .. lower
	local version_key = "main_menu_" .. lower .. "_version"
	local current = rawget(_G, global_name)
	if State[wrapper_key] and current == State[wrapper_key]
		and State[version_key] == MAIN_MENU_GUARD_VERSION then
		return true
	end
	if current == State[wrapper_key] then current = State[original_key] end
	if type(current) ~= "function" then return false end
	State[original_key] = current
	local wrapper = function(...)
		if global_name == "GenerateCurrentRandomMap" then
			-- Reset process-shared presets at the last reliable boundary before the
			-- engine allocates a new surface map. This preserves the START-armed toggle
			-- while removing dimensions/annotations republished by an older loaded save.
			local generation = SuperBigMap.MapGeneration
			if generation
				and type(generation.RestorePreparedMapDataForVanillaSession) == "function" then
				SafeCall(generation.RestorePreparedMapDataForVanillaSession,
					"GenerateCurrentRandomMap preflight")
			end
		end
		ActivateArmedExpansion(global_name)
		local load_entry = global_name == "LoadGame" or global_name == "LoadGameFromMem"
		if not load_entry then
			return State[original_key](...)
		end
		State.load_game_entry_depth = (State.load_game_entry_depth or 0) + 1
		if type(InstallRestoreInGameInterfaceGuard) == "function" then
			InstallRestoreInGameInterfaceGuard()
		end
		local results = { pcall(State[original_key], ...) }
		local ok = table.remove(results, 1)
		State.load_game_entry_depth = math.max(0, (State.load_game_entry_depth or 1) - 1)
		if State.load_game_entry_depth == 0 and not (SuperBigMap.Lifecycle
			and SuperBigMap.Lifecycle.IsActive())
			and type(UninstallRestoreInGameInterfaceGuard) == "function" then
			UninstallRestoreInGameInterfaceGuard()
		end
		if not ok then error(results[1]) end
		return (Engine.Unpack or unpack)(results)
	end
	State[wrapper_key] = wrapper
	State[version_key] = MAIN_MENU_GUARD_VERSION
	rawset(_G, global_name, wrapper)
	return true
end

local function InstallMainMenuTransitionGuards()
	InstallPreGameMainMenuResetGuard()
	InstallResetGameSessionGuard()
	InstallGameEntryGuard("NewGame")
	InstallGameEntryGuard("LoadGame")
	InstallGameEntryGuard("LoadGameFromMem")
	InstallGameEntryGuard("GenerateRandomMap")
	InstallGameEntryGuard("GenerateCurrentRandomMap")
end

local Lifecycle = {}

function Lifecycle.IsActive()
	local State = SuperBigMap.State or {}
	return State.active == true and State.expansion_session_active == true
end

-- Per-map application: bring the loaded map's bounds/sectors/overview into the
-- mod's configured state. Safe to call repeatedly (each step is idempotent).
function Lifecycle.Apply(map, rebuild, skip_buildable_rebuild)
	map = ResolveLiveMap(map)
	if not map then
		return false
	end

	-- Keep the global overview patches installed (idempotent) so they are ready
	-- for when a mod map loads -- but they are internally gated to mod maps, so on
	-- a non-mod map they stay vanilla.
	ApplyOverviewPatches("Lifecycle.Apply")

	-- New-game-only / mod-map-only gate: do NO per-map work (bounds, sector refit,
	-- overview reshaping) on vanilla maps or old saves not started with the mod.
	if not IsModMap(map) then
		NormalizeVanillaRuntimeState(map, "Lifecycle.Apply non-mod map")
		return false, "not a mod map"
	end

	-- Strict correspondence is also an old-save migration: remove only explicitly stamped
	-- density additions and restore feature GameLogic objects (notably SafariSight) that temporary
	-- source migration could not create. Both operations are provenance-gated and idempotent.
	local config = SuperBigMap.Config or {}
	if config.EXPANSION_STEP_13_CALCULATE_ENRICHMENT_ADDITIONS ~= true then
		local deposits = SuperBigMap.DepositRules
		if deposits and type(deposits.RemoveExpansionAdditions) == "function" then
			SafeCall(deposits.RemoveExpansionAdditions, map,
				"Lifecycle.Apply strict one-to-one migration")
		end
	end
	local generation = SuperBigMap.MapGeneration
	if generation and type(generation.RestoreTransferredPrefabFeatureGameLogic) == "function" then
		SafeCall(generation.RestoreTransferredPrefabFeatureGameLogic, map)
	end

	local bounds = SuperBigMap.MapBounds
	if bounds then
		bounds.ResetMapDataBounds(map, map.mapdata)
		bounds.ResetMapAreas(map)

		if rebuild and bounds.FullMapPlayableEnabled() then
			bounds.RebuildMapBounds(map, skip_buildable_rebuild)
			bounds.RefreshSectors(map)
		end
	end

	local render = SuperBigMap.OverviewRender
	if render then
		render.Apply(Global("IsOverviewMode") and IsOverviewMode())
	end
	local camera = SuperBigMap.OverviewCamera
	if camera then
		camera.ResetOverviewCamera(map, 0)
	end
	local elevator_button = SuperBigMap.PlaceElevatorButton
	if elevator_button and type(elevator_button.Show) == "function" then
		SafeCall(elevator_button.Show)
	end
	local terraform_button = SuperBigMap.TerraformButton -- TEMPORARY test button
	if terraform_button and type(terraform_button.Show) == "function" then SafeCall(terraform_button.Show) end
	-- Max Zoom Level is removed on every map that is not expanded (NormalizeVanillaRuntimeState,
	-- including the transient maps on the way into a game), so put it back for an expanded one
	-- (idempotent): Options -> Mods -> Super Big Map then lists it, after a new game or a load.
	local zoom_option = SuperBigMap.ZoomOption
	if zoom_option and type(zoom_option.ApplyModBehavior) == "function" then SafeCall(zoom_option.ApplyModBehavior) end
	local background_option = SuperBigMap.BackgroundOption
	if background_option and type(background_option.ApplyModBehavior) == "function" then SafeCall(background_option.ApplyModBehavior) end
	local planet_zoom_option = SuperBigMap.PlanetZoomOption
	if planet_zoom_option and type(planet_zoom_option.ApplyModBehavior) == "function" then SafeCall(planet_zoom_option.ApplyModBehavior) end
	local mods_menu = SuperBigMap.ModsMenu
	if mods_menu and type(mods_menu.Apply) == "function" then SafeCall(mods_menu.Apply, "Lifecycle.Apply") end
	ApplyUndergroundDarknessState(map)
	if map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Underground"
		and map.SuperBigMapUndergroundStretchDone == true
		and (SuperBigMap.Config or {}).UNDERGROUND_REVEAL_ALL_ENRICHMENTS_FOR_TESTING == true then
		local deposits = SuperBigMap.DepositRules
		if deposits and type(deposits.RevealAllUndergroundEnrichmentsForTesting) == "function" then
			SafeCall(deposits.RevealAllUndergroundEnrichmentsForTesting, map)
		end
	end
	return true
end

local function StretchEligibleForDeferredBounds(map)
	local config = SuperBigMap.Config or {}
	local env = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
	local desired = map and map.SuperBigMapDesiredWidthTiles
	local generator = map and map.SuperBigMapGeneratorWidthTiles
	return IsModMap(map)
		and type(desired) == "number" and type(generator) == "number" and desired > generator
		and (env ~= "Underground" or config.STRETCH_UNDERGROUND == true)
end

local function ShouldSkipNewMapBuildableRebuild(map)
	local config = SuperBigMap.Config or {}
	local env = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
	local buildable = map and map.buildable
	return config.OPTIMIZE_POSTLOAD_DEFERRED_BOUNDS == true
		and config.OPTIMIZE_STRETCH_DEFERRED_REBUILDS == true
		and config.SURFACE_STRETCH_AT_START == true
		and config.FULL_MAP_PLAYABLE == true
		and env == "Surface"
		and buildable and buildable.z_grid
		and StretchEligibleForDeferredBounds(map)
end

-- Install order (dependencies first); restore is the exact reverse.
local APPLY_ORDER = {
	"LegacyPathfinder",
	"PregameToggle",
	"LoadingUI",
	"MapGeneration",
	"ElevatorDebug",
	"DepositRules",
	"SectorGrid",
	"SectorExploration",
	"SectorHighlight",
	"OverviewCamera",
	"OverviewCurtains",
	"OverviewRender",
	"AdmireMars",
	"ZoomOption",
	"BackgroundOption",
	"PlanetZoomOption",
	"ModsMenu",
	"ZoomPlusIntegration",
	"MapBounds",
	"RocketRules",
	"HeatSafety",
	"UndergroundDarkness",
	"UndergroundSurvey",
}

local RESTORE_ORDER = {
	"UndergroundSurvey",
	"UndergroundDarkness",
	"HeatSafety",
	"RocketRules",
	"MapBounds",
	"ZoomPlusIntegration",
	"ModsMenu",
	"PlanetZoomOption",
	"BackgroundOption",
	"ZoomOption",
	"AdmireMars",
	"OverviewRender",
	"OverviewCurtains",
	"OverviewCamera",
	"SectorHighlight",
	"SectorExploration",
	"SectorGrid",
	"DepositRules",
	"ElevatorDebug",
	"MapGeneration",
	"LoadingUI",
	"PregameToggle",
	"LegacyPathfinder",
}

local function run_phase(order, method, skip_module)
	for i = 1, #order do
		local module_name = order[i]
		if module_name ~= skip_module then
			local mod = SuperBigMap[module_name]
			if type(mod) == "table" and type(mod[method]) == "function" then
				SafeCall(mod[method])
			end
		end
	end
end

function Lifecycle.Enable(force_from_main_menu, reapply)
	local cfg = SuperBigMap.Config or {}
	if cfg.ENABLE_MOD == false then
		return false
	end
	if SuperBigMap.State.expansion_session_active ~= true then
		return false
	end
	if SuperBigMap.State.main_menu_vanilla == true and force_from_main_menu ~= true then
		return false
	end

	if Lifecycle.IsActive() then
		if reapply == true then
			run_phase(APPLY_ORDER, "ApplyModBehavior")
			if type(InstallRestoreInGameInterfaceGuard) == "function" then
				InstallRestoreInGameInterfaceGuard()
			end
			Lifecycle.Apply(Global("CurrentMap"), true)
		end
		return true
	end

	run_phase(APPLY_ORDER, "ApplyModBehavior")
	SuperBigMap.State.active = true
	if type(InstallRestoreInGameInterfaceGuard) == "function" then
		InstallRestoreInGameInterfaceGuard()
	end
	Lifecycle.Apply(Global("CurrentMap"), true)
	-- The "fresh restart needed" notice is fired from the ModsReloaded handler (so it can
	-- tell a runtime toggle from the cold boot via GameUiIsUp), not here.
	return true
end

function Lifecycle.Disable(keep_pregame_toggle)
	-- Always execute the idempotent reverse phase. A late Lua/class reload can
	-- leave a wrapper or shared preset behind even if State.active was already
	-- cleared, and main-menu teardown is the last safe point to normalize it.
	run_phase(RESTORE_ORDER, "RestoreVanillaBehavior",
		keep_pregame_toggle == true and "PregameToggle" or nil)
	local elevator_button = SuperBigMap.PlaceElevatorButton
	if elevator_button and type(elevator_button.Hide) == "function" then
		SafeCall(elevator_button.Hide)
	end
	local terraform_button = SuperBigMap.TerraformButton -- TEMPORARY test button
	if terraform_button and type(terraform_button.Hide) == "function" then SafeCall(terraform_button.Hide) end
	ApplyUndergroundDarknessState(ResolveLiveMap(Global("CurrentMap")) or nil)
	SuperBigMap.State.active = false
	if (SuperBigMap.State.load_game_entry_depth or 0) == 0
		and type(UninstallRestoreInGameInterfaceGuard) == "function" then
		UninstallRestoreInGameInterfaceGuard()
	end
	return true
end

function Lifecycle.BeginExpandedSession(reason, reapply)
	local State = SuperBigMap.State
	State.expansion_session_active = true
	State.main_menu_vanilla = false
	return Lifecycle.Enable(true, reapply == true)
end

function Lifecycle.BeginVanillaSession(reason, reset_toggle)
	local State = SuperBigMap.State
	State.expansion_session_active = false
	State.main_menu_vanilla = true
	Lifecycle.Disable(true)
	NormalizeVanillaRuntimeState(ResolveLiveMap(Global("CurrentMap")) or nil,
		tostring(reason or "vanilla session"))
	if reset_toggle == true then
		local toggle = SuperBigMap.PregameToggle
		if toggle and type(toggle.ResetForVanillaSession) == "function" then
			SafeCall(toggle.ResetForVanillaSession, tostring(reason or "vanilla session"))
		end
	end
	return true
end

function Lifecycle.Bootstrap()
	EnsurePregameToggleInstalled("Bootstrap")
	local map = ResolveLiveMap(Global("CurrentMap"))
	local game_loaded = Global("Game") ~= nil and Global("Game") ~= false
	local toggle = SuperBigMap.PregameToggle
	local armed = toggle and type(toggle.ShouldExpandNewMap) == "function"
		and SafeCall(toggle.ShouldExpandNewMap) == true
	if (game_loaded and IsModMap(map)) or armed then
		return Lifecycle.BeginExpandedSession(game_loaded and IsModMap(map)
			and "Bootstrap expanded map" or "Bootstrap armed new game", true)
	end
	return Lifecycle.BeginVanillaSession("Bootstrap vanilla default", false)
end

Lifecycle.ReturnToMainMenuVanilla = ForceVanillaMainMenuState
Lifecycle.ActivateArmedExpansion = ActivateArmedExpansion

SuperBigMap.Lifecycle = Lifecycle
InstallMainMenuTransitionGuards()

-- ============================================================================
-- The single OnMsg site. Every handler is gated on IsActive() and delegates to
-- the domain modules in the original dispatch order.
-- ============================================================================
local function active()
	return Lifecycle.IsActive()
end

local function ActivatePersistedExpandedMap(map, reason)
	if active() then return true end
	if not IsModMap(map) then return false end
	return Lifecycle.BeginExpandedSession(tostring(reason or "persisted expanded map")) == true
end

-- True on the MOD EDITOR test map -- the authoritative "leave everything vanilla"
-- signal. IsModEditorMap (engine, GedModEditor.lua) is always available; the world
-- editor's IsEditorActive is kept only as a secondary check.
local function editor_active()
	local fn = Global("IsModEditorMap")
	if type(fn) == "function" then
		local ok, res = pcall(fn)
		if ok and res then
			return true
		end
	end
	local we = Global("IsEditorActive")
	return type(we) == "function" and we() == true
end

-- When on the mod editor map, force Super Big Map fully vanilla: disable ZoomPlus,
-- restore the overview camera/render (no popup -- the mod is silently inert in the editor).
-- Called from the map-load events (GameEnterEditor does not fire for the mod editor).
-- Returns true when the mod editor was detected/handled.
local function HandleModEditorMap()
	if not editor_active() then
		return false
	end
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom and type(zoom.RestoreVanillaBehavior) == "function" then zoom.RestoreVanillaBehavior() end
	local cam = SuperBigMap.OverviewCamera
	if cam and type(cam.RestoreVanillaBehavior) == "function" then cam.RestoreVanillaBehavior() end
	local render = SuperBigMap.OverviewRender
	if render and type(render.Apply) == "function" then render.Apply(false) end

	return true
end

RegisterOnce("PreNewMap", function(map, mapdata)
	if not active() then
		return
	end
	if map and map.SuperBigMapVanillaSourceMigration == true then
		return
	end
	LoadingLifecycle("PreNewMap", map, { mapdata = tostring(mapdata) })
	local bounds = SuperBigMap.MapBounds
	if bounds then
		bounds.ResetMapDataBounds(map, mapdata)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.EnsureSectorPatch(map or mapdata, "PreNewMap")
	end
end)

RegisterOnce("NewMap", function(map, mapdata)
	ActivatePersistedExpandedMap(map, "NewMap expanded save")
	if not active() then
		return
	end
	if map and map.SuperBigMapVanillaSourceMigration == true then
		return
	end
	LoadingLifecycle("NewMap", map, { mapdata = tostring(mapdata) })
	if HandleModEditorMap() then return end
	local skip_buildable_rebuild = ShouldSkipNewMapBuildableRebuild(map) == true
	Lifecycle.Apply(map, true, skip_buildable_rebuild)
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.EnsureSectorPatch(map or mapdata, "NewMap")
	end
end)

RegisterOnce("NewMapLoaded", function(map, mapdata)
	ActivatePersistedExpandedMap(map, "NewMapLoaded expanded save")
	if not active() then
		return
	end
	if map and map.SuperBigMapVanillaSourceMigration == true then
		return
	end
	LoadingLifecycle("NewMapLoaded", map, { mapdata = tostring(mapdata) })
	if HandleModEditorMap() then return end
	Lifecycle.Apply(map, false)
	-- Save-load path: the engine's NewMapLoaded restores MapSectors from save
	-- data; if that was built at a different sector size (e.g. saved at 10x10
	-- vanilla on a Big map), rebuild it here to match our current layout.
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.EnsureSectorsBuilt) == "function" then
		sectors.EnsureSectorsBuilt(map, "NewMapLoaded")
	end
end)

RegisterOnce("PostNewMapLoaded", function(map, mapdata)
	ActivatePersistedExpandedMap(map, "PostNewMapLoaded expanded save")
	if not active() then
		return
	end
	if map and map.SuperBigMapVanillaSourceMigration == true then
		return
	end
	if HandleModEditorMap() then return end
	LoadingLifecycle("PostNewMapLoaded", map, { mapdata = tostring(mapdata) })
	local gen = SuperBigMap.MapGeneration
	local env = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
	if IsModMap(map) and gen and type(gen.PatchDeferredUndergroundAccess) == "function" then
		gen.PatchDeferredUndergroundAccess("PostNewMapLoaded:" .. tostring(env or "?"))
	end
	local config = SuperBigMap.Config or {}
	local stretch_eligible = StretchEligibleForDeferredBounds(map)
	local defer_postload_bounds = config.OPTIMIZE_POSTLOAD_DEFERRED_BOUNDS == true
		and stretch_eligible
	Lifecycle.Apply(map, not defer_postload_bounds)
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.EnsureSectorsBuilt) == "function" then
		sectors.EnsureSectorsBuilt(map, "PostNewMapLoaded")
	end
	if env == "Underground" and not IsModMap(map) then
		NormalizeVanillaRuntimeState(map, "PostNewMapLoaded vanilla underground")
		return
	end
	-- Underground maps take their own stretch path, never the surface pipeline.
	if env == "Underground" then
		local scheduled = false
		if gen and type(gen.RunUndergroundStretchIfEnabled) == "function" then
			scheduled = gen.RunUndergroundStretchIfEnabled(map) == true
		end
		if defer_postload_bounds and not scheduled then
			Lifecycle.Apply(map, true)
		end
		-- Underground OVERVIEW mode (config UNDERGROUND_OVERVIEW_ENABLED): vanilla disallows
		-- overview on underground maps (mapdata.IsAllowedToEnterOverview=false), which is why
		-- there is no hover sector-highlight there -- zooming out stays in plain selection mode.
		-- Flipping the mapdata flag makes the game's own OverviewModeDialog (hover highlight,
		-- sector rollover, scan queue UI) work underground exactly as on the surface: the flag is
		-- read at CityStart and on every CurrentMapChangeDone to pick the dialog mode.
		if IsModMap(map) and (SuperBigMap.Config or {}).UNDERGROUND_OVERVIEW_ENABLED == true then
			if map.mapdata.IsAllowedToEnterOverview ~= true then
				if map.mapdata.SuperBigMapOriginalOverviewAllowedCaptured ~= true then
					map.mapdata.SuperBigMapOriginalOverviewAllowedCaptured = true
					map.mapdata.SuperBigMapOriginalOverviewAllowedWasNil =
						map.mapdata.IsAllowedToEnterOverview == nil
					map.mapdata.SuperBigMapOriginalOverviewAllowed = map.mapdata.IsAllowedToEnterOverview
				end
				map.mapdata.IsAllowedToEnterOverview = true
			end
		end
		return
	end

	-- Expansion-completion work runs only on a real mod-expanded scenario. The
	-- PreGame preview and non-mod maps are skipped entirely.
	if IsModMap(map) then
		-- Sync mapdata.Width/Height to the actual terrain grid size BEFORE the
		-- invalidate so the renderer's bounds extend to the full grid. The grids
		-- on expanded maps are 8192x8192 but mapdata often stays at the .fpk's
		-- native size (e.g. 6144), and the renderer appears to clamp drawing to
		-- mapdata bounds, so the expanded edge is fully rendered.
		if gen and type(gen.SyncMapDataToGrids) == "function" then
			gen.SyncMapDataToGrids(map)
		end
		-- Run the single supported proportional surface stretch.
		local scheduled = false
		if gen and type(gen.RunSurfaceStretchIfEnabled) == "function" then
			scheduled = gen.RunSurfaceStretchIfEnabled(map, "PostNewMapLoaded") == true
		end
		if defer_postload_bounds and not scheduled then
			Lifecycle.Apply(map, true)
		end
	end
end)

-- Engine fires MapSectorsReady at the END of Exploration:InitExploration (after
-- InitSectors + InitMapArea + InitialExplore). Ensure the final sector layout once
-- vanilla has completed that stage.
RegisterOnce("MapSectorsReady", function(exploration)
	if not active() then
		return
	end
	local sectors = SuperBigMap.SectorExploration
	local map = exploration and type(exploration.GetMap) == "function" and exploration:GetMap() or false
	LoadingLifecycle("MapSectorsReady", map)
	if sectors and map and type(sectors.EnsureSectorsBuilt) == "function" then
		sectors.EnsureSectorsBuilt(map, "MapSectorsReady")
	end
	if map and not IsModMap(map) then
		NormalizeVanillaRuntimeState(map, "MapSectorsReady non-mod map")
	end
end)

-- CityInitialized fires from InitCity right after InitExploration. Tapping it
-- confirms whether InitCity ran for the map (when the engine's NewMapLoaded
-- handler conditions did not skip it).
RegisterOnce("CityInitialized", function(city)
	if not active() then
		return
	end
	local map = city and type(city.GetMap) == "function" and city:GetMap() or false
	LoadingLifecycle("CityInitialized", map)
	local sectors = SuperBigMap.SectorExploration
	if sectors and map and type(sectors.EnsureSectorsBuilt) == "function" then
		sectors.EnsureSectorsBuilt(map, "CityInitialized-readiness-fallback")
	end
	local gen = SuperBigMap.MapGeneration
	if gen and map and type(gen.NotifyGenerationMilestone) == "function" then
		gen.NotifyGenerationMilestone(map, "CityInitialized", "CityInitialized-after-sectors")
	end
	local camera = SuperBigMap.OverviewCamera
	if IsModMap(map) and camera and type(camera.ReframeFinalizedDestination) == "function" then
		camera.ReframeFinalizedDestination(map, "CityInitialized")
	end
	if map and not IsModMap(map) then
		NormalizeVanillaRuntimeState(map, "CityInitialized non-mod map")
	end
end)

-- Defensive guard against a vanilla crash exposed by upgrading the mod's
-- version mid-game.
--
-- The crash: vanilla RestoreInGameInterfaceOnLoadGame (InGameInterface.lua:754)
--   1. Reads InGameInterface_OverviewState (set by PersistLoad from save data).
--   2. SetMode("overview", { camera_transition_time = 0 }).
--   3. WaitMsg("CameraTransitionEnd")  -- thread yields here.
--   4. dlg.exit_to = InGameInterface_OverviewState.exit_to   -- crashes.
--
-- During the WaitMsg yield, if the save's mod version doesn't match the loaded
-- mod, the engine triggers a full Lua reload (Mod.lua dofile("autorun.lua")).
-- Re-running vanilla InGameInterface.lua hits its module-load initializer
-- `InGameInterface_OverviewState = false`, wiping the value PersistLoad just
-- restored. WaitMsg then returns and line 771 indexes `false`.
--
-- We can't stop the Lua reload (engine-internal). We CAN wrap the vanilla
-- function so it re-checks the global after the WaitMsg yield. If the global
-- was wiped to `false` mid-call, we skip the now-impossible restore step and
-- complete the rest of RestoreInGameInterfaceOnLoadGame cleanly.
InstallRestoreInGameInterfaceGuard = function()
	local State = SuperBigMap.State or {}
	SuperBigMap.State = State
	if State.original_restore_in_game_interface_on_load_game then
		return -- already wrapped
	end
	local original = rawget(_G, "RestoreInGameInterfaceOnLoadGame")
	if type(original) ~= "function" then
		return
	end
	State.original_restore_in_game_interface_on_load_game = original
	local wrapper = function(...)
		-- Capture the global BEFORE vanilla runs; if a reload mid-call wipes
		-- it, we still have the value to detect the wipe.
		local pre = rawget(_G, "InGameInterface_OverviewState")
		local ok, err = pcall(original, ...)
		if ok then
			return
		end
		-- Only swallow the specific known crash. Re-raise anything else.
		local err_str = tostring(err)
		if not err_str:find("InGameInterface_OverviewState") then
			error(err)
		end
	end
	State.restore_in_game_interface_wrapper = wrapper
	rawset(_G, "RestoreInGameInterfaceOnLoadGame", wrapper)
end

UninstallRestoreInGameInterfaceGuard = function()
	local State = SuperBigMap.State or {}
	if rawget(_G, "RestoreInGameInterfaceOnLoadGame") == State.restore_in_game_interface_wrapper
		and type(State.original_restore_in_game_interface_on_load_game) == "function" then
		rawset(_G, "RestoreInGameInterfaceOnLoadGame",
			State.original_restore_in_game_interface_on_load_game)
	end
	State.restore_in_game_interface_wrapper = nil
	State.original_restore_in_game_interface_on_load_game = nil
end

RegisterOnce("LoadGame", function()
	local current = Global("CurrentMap")
	ActivatePersistedExpandedMap(current, "LoadGame expanded save")
	if not IsModMap(current) then
		Lifecycle.BeginVanillaSession("LoadGame non-expanded save", false)
		return
	end
	if not active() then return end
	InstallRestoreInGameInterfaceGuard()
	Lifecycle.Apply(current, true)
	-- Sync mapdata to the actual (expanded) terrain grids FIRST. On load, mapdata reverts to
	-- the preset's native tile count (e.g. 6144) while the saved terrain is the expanded size
	-- (e.g. 8192). The sector-count math derives from mapdata.Width, so if we rebuild sectors
	-- before this sync it computes the WRONG count (15x15 from 6144 instead of 20x20 from 8192)
	-- and the overview grid only covers part of the map. SyncMapDataToGrids sets mapdata.Width
	-- to match the real terrain, so it MUST run before EnsureSectorsBuilt.
	local gen = SuperBigMap.MapGeneration
	-- Readiness milestones became persisted MapVars after deferred underground expansion shipped.
	-- Older saves necessarily lack those fields even though their saved underground city and sector
	-- grid prove native generation completed. Reconstruct only that validated legacy state before
	-- installing the first-access gate; the migration never stretches or otherwise mutates terrain.
	if gen and type(gen.RecoverLoadedUndergroundReadiness) == "function" then
		gen.RecoverLoadedUndergroundReadiness("LoadGame")
	end
	-- Presets are freshly loaded, not saved with terrain. Normalize BOTH maps:
	-- loading an underground save otherwise leaves the offscreen surface with
	-- vanilla dimensions/border even though its native saved pass grid is full size.
	for _, loaded in ipairs(Global("LoadedMaps") or {}) do
		if IsModMap(loaded) then
			if gen and type(gen.SyncMapDataToGrids) == "function" then gen.SyncMapDataToGrids(loaded) end
			local bounds = SuperBigMap.MapBounds
			if bounds and type(bounds.ResetMapDataBounds) == "function" then bounds.ResetMapDataBounds(loaded) end
		end
	end
	local readiness = SuperBigMap.GenerationReadiness
	if readiness and type(readiness.RecoverLoadedSurfaceDensityFailure) == "function" then
		readiness.RecoverLoadedSurfaceDensityFailure(Global("MainMap"))
	end
	if gen and type(gen.PatchDeferredUndergroundAccess) == "function" then
		gen.PatchDeferredUndergroundAccess("LoadGame")
	end
	if gen and type(gen.SyncMapDataToGrids) == "function" and current then
		gen.SyncMapDataToGrids(current)
	end
	-- Older saves may contain a completed Elevator whose two halves missed vanilla's queued
	-- post-link supply merge. Repair both electricity and water fragments immediately on load;
	-- the same invariant is checked again after every map-change lifecycle below.
	if gen and type(gen.RepairExpandedElevatorSupplyNetworks) == "function" and current then
		gen.RepairExpandedElevatorSupplyNetworks(current,
			"LoadGame backward-compatible Elevator supply repair")
	end
	if gen and type(gen.RepairExpandedElevatorCargoNetworks) == "function" and current then
		gen.RepairExpandedElevatorCargoNetworks(current,
			"LoadGame backward-compatible Elevator cargo repair")
	end
	if gen and type(gen.RepairExpandedElevatorPassageVisuals) == "function" and current then
		gen.RepairExpandedElevatorPassageVisuals(
			"LoadGame backward-compatible completed-passage visual repair")
	end
	if gen and type(gen.ReseatExpandedUndergroundWonders) == "function" and current then
		local reseat_ok, reseat_result = gen.ReseatExpandedUndergroundWonders(current,
			"LoadGame after Lifecycle.Apply and mapdata synchronization")
		if reseat_ok ~= true then
			current.SuperBigMapUndergroundPreparationFailed = true
			current.SuperBigMapUndergroundStretchFailed = tostring(reseat_result)
		end
	end
	local terrain_copy = SuperBigMap.TerrainCopy
	if terrain_copy and type(terrain_copy.InitializeUndergroundRubbleRendering) == "function" then
		terrain_copy.InitializeUndergroundRubbleRendering(current)
	end
	local validation=SuperBigMap.DecorationValidation
	if validation then
		for _,loaded in ipairs(Global("LoadedMaps") or {}) do
			if IsModMap(loaded) then validation.Loaded(loaded) end
		end
		if IsModMap(current) then validation.Schedule(current,"save load") end
	end
	-- Save load preserves the city's MapSectors from save data; if its grid
	-- size doesn't match what our layout expects (e.g. saved at 10x10 vanilla,
	-- now expecting 20x20), rebuild here -- now that mapdata is synced to the real size.
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.EnsureSectorsBuilt) == "function" and current then
		sectors.EnsureSectorsBuilt(current, "LoadGame")
	end
	local deposits = SuperBigMap.DepositRules
	if deposits and type(deposits.RestorePendingSurfaceDiscovery) == "function" then
		for _, loaded in ipairs(Global("LoadedMaps") or {}) do
			deposits.RestorePendingSurfaceDiscovery(loaded)
			-- Older expanded saves predate the explicit commander grant. Repair it
			-- once; the persisted record prevents re-granting a depleted deposit.
			if type(deposits.RevealCommanderStartDeposit) == "function" then
				local granted, reason = deposits.RevealCommanderStartDeposit(loaded, true)
				-- A developed old colony may have exhausted/obstructed every
				-- candidate. That must not prevent loading the player's save.
				if not granted then
					LoadingLifecycle("commander deposit repair unavailable", loaded, { reason = reason })
				end
			end
		end
	end
	-- Re-invalidate so the expanded terrain gets textures painted on. The save preserves the
	-- type/height grid data but the renderer may not stream textures into the expanded area
	-- until explicitly invalidated.
	if gen and type(gen.ReinvalidateExpandedTerrain) == "function" and current then
		gen.ReinvalidateExpandedTerrain(current)
	end
end)

-- ConstructionComplete is emitted before a newly placed building's queued GameInit has finished.
-- Reconcile on the next game-time task so a consumer built beside an Elevator is incorporated into
-- the current-side fragment, then reassert the cross-map electricity/water merge. This also covers
-- instant/quick-build paths, while load and map-change boundaries repair already-saved buildings.
RegisterOnce("ConstructionComplete", function(building)
	if not active() or not building then return end
	local map = type(building.GetMap) == "function" and SafeCall(building.GetMap, building) or nil
	if not IsModMap(map) then return end
	local diagnostics = SuperBigMap.Diagnostics
	if diagnostics and type(diagnostics.Elevator) == "function" then
		diagnostics.Elevator("CONSTRUCTION_COMPLETE", {
			class = tostring(building.class), building = tostring(building),
		}, map)
	end
	local gen = SuperBigMap.MapGeneration
	if gen and type(gen.ScheduleExpandedElevatorSupplyRepair) == "function" then
		gen.ScheduleExpandedElevatorSupplyRepair(map,
			"ConstructionComplete " .. tostring(building.class))
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ScheduleAudit) == "function" then
		elevator_debug.ScheduleAudit(map, "ConstructionComplete " .. tostring(building.class))
	end
end)

-- Vanilla remembers selection/overview independently on each city. Capture only a real expanded
-- gameplay map being left; internal temporary-source switches run under the migration guard and
-- must neither replace nor consume this pending user-facing transition.
RegisterOnce("CurrentMapChange", function(map_slot, map)
	if not active() or editor_active() then return end
	local State = SuperBigMap.State or {}
	if State.vanilla_source_migration_active == true then return end
	-- First-time rover access temporarily switches to the underground and back solely to build it.
	-- That hidden round trip owns an exact camera snapshot/restore and must not be interpreted as a
	-- player-facing Surface <-> Underground transition.
	if State.deferred_elevator_hidden_roundtrip_active ~= nil then
		State.overview_switch_source_map = nil
		State.overview_switch_source_environment = nil
		return
	end
	local environment = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
	if IsModMap(map) and (environment == "Surface" or environment == "Underground") then
		State.overview_switch_source_map = map
		State.overview_switch_source_environment = environment
	else
		State.overview_switch_source_map = nil
		State.overview_switch_source_environment = nil
	end
end)

RegisterOnce("CurrentMapChangeDone", function(map_slot, map)
	-- Reclaim both menu-boundary wrappers after any late game-Lua replacement.
	InstallMainMenuTransitionGuards()
	ActivatePersistedExpandedMap(map, "CurrentMapChangeDone expanded save")
	if not active() then
		return
	end
	if HandleModEditorMap() then return end
	LoadingLifecycle("CurrentMapChangeDone", map, { map_slot = tostring(map_slot) })
	local gen = SuperBigMap.MapGeneration
	if IsModMap(map) and gen and type(gen.PatchDeferredUndergroundAccess) == "function" then
		gen.PatchDeferredUndergroundAccess("CurrentMapChangeDone")
	end
	-- Safety net for engine/generated-UI switch paths that bypassed the pre-switch gate. The
	-- handler schedules the full deferred preparation only when an unprepared expanded underground
	-- has already become current.
	if IsModMap(map) and gen and type(gen.HandleDeferredUndergroundMapChange) == "function" then
		gen.HandleDeferredUndergroundMapChange(map_slot, map)
	end
	local defer_rebuild = gen and type(gen.ShouldDeferStretchRebuilds) == "function"
		and gen.ShouldDeferStretchRebuilds(map) == true
	local skip_final_underground_rebuild = map
		and map.SuperBigMapSkipNextLifecycleBoundsRebuild == true
	if skip_final_underground_rebuild then
		map.SuperBigMapSkipNextLifecycleBoundsRebuild = nil
	end
	Lifecycle.Apply(map, not defer_rebuild and not skip_final_underground_rebuild)
	-- Read-only audit of the outer resource footprints at the generation boundary only. Once the
	-- surface pipeline has published T1, players build on those hexes, so a failed footprint means
	-- nothing and re-auditing on every map switch (including after loads) only logged errors (owner
	-- report 2026-09-26: the "mod problem detected" popup when returning to the surface).
	local terrain_copy = SuperBigMap.TerrainCopy
	if IsModMap(map) and terrain_copy
		and type(terrain_copy.InitializeUndergroundRubbleRendering) == "function" then
		terrain_copy.InitializeUndergroundRubbleRendering(map)
	end
	if IsModMap(map) and map and map.mapdata and Engine.MapDataEnvironment(map.mapdata) == "Surface"
		and map.SuperBigMapSurfacePostPipelineRevalidationComplete ~= true
		and type(map.SuperBigMapOuterResourceTerrainSites) == "table"
		and terrain_copy and type(terrain_copy.AuditOuterResourceTerrain) == "function" then
		local call_ok, audit_ok, audit_stats = pcall(
			terrain_copy.AuditOuterResourceTerrain, map)
		LoadingLifecycle("CurrentMapChangeDone outer resource access audit", map, {
			call_ok = tostring(call_ok), audit_ok = tostring(audit_ok == true),
			resource_failures = audit_stats and audit_stats.resource_failures,
			rocket_failures = audit_stats and audit_stats.rocket_failures,
			passability_repairs = audit_stats and audit_stats.passability_clears,
			error = call_ok and "" or tostring(audit_ok),
		})
	end
	if IsModMap(map) and gen
		and type(gen.ReseatExpandedUndergroundWonders) == "function" then
		local reseat_ok, reseat_result = gen.ReseatExpandedUndergroundWonders(
			map, "CurrentMapChangeDone after Lifecycle.Apply")
		if reseat_ok ~= true then
			map.SuperBigMapUndergroundPreparationFailed = true
			map.SuperBigMapUndergroundStretchFailed = tostring(reseat_result)
		end
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.EnsureSectorsBuilt) == "function" and map then
		sectors.EnsureSectorsBuilt(map, "CurrentMapChangeDone")
	end
	-- This is the authoritative no-delay boundary for deferred underground Elevators. The map is
	-- current and Lifecycle.Apply has completed every final grid rebuild. The handler owns a
	-- monotonic generation token, so stale work from an older map transaction cannot proceed.
	if IsModMap(map) and gen
		and type(gen.HandlePendingUndergroundElevatorRestore) == "function" then
		gen.HandlePendingUndergroundElevatorRestore(
			map_slot, map, "CurrentMapChangeDone after Lifecycle.Apply")
	end
	if IsModMap(map) and gen
		and type(gen.RepairExpandedElevatorSupplyNetworks) == "function" then
		gen.RepairExpandedElevatorSupplyNetworks(map,
			"CurrentMapChangeDone after final Elevator restoration")
	end
	if IsModMap(map) and gen
		and type(gen.RepairExpandedElevatorCargoNetworks) == "function" then
		gen.RepairExpandedElevatorCargoNetworks(map,
			"CurrentMapChangeDone after final Elevator restoration")
	end
	-- Existing underground Elevators are moved by the stretch pass, so their cached absolute
	-- waypoint chains must be rebuilt after the final terrain/buildable lifecycle. Restore any
	-- rover lights deferred while that destination was off-screen at this same renderer-safe point.
	if IsModMap(map) and gen
		and type(gen.RebuildExpandedElevatorWaypointChains) == "function" then
		gen.RebuildExpandedElevatorWaypointChains(map,
			"CurrentMapChangeDone after final Elevator restoration")
	end
	if gen and type(gen.RestoreDeferredVehicleNightLights) == "function" then
		gen.RestoreDeferredVehicleNightLights(map)
	end
	local entrance_highlight = SuperBigMap.SectorHighlight
	if entrance_highlight and type(entrance_highlight.EnsureEntranceVisualsReady) == "function" then
		SafeCall(entrance_highlight.EnsureEntranceVisualsReady, map, nil, "CurrentMapChangeDone")
	end
	-- Clear any legacy underground overview decals on a map switch.
	do
		local highlight = SuperBigMap.SectorHighlight
		if highlight and type(highlight.UpdateUndergroundOverviewVisuals) == "function" then
			SafeCall(highlight.UpdateUndergroundOverviewVisuals, false)
		end
	end
	if not IsModMap(map) then
		NormalizeVanillaRuntimeState(map, "CurrentMapChangeDone non-mod map")
	end
	local State = SuperBigMap.State or {}
	if State.vanilla_source_migration_active ~= true
		and State.deferred_elevator_hidden_roundtrip_active == nil then
		local source_map = State.overview_switch_source_map
		local source_environment = State.overview_switch_source_environment
		State.overview_switch_source_map = nil
		State.overview_switch_source_environment = nil
		local target_environment = map and map.mapdata and Engine.MapDataEnvironment(map.mapdata)
		local surface_underground_switch = source_map and source_map ~= map
			and ((source_environment == "Surface" and target_environment == "Underground")
				or (source_environment == "Underground" and target_environment == "Surface"))
		if surface_underground_switch and IsModMap(map) then
			local camera = SuperBigMap.OverviewCamera
			if camera and type(camera.EnterAfterSurfaceUndergroundSwitch) == "function" then
				SafeCall(camera.EnterAfterSurfaceUndergroundSwitch, map,
					tostring(source_environment) .. "->" .. tostring(target_environment))
			end
		end
	else
		-- Never let an earlier real transition's source survive into a hidden preparation switch.
		State.overview_switch_source_map = nil
		State.overview_switch_source_environment = nil
	end
	-- Internal native-backing generation visits the underground and lets vanilla set this
	-- process-global renderer value to 90. The player-facing map is current again now, so derive
	-- the final value from it exactly as vanilla does: Surface=0 and Underground=90.
	ApplyUndergroundDarknessState(ResolveLiveMap(Global("CurrentMap")) or map)
	-- The game's eye-adaptation reset lands on a pre-scene frame on expanded maps; re-issue it
	-- once the new map renders (sbm_overview_render).
	local render = SuperBigMap.OverviewRender
	if IsModMap(map) and render and type(render.ResyncExposureAfterMapSwitch) == "function" then
		SafeCall(render.ResyncExposureAfterMapSwitch, map)
	end
	local validation=SuperBigMap.DecorationValidation
	if validation and IsModMap(map) then validation.Schedule(map,"map switch") end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if IsModMap(map) and elevator_debug and type(elevator_debug.ScheduleAudit) == "function" then
		elevator_debug.ScheduleAudit(map, "CurrentMapChangeDone final boundary")
	end
end)

-- Already-current recovery never performs an artificial map switch, so it has no
-- CurrentMapChangeDone of its own. The completed stretch emits this explicit lifecycle event after
-- all final grids are installed; it follows the same tokenized handler and contains no timer.
RegisterOnce("SuperBigMapUndergroundSupplyReady", function(map, token_id, reason)
	if not active() or not IsModMap(map) then return end
	LoadingLifecycle("SuperBigMapUndergroundSupplyReady", map, {
		token = tostring(token_id), reason = tostring(reason),
	})
	local gen = SuperBigMap.MapGeneration
	if gen and type(gen.ReseatExpandedUndergroundWonders) == "function" then
		local reseat_ok, reseat_result = gen.ReseatExpandedUndergroundWonders(
			map, tostring(reason or "SuperBigMapUndergroundSupplyReady"))
		if reseat_ok ~= true then
			map.SuperBigMapUndergroundPreparationFailed = true
			map.SuperBigMapUndergroundStretchFailed = tostring(reseat_result)
			return
		end
	end
	if gen and type(gen.HandlePendingUndergroundElevatorRestore) == "function" then
		gen.HandlePendingUndergroundElevatorRestore(map and map.slot, map,
			tostring(reason or "SuperBigMapUndergroundSupplyReady") .. " token=" .. tostring(token_id))
	end
	if gen and type(gen.RepairExpandedElevatorSupplyNetworks) == "function" then
		gen.RepairExpandedElevatorSupplyNetworks(map,
			tostring(reason or "SuperBigMapUndergroundSupplyReady") .. " final supply audit")
	end
	if gen and type(gen.RepairExpandedElevatorCargoNetworks) == "function" then
		gen.RepairExpandedElevatorCargoNetworks(map,
			tostring(reason or "SuperBigMapUndergroundSupplyReady") .. " final cargo audit")
	end
	if gen and type(gen.RebuildExpandedElevatorWaypointChains) == "function" then
		gen.RebuildExpandedElevatorWaypointChains(map,
			tostring(reason or "SuperBigMapUndergroundSupplyReady") .. " final geometry")
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ScheduleAudit) == "function" then
		elevator_debug.ScheduleAudit(map,
			tostring(reason or "SuperBigMapUndergroundSupplyReady") .. " final boundary")
	end
end)

-- Authoritative, class-agnostic rocket-landing hook: the RocketLanded message fires for
-- every rocket regardless of subclass (the LandOnMars method wrap can miss subclasses if
-- the engine flattens methods). Delegates to RocketRules to snap a ground-landed rocket
-- onto the live expanded terrain.
RegisterOnce("RocketLandAttempt", function(rocket)
	if not active() then
		return
	end
	local map = rocket and type(rocket.GetMap) == "function" and SafeCall(rocket.GetMap, rocket)
	if not IsModMap(map) then return end
	local rockets = SuperBigMap.RocketRules
	if rockets and type(rockets.OnRocketLandAttempt) == "function" then
		SafeCall(rockets.OnRocketLandAttempt, rocket)
	end
end)

RegisterOnce("BuildingInit", function(obj)
	if not active() or not obj or obj.class ~= "CaveInRubble" then return end
	-- AddAreaRubble selects 'falling' and places the object AFTER BuildingInit.
	-- Inspect its completed initialization, including while the game is paused.
	CreateRealTimeThread(function()
		Sleep(1)
		if not active() or not IsValid(obj) then return end
		local validation=SuperBigMap.DecorationValidation
		local map=obj:GetMap()
		if validation and IsModMap(map) and map.SuperBigMapUndergroundPrepared==true then
			validation.Run("CaptureGroup",map,{obj})
		end
		local terrain_copy = SuperBigMap.TerrainCopy
		if terrain_copy and type(terrain_copy.InitializeCaveInRendering) == "function" then
			terrain_copy.InitializeCaveInRendering(obj)
		end
		if validation then validation.Schedule(obj:GetMap(),"new cave-in") end
	end)
end)

RegisterOnce("RocketLanded", function(rocket)
	if not active() then
		return
	end
	local map = rocket and type(rocket.GetMap) == "function" and SafeCall(rocket.GetMap, rocket)
	if not IsModMap(map) then return end
	local rockets = SuperBigMap.RocketRules
	if rockets and type(rockets.OnRocketLanded) == "function" then
		SafeCall(rockets.OnRocketLanded, rocket)
	end
end)

-- The START action activates the lifecycle before expanded generation begins, so this hook can
-- remain absent from vanilla previews and still cap the expanded working grid before DoGenerate
-- reaches the engine's GSRP size limit.
local function EnsureGeneratorHookInstalled()
	if (SuperBigMap.Config or {}).ENABLE_MOD == false then
		return
	end
	if not Lifecycle.IsActive() then
		return
	end
	local gen = SuperBigMap.MapGeneration
	if gen and type(gen.PatchRandomMapGenerator) == "function" then
		gen.PatchRandomMapGenerator()
	end
	-- CommonLua finishes reloading after mod modules first execute and can replace global
	-- ChangeCurrentMapSlot with vanilla afterward. Re-verify the first-access underground gate
	-- from these later lifecycle events; the patch is identity-checked and otherwise a no-op.
	if gen and type(gen.PatchDeferredUndergroundAccess) == "function" then
		gen.PatchDeferredUndergroundAccess("EnsureGeneratorHookInstalled")
	end
end

EnsurePregameToggleInstalled = function(reason)
	if (SuperBigMap.Config or {}).ENABLE_MOD == false then
		return
	end
	InstallMainMenuTransitionGuards()
	-- Unlike gameplay patches, the opt-in control belongs to pregame itself. Classes can be
	-- rebuilt after ResetGameSession, so reclaim its Open wrapper even while gameplay remains in
	-- the fully vanilla main-menu state. PatchLandingDialog is identity-checked and otherwise inert.
	local toggle = SuperBigMap.PregameToggle
	if toggle and type(toggle.PatchLandingDialog) == "function" then
		toggle.PatchLandingDialog()
	end
end

RegisterOnce("ClassesPostprocess", function()
	-- The installer is session-gated: it does nothing for vanilla previews and repairs the
	-- expanded generator wrapper after a class rebuild only when EXPAND MAP owns the session.
	EnsureGeneratorHookInstalled()
	EnsurePregameToggleInstalled("ClassesPostprocess")
	if not active() then
		return
	end
	-- An active expanded game keeps its load-interface guard across class rebuilds. Main-menu
	-- loads install the same guard only for the duration of the LoadGame entry wrapper.
	InstallRestoreInGameInterfaceGuard()
	ApplyOverviewPatches("ClassesPostprocess")
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.PatchRandomMapGenerator()
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ApplyModBehavior) == "function" then
		SafeCall(elevator_debug.ApplyModBehavior)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.InstallSectorPatch()
	end
end)

RegisterOnce("DataLoaded", function()
	-- Re-verify expanded-session hooks after engine data reloads; inactive sessions remain vanilla.
	EnsureGeneratorHookInstalled()
	EnsurePregameToggleInstalled("DataLoaded")
	if not active() then
		return
	end
	ApplyOverviewPatches("DataLoaded")
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.PatchRandomMapGenerator()
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ApplyModBehavior) == "function" then
		SafeCall(elevator_debug.ApplyModBehavior)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.InstallSectorPatch()
	end
end)

RegisterOnce("SectorScanned", function(status, sector, _old_status)
	if not active() then
		return
	end
	-- Engine builds have exposed this message as either (status, sector, old_status) or
	-- (status, col, row). Only dereference the second argument when it is a sector object.
	local sector_obj = type(sector) == "table" and sector or nil
	local event_col = sector_obj and sector_obj.col or sector
	local event_row = sector_obj and sector_obj.row or _old_status
	if not sector_obj and type(event_col) == "number" and type(event_row) == "number" then
		local city = Global("UICity") or Global("MainCity")
		local sectors_col = city and type(city.MapSectors) == "table" and city.MapSectors[event_col]
		sector_obj = type(sectors_col) == "table" and sectors_col[event_row] or nil
	end
	local sector_map = sector_obj and type(sector_obj.GetMap) == "function"
		and SafeCall(sector_obj.GetMap, sector_obj) or Global("CurrentMap")
	if not IsModMap(sector_map) then return end
	-- Reveal cloned subsurface deposits/anomalies now that their sector is scanned.
	local deposits = SuperBigMap.DepositRules
	if deposits and type(deposits.OnSectorScanned) == "function" then
		deposits.OnSectorScanned(status, sector_obj)
	end
	-- Revealing an underground entrance completes a vanilla scenario that may create or refresh
	-- its sign. Re-assert the exact post-expansion starting XYZ after the reveal has run.
	local gen = SuperBigMap.MapGeneration
	if gen and type(gen.RestoreEntranceBadgePositions) == "function" then
		local map = sector_map
		if not map and sector_obj and sector_obj.city and type(sector_obj.city.GetMap) == "function" then
			map = SafeCall(sector_obj.city.GetMap, sector_obj.city)
		end
		SafeCall(gen.RestoreEntranceBadgePositions, map or Global("CurrentMap"), "SectorScanned")
	end
	-- RegisterOnce stores one callback per message name, so sector-visual maintenance must share
	-- this handler with the gameplay work above instead of registering a second SectorScanned body.
	if editor_active() then return end
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.RepairSectorVisualGeometry) == "function" then
		local city = Global("UICity") or Global("MainCity")
		local repairs = sectors.RepairSectorVisualGeometry(city)
		local orphan_count, _, orphan_samples = 0, 0, "unavailable"
		if type(sectors.PruneOrphanSectorDecals) == "function" then
			orphan_count, _, orphan_samples = sectors.PruneOrphanSectorDecals(city, sector_map)
		end
		if type(sectors.AuditOverviewGridVisuals) == "function" then
			sectors.AuditOverviewGridVisuals(city, "SectorScanned", {
				scanned_status = tostring(status),
				scanned_col = tostring(event_col),
				scanned_row = tostring(event_row),
				repaired_sector_positions = tostring(repairs.sector_positions),
				repaired_decal_positions = tostring(repairs.decal_positions),
				repaired_decal_scales = tostring(repairs.decal_scales),
				repaired_scan_positions = tostring(repairs.scan_positions),
				pruned_orphan_decals = tostring(orphan_count),
				pruned_orphan_samples = tostring(orphan_samples),
			})
		end
	end
end)

-- These wrappers sit on engine methods/functions that ClassesBuilt and Lua reloads recreate.
-- Reinstall them only after the session has opted in; the START wrapper activates early enough
-- to cover the first expanded ConstructionController/BuildableGrid call.
local function ReinstallTerrainCriticalPatches(reason)
	local cfg = SuperBigMap.Config or {}
	if cfg.ENABLE_MOD == false then
		return false
	end
	if not Lifecycle.IsActive() then
		return false
	end
	-- The session gate above is intentional even though the hooks are internally map-gated.
	local legacy = SuperBigMap.LegacyPathfinder
	if legacy then legacy.ApplyModBehavior() end
	local bounds = SuperBigMap.MapBounds
	local bounds_fn = bounds and (bounds.ReinstallGlobalHooks or bounds.ApplyModBehavior)
	local bounds_ok, bounds_result = false, "module/function unavailable"
	if type(bounds_fn) == "function" then
		bounds_ok, bounds_result = pcall(bounds_fn)
	end
	local rockets = SuperBigMap.RocketRules
	local rockets_fn = rockets and (rockets.ReinstallGlobalHooks or rockets.ApplyModBehavior)
	local rockets_ok, rockets_result = false, "module/function unavailable"
	if type(rockets_fn) == "function" then
		rockets_ok, rockets_result = pcall(rockets_fn)
	end
	return bounds_ok and rockets_ok
end

RegisterOnce("ClassesBuilt", function()
	-- ClassesBuilt rebuilds RandomMapGenerator to vanilla; the installer repairs it only for
	-- an already-committed expanded session.
	EnsureGeneratorHookInstalled()
	EnsurePregameToggleInstalled("ClassesBuilt")
	ReinstallTerrainCriticalPatches("ClassesBuilt")
	if not active() then
		return
	end
	-- ClassesBuilt rebuilds RandomMapGenerator to vanilla; re-install our hook
	-- (the patch self-verifies and re-applies if its wrapper was reset).
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.PatchRandomMapGenerator()
		if type(gen.PatchEntranceBadgePosition) == "function" then
			gen.PatchEntranceBadgePosition()
		end
		if type(gen.PatchCaveInShapePoints) == "function" then
			gen.PatchCaveInShapePoints()
		end
		if type(gen.PatchUndergroundWonderShapePoints) == "function" then
			gen.PatchUndergroundWonderShapePoints()
		end
	end
	local deposits = SuperBigMap.DepositRules
	if deposits and type(deposits.ApplyModBehavior) == "function" then
		SafeCall(deposits.ApplyModBehavior)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.InstallSectorPatch()
		if type(sectors.PatchInitialExplore) == "function" then
			sectors.PatchInitialExplore()
		end
	end
	-- Global-function wraps (FlattenTerrainInBuildShape etc.) get wiped when a Lua reload
	-- re-executes the game files; the rocket patches self-verify, so re-applying is a no-op
	-- when they are still installed.
	local rockets = SuperBigMap.RocketRules
	if rockets and type(rockets.ApplyModBehavior) == "function" then
		SafeCall(rockets.ApplyModBehavior)
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ApplyModBehavior) == "function" then
		SafeCall(elevator_debug.ApplyModBehavior)
	end
	local survey = SuperBigMap.UndergroundSurvey
	if survey and type(survey.ApplyModBehavior) == "function" then
		SafeCall(survey.ApplyModBehavior)
	end
end)

-- The engine sends ModUnloadLua just before it unloads a mod's Lua (the mod was disabled or
-- removed without restarting the game). Leave nothing of the shader override active: switch the
-- reflection marks off, unmount, and restore vanilla's darkness strength for the current map.
RegisterOnce("ModUnloadLua", function(mod_id)
	local own_id = rawget(_G, "CurrentModId") or "SuperBigMap"
	if mod_id ~= own_id then return end
	local darkness = SuperBigMap.UndergroundDarkness
	if darkness and type(darkness.Unmount) == "function" then
		SafeCall(darkness.Unmount, "mod unloaded")
	end
	-- Hand the planet scale back to the lightmodel before the sky thread's code goes away.
	local render = SuperBigMap.OverviewRender
	if render and type(render.StopSky) == "function" then SafeCall(render.StopSky) end
	-- And take the mod's entry out of Options -> Mods.
	local mods_menu = SuperBigMap.ModsMenu
	if mods_menu and type(mods_menu.Restore) == "function" then SafeCall(mods_menu.Restore, "mod unloaded") end
	local update_reveal = Global("UpdateRevealDarkness")
	local map = Global("CurrentMap")
	if map and type(update_reveal) == "function" then SafeCall(update_reveal, map) end
end)

RegisterOnce("ModsReloaded", function()
	if active() and type(SuperBigMap.ShowFreshRestartNotice) == "function" then
		SuperBigMap.ShowFreshRestartNotice()
	end
	-- A reload resets engine classes; session-gated installers repair only an expanded game.
	EnsureGeneratorHookInstalled()
	EnsurePregameToggleInstalled("ModsReloaded")
	ReinstallTerrainCriticalPatches("ModsReloaded")
	if not active() then
		return
	end
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.PatchRandomMapGenerator()
	end
	local elevator_debug = SuperBigMap.ElevatorDebug
	if elevator_debug and type(elevator_debug.ApplyModBehavior) == "function" then
		SafeCall(elevator_debug.ApplyModBehavior)
	end
	local survey = SuperBigMap.UndergroundSurvey
	if survey and type(survey.ApplyModBehavior) == "function" then
		SafeCall(survey.ApplyModBehavior)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.InstallSectorPatch()
		-- A hot-reload (e.g. the mod files changed on disk mid-session) re-executes the
		-- modules but fires NO map event, so the live overview grid can be left collapsed
		-- to a vanilla 10x10. Rebuild OUR grid for the current map and recreate the
		-- per-sector decals so a reload is seamless instead of wiping the expanded grid.
		local map = Global("CurrentMap")
		if map then
			-- Restore const.SectorCount (a module re-exec can leave it at the vanilla 10,
			-- which renders a 10x10 overview even when our 20x20 MapSectors data survived).
			local grid = SuperBigMap.SectorGrid
			if grid and type(grid.ConfigureGlobalSectorCount) == "function" then
				SafeCall(grid.ConfigureGlobalSectorCount, map, "ModsReloaded")
			end
			if type(sectors.EnsureSectorsBuilt) == "function" then
				sectors.EnsureSectorsBuilt(map, "ModsReloaded")
			end
			if type(sectors.RefreshSectorDecals) == "function" then
				sectors.RefreshSectorDecals(map.City)
			end
		end
	end
	-- Re-apply bounds + overview framing for the current map too.
	if Lifecycle.IsActive() then
		Lifecycle.Apply(Global("CurrentMap"), true)
	end
end)

RegisterOnce("ChangingMap", function(map_slot, map_name, map_instance)
	ActivateArmedExpansion("ChangingMap armed expansion")
	-- START arms and activates the session before real generation. Vanilla landing previews stay
	-- unpatched; expanded generation gets the GSRP-safe wrapper before allocation begins.
	EnsureGeneratorHookInstalled()
	EnsurePregameToggleInstalled("ChangingMap")
	ReinstallTerrainCriticalPatches("ChangingMap")
	if not active() then
		return
	end
	if map_instance and map_instance.SuperBigMapVanillaSourceMigration == true then
		return
	end
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.PrepareMapDataForExpansion(map_slot, map_name, map_instance, "ChangingMap")
	end
	LoadingLifecycle("ChangingMap after expansion allocation plan", map_instance, {
		map_slot = tostring(map_slot), map_name = tostring(map_name),
	})
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.EnsureSectorPatch(map_instance, "ChangingMap")
	end
end)

RegisterOnce("NewMapObject", function(map)
	if not active() then
		return
	end
	if map and map.SuperBigMapVanillaSourceMigration == true then
		return
	end
	local gen = SuperBigMap.MapGeneration
	if gen then
		gen.AttachPendingMapState(map)
	end
	LoadingLifecycle("NewMapObject", map)
end)

RegisterOnce("MapGenerated", function(map)
	ActivatePersistedExpandedMap(map, "MapGenerated expanded save")
	if not active() then
		return
	end
	local gen = SuperBigMap.MapGeneration
	local mod_map = IsModMap(map)
	LoadingLifecycle("MapGenerated", map, { mod_map = tostring(mod_map) })
	if mod_map and gen and type(gen.PatchDeferredUndergroundAccess) == "function" then
		gen.PatchDeferredUndergroundAccess("MapGenerated")
	end
	local defer_rebuild = gen and type(gen.ShouldDeferStretchRebuilds) == "function"
		and gen.ShouldDeferStretchRebuilds(map) == true
	if gen then
		gen.FinalizeExpandedMap(map)
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors then
		sectors.EnsureSectorPatch(map, "MapGenerated")
		if type(sectors.EnsureSectorsBuilt) == "function" then
			sectors.EnsureSectorsBuilt(map, "MapGenerated")
		end
	end
	-- Final terrain re-invalidate after source generation and sector rebuild.
	-- PostNewMapLoaded fires BEFORE MapGenerated, so the earlier invalidate ran
	-- when the type grid was still uniform 17 from initial map allocation.
	-- This second pass runs after generated texture data is available.
	if mod_map and gen then
		if type(gen.SyncMapDataToGrids) == "function" then
			gen.SyncMapDataToGrids(map)
		end
		if not defer_rebuild and type(gen.ReinvalidateExpandedTerrain) == "function" then
			gen.ReinvalidateExpandedTerrain(map)
		end
	end
	local entrance_highlight = SuperBigMap.SectorHighlight
	if mod_map and entrance_highlight and type(entrance_highlight.EnsureEntranceVisualsReady) == "function" then
		SafeCall(entrance_highlight.EnsureEntranceVisualsReady, map, nil, "MapGenerated-finalized")
	end
	-- The startup OverviewMode message may have fired while exact-vanilla source
	-- generation owned CurrentMap. Reframe explicitly now that the expanded map and
	-- its complete sector grid are finalized; retries cover the UI opening slightly
	-- after MapGenerated.
	local camera = SuperBigMap.OverviewCamera
	if mod_map and camera and type(camera.ReframeFinalizedDestination) == "function" then
		camera.ReframeFinalizedDestination(map, "MapGenerated-after-sectors")
	end
	if gen and type(gen.NotifyGenerationMilestone) == "function" then
		gen.NotifyGenerationMilestone(map, "MapGenerated", "MapGenerated-handler-complete")
	end
	if mod_map then
		-- FinalizeExpandedMap may temporarily generate the opposite environment as a native backing
		-- map. Restore the global renderer state for the actual player-facing map afterwards.
		ApplyUndergroundDarknessState(ResolveLiveMap(Global("CurrentMap")) or map)
	end
	if not mod_map then
		NormalizeVanillaRuntimeState(map, "MapGenerated non-mod map")
	end
end)

RegisterOnce("NewHour", function(hour)
	if not active() or editor_active() then return end
	local map = Global("CurrentMap")
	if not IsModMap(map) then return end
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.AuditOverviewGridVisuals) == "function" then
		local city = Global("UICity") or Global("MainCity")
		local repairs = type(sectors.RepairSectorVisualGeometry) == "function"
			and sectors.RepairSectorVisualGeometry(city) or {}
		local orphan_count, _, orphan_samples = 0, 0, "unavailable"
		if type(sectors.PruneOrphanSectorDecals) == "function" then
			orphan_count, _, orphan_samples = sectors.PruneOrphanSectorDecals(city, map)
		end
		sectors.AuditOverviewGridVisuals(city, "NewHour", {
			new_hour = tostring(hour),
			repaired_sector_positions = tostring(repairs.sector_positions),
			repaired_decal_positions = tostring(repairs.decal_positions),
			repaired_decal_scales = tostring(repairs.decal_scales),
			repaired_scan_positions = tostring(repairs.scan_positions),
			pruned_orphan_decals = tostring(orphan_count),
			pruned_orphan_samples = tostring(orphan_samples),
		})
	end
end)

RegisterOnce("OverviewMode", function(enabled)
	if SuperBigMap.State and SuperBigMap.State.vanilla_source_migration_active == true then
		return
	end
	if editor_active() then
		return
	end
	if not active() then
		return
	end
	local current_map = Global("CurrentMap")
	if not IsModMap(current_map) then
		NormalizeVanillaRuntimeState(current_map, "OverviewMode non-mod map")
		return
	end
	-- Underground sectors are data-only: keep their hover context but suppress all grid decals.
	local highlight = SuperBigMap.SectorHighlight
	if highlight and type(highlight.UpdateUndergroundOverviewVisuals) == "function" then
		SafeCall(highlight.UpdateUndergroundOverviewVisuals, enabled == true)
	end
	if enabled and highlight and type(highlight.EnsureEntranceVisualsReady) == "function" then
		SafeCall(highlight.EnsureEntranceVisualsReady, Global("CurrentMap"), true, "OverviewMode(true)")
	end
	local camera = SuperBigMap.OverviewCamera
	if enabled then
		-- Re-apply the ZoomPlus far zoom-out limit BEFORE reframing. The overview
		-- camera pulls farther back than the vanilla zoom-out clamp allows, so without
		-- this the camera (correctly computed) gets clamped too close on the first
		-- entry -- which is why a manual zoom, routed through CameraTransitionEnd
		-- (ApplyNormalZoom + reframe), is what "fixes" it.
		local zoom = SuperBigMap.ZoomPlusIntegration
		if zoom then
			zoom.ApplyNormalZoom("OverviewMode(true)")
		end
		if camera then
			camera.RefreshOverviewCamera()
			camera.ScheduleOverviewCameraRefresh()
		end
	else
		if camera then
			camera.CancelScheduledRefresh()
		end
		local render = SuperBigMap.OverviewRender
		if render then
			render.Apply(false)
		end
		local sectors = SuperBigMap.SectorExploration
		if sectors and type(sectors.HideSectorVisuals) == "function" then
			sectors.HideSectorVisuals(Global("UICity"), "OverviewMode(false)")
		end
	end
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.AuditOverviewGridVisuals) == "function" then
		sectors.AuditOverviewGridVisuals(Global("UICity") or Global("MainCity"), "OverviewMode", {
			overview_enabled = tostring(enabled),
		})
	end
end)

-- Apply the custom first overview-exit transition on expanded maps.
RegisterOnce("CameraTransitionStart", function(eye, lookat, time)
	if editor_active() then
		return
	end
	if not active() then
		return
	end
	local current_map = Global("CurrentMap")
	if not IsModMap(current_map) then
		NormalizeVanillaRuntimeState(current_map, "CameraTransitionStart non-mod map")
		return
	end
	-- Take over only the first/startup overview->sector exit descent with a straight
	-- mod-driven path. Later overview exits are left on the vanilla transition path.
	local overview = SuperBigMap.OverviewCamera
	if overview and type(overview.TakeOverExitTransition) == "function" then
		overview.TakeOverExitTransition(eye, lookat, time)
	end
end)

RegisterOnce("CameraTransitionEnd", function()
	if SuperBigMap.State and SuperBigMap.State.vanilla_source_migration_active == true then
		return
	end
	if editor_active() then
		return
	end
	if not active() then
		return
	end
	local current_map = Global("CurrentMap")
	if not IsModMap(current_map) then
		NormalizeVanillaRuntimeState(current_map, "CameraTransitionEnd non-mod map")
		return
	end
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom then
		zoom.ApplyNormalZoom("CameraTransitionEnd")
	end
	local camera = SuperBigMap.OverviewCamera
	if camera then
		camera.RefreshOverviewCamera()
	end
	local is_overview = Global("IsOverviewMode")
	local overview_active = type(is_overview) == "function" and SafeCall(is_overview) == true
	local highlight = SuperBigMap.SectorHighlight
	if highlight and type(highlight.EnsureEntranceVisualsReady) == "function" then
		SafeCall(highlight.EnsureEntranceVisualsReady, Global("CurrentMap"), overview_active,
			"CameraTransitionEnd")
	end
	if overview_active ~= true then
		local sectors = SuperBigMap.SectorExploration
		if sectors and type(sectors.HideSectorVisuals) == "function" then
			sectors.HideSectorVisuals(Global("UICity"), "CameraTransitionEnd:not_overview")
		end
	end
end)

-- The map/mod editor is NOT a new game, so the mod must do nothing there: restore
-- the vanilla camera/overview/zoom (the editor uses stock camera behaviour) and warn
-- once that a new game is required. IsModMap() also returns false while the editor is
-- open, so every per-map gate stays vanilla.
RegisterOnce("GameEnterEditor", function()
	if not active() then
		return
	end
	local cam = SuperBigMap.OverviewCamera
	if cam and type(cam.RestoreVanillaBehavior) == "function" then cam.RestoreVanillaBehavior() end
	local render = SuperBigMap.OverviewRender
	if render and type(render.Apply) == "function" then render.Apply(false) end
	local curtains = SuperBigMap.OverviewCurtains
	if curtains and type(curtains.RestoreVanillaBehavior) == "function" then curtains.RestoreVanillaBehavior() end
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom and type(zoom.RestoreVanillaBehavior) == "function" then zoom.RestoreVanillaBehavior() end

end)

-- Leaving the editor: reinstall the mod's patches and re-apply to the current map
-- (Apply is a no-op on non-mod maps) so normal play resumes as before.
RegisterOnce("GameExitEditor", function()
	if not active() then
		return
	end
	ApplyOverviewPatches("GameExitEditor")
	local zoom = SuperBigMap.ZoomPlusIntegration
	if zoom and type(zoom.ApplyModBehavior) == "function" then zoom.ApplyModBehavior() end
	local map = Global("CurrentMap")
	Lifecycle.Apply(map, true)
	local sectors = SuperBigMap.SectorExploration
	if sectors and type(sectors.EnsureSectorsBuilt) == "function" and map then
		sectors.EnsureSectorsBuilt(map, "GameExitEditor")
	end
end)
