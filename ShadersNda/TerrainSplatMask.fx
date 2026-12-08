#define TERRAIN_PROCESS
#include "Common.fh"

#if !defined(RT_COUNT)

DefineRWTextureArray(SplatMaps, 0, UNORM_FMT, unorm8_c1, NON_COHERENT);
DefineRWStructBuffer(CS, TypeRects, 1, int4, COHERENT);

DefineTexture2D(CS, TypesMap, 0, UINT_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM_ARR(int4, TextureIds, 256 / 4)
	DECL_UNIFORM(int4, Rect)
	DECL_UNIFORM(int, NumTextures)
	DECL_UNIFORM(int, Scale)
	DECL_UNIFORM(int, SplatMapSize)
END_CBUFFER

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int2 rectSize = Rect.zw - Rect.xy;
	const int2 usedSplatMap = min(rectSize, broadcast2(SplatMapSize));

	const int2 maskPos = int2(DISPATCH_THREAD_ID.xy);
	if (any(greaterThan(maskPos, usedSplatMap)))
		return;

	const int2 pixPos = Rect.xy + maskPos * rectSize / usedSplatMap;

	uint typeIds[25];
	for (int i = 0; i < 25; ++i)
		typeIds[i] = 0;

	uint typesPresent[256/32] = (uint[256/32])0;

	for (int y = 0; y < Scale; ++y) 
	{
		for(int x = 0; x < Scale; ++x) 
		{
			int idxInArray = y * Scale + x;
			uint typeId = tex2DFetch(TypesMap, pixPos + int2(x, y)).x;
			typeIds[idxInArray / 4] |= typeId << (idxInArray % 4) * 8;
			typesPresent[typeId / 32] |= 1u << (typeId % 32);
		}
	}

	for (int t = 0; t < NumTextures; ++t) 
	{
		const int texId = TextureIds[t / 4][t % 4];
		if ((typesPresent[texId / 32] & (1u << (texId % 32))) == 0) 
		{
			RW_textureStore(SplatMaps, uint3(maskPos, texId), 0);
			continue;
		}

		float strength = 0;
		for (int y = 0; y < Scale; ++y) 
		{
			for(int x = 0; x < Scale; ++x) 
			{
				int idxInArray = y * Scale + x;
				uint type = (typeIds[(y * Scale + x) / 4] >> (idxInArray % 4) * 8) & 0xFF;
				strength += type == texId;
			}
		}
		strength /= Scale * Scale;

		if (strength > 0) 
		{
			RW_textureStore(SplatMaps, uint3(maskPos, texId), strength);
			int dummy;
			InterlockedMin(TypeRects[texId].x, maskPos.x, dummy);
			InterlockedMin(TypeRects[texId].y, maskPos.y, dummy);
			InterlockedMax(TypeRects[texId].z, maskPos.x, dummy);
			InterlockedMax(TypeRects[texId].w, maskPos.y, dummy);
		}
	}
END_COMPUTE_SHADER

#if defined(RENDER_STATE)
	SLOTS_LAYOUT = TerrainCompute;
#endif

#else 

#include "Terrain.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, RectStart)
	DECL_UNIFORM(float2, RectEnd)
	DECL_UNIFORM(int3, Types)
	DECL_UNIFORM(int, SplatMapSize)
	DECL_UNIFORM(int, Scale)
END_CBUFFER

DEFINE_INTERPS
	DECL_INTERP(float2, type_tc);
ENDDEF_INTERPS

DEFINE_VERT_INP
ENDDEF_VERT_INP

BEGIN_VERT_SHADER
	float2 rect_size = RectEnd - RectStart;
	float2 used_splat_map = min(broadcast2(1.0), rect_size / SplatMapSize);

	float2 vert_start;
	vert_start.x = -1;
	vert_start.y = 1;
	float2 vert_end;
	vert_end.x = vert_start.x + used_splat_map.x * 2;
	vert_end.y = vert_start.y - used_splat_map.y * 2;

	if (VERTEX_ID % 2u == 0u) {
		VERT_POS.x = vert_start.x;
		INTERP(type_tc).x = RectStart.x;
	}
	else {
		VERT_POS.x = vert_end.x;
		INTERP(type_tc).x = RectEnd.x;
	}
	if (VERTEX_ID < 2u) {
		VERT_POS.y = vert_start.y;
		INTERP(type_tc).y = RectStart.y;
	}
	else {
		VERT_POS.y = vert_end.y;
		INTERP(type_tc).y = RectEnd.y;
	}
	VERT_POS.z = 1;
	VERT_POS.w = 1;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm8_c1, splat_map0, 0);
#if RT_COUNT > 1
	DECL_FO_RT(unorm8_c1, splat_map1, 1);
#endif
#if RT_COUNT > 2
	DECL_FO_RT(unorm8_c1, splat_map2, 2);
#endif
ENDDEF_FRAG_OUTP

float3 GetType(int2 coords)
{
	float3 res = float3(0, 0, 0);

	uint type = tex2DFetch(TypesMap, coords).x;
	if (uint(Types[0]) == type)
		res.x = 1;
	else if (uint(Types[1]) == type)
		res.y = 1;
	else if (uint(Types[2]) == type)
		res.z = 1;

	return res;
}

BEGIN_FRAG_SHADER
	float3 res = float3(0, 0, 0);
	
	int2 trunc_coords = int2(INTERP(type_tc));

	for (int i = 0; i < Scale; ++i)
		for(int j = 0; j < Scale; ++j)
			res += GetType(trunc_coords + int2(i, j));
	res /= Scale * Scale;
	
	FRAG_OUT(splat_map0) = gvec4(res[0]);
#if RT_COUNT > 1
	FRAG_OUT(splat_map1) = gvec4(res[1]);
#endif
#if RT_COUNT > 2
	FRAG_OUT(splat_map2) = gvec4(res[2]);
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15
	CULL = None;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = TerrainProcess;
#endif

#endif // RT_COUNT > 0