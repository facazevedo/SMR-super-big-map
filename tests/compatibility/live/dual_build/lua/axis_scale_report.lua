-- Independent X, Y, Z scaling of decorations on the current colony, for P.layer ("surface" or
-- "underground"): the account's choice, the colony's own choice, what the stretch did when the map
-- was generated, and every decoration it scaled. Each must still show its scaled entity and render
-- meshes; after a load these are rebuilt by a thread the mod starts on PostLoadGame, so wait for
-- them (up to 60 s). The digest lists each scaled decoration (handle, scaled entity, position) so
-- the same colony can be compared before and after a reload. Results are in SBM_DUAL_AXIS.
local r = {stage = "running", layer = P.layer}
rawset(_G, "SBM_DUAL_AXIS", r)

local function census(map)
	local c = {count = 0, valid = 0, shown = 0, lods = 0, non_uniform = 0, variants = 0}
	local lines, variants = {}, {}
	for obj, recipe in pairs(map.SBMAxisScaleEdits or {}) do
		c.count = c.count + 1
		if IsValid(obj) then
			c.valid = c.valid + 1
			if obj:GetEntity() == recipe.variant and IsValidEntity(recipe.variant) then c.shown = c.shown + 1 end
			local lods = GetRenderingMeshLods(obj)
			if lods and lods:get() then c.lods = c.lods + 1 end
			local s = recipe.scale or {}
			if not (s[1] == s[2] and s[2] == s[3]) then c.non_uniform = c.non_uniform + 1 end
			if not variants[recipe.variant] then
				variants[recipe.variant] = true
				c.variants = c.variants + 1
			end
			local x, y, z = obj:GetVisualPosXYZ()
			lines[#lines + 1] = string.format("%d:%s:%s:%d,%d,%d", obj.handle, tostring(recipe.source),
				tostring(recipe.variant), x, y, z)
			if #lines <= 3 then
				c.sample = c.sample or {}
				c.sample[#c.sample + 1] = {source = recipe.source, scale = s, entity = obj:GetEntity()}
			end
		end
	end
	table.sort(lines)
	c.digest = xxhash(table.concat(lines, "\n"))
	c.digest = tostring(c.digest)
	return c
end

CreateRealTimeThread(function()
	local ok, problem = xpcall(function()
		local S = sbm()
		local A = S.AxisScale
		local map = P.layer == "underground" and UndergroundMap or MainMap
		if not map then return "no " .. tostring(P.layer) .. " map" end
		local account = AccountStorage and AccountStorage.Options
			and AccountStorage.Options[S.ModOptions.SCALING_OPTION]
		r.account = account == nil and "unset" or account
		r.choice = A.PlayerChoice()
		local colony = g_SessionOptions.SuperBigMapIndependentDecorations
		r.colony = colony == nil and "unset" or colony
		r.enabled = A.IndependentDecorationsEnabled()
		r.seating_route = map.SuperBigMapSeatingRoute or false
		r.z_compressed = map.SuperBigMapZMeasuredMaxHeight ~= nil
		local stretch = map.SuperBigMapDecorationAxisStretch
		if type(stretch) == "table" then
			r.stretch = {x = stretch.x, y = stretch.y, z = stretch.z, scaled = stretch.scaled,
				uniform = stretch.uniform, skipped = {}, unsupported = 0}
			for why, n in pairs(stretch.skipped or {}) do r.stretch.skipped[tostring(why)] = n end
			for _ in pairs(stretch.unsupported or {}) do r.stretch.unsupported = r.stretch.unsupported + 1 end
		else
			r.stretch = false
		end
		local started = GetPreciseTicks()
		local c = census(map)
		while (c.shown < c.valid or c.lods < c.valid) and GetPreciseTicks() - started < 60000 do
			Sleep(500)
			c = census(map)
		end
		r.waited_ms = GetPreciseTicks() - started
		r.edits = c
	end, debug.traceback)
	if not ok or problem then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
