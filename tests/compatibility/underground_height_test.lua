local f=assert(io.open('Code/sbm_terrain_copy.lua','r'))
local source=f:read('*a');f:close()
local block=assert(source:match('(local uniform_underground = environment == "Underground".-)\n%s*pcall%(grid_muldivadd'))
-- The height patch (sbm_height_patch.lua): off unless a test turns it on.
local patch_on,patch_calls=false,{}
local HeightPatch={MAP_FLAG='SuperBigMapHeightPatch',WORLD_MUL=4,WORLD_DIV=3,STORED_MAX=65535}
function HeightPatch.ForNewSurface(map) patch_calls[#patch_calls+1]='want'; if patch_on then return true end return false,'option off' end
function HeightPatch.Enable(map) patch_calls[#patch_calls+1]='enable'; return true end
function HeightPatch.OptionOn() return patch_on end
function HeightPatch.Visible() return true end
function HeightPatch.ReportGenerationFailure() error('no failure expected') end
function HeightPatch.ToStored(world) return math.max(0,math.min(65535,(3*world+2)//4)) end
function HeightPatch.ToWorld(stored) return stored*4//3 end
local last_map
local function transform(environment,min0,max0,cap,shift)
 last_map={}
 local env=setmetatable({environment=environment,min0=min0,max0=max0,cap=cap,
  full_tw=8192,sw_tiles=6144,Z_FLOOR_WU=1000,map=last_map,SuperBigMap={HeightPatch=HeightPatch},
  cfg_bool=function(key,default)
   if key=='STRETCH_SHIFT_HEIGHTS_DOWN' and shift~=nil then return shift end
   return default
  end}, {__index=_G})
 return assert(load(block..'\nreturn zmul,zdiv,zadd,normalized','height transform','t',env))()
end
local m,d,a,n=transform('Underground',10000,22784,65535)
assert(m==8192 and d==6144 and a==-3333 and n==false)
assert(math.floor(10000*m/d)+a==10000,'the native underground floor must not be lowered')
assert(math.floor(22784*m/d)+a<=65535)
local sm,sd,sa,sn=transform('Surface',10000,22784,65535)
assert(sm==8192 and sd==6144 and sa==-12333 and sn==false,
 'surface headroom normalization is unchanged')
m,d,a,n=transform('Underground',10000,22784,65535,false)
assert(a==0,'explicit normalization opt-out remains honored')
local ok=pcall(transform,'Underground',50000,65000,65535)
assert(not ok,'an underground map that cannot fit must not silently squash or lower')
-- Height patch: an underground never asks; a surface without the option keeps the transform above.
patch_calls={}
transform('Underground',10000,22784,65535)
assert(#patch_calls==0,'an underground never uses the height patch')
assert(last_map.SuperBigMapHeightPatch==false)
transform('Surface',10000,22784,65535)
assert(patch_calls[1]=='want' and #patch_calls==1 and last_map.SuperBigMapHeightPatch==false,
 'the option off keeps the standard surface stretch')
-- With the patch the surface stretches in stored units (world * 3/4): 8192 from 6144 stores the
-- source heights shifted to the stored floor (750 = 1000 world).
patch_on,patch_calls=true,{}
m,d,a,n=transform('Surface',10000,22784,65535)
assert(patch_calls[1]=='want' and patch_calls[2]=='enable' and last_map.SuperBigMapHeightPatch==true,
 'the patch is bound before the transform')
assert(m==1 and d==1 and a==750-10000 and n==false,'patched surface stores the source heights')
assert((10000*m//d+a)*4//3==1000,'the patched floor is the same world floor')
assert((22784*m//d+a)*4//3==(22784*8192//6144-12333),'within the old ceiling the world heights are unchanged')
-- A tall map the standard ceiling had to squash stays uniform under the patch.
local um,ud=transform('Surface',1000,60000,65535)
assert(um==1 and ud==1,'a 79667-unit world span fits the patched ceiling without normalization')
patch_on=false
local tm,td,_,tn=transform('Surface',1000,60000,65535)
assert(tn==true and tm*6144~=td*8192,'without the patch the same map is normalized (non-uniform)')
patch_on=true
local nm,nd,na,nn=transform('Surface',0,65535,65535)
assert(nn==true and nm==65535-750 and nd==65535 and na==750,'beyond 87380 world the patched surface normalizes in stored units')
print('underground height: floor anchor, uniform scale, surface isolation, overflow and height patch passed')
