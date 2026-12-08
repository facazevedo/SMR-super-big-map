#include "Common.fh"

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
DECL_UNIFORM(float4, ViewportData) // x=1/rviewport_width, y=1/rviewport_height, z=rviewport_width/rtarget_width, w=rviewport_height/rtarget_height
DECL_UNIFORM(float4, SmaaParams)
DECL_UNIFORM(float2, RenderTargetParams)
END_CBUFFER

#define SMAA_RT_METRICS SmaaParams
#define SMAA_PRESET_ULTRA 1

#define SMAA_CUSTOM_SL
#define SMAATexture2D(tex) RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) tex
#define SMAATexturePass2D(tex) TEXTURE_ARG(tex)
#define SMAASampleLevelZero(tex, coord) tex2DLod(tex, coord, 0.0f, LinearClampPS)
#define SMAASampleLevelZeroPoint(tex, coord) tex2DLodOffset(tex, coord, 0.0f, offset, PointClampPS)
#define SMAASampleLevelZeroOffset(tex, coord, offset) tex2DLodOffset(tex, coord, 0.0f, offset, LinearClampPS)
#define SMAASample(tex, coord) tex2D(tex, coord, LinearClampPS)
#define SMAASamplePoint(tex, coord) tex2D(tex, coord, PointClampPS)
#define SMAASampleOffset(tex, coord, offset) tex2DLodOffset(tex, coord, 0.0f, offset, LinearClampPS)
#define SMAA_FLATTEN FLATTEN
#define SMAA_BRANCH BRANCH
#define SMAAGather(tex, coord) tex2DGatherRed(tex, coord, LinearClampPS)

#if defined(PSSL)
#	pragma warning(disable : 8201) // Variable is potentially being used uninitialized.
#endif

#include "SMAA.fh"

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

#define CommonVSPart \
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f); \
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;

void Explode(float4 arr[3], out float4 o0, out float4 o1, out float4 o2) {
	o0 = arr[0]; o1 = arr[1]; o2 = arr[2];
}

#ifdef PASS_EDGE_DETECTION
	DEFINE_FRAG_OUTP
		DECL_FO_RT(unorm8_c2, main, 0);
	ENDDEF_FRAG_OUTP

	#define screen tex0

	DefineTexture2D(PS, screen, 0, FLOAT4_FMT);

	DEFINE_INTERPS
		DECL_INTERP(float2, tc);
		DECL_INTERP(float4, offset0);
		DECL_INTERP(float4, offset1);
		DECL_INTERP(float4, offset2);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		CommonVSPart;
		float4 offset[3];
		SMAAEdgeDetectionVS(INTERP(tc), offset);
		Explode(offset, INTERP(offset0), INTERP(offset1), INTERP(offset2));
	END_VERT_SHADER

	BEGIN_FRAG_SHADER
		float4 offset[3] = {
			INTERP(offset0), INTERP(offset1), INTERP(offset2)
		};

		float2 c = SMAALumaEdgeDetectionPS(
			INTERP(tc),
			offset,
			SMAATexturePass2D(screen)
		);
		FRAG_OUT(main) = float4(c, 0.0, 0.0);
	END_FRAG_SHADER
#endif

#ifdef PASS_BLENDING_WEIGHT_CALC
	DEFINE_FRAG_OUTP
		DECL_FO_RT(unorm8_c4, main, 0);
	ENDDEF_FRAG_OUTP

	#define edgesTex tex0
	#define searchTex tex1
	#define areaTex tex2

	DefineTexture2D(PS, edgesTex, 0, FLOAT4_FMT);
	DefineTexture2D(PS, searchTex, 1, FLOAT4_FMT);
	DefineTexture2D(PS, areaTex, 2, FLOAT4_FMT);

	DEFINE_INTERPS
		DECL_INTERP(float2, tc);
		DECL_INTERP(float4, offset0);
		DECL_INTERP(float4, offset1);
		DECL_INTERP(float4, offset2);
		DECL_INTERP(float2, pixcoord);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		CommonVSPart;
		float4 offset[3];
		SMAABlendingWeightCalculationVS(INTERP(tc), INTERP(pixcoord), offset);
		Explode(offset, INTERP(offset0), INTERP(offset1), INTERP(offset2));
	END_VERT_SHADER

	BEGIN_FRAG_SHADER
		float4 offset[3] = {
			INTERP(offset0), INTERP(offset1), INTERP(offset2)
		};
		FRAG_OUT(main) = SMAABlendingWeightCalculationPS(
			INTERP(tc),
			INTERP(pixcoord),
			offset,
			SMAATexturePass2D(edgesTex),
			SMAATexturePass2D(areaTex),
			SMAATexturePass2D(searchTex),
			float4(0.0f, 0.0f, 0.0f, 0.0f) // subsampleIndices for SMAA1x
			);
	END_FRAG_SHADER
#endif

#ifdef PASS_NEIGHBORHOOD_BLENDING
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
	ENDDEF_FRAG_OUTP

	#define screen tex0
	#define blendTex tex1

	DefineTexture2D(PS, screen, 0, FLOAT4_FMT);
	DefineTexture2D(PS, blendTex, 1, FLOAT4_FMT);
	
	DEFINE_INTERPS
		DECL_INTERP(float2, tc);
		DECL_INTERP(float4, offset);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		CommonVSPart;
		SMAANeighborhoodBlendingVS(INTERP(tc), INTERP(offset));
	END_VERT_SHADER

	BEGIN_FRAG_SHADER
		float4 c = SMAANeighborhoodBlendingPS(
			INTERP(tc),
			INTERP(offset),
			SMAATexturePass2D(screen),
			SMAATexturePass2D(blendTex)
		);
		FRAG_OUT(main) = c;
	END_FRAG_SHADER
#endif

#ifdef RENDER_STATE
	WRITE_MASK = 15;
	SLOTS_LAYOUT = PostProcess;
#endif