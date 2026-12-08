#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"
#include "DL_MeshGameSpecific.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicClamp, 6);
DefineSampler(PS, AnisotropicRepeat, 7);

#if defined(DISPLACEMENT_MAP)
	#define DEPTH_DISPLACEMENT
#endif

#define	USE_TERRAIN_NORMALS
#define USE_DITHER
#include "MeshCommon.fh"

#if 1 // !defined(DISCARDABLE)
#	define NO_REACTIVE_MASK
#endif
#include "MeshFragmentOutputs.fh"

// ----------------------------------------------------------------------------------------------------------------------------
//   Interpolators
// ----------------------------------------------------------------------------------------------------------------------------

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
	DECL_INTERP_GAME_SPECIFIC
ENDDEF_INTERPS

// ----------------------------------------------------------------------------------------------------------------------------
//   Vertex shader
// ----------------------------------------------------------------------------------------------------------------------------

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	FillGameSpecificInterpolators(v.model_pos, IN.pos, GAME_SPECIFIC_INTERP_ARGS);

	VERT_POS = v.vert_pos;

	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER

// ----------------------------------------------------------------------------------------------------------------------------
//   Pixel shader
// ----------------------------------------------------------------------------------------------------------------------------

ENABLE_RE_DEPTH_STENCIL
BEGIN_FRAG_SHADER
	InterpData id = (InterpData)0;

	float2 screenPos = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);
	float3 nnv = lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screenPos.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screenPos.x),
		screenPos.y
	).xyz;
	// at this point dot(nnv, EyeAt) == 1
	id.wpos = EyePosWorld + nnv * LinearizeDepth(VERT_POS.z);
	id.frag_pos = FRAG_POS;
	id.frag_front_facing = FRAG_FRONT_FACING;
	#if defined(DEBUG_ENABLED) && defined(FRAG_PRIMITIVE_ID)
		id.frag_primitive_id = FRAG_PRIMITIVE_ID;
	#endif

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);

	GameSpecificModifyMaterialData(ID_PS.Flags, GAME_SPECIFIC_INTERP_ARGS, material_data);
	EncodeGBuffers(material_data, FRAG_OUT(gbuffer0),  FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));

	#if defined(MOTION_DATA)
		FRAG_OUT(motion_vectors) = gvec4(material_data.motion_vector);
		#if defined(DISCARDABLE)
			//FRAG_OUT(reactive_mask) = float4(any(greaterThan(abs(material_data.motion_vector), 0.0001)), 0, 0, 0);
		#endif
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_READ_MASK = 0;
	STENCIL_FUNC = Always;
	STENCIL_PASS = Replace;
	STENCIL_DFAIL = Keep;
	STENCIL_WRITE_MASK = 0x0F;

	SLOTS_LAYOUT = DeferredObject;
	WIREFRAME_CLASS = Object;
#endif
