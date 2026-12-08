local active=false
local applied,events={},{}
local vanilla={id="Brightness"}
local globals={OptionsObject={properties={vanilla}},g_SessionOptions={}}
local mod={Config={},Lifecycle={IsActive=function()return active end},
	Engine={Global=function(k)return globals[k] end,SafeCall=function(f,...)return f(...) end,
	ChainOnMsg=function(name,f)events[name]=f end}}
mod.ZoomPlusIntegration={ApplyNormalZoom=function() applied[#applied+1]=mod.ZoomOption.GetMultiplier() end}
local env=setmetatable({SuperBigMap=mod},{__index=_G}); env._G=env
assert(loadfile("Code/sbm_zoom_option.lua","t",env))()
local zoom=mod.ZoomOption
events.PostLoadGame(); assert(#applied==0 and not zoom.IsInstalled())
active=true; zoom.ApplyModBehavior(); zoom.ApplyModBehavior()
local properties=globals.OptionsObject.properties
assert(#properties==2 and properties[2].id==zoom.OPTION_ID and properties[2].storage=="session")
globals.g_SessionOptions[zoom.OPTION_ID]=925
events.OptionsApply(); assert(applied[1]==9.25)
globals.g_SessionOptions={}; events.PostLoadGame(); assert(applied[2]==9)
globals.g_SessionOptions[zoom.OPTION_ID]=9999; assert(zoom.GetPercent()==1200)
globals.g_SessionOptions[zoom.OPTION_ID]=1; assert(zoom.GetPercent()==100)
active=false; zoom.RestoreVanillaBehavior(); events.OptionsApply()
assert(#applied==2 and #properties==1 and properties[1]==vanilla)
print("zoom: per-save values, fractional zoom, clamping, vanilla isolation and teardown passed")
