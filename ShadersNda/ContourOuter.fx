#include "Common.fh"

#define BitMask BIT_MASK(PROJ_CONTOUR_OUTER_ID_BITS)
#define BitShift 4u

#define TileShift 3
#define TileSize (1 << TileShift)

uint UnpackID(uint bits)
{
	return (bits >> BitShift) & BitMask;
}

#if defined(PASS_TILES)

DefineTexture2D(CS, OutlineIDs, 0, UINT2_FMT);
DefineRWTexture2D(TileIDs, 0, UINT_FMT, uint32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int2 tileMaxCoord = int2(tex2DSize(TileIDs)) - int2(1, 1);
	if (any(greaterThan(DISPATCH_THREAD_ID.xy, uint2(tileMaxCoord))))
		return;

	const int2 maxCoord = int2(tex2DSize(OutlineIDs).xy) - int2(1, 1);
	const int2 base = int2(DISPATCH_THREAD_ID.xy) * TileSize;

	uint tileID = 0u;
	for (int v = 0; v < TileSize; ++v)
	{
		for (int u = 0; u < TileSize; ++u)
		{
			const int2 coord = min(base + int2(u, v), maxCoord);
			tileID = max(tileID, UnpackID(tex2DFetch(OutlineIDs, coord).y));
		}
	}

	RW_textureStore(TileIDs, int2(DISPATCH_THREAD_ID.xy), tileID);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#else

#if defined(PASS_APPLY_MOTION)
	#define MOTION_DATA
#endif

struct TParamsID
{
	uint Size;
	uint Color;
	uint IsBlendOverlay;
	float BlinkPeriod;
	float FadeoutRate;
};

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, MaxSize)
	DECL_UNIFORM_ARR(TParamsID, ParamsPerID, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineTexture2D(PS, OutlineIDs, 0, UINT2_FMT);
DefineTexture2D(PS, OutputCopy, 1, FLOAT3_FMT);
DefineTexture2D(PS, TileIDs, 2, UINT_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, color, 0);
	#if defined(MOTION_DATA)
		DECL_FO_RT(unorm8_c1, reactive_mask, 1);
		DECL_FO_RT(unorm8_c1, transparent_mask, 2);
	#endif
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const int2 pos = int2(FRAG_POS);
	const int2 maxCoord = int2(tex2DSize(OutlineIDs).xy) - int2(1, 1);
	const uint originalID = UnpackID(tex2DFetch(OutlineIDs, pos).y);

	const int2 tileMaxCoord = int2(tex2DSize(TileIDs).xy) - int2(1, 1);
	const int2 t0 = clamp((pos - MaxSize) >> TileShift, int2(0, 0), tileMaxCoord);
	const int2 t1 = clamp((pos + MaxSize) >> TileShift, int2(0, 0), tileMaxCoord);

	uint tileID = tex2DFetch(TileIDs, t0).x;
	tileID = max(tileID, tex2DFetch(TileIDs, int2(t1.x, t0.y)).x);
	tileID = max(tileID, tex2DFetch(TileIDs, int2(t0.x, t1.y)).x);
	tileID = max(tileID, tex2DFetch(TileIDs, t1).x);

	if (tileID <= originalID) DISCARD;

	uint bestDist = ~0u;
	uint outlineID = 0u;

	for (int v = -MaxSize; v <= MaxSize; ++v)
	{
		for (int u = -MaxSize; u <= MaxSize; ++u)
		{
			const int2 sampleCoord = clamp(pos + int2(u, v), int2(0, 0), maxCoord);
			const uint sampleID = UnpackID(tex2DFetch(OutlineIDs, sampleCoord).y);
			if (sampleID <= originalID)
				continue;

			const int2 diff = pos - sampleCoord;
			const uint dist = uint(dot(diff, diff));
			if (dist < bestDist)
			{
				bestDist = dist;
				outlineID = sampleID;
			}
		}
	}

	if (bestDist > Square(ParamsPerID[outlineID].Size)) DISCARD;

	FRAG_OUT(color) = UnpackBGRA(ParamsPerID[outlineID].Color);

	BRANCH
	if (ParamsPerID[outlineID].IsBlendOverlay != 0)
	{
		FRAG_OUT(color).xyz = Overlay(
			tex2DFetch(OutputCopy, pos).xyz,
			FRAG_OUT(color).xyz
		);
	}

	BRANCH
	if (ParamsPerID[outlineID].FadeoutRate >= 1.0f)
	{
		float outlineSize = ParamsPerID[outlineID].Size;
		outlineSize *= abs(cos(GameTime * ParamsPerID[outlineID].BlinkPeriod));

		// Smooth step like curve courtesy of:
		// https://math.stackexchange.com/a/1754900
		float fadeout = RemapValue(sqrt(float(bestDist)), outlineSize, 0.0f, 0.0f, 1.0f);
		FRAG_OUT(color).a *= 1.0f - pow(1.0f - fadeout, ParamsPerID[outlineID].FadeoutRate);
	}

	#if defined(MOTION_DATA)
		float react = FRAG_OUT(color).w * PostProcMotionReactivity;
		FRAG_OUT(reactive_mask) = gvec4(react);
		FRAG_OUT(transparent_mask) = gvec4(react);
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	CULL = None;
	STENCIL = False;
	WRITE_MASK = 15;

	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;

#if defined(MOTION_DATA)
	BLEND_RT1 = True;
	BLEND_SRC_RT1 = One;
	BLEND_DST_RT1 = One;
	BLEND_FUNC_RT1 = Add;
	WRITE_MASK_RT1 = 1;

	BLEND_RT2 = True;
	BLEND_SRC_RT2 = One;
	BLEND_DST_RT2 = One;
	BLEND_FUNC_RT2 = Add;
	WRITE_MASK_RT2 = 1;
#endif

	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif