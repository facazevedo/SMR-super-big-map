#if !defined(BASECOLOR_MAP) && defined(ALPHA_TEST)
	#error "Alpha test without basecolor map used!"
#endif

#if defined(PASS_LIGHT_VOLUMES) || defined(PASS_OPACITY_SHADOW)
	#define PASS_DEPTH_ONLY
#endif

#include "Common.fh"
#include "Bindless.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"
#if defined(PASS_OPACITY_SHADOW)
	#include "VolumetricLightingCommon.fh"
#endif

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicRepeat, 7);

#if defined(DEPOSITION)
	#undef DEPOSITION
#endif

#define USE_DITHER
#include "MeshCommon.fh"

DEFINE_INTERPS
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
	#if defined(DISCARDABLE) || defined(PASS_OPACITY_SHADOW)
		DECL_FLAT_INTERP(int, instanceId);
	#endif
	#if defined(DISCARDABLE)
		DECL_INTERP(float3, wpos);
	#endif
	#if defined(PASS_OPACITY_SHADOW)
		DECL_INTERP(float, fog_depth);
	#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

#if defined(DISCARDABLE)
	INTERP(wpos) = v.wpos.xyz;
#endif

#if defined(PASS_OPACITY_SHADOW)
	const float3 texPos = TRANSFORM(float4(v.wpos.xyz, 1.0f), OpacityShadowWorldToFrame[SceneCascadeIndex]).xyz;
	VERT_POS = float4(texPos.x * 2.0f - 1.0f, 1.0f - texPos.y * 2.0f, 0.5f, 1.0f);
	INTERP(fog_depth) = (dot(v.wpos.xyz, OpacityShadowLightAxis) - OpacityShadowWindowStartAt(SceneCascadeIndex)) * OpacityShadowWindowInvLenAt(SceneCascadeIndex);
#else
	VERT_POS = v.vert_pos;
#if defined(PASS_DEPTH_ONLY)
	VERT_POS.z += ID_VS.DepthBiasOffset;
#endif
#endif

#if defined(PASS_LIGHT_VOLUMES)
	if (VERT_POS.w < 0) {
		// vertices behind the camera are brought to the corners of the near clip plane
		VERT_POS = float4(
			VERT_POS.x < 0 ? -1 : 1,
			VERT_POS.y < 0 ? -1 : 1,
			1,
			1 // implies reverse depth
		);
	}
#endif

	#if defined(DISCARDABLE) || defined(PASS_OPACITY_SHADOW)
		INTERP(instanceId) = INSTANCE_ID;
	#endif
END_VERT_SHADER

DEFINE_FRAG_OUTP
	#if defined(PASS_LIGHT_VOLUMES)
		DECL_FO_RT(uint8_c4, GBuffer3, 0);
	#elif defined(PASS_OPACITY_SHADOW)
		DECL_FO_RT(float16_c4, q0, 0);
		DECL_FO_RT(float16_c4, q1, 1);
		DECL_FO_RT(float16_c4, q2, 2);
		DECL_FO_RT(float16_c4, q3, 3);
	#endif
ENDDEF_FRAG_OUTP

ENABLE_RE_DEPTH_STENCIL
BEGIN_FRAG_SHADER
	InterpData id = (InterpData)0;
	
#if defined(DISCARDABLE)
	id.wpos = INTERP(wpos);
#endif
	id.frag_pos = FRAG_POS;
	id.frag_front_facing = FRAG_FRONT_FACING;

	int instanceId = 0;
	#if defined(DISCARDABLE) || defined(PASS_OPACITY_SHADOW)
		instanceId = INTERP(instanceId);
	#endif

	InstanceDataStruct id_ps = InstanceData[instanceId];

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), id_ps, TrilinearRepeatPS);

	#if defined(PASS_LIGHT_VOLUMES)
		FRAG_OUT(GBuffer3) = uint4(0, 0, 0, 1u << 2u);
	#elif defined(PASS_OPACITY_SHADOW)
		const float tau = -log(max(1.0f - material_data.base_color.a, 1.0f / 255.0f));
		float4 fom[OPACITY_SHADOW_FOM_QUADS];
		FomSegment(INTERP(fog_depth), INTERP(fog_depth), tau, fom);
		FRAG_OUT(q0) = fom[0];
		FRAG_OUT(q1) = fom[1];
		FRAG_OUT(q2) = fom[2];
		FRAG_OUT(q3) = fom[3];
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = False;
	DEPTH_CLIP = False;

	#if defined(PASS_OPACITY_SHADOW)
		DEPTH = False;
		DEPTH_WRITE = False;
		CULL = None;
		BLEND = True;
		BLEND_COLOR_FUNC = Add;
		BLEND_COLOR_SRC = One;
		BLEND_COLOR_DST = One;
		WRITE_MASK = 15;
	#elif defined(PASS_LIGHT_VOLUMES)
		DEPTH_WRITE = False;
		WRITE_MASK = 8;
		LOGIC_OP_ENABLE = True;
		LOGIC_OP = Xor;
	#else
		WRITE_MASK = 0;
		DATA_FORMAT_DS = fmt_unorm16_c1;
	#endif

	WIREFRAME_CLASS = Object;
#endif
