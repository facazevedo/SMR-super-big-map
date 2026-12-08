-- Exercise the generated rock upload with authored packed tangent-space data.
-- Stop at the upload boundary, before registering a test entity in the engine.
local formats = {fmt_sint16_c2=28, fmt_sint16_c1=26, fmt_unorm8_c4=39,
	fmt_unorm8_c2=35, fmt_unorm8_c1=33, fmt_float32_c3=1, fmt_float32_c2=2,
	SurfaceTypes={}, gofPermanent=1}
local attrs = {}
local function attr(name, format, offset)
	attrs[#attrs+1] = {name=name, format=format, offset=offset, stream=0, flags="vafNone"}
end
attr("pos_xy",28,0)
attr("pos_z",26,4)
attr("tc1",28,6)
attr("tangent",39,10)
attr("binormal_xy",35,14)
attr("binormal_z",33,16)
local geom = {vertexLayout={streams={{stride=17}},attributes=attrs},indices={0,0,0},
	vertices={0,0,0,0,0,0,0,0,0,0,254,127,127,255,127,254,127}}
local resource = {HasObject=function() return true end}
function resource:AsAnyRef() return {get=function() return geom end} end
local resources = {GetResourceID=function(path) return path end,
	LoadToolResource=function() return resource end, GetResource=function() return resource end}
local uploaded, pack_positions, discard_cpu
local globals = {const=formats, ResourceManager=resources, EntityStates={idle=1}, AssetsRevision=1,
	IsValid=function() return false end, IsKindOf=function() return false end,
	GetRenderingMeshLods=function() end, xxhash=function() return 1 end,
	GetStateMeshLodsData=function() return {size=function() return 1 end,get=function() return 100 end} end,
	TypeInfo={CreateValue=function() return {resize=function() end,set=function() end} end},
	GetStateLODMeshData=function() return {{material="rock.mtl",mesh="rock.hgrm"}} end,
	CreateGeomData=function(data) return data end, GetPreciseTicks=function() return 1 end,
	CreateMesh=function() return {} end,
	MeshSetGeomData=function(_,data,pack,discard)
		uploaded,pack_positions,discard_cpu=data,pack,discard
		error("end of test upload")
	end}
SuperBigMap = {Engine={Global=function(k) return globals[k] end,ChainOnMsg=function() end,
	MaxObjectScale=function() return 2047 end},
	DecorationGeometry={ReadMesh=function() return {geometry={vertices={{1,2,3}}}} end,
		ToolResources=function() return resources end, Material=function() return {complete=true} end}}
dofile("Code/sbm_axis_scale.lua")
local rock={GetAngle=function() return 0 end,GetAxis=function() end,GetParent=function() end,
	GetNumAttaches=function() return 0 end,GetState=function() return 1 end,
	GetGameFlags=function() return 1 end,GetEntity=function() return "Rocks_01" end,SetScale=function() end}
SuperBigMap.AxisScale.ScaleGenerated({},rock,100,1,{x=2,y=3,z=1,skipped={},unsupported={},uniform=0})
assert(uploaded and pack_positions==true and discard_cpu==false,"rock material requires packed positions and CPU geometry")
local inputs={}
for _, a in ipairs(uploaded) do inputs[a.name]=a.values end
assert(table.concat(inputs.pos,",")=="2,6,3")
assert(table.concat(inputs.tangent,",")=="254,127,127,255","preserve tangent and handedness")
local b=inputs.binormal
assert(b[1]==0 and b[2]==1 and b[3]==0,"inverting the authored binormal reverses rock lighting")
print("generated rock uploads packed positions and retains its authored tangent frame")
