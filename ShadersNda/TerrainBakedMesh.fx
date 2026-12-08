#define PASS_DECAL

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

#if defined(DEPOSITION)
	#undef DEPOSITION
#endif

#include "MeshCommon.fh"

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
ENDDEF_INTERPS


BEGIN_CBUFFER(ChunkDecalParams, 3)
	DECL_UNIFORM(float2, ChunkCoords)
	DECL_UNIFORM(float, ChunkSize)
END_CBUFFER

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	float2 wpos = v.wpos.xy;
	
	float2 chunk_pos;
	chunk_pos.x = (wpos.x - ChunkCoords.x) / ChunkSize;
	chunk_pos.y = 1 - (wpos.y - ChunkCoords.y) / ChunkSize;
	chunk_pos = chunk_pos * 2 - 1;
	
	VERT_POS.xy = chunk_pos;
	VERT_POS.zw = float2(0.0f, 1.0f);

	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(TR_SPLAT_GB0_RT_FMT, splat_gb0, 0);
	DECL_FO_RT(TR_SPLAT_GB1_RT_FMT, splat_gb1, 1);
	DECL_FO_RT(TR_SPLAT_GB2_RT_FMT, splat_gb2, 2);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	InterpData id = (InterpData)0;

	id.frag_pos = FRAG_POS;
	id.frag_front_facing = FRAG_FRONT_FACING;

	MaterialData materialData = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, TrilinearRepeatPS);

	EncodeSplatGBuffers(materialData, FRAG_OUT(splat_gb0), FRAG_OUT(splat_gb1), FRAG_OUT(splat_gb2));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	SLOTS_LAYOUT = DeferredObject;
	WRITE_MASK = 7;
	USE_BLEND_TYPE = -1;
#endif