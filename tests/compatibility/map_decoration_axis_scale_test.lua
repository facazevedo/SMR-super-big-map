-- Exercise the generation entry point, including world-to-object conversion
-- for a quarter-turned, mirrored prop. Capture its transformed collision vertex.
local function point(x,y,z)
	local p = {x=function() return x end,y=function() return y end,z=function() return z end,
		xyz=function() return x,y,z end}
	return setmetatable(p,{__sub=function(a,b) return point(a:x()-b:x(),a:y()-b:y(),a:z()-b:z()) end})
end
local vertex
local globals = {
	point=point, IsValid=function(o) return o ~= nil end, IsKindOf=function() return false end,
	EntityStates={idle=1}, const={gofPermanent=1,SurfaceTypes={collision=1}},
	xxhash=function() return 10 end, AssetsRevision=1, GetRenderingMeshLods=function() end,
	ForEachSurface=function(_,_,_,fn) fn(point(1,2,3),point(0,0,0),point(0,0,0)) end,
	vec3f=function(x,y,z) vertex=vertex or {x,y,z}; return {x,y,z} end,
	GetStateMeshLodsData=function() error("fixture stopped after collision") end,
}
SuperBigMap = {Config={},Engine={Global=function(k) return globals[k] end,ChainOnMsg=function() end,
	MaxObjectScale=function() return 2047 end}}
dofile("Code/sbm_axis_scale.lua")
local axis=SuperBigMap.AxisScale
local map={SuperBigMapZScaleMul=1,SuperBigMapZScaleDiv=2}
assert(axis.MapStretch(map,2,3)==nil)
SuperBigMap.Config.scale_decorations_independently=true
globals.g_SessionOptions={}
axis.StartExpandedColony()
assert(axis.MapStretch(map,.5,.5)==nil)
assert(axis.MapStretch({},2,3).z==1)
local stretch=axis.MapStretch(map,2,3)
assert(stretch.x==2 and stretch.y==3 and stretch.z==.5)
assert(axis.UniformPercent(80,stretch.largest)==240,'top-up must preserve authored size and take largest Y')
assert(axis.UniformPercent(75,axis.MapStretch({},2,1).largest)==150,'largest X')
local tall=axis.MapStretch({SuperBigMapZScaleMul=9,SuperBigMapZScaleDiv=4},1.5,2)
assert(axis.UniformPercent(90,tall.largest)==203,'largest Z rounded to an engine percentage')
-- Vanilla authors decorations up to 600%: they grow with the map, up to the engine's own limit.
assert(axis.UniformPercent(300,tall.largest)==675,'no clamp below the engine limit')
assert(axis.UniformPercent(600,4/3)==800,'a 600% vanilla decoration grows with the map')
assert(axis.UniformPercent(1000,tall.largest)==2047,'engine scale ceiling (const.GameObjectMaxScale)')
local obj={GetEntity=function() return "Rock" end,GetParent=function() end,
	GetNumAttaches=function() return 0 end,GetState=function() return 1 end,GetGameFlags=function() return 1 end,
	GetAxis=function() return point(0,0,1) end,GetAngle=function() return 5400 end,
	GetRelativePoint=function(_,p) return point(10+p:y(),20+p:x(),30+p:z()) end,
	SetScale=function(self,n) self.scale=n end}
axis.ScaleGenerated(map,obj,80,2,stretch)
assert(vertex and vertex[1]==3 and vertex[2]==4 and vertex[3]==1.5)
assert(stretch.uniform==1 and stretch.scaled==0 and obj.scale==160)
map.SBMAxisScaleEdits={[obj]={source="AuthoredRock",variant="BakedRock"}}
obj.GetMap=function() return map end
obj.GetMirrored=function() return true end
local clone={SetScale=obj.SetScale,ChangeEntity=function(self,e) self.entity=e end,
	SetAxis=function(self,a) self.axis=a end,SetAngle=function(self,a) self.angle=a end,
	SetMirrored=function(self,m) self.mirrored=m end}
axis.ScaleTopUpClone(clone,obj,80,stretch,true)
assert(clone.entity=="AuthoredRock" and clone.scale==240 and clone.angle==5400 and clone.mirrored)
assert(not map.SBMAxisScaleEdits[clone] and clone.axis:z()==1)
clone.entity="OrdinaryRock"
axis.ScaleTopUpClone(clone,obj,60,tall,false)
assert(clone.entity=="OrdinaryRock" and clone.scale==135)
print("map decoration axis scaling: switch, unstretched heights, uniform case and rotated collision passed")
