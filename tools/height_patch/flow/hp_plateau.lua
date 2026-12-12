-- Building on ground above 655.35 m (version 1266), with the game's own calls: SetHeightCircle raises
-- a plateau to P.z world units, RebuildBuildableGrid makes its hexes buildable there, and a
-- construction flatten (FlattenTerrainInBuildShape with the largest of P.entities' flatten shapes)
-- levels a bump raised on its middle hex after the grid was built.
-- Also reads BuildableGrid.GetZ and HexMaxHeight (surface deposits' z) on it. Results are in
-- SBM_HP_FLOW[P.label].
local SBM_HP_FLOW = rawget(_G, "SBM_HP_FLOW") or {}
rawset(_G, "SBM_HP_FLOW", SBM_HP_FLOW)
local r = {stage = "running"}
SBM_HP_FLOW[P.label] = r
CreateRealTimeThread(function()
	local ok, problem = pcall(function()
		local S = sbm()
		local HP = S.HeightPatch
		local map = MainMap
		r.bound = HP.Bound(map)
		local tile = const.HeightTileSize
		local q, hr = WorldToHex(P.x * tile, P.y * tile)
		local center = point(HexToWorld(q, hr))
		r.hex = {q = q, r = hr}
		local function ring(radii)
			local out = {center = terrain.GetHeight(map, center)}
			local lo, hi = max_int, -max_int
			for _, d in ipairs(radii) do
				for a = 0, 21600 - 1, 2700 do
					local z = terrain.GetHeight(map, RotateRadius(d, a, center))
					if z < lo then lo = z end
					if z > hi then hi = z end
				end
			end
			out.min, out.max = lo, hi
			return out
		end
		r.ground = ring({0})
		terrain.SetHeightCircle(map, center, P.inner, P.outer, P.z)
		r.circle = ring({0, P.inner // 3, P.inner * 2 // 3, P.inner - 100})
		-- Control: a plateau below 655.35 m nearby, built the same way.
		local cq, cr = WorldToHex(P.cx * tile, P.cy * tile)
		local control = point(HexToWorld(cq, cr))
		terrain.SetHeightCircle(map, control, P.inner, P.outer, P.cz)
		local function ranges(t) return type(t) == "table" and {from = t.from, to = t.to} or tostring(t) end
		r.ranges = {visible = ranges(map.mapdata.visible_height_range), playable = ranges(map.mapdata.playable_height_range)}
		local function src(f)
			if type(f) ~= "function" then return type(f) end
			local ok_, info = pcall(debug.getinfo, f, "S")
			return ok_ and info and (info.short_src .. ":" .. tostring(info.linedefined)) or "?"
		end
		local build = g_Classes.BuildableGrid.Build
		r.build = src(build)
		local mt = getmetatable(_G)
		local real = mt and type(mt.__index) == "table" and mt.__index or _G
		r.real_is_proxy = real ~= _G
		r.init_real_before = src(rawget(real, "InitBuildableGrid"))
		r.process_real = src(rawget(real, "ProcessBuildableGrid"))
		r.open_menu_real = src(rawget(real, "OpenPreGameMainMenu"))
		r.init_global = src(rawget(_G, "InitBuildableGrid"))
		r.build_upvalues = {}
		for i = 1, 60 do
			local ok_, name, value = pcall(debug.getupvalue, build, i)
			if not ok_ or not name then break end
			r.build_upvalues[name] = src(value)
		end
		-- This hook wraps the mod's wrapper, so init_calls shows what the game passes (65535 when the
		-- map has no visible_height_range), before the mod raises it.
		local seen, current = {}, rawget(real, "InitBuildableGrid")
		rawset(real, "InitBuildableGrid", function(m, params, ...)
			seen[#seen + 1] = {same_map = m == map, max = type(params) == "table" and params.map_max_height or "?"}
			return current(m, params, ...)
		end)
		local t0 = GetPreciseTicks()
		local rebuilt_ok, rebuilt_err = pcall(RebuildBuildableGrid, map)
		r.rebuild_ms = GetPreciseTicks() - t0
		rawset(real, "InitBuildableGrid", current)
		r.init_calls = seen
		if not rebuilt_ok then error(rebuilt_err) end
		r.get_z = map.buildable:GetZ(q, hr)
		r.hex_max = HexMaxHeight(map, q, hr)
		local function count(hq, hr0)
			local n, total, zs = 0, 0, {}
			for dq = -6, 6 do
				for dr = -6, 6 do
					local z = map.buildable:GetZ(hq + dq, hr0 + dr)
					total = total + 1
					-- GetZ reads world units on the patched surface (72000 is buildable); 65535 is UnbuildableZ.
					if z and z ~= 65535 then n = n + 1; zs[tostring(z)] = (zs[tostring(z)] or 0) + 1 end
				end
			end
			return {buildable = n, of = total, z = zs}
		end
		r.plateau_hexes = count(q, hr)
		r.control_hexes = count(cq, cr)
		r.control_get_z = map.buildable:GetZ(cq, cr)
		-- The construction flatten: a building's flatten shape from its class (as ConstructionSite does),
		-- over a bump raised on the plateau after the grid was built, so the flatten has work to do.
		local shape_ok, shape
		r.shapes = {}
		for _, name in ipairs(P.entities) do
			local proto = BuildingTemplates[name] or g_Classes[name] -- ConstructionSite.lua's lookup
			local ok_, s_ = pcall(function() return proto:GetFlattenShape() end)
			r.shapes[name] = ok_ and type(s_) == "table" and #s_ or tostring(s_)
			if ok_ and type(s_) == "table" and #s_ > (shape_ok and #shape or 0) then
				shape_ok, shape, r.entity = true, s_, name -- the largest shape
			end
		end
		r.shape = shape_ok and #shape or 0
		terrain.SetHeightCircle(map, center, P.bump_inner, P.bump_outer, P.bump_z)
		r.bump = ring({0, P.bump_inner // 2})
		local obj = PlaceObjectIn("Shapeshifter", map)
		obj:SetPos(center)
		r.bbox = tostring(FlattenTerrainInBuildShape(shape_ok and shape or nil, obj))
		DoneObject(obj)
		r.flatten = ring({0, P.bump_inner // 2, P.bump_inner})
		r.get_z_after = map.buildable:GetZ(q, hr)
	end)
	if not ok then r.error = tostring(problem) end
	r.stage = r.error and "error" or "done"
end)
