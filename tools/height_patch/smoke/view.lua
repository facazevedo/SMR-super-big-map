-- Pause, close popups, aim the camera at the highest sampled point of the current map. SBM_HP_VIEW.
local r = {stage = "starting"}
rawset(_G, "SBM_HP_VIEW", r)
CreateRealTimeThread(function()
	local ok, err = pcall(function()
		SetGameSpeed("pause")
		for _ = 1, 20 do
			if GetDialog("PopupNotification") then CloseDialog("PopupNotification") end
			Sleep(100)
		end
		local w, h = terrain.GetMapSize(CurrentMap)
		local best, bx, by = -1, 0, 0
		for iy = 2, 31 do
			for ix = 2, 31 do
				local x, y = w * ix // 33, h * iy // 33
				local z = terrain.GetHeight(CurrentMap, point(x, y))
				if z > best then best, bx, by = z, x, y end
			end
		end
		r.peak = {bx, by, best}
		local look = point(bx, by, best)
		local eye = point(bx + 40000, by + 40000, best + 25000)
		cameraRTS.SetCamera(eye, look, 0)
		Sleep(1500)
	end)
	r.error = not ok and tostring(err) or nil
	r.stage = ok and "done" or "error"
end)
