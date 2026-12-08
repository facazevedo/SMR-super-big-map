#include "Common.fh"

DefineTextureCube(CS, PrevCubeMap, 0, FLOAT3_FMT);
DefineTextureCube(CS, NextCubeMap, 1, FLOAT3_FMT);
DefineRWTexture2D(InterpolatedCubeMap, 0, FLOAT3_FMT, PROJ_MAIN_RT_FMT, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, Mip)
	DECL_UNIFORM(float, Coefficient)
	DECL_UNIFORM(int, Face)
	DECL_UNIFORM(int, EdgeSize)
END_CBUFFER

BEGIN_COMPUTE_SHADER(8, 8, 1)
	if (any(greaterThanEqual(DISPATCH_THREAD_ID.xy, uint(EdgeSize))))
		return;

	float2 frag_pos = DISPATCH_THREAD_ID.xy + 0.5f;
	float3 direction = ComputeCubeTexelVector(frag_pos / EdgeSize, Face);
	float3 prev = texCubeLod(PrevCubeMap, direction, Mip, PointClampCS);
	float3 next = texCubeLod(NextCubeMap, direction, Mip, PointClampCS);
	RW_textureStore(InterpolatedCubeMap, int2(DISPATCH_THREAD_ID.xy), lerp(prev, next, Coefficient));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif