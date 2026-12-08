#include "Common.fh"

DefineTexture2D(PS, SceneCopyMap, 0, FLOAT4_FMT);
DefineTexture2D(PS, FilmGrainNoiseRawMap, 1, FLOAT4_FMT);

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float4, ViewportData)
	DECL_UNIFORM(float4, LinearFilterCoeffsA) // Weights for 4 taps
	DECL_UNIFORM(float4, LinearFilterCoeffsAndOffsets) // Weight for tap under the current pixel and offsets for the 4 taps
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float2 c     = INTERP(tc);
	float4 scene_gamma = Linear2Gamma(tex2D(SceneCopyMap, c, LinearClampPS)); // linear (sRGB SRV decodes on read)

	float2 tc0 = INTERP(tc);

	// 4-tap bilinear blur (+ point-sampled center) softens / enlarges the grain. Weights and tap
	// offsets are derived in C from the repurposed FilmGrain "Size" param; weights sum to 1, so the
	// already zero-mean Lag-2 AR noise stays zero-mean. At Size 0 the offsets vanish -> crisp grain.
	float2 fo = LinearFilterCoeffsAndOffsets.yz;
	float noise0 =
		LinearFilterCoeffsAndOffsets.x * tex2D(FilmGrainNoiseRawMap, tc0,                        PointRepeatPS ).r +
		LinearFilterCoeffsA.x          * tex2D(FilmGrainNoiseRawMap, tc0 + float2( fo.x,  fo.y), LinearRepeatPS).r +
		LinearFilterCoeffsA.y          * tex2D(FilmGrainNoiseRawMap, tc0 + float2(-fo.x,  fo.y), LinearRepeatPS).r +
		LinearFilterCoeffsA.z          * tex2D(FilmGrainNoiseRawMap, tc0 + float2( fo.x, -fo.y), LinearRepeatPS).r +
		LinearFilterCoeffsA.w          * tex2D(FilmGrainNoiseRawMap, tc0 + float2(-fo.x, -fo.y), LinearRepeatPS).r;

	float3 grain = float3(noise0, noise0, noise0) * 2.0f - broadcast3(1.0f);
	
	float strength = FilmGrainStrength * 0.5f;

	float luma = saturate(LumLinear(scene_gamma.rgb));
	float t = luma * 7.0f;
	int   i = min((int)floor(t), 6);
	float f = t - (float)i;
	float ys[8] = {
		FilmGrainLumCurveY0.x, FilmGrainLumCurveY0.y, FilmGrainLumCurveY0.z, FilmGrainLumCurveY0.w,
		FilmGrainLumCurveY1.x, FilmGrainLumCurveY1.y, FilmGrainLumCurveY1.z, FilmGrainLumCurveY1.w,
	};
	float lumBasedMultiplier = lerp(ys[i], ys[i + 1], f);
	scene_gamma.rgb = saturate(scene_gamma.rgb + grain * strength * lumBasedMultiplier);

	FRAG_OUT(main) = Gamma2Linear(scene_gamma);

	// Debug visualizations for authoring noise settings, driven by the lightmodel Film Grain debug mode.
	if (FilmGrainDebugMode == 1)
		FRAG_OUT(main).xyz = float3(1,1,1) * RemapValue(grain.x, -1.0f, 1.0f, 0.0f, 1.0f);
	else if (FilmGrainDebugMode == 2)
		FRAG_OUT(main).xyz = float3(1,1,1) * lumBasedMultiplier;

END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = PostProcess;
#endif
