#include "Common.fh"

#if !defined(PASS_SHOW_IDS)

DefineTexture2D(CS, GBuffer0, 0, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, DepthMap, 1, FLOAT_FMT);

DefineRWTexture2D(Picks, 0, FLOAT4_FMT, PROJ_GB0_RT_FMT, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(uint2, Coords)
	DECL_UNIFORM(uint2, HalfWidth)
	DECL_UNIFORM(uint, Pick)
END_CBUFFER

BEGIN_COMPUTE_SHADER(9, 9, 1)
	float4 id = broadcast4(0.0f);
	uint2 modCoords = Coords + GROUP_THREAD_ID.xy - HalfWidth;

	if (!IsSkyDepth(tex2DFetch(DepthMap, Coords)))
		id = tex2DFetch(GBuffer0, modCoords);
	RW_textureStore(Picks, int2(GROUP_THREAD_ID.xy), id);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_SHOW_IDS)

DefineTexture2D(PS,  PreciseSelectionIDs, 0, FLOAT4_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(int, MaxID)
	DECL_UNIFORM(uint, Bits)
END_CBUFFER

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
	int id = int(tex2D(PreciseSelectionIDs, screen, PointClampPS).w * 255);
	float gray_shade = (id & Bits) / float(MaxID);
	FRAG_OUT(main) = broadcast4(gray_shade);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif