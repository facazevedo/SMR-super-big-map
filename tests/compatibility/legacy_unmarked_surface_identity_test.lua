-- v1.1.x colonies started with an early Super Big Map carry no expansion marker on the
-- surface. Loading one syncs mapdata.Width to the 8192 terrain and records the preset
-- size it replaced; the surface must still count as expanded afterwards (the overview,
-- bounds and sectors depend on it), only on the 1.1.x family.
local legacy = true
local globals={const={HeightTileSize=100},IsModEditorMap=function()return false end}
local env={}
setmetatable(env,{__index=_G});env._G=env
env.SuperBigMap={Engine={Global=function(k)return globals[k] end,
  SafeCall=function(fn,...)return fn(...) end,Round=function(v)return math.floor(v+.5)end},
  GameBuild={IsLegacyFamily=function() return legacy end}}
assert(loadfile('Code/sbm_sector_grid.lua','t',env))()
local grid=env.SuperBigMap.SectorGrid
local checks=0
local function check(cond,msg) assert(cond,msg); checks=checks+1 end

-- The player's surface: no SBM MapVars, preset 6144 over an 8192 terrain.
local map={Width=819200,Height=819200,mapdata={Width=6144,Height=6144},SuperBigMapExpanded=false}
check(grid.IsModMap(map),'the preset/terrain ratio identifies the surface before synchronization')
-- What SyncMapDataToGrids does on load.
map.mapdata.SuperBigMapOriginalMapDataWidth=6144;map.mapdata.SuperBigMapOriginalMapDataHeight=6144
map.mapdata.Width=8192;map.mapdata.Height=8192
check(grid.IsModMap(map),'the synchronized surface must stay expanded on 1.1.x')

-- Same state on the current game: behavior unchanged (the earlier rule only).
legacy=false
check(not grid.IsModMap(map),'the current game keeps its earlier identity rule')
legacy=true

-- Vanilla maps are never claimed.
local vanilla_big={Width=614400,Height=614400,mapdata={Width=6144,Height=6144}}
check(not grid.IsModMap(vanilla_big),'a vanilla 6144 map is not expanded')
vanilla_big.mapdata.SuperBigMapOriginalMapDataWidth=6144
check(not grid.IsModMap(vanilla_big),'a recorded preset equal to the terrain is not an expansion')
local vanilla_small={Width=409600,Height=409600,mapdata={Width=4096,Height=4096}}
check(not grid.IsModMap(vanilla_small),'a vanilla 4096 map is not expanded')

-- Missing GameBuild (defensive): no claim from the recorded preset.
env.SuperBigMap.GameBuild=nil
check(not grid.IsModMap(map),'without build detection the recorded preset is ignored')
env.SuperBigMap.GameBuild={IsLegacyFamily=function() return legacy end}

-- The mod editor map stays excluded.
globals.IsModEditorMap=function()return true end
check(not grid.IsModMap(map),'editor map must remain excluded')

print(('legacy unmarked surface identity: %d checks passed'):format(checks))
