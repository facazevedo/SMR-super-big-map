local expanded, vanilla = {}, {}
local function check(enabled)
	local env = setmetatable({CurrentMap = expanded}, {__index = _G})
	env._G = env
	local dialog = {SetVisible = function(self, visible) self.visible = visible end}
	local function set(self, width, height) self.width, self.height = width, height end
	local function size() return 12, 17 end
	local function show(visible, force) return visible, force end
	env.OverviewMapCurtainsUI = {SetOverviewCurtains = set}
	setmetatable(dialog, {__index = env.OverviewMapCurtainsUI})
	env.GetDialog = function(id) assert(id == "OverviewMapCurtains"); return dialog end
	env.CalcOverviewCurtainsSize, env.ShowOverviewMapCurtains = size, show
	env.SuperBigMap = {Config = {HIDE_OVERVIEW_CURTAINS = enabled},
		SectorGrid = {IsModMap = function(map) return map == expanded end},
		Engine = {Global = function(k) return env[k] end, SafeCall = function(fn, ...) return fn(...) end}}
	assert(loadfile("Code/sbm_overview_curtains.lua", "t", env))()
	local curtains = env.SuperBigMap.OverviewCurtains
	curtains.ApplyModBehavior()
	curtains.ApplyModBehavior()
	assert(curtains.IsPatched() == enabled)
	local w, h = env.CalcOverviewCurtainsSize()
	if enabled then
		assert(w == 0 and h == 0 and dialog.visible == false)
		dialog:SetOverviewCurtains(90, 91)
		assert(dialog.width == 0 and dialog.height == 0)
	else
		assert(w == 12 and h == 17 and dialog.visible == nil)
	end
	env.CurrentMap = vanilla
	w, h = env.CalcOverviewCurtainsSize()
	local visible, force = env.ShowOverviewMapCurtains(true, "force")
	dialog:SetOverviewCurtains(90, 91)
	assert(w == 12 and h == 17 and visible and force == "force" and dialog.width == 90 and dialog.height == 91)
	curtains.RestoreVanillaBehavior()
	assert(not curtains.IsPatched() and env.CalcOverviewCurtainsSize == size
		and env.ShowOverviewMapCurtains == show and env.OverviewMapCurtainsUI.SetOverviewCurtains == set)
end
check(true)
check(false)
print("overview curtain sizing, vanilla map transitions and restoration passed")
