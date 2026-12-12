-- The heat grid excludes a border even on fully traversable expanded maps.
local env=setmetatable({}, {__index=_G}); env._G=env
local expanded, vanilla={expanded=true}, {}
local xy=function(_,x,y) return x,y end
local obj_heat=function(_,obj) return obj end
local class={GetHeatAtXY=xy, GetHeatAt=obj_heat}
local grid=setmetatable({map=expanded,map_width=100,map_height=80},{__index=class})
expanded.heat_grid=grid
env.CurrentMap=expanded; env.const={HeatGridBorder=10}
local global_xy=function(x,y) return x,y end
local global_obj=function(obj) return obj end
env.GetHeatAtXY,env.GetHeatAt=global_xy,global_obj
env.IsPoint=function(o) return type(o)=="table" and o.xy end
env.SuperBigMap={Config={CLAMP_HEAT_QUERIES=true},SectorGrid={IsModMap=function(m) return m.expanded end},
	Engine={Global=function(k)return env[k] end,ClassTable=function()return class end,
	SafeCall=function(f,...)return f(...) end,SetGameGlobal=function(k,v) rawset(env,k,v) end}}
assert(loadfile("Code/sbm_heat_safety.lua","t",env))()
local heat=env.SuperBigMap.HeatSafety
heat.ApplyModBehavior()
local installed=class.GetHeatAt
heat.ApplyModBehavior()
assert(heat.IsPatched() and installed==class.GetHeatAt)
local unit={GetMap=function()return expanded end,GetPosXYZ=function()return -20,110 end,
	GetVisualPosXYZ=function()return 50,40 end}
local x,y=grid:GetHeatAt(unit); assert(x==10 and y==69)
x,y=env.GetHeatAt(unit); assert(x==10 and y==69)
x,y=env.GetHeatAtXY({xy=function()return 100,0 end}); assert(x==89 and y==10)
x,y=grid:GetHeatAtXY(30,40); assert(x==30 and y==40)
unit.GetMap=function()return vanilla end
env.CurrentMap=vanilla
assert(grid:GetHeatAt(unit)==unit and env.GetHeatAt(unit)==unit)
x,y=env.GetHeatAtXY(-20,110); assert(x==-20 and y==110)
heat.RestoreVanillaBehavior()
assert(not heat.IsPatched() and class.GetHeatAtXY==xy and class.GetHeatAt==obj_heat)
assert(env.GetHeatAt==global_obj and env.GetHeatAtXY==global_xy)
print("heat: logical position, rectangular grid borders, vanilla isolation and teardown passed")
