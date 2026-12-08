#include "Common.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, HeightmapSize)
	DECL_UNIFORM(int, HeightmapSampleMip)
	DECL_UNIFORM(int, HeightmapWriteMip)
END_CBUFFER

DefineTexture2D(PS, NormalMap, 0, FLOAT2_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

DEFINE_VERT_INP
ENDDEF_VERT_INP

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm8_c2, normal, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const int2 srcLastIndex = tex2DSize(NormalMap).xy - 1;
	const int2 srcOffset = int2(FRAG_POS) * 2;

	float3 final_normal = float3(0, 0, 0);
	UNROLL_LOOP
	for (int y = 0; y < 2; ++y)
	{
		UNROLL_LOOP
		for (int x = 0; x < 2; ++x)
		{
			const int2 pos = min(srcOffset + int2(x, y), srcLastIndex);
			const float3 curr_normal = DecodeCompressedNormal(
				tex2DFetch(NormalMap, pos)
			);
			final_normal += curr_normal;
		}
	}
	
	FRAG_OUT(normal) = gvec4((normalize(final_normal) + float3(1, 1, 1)) / 2.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 3;
	CULL = None;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = MiscGraphics;
#endif
