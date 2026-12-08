-- During early mod loading the shortcut host can already exist while XAction
-- still lacks inherited methods. Test that exact load order, then the ready UI.
local created, removed, registered = 0, 0, {}
local host = {}
function host:ActionById(id) return self[id] end
function host:RemoveAction(action) self[action.ActionId]=nil; removed=removed+1 end
local globals = {XShortcutsTarget=host, XAction={}, IsValid=function(o) return o.alive end}
local callbacks={}
local meshes_available=true
local mod={Config={scale_decorations_independently=true},
	DecorationGeometry={MeshSeating=function() return meshes_available end},
	Engine={Global=function(k) return globals[k] end,
	ChainOnMsg=function(name,f) callbacks[name]=f end}}
local env=setmetatable({SuperBigMap=mod,CurrentModId="SuperBigMap"},{__index=_G})
env._G=env
assert(loadfile("Code/sbm_axis_scale.lua","t",env))()
callbacks.Shortcuts({})
callbacks.GameEnterEditor()
assert(created==0 and not host:ActionById("SBMScaleObjectAxes"))
function globals.XAction:new(action, target)
	created=created+1; target[action.ActionId]=action
end
callbacks.Shortcuts(host)
callbacks.GameEnterEditor()
local action=assert(host:ActionById("SBMScaleObjectAxes"))
assert(created==1 and action.ActionShortcut=="Ctrl-Shift-R" and action.ActionMode=="Editor")

local a,b,dead={alive=true},{alive=true},{alive=false}
local one,two="SBMAxisScale_ab","SBMAxisScale_12"
globals.LoadedMaps={{SBMAxisScaleEdits={[a]={variant=one},[dead]={variant="dead"}}},
	{SBMAxisScaleEdits={[b]={variant=two}}},{}}
local metadata={}
callbacks.GatherGameMetadata(metadata)
local names=metadata.sbm_axis_scale_entities
assert(names[one] and names[two] and not names.dead)
globals.IsValidEntity=function(name) return name==one end
globals.AsyncLoadAdditionalEntities=function(paths) registered=paths end
names.unrelated=true
callbacks.PreLoadGame(metadata)
assert(#registered==1 and registered[1]=="AppData/SuperBigMap/AxisScale/"..two..".entjson")
-- A published 1213 expanded colony has finished its generation and has no
-- per-object recipes or generated entity metadata. Loading and resaving it
-- must preserve the authored objects and leave that metadata absent.
local release_map={SuperBigMapSurfacePostPipelineRevalidationComplete=true}
globals.LoadedMaps={release_map}
globals.AsyncLoadAdditionalEntities=function() error("unexpected entity preload on 1213 save") end
globals.CreateRealTimeThread=function(fn) fn() end
assert(loadfile("Code/sbm_pregame_toggle.lua","t",env))()
local axis,toggle=mod.AxisScale,mod.PregameToggle
for _, version in ipairs({1200,1210,1213}) do
	globals.g_SessionOptions={SuperBigMapMaxZoom=750}
	local metadata={active_mods={{id="SuperBigMap",version=version}}}
	callbacks.PreLoadGame(metadata)
	callbacks.PostLoadGame()
	callbacks.GatherGameMetadata(metadata)
	assert(release_map.SBMAxisScaleEdits==nil and metadata.sbm_axis_scale_entities==nil)
	toggle.SetStartArmed(false)
	assert(not axis.IndependentDecorationsEnabled() and not axis.MapStretch({},2,3))
	assert(globals.g_SessionOptions.SuperBigMapIndependentDecorations==nil)
	assert(globals.g_SessionOptions.SuperBigMapMaxZoom==750)
end
-- START captures the code setting once for both layers. A resave or a
-- different code default must not change an existing colony's choice.
for _, enabled in ipairs({true,false}) do
	globals.g_SessionOptions={}
	mod.Config.scale_decorations_independently=enabled
	toggle.SetStartArmed(true)
	local saved=globals.g_SessionOptions.SuperBigMapIndependentDecorations
	assert(saved==enabled)
	toggle.SetStartArmed(false)
	mod.Config.scale_decorations_independently=not enabled
	globals.g_SessionOptions={SuperBigMapIndependentDecorations=saved}
	callbacks.PostLoadGame()
	assert(axis.IndependentDecorationsEnabled()==enabled)
	assert((axis.MapStretch({},2,3)~=nil)==enabled)
end
-- The player's Options / Mods / Super Big Map checkbox, stored with the account,
-- overrides the code default in both directions; with no account entry the
-- default (dependent scaling) applies.
for _, choice in ipairs({true,false}) do
	globals.AccountStorage={Options={[axis.PLAYER_OPTION]=choice}}
	mod.Config.scale_decorations_independently=not choice
	globals.g_SessionOptions={}
	assert(axis.PlayerChoice()==choice)
	toggle.SetStartArmed(true)
	assert(globals.g_SessionOptions.SuperBigMapIndependentDecorations==choice)
	assert(axis.IndependentDecorationsEnabled()==choice)
	assert((axis.MapStretch({},2,3)~=nil)==choice)
	toggle.SetStartArmed(false)
	-- Changing the checkbox later does not change a colony that already started.
	globals.AccountStorage.Options[axis.PLAYER_OPTION]=not choice
	callbacks.PostLoadGame()
	assert(axis.IndependentDecorationsEnabled()==choice)
end
-- In the game AccountStorage is hidden from mods (ModEnvBlacklist): the choice is read through
-- ModOptions.AccountValue (the engine's GetAccountStorageOptionValue), in both directions.
globals.AccountStorage=nil
local engine_account={}
mod.ModOptions={AccountValue=function(id) return engine_account[id] end}
for _, choice in ipairs({true,false}) do
	engine_account[axis.PLAYER_OPTION]=choice
	mod.Config.scale_decorations_independently=not choice
	globals.g_SessionOptions={}
	assert(axis.PlayerChoice()==choice)
	toggle.SetStartArmed(true)
	assert(globals.g_SessionOptions.SuperBigMapIndependentDecorations==choice)
	toggle.SetStartArmed(false)
end
engine_account[axis.PLAYER_OPTION]=nil
mod.Config.scale_decorations_independently=false
assert(axis.PlayerChoice()==false)
mod.ModOptions=nil
-- A platform without the mesh loader cannot build per-axis variants: dependent scaling even when
-- the player asked for independent scaling.
meshes_available=false
globals.AccountStorage={Options={[axis.PLAYER_OPTION]=true}}
globals.g_SessionOptions={}
toggle.SetStartArmed(true)
assert(globals.g_SessionOptions.SuperBigMapIndependentDecorations==false and not axis.IndependentDecorationsEnabled())
toggle.SetStartArmed(false)
meshes_available=true
globals.AccountStorage={Options={}}
mod.Config.scale_decorations_independently=false
globals.g_SessionOptions={}
toggle.SetStartArmed(true)
assert(globals.g_SessionOptions.SuperBigMapIndependentDecorations==false)
toggle.SetStartArmed(false)
globals.AccountStorage=nil
globals.LoadedMaps={{},{}}
local vanilla={}
callbacks.GatherGameMetadata(vanilla)
assert(next(vanilla)==nil)
callbacks.ModUnloadLua("other")
assert(removed==0)
callbacks.ModUnloadLua("SuperBigMap")
assert(removed==1)
globals.XShortcutsTarget={}
callbacks.ModUnloadLua("SuperBigMap")
print("axis scaling: early mod load, deferred shortcut, save metadata and scoped teardown passed")
