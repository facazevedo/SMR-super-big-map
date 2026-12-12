-- TEMPORARY test button (owner 2026-11-07: "add a temporary button for complete terraforming"):
-- in expanded games, it sets the four terraforming parameters to 100% through the game's own
-- SetTerraformParamPct and has the overview globe read them at once; it refuses without
-- terraforming or under the NoTerraforming game rule (SetTerraformParam asserts there).
local checks = 0
local function check(ok, message) assert(ok, message); checks = checks + 1 end
local function read(path)
	local f = assert(io.open(path, "rb")); local s = f:read("*a"); f:close(); return (s:gsub("\r\n", "\n"))
end

local function load_module(opts)
	opts = opts or {}
	local world = { set = {}, refreshed = 0, windows = {} }
	local desktop = {}
	function desktop:ResolveId(id) return world.windows[id] end
	local globals = {
		SetTerraformParamPct = function(name, pct)
			if opts.set_error then error("assert") end
			world.set[#world.set + 1] = name .. "=" .. pct
		end,
		IsGameRuleActive = function(rule) return rule == "NoTerraforming" and opts.no_rule == true end,
		terminal = { desktop = desktop },
		XTextButton = { new = function(_, props, parent)
			local b = { props = props, parent = parent, visible = true, window_state = "open" }
			function b:SetVisible(v) self.visible = v end
			function b:SetText(t) self.text = t end
			function b:SetTextColor() end
			function b:Open() self.opened = true end
			world.windows[props.Id] = b
			world.button = b
			return b
		end },
		box = function(a, b, c, d) return { a, b, c, d } end,
		RGBA = function(r, g, b, a) return r * 16777216 + g * 65536 + b * 256 + a end,
	}
	if not opts.no_terraforming then globals.Terraforming = {} end
	local SuperBigMap = {
		Config = { TERRAFORM_TEST_BUTTON = opts.enabled ~= false },
		Engine = { Global = function(name) return globals[name] end, SafeCall = function(f, ...) return f(...) end },
		Lifecycle = { IsActive = function() return opts.expanded ~= false end },
		OverviewRender = { RefreshGlobeTerraform = function() world.refreshed = world.refreshed + 1 end },
	}
	local env = setmetatable({ SuperBigMap = SuperBigMap }, { __index = _G })
	env._G = env
	assert(loadfile("Code/sbm_terraform_button.lua", "t", env))()
	return SuperBigMap.TerraformButton, world
end

-- 1. Completing.
local T, W = load_module()
check(T.Complete() == true, "complete")
check(table.concat(W.set, ",") == "Atmosphere=100,Temperature=100,Water=100,Vegetation=100", "all four parameters to 100%, through the game")
check(W.refreshed == 1, "the globe reads the new values at once")
for _, case in ipairs({
	{ { no_terraforming = true }, "no terraforming in this game" },
	{ { no_rule = true }, "the NoTerraforming game rule is on" },
}) do
	local Tx, Wx = load_module(case[1])
	local ok, why = Tx.Complete()
	check(ok == false and why == case[2] and #Wx.set == 0 and Wx.refreshed == 0, "refuses: " .. case[2])
end
local Te, We = load_module({ set_error = true })
local ok_e, why_e = Te.Complete()
check(ok_e == false and why_e:find("SetTerraformParamPct(Atmosphere)", 1, true) and We.refreshed == 0, "an engine error is caught and reported")

-- 2. The button: shown in expanded games when switched on, above the other test buttons.
check(T.Show() == true and W.button and W.button.visible == true and W.button.opened, "shown in an expanded game")
local p = W.button.props
check(p.Id == "SBMCompleteTerraforming" and p.Text == "Complete Terraforming" and p.Translate == false, "id and label")
check(p.HAlign == "right" and p.VAlign == "bottom" and p.Margins[4] == 190, "bottom right, above the others (70-150)")
p.OnPress(W.button)
check(W.button.text == "Terraforming complete" and #W.set == 8, "pressing completes it and says so")
local first = W.button
T.Show()
check(W.button == first, "one button, not one per map change")
T.Hide()
check(first.visible == false, "hidden on other maps")
local Tv, Wv = load_module({ expanded = false })
check(Tv.Show() == false and Wv.button == nil, "not in a game that is not expanded")
local Toff, Woff = load_module({ enabled = false })
check(Toff.Show() == false and Woff.button == nil, "switched off: no button")
local Tr, Wr = load_module({ no_rule = true })
Tr.Show()
Wr.button.props.OnPress(Wr.button)
check(Wr.button.text == "Terraforming: the NoTerraforming game rule is on", "a refusal shows its reason on the button")

-- 3. Wiring, and off in published builds.
local lifecycle = read("Code/sbm_lifecycle.lua")
local _, hides = lifecycle:gsub("if terraform_button and type%(terraform_button.Hide%) == \"function\" then SafeCall%(terraform_button.Hide%) end", "")
local _, shows = lifecycle:gsub("if terraform_button and type%(terraform_button.Show%) == \"function\" then SafeCall%(terraform_button.Show%) end", "")
check(hides == 2 and shows == 1, "shown with the test buttons, hidden where they are")
local config = read("Code/sbm_config.lua")
-- Published builds ship with the test buttons off (owner 2026-09-28); a test turns it on at runtime.
check(config:find("config.TerraformTestButton = false", 1, true) and config:find("C.TERRAFORM_TEST_BUTTON = as_bool(config.TerraformTestButton)", 1, true)
	and config:find("Off in published builds", 1, true), "config switch, off in published builds")
check(read("metadata.lua"):find('"Code/sbm_terraform_button.lua"', 1, true) and read("items.lua"):find('"Code/sbm_terraform_button.lua"', 1, true),
	"loaded with the mod")
check(read("Code/sbm_overview_render.lua"):find("function OverviewRender.RefreshGlobeTerraform()\n\tglobe_state.terraform_at = false", 1, true),
	"the globe's refresh")

print("terraform button: " .. checks .. " checks passed")
