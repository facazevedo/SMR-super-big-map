#include "Common.fh"

DEFINE_INTERPS
ENDDEF_INTERPS

DEFINE_VERT_INP
ENDDEF_VERT_INP

DefineTexture2D(PS, HeightMap, 0, UINT_FMT);

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm8_c2, norm, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const int2 srcLastIndex = tex2DSize(HeightMap).xy - 1;
	const int2 srcPosition = int2(FRAG_POS);

	float height;
	height = tex2DFetch(HeightMap, srcPosition + int2(0, srcPosition.y < srcLastIndex.y)) * TerrainHeightScale;
	const float3 n = float3(0, TerrainScale, height);
	height = tex2DFetch(HeightMap, srcPosition - int2(0, srcPosition.y > 0)) * TerrainHeightScale;
	const float3 s = float3(0, -TerrainScale, height);
	height = tex2DFetch(HeightMap, srcPosition + int2(srcPosition.x < srcLastIndex.x, 0)) * TerrainHeightScale;
	const float3 e = float3(TerrainScale, 0, height);
	height = tex2DFetch(HeightMap, srcPosition - int2(srcPosition.x > 0, 0)) * TerrainHeightScale;
	const float3 w = float3(-TerrainScale, 0, height);

	float3 ns = n - s;
	float3 ew = e - w;
	float3 norm = (normalize(cross(ew, ns)) + float3(1, 1, 1)) / 2;

	FRAG_OUT(norm) = gvec4(norm.xy);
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
