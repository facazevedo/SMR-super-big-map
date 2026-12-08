local queue, lines, captures = {}, {}, {}
local clock, loading, notification, fade, fail_capture = 110, false, false, false, false
local env = setmetatable({
	LuaRevision = 411442, OnMsg = {},
	print = function(line) lines[#lines + 1] = line end,
	CreateRealTimeThread = function(thread) queue[#queue + 1] = thread end,
	WaitNextFrame = function() end,
	GetPreciseTicks = function() return clock end,
	GetLoadingScreenDialog = function() return loading end,
	GetDialog = function(id)
		if id == "PopupNotification" then return notification end
		if id == "XLoadingScreen" then return fade end
	end,
	Sleep = function(milliseconds) clock = clock + milliseconds end,
	WaitCaptureScreenshot = function(path, options)
		assert(options.interface)
		captures[#captures + 1] = path
		if fail_capture then return "capture failed" end
	end,
}, {__index = _G})
assert(loadfile("tests/compatibility/live/retail_probe/Code/retail_probe.lua", "t", env))()
assert(lines[1] == "SBM_RETAIL_V1 ready 411442")
env.OnMsg.CurrentMapChangeDone()
assert(#queue == 0)
env.CurrentMap = {name = "Test Map", mapdata = {Width = 8192, Height = 4096,
	GetEnvironment = function() return "Surface" end}, City = {MapSectors = {{1, 2}, {3}}}}
env.OnMsg.CurrentMapChangeDone()
env.OnMsg.PostLoadGame()
queue[1]()
queue[2]()
assert(#captures == 1 and captures[1] == "AppData/SBMRetail-411442-Test_Map-2110-2.png")
assert(lines[2] == "SBM_RETAIL_V1 snapshot 411442 save_loaded Test_Map Surface 8192 4096 3 SBMRetail-411442-Test_Map-2110-2.png")
loading = true
env.OnMsg.CurrentMapChangeDone()
queue[3]()
assert(lines[3]:match(" blocked$") and #captures == 1)
loading, notification = false, true
env.OnMsg.CurrentMapChangeDone()
queue[4]()
assert(lines[4]:match(" blocked$") and #captures == 1)
notification, fade = false, true
env.OnMsg.CurrentMapChangeDone()
queue[5]()
assert(lines[5]:match(" blocked$") and #captures == 1)
fade, fail_capture = false, true
env.OnMsg.CurrentMapChangeDone()
queue[6]()
assert(lines[6]:match(" failed$"))
env.WaitCaptureScreenshot = false
env.OnMsg.CurrentMapChangeDone()
queue[7]()
assert(lines[7]:match(" unavailable$"))
