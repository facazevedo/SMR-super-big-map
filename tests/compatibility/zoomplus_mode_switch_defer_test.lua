-- Regression: disabling ZoomPlus must not re-enter InGameInterface:SetMode while a mode switch
-- is already in flight. A Phobos map-slot change routes CameraTransitionEnd -> RestoreVanilla
-- Behavior -> DisableZoomPlus; ZoomPlus.Disable's beyond-vanilla branch calls igi:SetMode
-- ("overview"), which -- run reentrantly during the engine's own SetMode -- closed the
-- half-torn-down SelectionModeDialog twice ("XWindow:Close window is neither closing nor open").
-- The integration layer holds the disable until igi.switching_mode clears.

local expanded = {}
local enabled, limit, multiplier = false, 100, 4
local disable_calls = 0
local zoom = {
	IsEnabled = function() return enabled end,
	SetMultiplier = function(value) multiplier = value end,
	Enable = function() enabled, limit = true, limit * multiplier; return true end,
	Reapply = function() return true end,
	Disable = function() enabled, limit, disable_calls = false, 100, disable_calls + 1 end,
}

-- The engine interface double. SetMode would be the reentrant call we must never make while
-- switching_mode is set; if it ever runs during a switch the test fails loudly.
local igi = {switching_mode = false, Mode = "selection"}
function igi:SetMode(mode)
	assert(not self.switching_mode, "igi:SetMode re-entered while a mode switch was in flight")
	self.Mode = mode
end

-- A captured (not auto-run) deferred thread, so the test can observe that the disable was held.
local captured, wait_calls = nil, 0
local globals = {
	CurrentMap = expanded,
	SuperBigMapZoomPlus = zoom,
	IsModEditorMap = function() return false end,
	GetInGameInterface = function() return igi end,
	CreateRealTimeThread = function(fn) captured = fn end,
	-- Each yielded frame clears the switch after the first wait, modelling the synchronous
	-- SetMode returning. wait_calls proves the thread actually yielded before disabling.
	WaitNextFrame = function() wait_calls = wait_calls + 1; igi.switching_mode = false end,
}

SuperBigMap = {
	Engine = {Global = function(k) return globals[k] end, SafeCall = function(fn, ...) return fn(...) end},
	Config = {ENABLE_NORMAL_ZOOM_PLUS = true, NORMAL_ZOOM_MULTIPLIER = 4},
	SectorGrid = {IsModMap = function(map) return map == expanded end},
}
dofile("Code/sbm_zoomplus_integration.lua")
local api = SuperBigMap.ZoomPlusIntegration

-- 1. No switch in flight: disable happens immediately, exactly as before.
assert(api.ApplyNormalZoom() and enabled and limit == 400)
api.RestoreVanillaBehavior()
assert(not enabled and disable_calls == 1, "with no mode switch, disable is synchronous")

-- 2. Mode switch in flight: the disable is DEFERRED, not run synchronously.
assert(api.ApplyNormalZoom() and enabled)
igi.switching_mode, captured, wait_calls = true, nil, 0
api.RestoreVanillaBehavior()
assert(enabled, "disable must be held while the engine is switching modes")
assert(disable_calls == 1, "no synchronous disable during a mode switch")
assert(type(captured) == "function", "a deferred-disable thread must be scheduled")

-- Draining the deferred thread yields until the switch clears, then disables once.
captured()
assert(wait_calls >= 1, "the deferral must yield at least one frame before disabling")
assert(not enabled and disable_calls == 2, "the held disable runs once the switch completes")

-- 3. A re-enable before the deferred thread drains cancels the stale disable (no clobber).
assert(api.ApplyNormalZoom() and enabled)
igi.switching_mode, captured = true, nil
api.RestoreVanillaBehavior()                 -- schedules a deferred disable
assert(type(captured) == "function")
igi.switching_mode = false
assert(api.ApplyNormalZoom() and enabled)    -- re-apply zoom: must cancel the pending disable
local before = disable_calls
captured()                                   -- stale thread drains...
assert(enabled and disable_calls == before, "a re-enable cancels the pending deferred disable")

-- 4. Host without a thread facility: fall back to an immediate disable (no leaked hooks).
globals.CreateRealTimeThread, globals.WaitNextFrame = nil, nil
assert(api.ApplyNormalZoom() and enabled)
igi.switching_mode = true
api.RestoreVanillaBehavior()
assert(not enabled, "without CreateRealTimeThread the disable falls back to synchronous")

print("zoom disable defers across an in-flight interface mode switch without re-entering SetMode")
