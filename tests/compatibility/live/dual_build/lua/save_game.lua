-- Save the current colony to a new slot. P: label. Results are in SBM_DUAL_SAVE.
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
local r = {stage = "saving"}
rawset(_G, "SBM_DUAL_SAVE", r)
CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		r.snapshot = snapshot()
		r.sol = UIColony.day
		r.before = config.MemorySavegameSize
		local err, file, peak = save_with_peak(P.label .. " " .. GetPreciseTicks())
		r.at_write = peak
		r.error = err or false
		r.file = file
		r.after = config.MemorySavegameSize
		if err then return "SaveGame: " .. tostring(err) end
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = (r.error and r.error ~= false) and "error" or "done"
end)
