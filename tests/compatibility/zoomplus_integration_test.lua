local expanded, vanilla = {}, {}
local editor, enabled = false, false
local limit, multiplier, saved_multiplier = 100, 1, 3
local zoom = {
	IsEnabled = function() return enabled end,
	SetMultiplier = function(value) multiplier = value end,
	Enable = function()
		assert(not enabled and limit == 100, "enable from the original camera limit")
		enabled, limit = true, limit * multiplier
		return true
	end,
	Reapply = function() assert(enabled); return true end,
	Disable = function() enabled, limit = false, 100 end,
}
local globals = {CurrentMap=expanded, SuperBigMapZoomPlus=zoom, IsModEditorMap=function() return editor end}
SuperBigMap = {Engine={Global=function(k) return globals[k] end, SafeCall=function(fn, ...) return fn(...) end},
	Config={ENABLE_NORMAL_ZOOM_PLUS=true, NORMAL_ZOOM_MULTIPLIER=4},
	SectorGrid={IsModMap=function(map) return map == expanded end},
	ZoomOption={GetMultiplier=function() return saved_multiplier end}}
dofile("Code/sbm_zoomplus_integration.lua")
local api = SuperBigMap.ZoomPlusIntegration
assert(api.ApplyNormalZoom() and limit == 300)
assert(api.ApplyNormalZoom() and limit == 300)
saved_multiplier = 2
assert(api.ApplyNormalZoom() and limit == 200, "changing the option must not compound zoom")
saved_multiplier = 1
assert(api.ApplyNormalZoom() and not enabled and limit == 100)
saved_multiplier = nil
assert(api.ApplyNormalZoom() and limit == 400, "use configured zoom when the save has no option")
editor = true
assert(not api.ApplyNormalZoom() and not enabled and limit == 100)
editor = false
assert(api.ApplyNormalZoom() and limit == 400)
globals.CurrentMap = vanilla
assert(not api.ApplyNormalZoom() and not enabled and limit == 100)
globals.CurrentMap = expanded
assert(api.ApplyNormalZoom() and enabled)
api.RestoreVanillaBehavior()
assert(not enabled and limit == 100)
print("session zoom reaches the camera integration and restores vanilla limits")
