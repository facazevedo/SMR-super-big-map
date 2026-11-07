-- Super Big Map -- TEMPORARY test button: complete terraforming.
--
-- Owner request 2026-11-07: "add a temporary button for complete terraforming", to see the overview
-- globe's terraforming look (seas, vegetation, ice, the cloud layer) without playing it out. The
-- button sets the four Green Planet parameters to 100% through the game's own SetTerraformParamPct
-- (Lua/Terraforming.lua), so every terraforming effect of the game follows, then has the globe read
-- the new values at once. It refuses when the game has no terraforming (no Terraforming table) or the
-- NoTerraforming game rule is on (SetTerraformParam asserts there).
--
-- Remove before publishing: config.TerraformTestButton (sbm_config.lua) shows it in expanded games.

local SuperBigMap = rawget(_G, "SuperBigMap")
if type(SuperBigMap) ~= "table" then
	SuperBigMap = {}
	rawset(_G, "SuperBigMap", SuperBigMap)
end
local Engine = SuperBigMap.Engine
local Global = Engine.Global
local SafeCall = Engine.SafeCall
local State = SuperBigMap.State or {}
SuperBigMap.State = State

local TerraformButton = {}
TerraformButton.WINDOW_ID = "SBMCompleteTerraforming"
TerraformButton.PARAMS = { "Atmosphere", "Temperature", "Water", "Vegetation" }
TerraformButton.TEXT = "Complete Terraforming"

local function Enabled()
	return (SuperBigMap.Config or {}).TERRAFORM_TEST_BUTTON == true
end

local function WindowLive(window)
	return type(window) == "table" and window.window_state ~= "destroying" and window.window_state ~= "destroyed"
end

local function ExpandedGame()
	local lifecycle = SuperBigMap.Lifecycle
	if type(lifecycle) ~= "table" or type(lifecycle.IsActive) ~= "function" then return false end
	local ok, active = pcall(lifecycle.IsActive)
	return ok and active == true
end

-- Every parameter to 100%. Returns true, or false and why.
function TerraformButton.Complete()
	local set, rule = Global("SetTerraformParamPct"), Global("IsGameRuleActive")
	if type(set) ~= "function" or type(Global("Terraforming")) ~= "table" then return false, "no terraforming in this game" end
	if type(rule) == "function" and rule("NoTerraforming") then return false, "the NoTerraforming game rule is on" end
	for _, name in ipairs(TerraformButton.PARAMS) do
		local ok, err = pcall(set, name, 100)
		if not ok then return false, "SetTerraformParamPct(" .. name .. "): " .. tostring(err) end
	end
	local render = SuperBigMap.OverviewRender
	if type(render) == "table" and type(render.RefreshGlobeTerraform) == "function" then render.RefreshGlobeTerraform() end
	return true
end

local function Color(r, g, b, a)
	local rgba = Global("RGBA")
	return type(rgba) == "function" and rgba(r, g, b, a) or 0
end

local function Build()
	local desktop = (Global("terminal") or {}).desktop
	local button_class, box = Global("XTextButton"), Global("box")
	if not desktop or type(button_class) ~= "table" or type(box) ~= "function" then return nil end
	local button = button_class:new({
		Id = TerraformButton.WINDOW_ID,
		Text = TerraformButton.TEXT,
		Translate = false,
		TextStyle = "ConsoleLog",
		HAlign = "right",
		VAlign = "bottom",
		Margins = box(0, 0, 30, 190), -- above the other test buttons (70-150)
		Padding = box(12, 4, 12, 4),
		Background = Color(30, 84, 96, 235),
		RolloverBackground = Color(44, 118, 134, 235),
		PressedBackground = Color(22, 62, 72, 235),
		RolloverTextColor = Color(236, 236, 238, 255),
		DisabledTextColor = Color(236, 236, 238, 255),
		DisabledRolloverTextColor = Color(236, 236, 238, 255),
		ZOrder = 100000,
		OnPress = function(self)
			local ok, why = TerraformButton.Complete()
			if type(self.SetText) == "function" then
				SafeCall(self.SetText, self, ok and "Terraforming complete" or ("Terraforming: " .. tostring(why)))
			end
		end,
	}, desktop)
	if WindowLive(button) and type(button.SetTextColor) == "function" then button:SetTextColor(Color(236, 236, 238, 255)) end
	if WindowLive(button) and type(button.Open) == "function" then pcall(button.Open, button) end
	State.terraform_test_button_window = button
	return button
end

local function Existing()
	local window = State.terraform_test_button_window
	if WindowLive(window) then return window end
	local desktop = (Global("terminal") or {}).desktop
	if desktop and type(desktop.ResolveId) == "function" then
		local resolved = SafeCall(desktop.ResolveId, desktop, TerraformButton.WINDOW_ID)
		if WindowLive(resolved) then return resolved end
	end
	return nil
end

function TerraformButton.Show()
	local show = Enabled() and ExpandedGame()
	local button = Existing()
	if show and not button then button = Build() end
	if button and type(button.SetVisible) == "function" then SafeCall(button.SetVisible, button, show) end
	return show
end

function TerraformButton.Hide()
	local button = Existing()
	if button and type(button.SetVisible) == "function" then SafeCall(button.SetVisible, button, false) end
	return true
end

TerraformButton.ApplyModBehavior = TerraformButton.Show
TerraformButton.RestoreVanillaBehavior = TerraformButton.Hide
SuperBigMap.TerraformButton = TerraformButton
