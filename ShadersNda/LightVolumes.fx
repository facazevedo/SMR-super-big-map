#define RESOURCE_REGISTERS
#define regLightsCB          3

#include "Common.fh"
#include "GBufferUtils.fh"
#include "Lights.fh"

DefineTexture3D(PS, LightsClusterPS, 0, UINT2_FMT);
DefineTexture2D(PS, LightsIndexPS, 1, UINT_FMT);
DefineTexture2D(PS, DepthMap, 2, FLOAT4_FMT);

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(uint8_c4, GBuffer3, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	float linear_depth = LinearizeDepth(depth);
	if (IsSkyDepth(depth))
		DISCARD;

	float3 nnV = INTERP(view) * linear_depth;
	float3 wpos = EyePosWorld + nnV;

	int3 cluster = GetClusterPos(linear_depth, FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
	float is_exterior = ComputeIsExterior(wpos, cluster, LightsClusterPS, LightsIndexPS);

	FRAG_OUT(GBuffer3) = uint4(0, 0, 0, uint(is_exterior < 0.5f) << 2u);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
#if defined(APPLY_DEBUG)
	BLEND = True;
	BLEND_SRC = One;
	BLEND_DST = Zero;
	BLEND_FUNC = Add;
#else
	BLEND = False;
	LOGIC_OP_ENABLE = True;
	LOGIC_OP = Xor;
#endif
	WRITE_MASK = 8;
	SLOTS_LAYOUT = MiscGraphics;
#endif