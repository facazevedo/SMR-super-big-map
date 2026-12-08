#include "Common.fh"
#include "Bindless.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"
#include "MeshFragmentOutputs.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(float4, Position)
	DECL_UNIFORM(float2, Size)
	DECL_UNIFORM(float2, ShadowOffset)
	DECL_UNIFORM_ARR(float4, Colors, 2)
	#if defined(MOTION_DATA)
		DECL_UNIFORM(float2, PositionMotion)
		DECL_UNIFORM(float2, SizeMotion)
	#endif
	DECL_UNIFORM(BindlessDescriptor, image)
END_CBUFFER


DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_FLAT_INTERP(uint, layer);
	#if defined(MOTION_DATA)
		DECL_INTERP(float2, vert_pos_motion);
	#endif
ENDDEF_INTERPS

#if defined(MOTION_DATA)
	#define FOR_MOTION(code) code
#else
	#define FOR_MOTION(code)
#endif

BEGIN_VERT_SHADER
	VERT_POS = Position;
	FOR_MOTION(INTERP(vert_pos_motion) = PositionMotion.xy);

	INTERP(layer) = uint(VERTEX_ID >= 4);
	uint layer_vertex_id = VERTEX_ID;
	if (INTERP(layer) == 1)
		layer_vertex_id -= 4;
	else 
	{
		float2 shadowOffset = 2 * float2(ShadowOffset.x, -ShadowOffset.y) / RTSize;
		VERT_POS.xy += shadowOffset;
		FOR_MOTION(INTERP(vert_pos_motion).xy += shadowOffset);
	}

	if (layer_vertex_id < 2u)
	{
		VERT_POS.x += Size.x;
		FOR_MOTION(INTERP(vert_pos_motion).x += SizeMotion.x);
		INTERP(tc).x = 1.0f;
	}
	else
	{
		VERT_POS.x -= Size.x;
		FOR_MOTION(INTERP(vert_pos_motion).x -= SizeMotion.x);
		INTERP(tc).x = 0.0f;
	}

	if (layer_vertex_id % 2u != 0u)
	{
		VERT_POS.y += Size.y;
		FOR_MOTION(INTERP(vert_pos_motion).y += SizeMotion.y);
		INTERP(tc).y = 0.0f;
	}
	else
	{
		VERT_POS.y -= Size.y;
		FOR_MOTION(INTERP(vert_pos_motion).y -= SizeMotion.y);
		INTERP(tc).y = 1.0f;
	}

	FOR_MOTION(INTERP(vert_pos_motion).y *= -1);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	FRAG_OUT(main) = Colors[INTERP(layer)];
	FRAG_OUT(main) *= tex2D(GetBindlessUniformTexture(image), INTERP(tc), PointClampPS).x;

	#if defined(MOTION_DATA)
		// by default, no motion vector, just add reactivity
		float main_alpha = FRAG_OUT(main).a;
		float4 motion_vec = broadcast4(0.0f);
		float4 reactive = float4(main_alpha, 0, 0, 1);

		if (main_alpha >= MotionVectorAlphaCutoff) {
			// large alpha - output motion vector, set reactivity for the pixel contribution that's NOT from this shader
			motion_vec.xy = GetMotionVector(FRAG_POS, RTSize, float3(INTERP(vert_pos_motion), 1));
			motion_vec.w = 1;

			reactive = float4(1 - main_alpha, 0, 0, 0);
		}

		FRAG_OUT(motion_vectors) = motion_vec;
		FRAG_OUT(reactive_mask) = reactive;
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	CULL = CULL_MODE;
	PRIMITIVE_TOPOLOGY = TOPOLOGY_TYPE;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;
	SLOTS_LAYOUT = ForwardObject;
#endif