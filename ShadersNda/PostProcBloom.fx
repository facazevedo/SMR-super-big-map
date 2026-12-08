#include "Common.fh"
#include "Tonemap.fh"
#include "PostProcDefinitions.h"

#undef mul

#if defined(PASS_HGAUSS_TINT) || defined(PASS_HGAUSS_LDR)
#	define PASS_HGAUSS
#elif defined(PASS_VGAUSS_ADD) || defined(PASS_VGAUSS_LDR)
#	define PASS_VGAUSS
#endif

#if defined(PASS_BLOOM_OUTPUT_RAW_AUTO_EXPOSURE_SPLIT)
	#define APPLY_BLOOM
	#define OUTPUT_RAW
	#define AUTO_EXPOSURE_SPLIT
#elif defined(PASS_BLOOM_OUTPUT_RAW)
	#define APPLY_BLOOM
	#define OUTPUT_RAW
#elif defined(PASS_BLOOM_AUTO_EXPOSURE_SPLIT)
	#define APPLY_BLOOM
	#define AUTO_EXPOSURE_SPLIT
#elif defined(PASS_BLOOM)
	#define APPLY_BLOOM
#elif defined(PASS_OUTPUT_RAW_AUTO_EXP_SPLIT)
	#define OUTPUT_RAW
	#define AUTO_EXPOSURE_SPLIT
#elif defined(PASS_OUTPUT_RAW)
	#define OUTPUT_RAW
#elif defined(PASS_AUTO_EXP_SPLIT)
	#define AUTO_EXPOSURE_SPLIT
#endif

#if defined(APPLY_BLOOM) || defined(OUTPUT_RAW) || defined(AUTO_EXPOSURE_SPLIT)
#	define PASS_COMPOSE
#endif

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float4, ViewportData) // x=1/rviewport_width, y=1/rviewport_height, z=rviewport_width/rtarget_width, w=rviewport_height/rtarget_height
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(uint, ColorGradingColorimetry)
	DECL_UNIFORM(TBloomParams, BloomParams)

	#if defined(PASS_HGAUSS)
		#if defined(PASS_HGAUSS_TINT)
			DECL_UNIFORM(float3, BlurTint)
		#endif
		DECL_UNIFORM(int, BlurTaps)
		DECL_UNIFORM_ARR(float2, HBlurOffsetsAndWeigths, 256)
	#elif defined(PASS_VGAUSS)
		DECL_UNIFORM(int, BlurTaps)
		DECL_UNIFORM_ARR(float2, VBlurOffsetsAndWeigths, 256) // used to identify horizontal and vertical passes
	#elif defined(PASS_COMPOSE)
		DECL_UNIFORM(TVignetteParams, Vignette)
		DECL_UNIFORM(TChromaticAberration, ChromaticAberration)
		DECL_UNIFORM(TPurkinjeShiftParams, PurkinjeShiftParams)
	#endif
END_CBUFFER

DefineTexture2D(PS, tex0, 0, FLOAT4_FMT);
DefineTexture2D(PS, tex1, 1, FLOAT4_FMT);
DefineTexture2D(PS, tex2, 2, FLOAT4_FMT);

// ---------------------------------------------------------------------------
// BRIGHT PASS, used by the BLOOM
// ---------------------------------------------------------------------------

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

#ifdef PASS_BRIGHT_PASS_AND_DOWN_4X
	float4 BrightPass( float4 color, float exposure )
	{
		float threshold = ACESFilm(BloomParams.Threshold);
		float contrast = BloomParams.Contrast;

		color.xyz = min(float3(100, 100, 100), color.xyz);
		float bloom = max(ACESFilm(exposure*LumLinear(color.xyz)) - threshold, 0.0f) * contrast;
		color.xyz /= max(color.x, color.y, color.z, 0.00001f);

		return float4(color.xyz * bloom, 1.0);
	}

	DEFINE_INTERPS
		DECL_INTERP(float4, off);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		float2 screen = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		INTERP(off) = screen.xyxy + float4((-1.0/4.0)*RenderTargetParams.x, (-1.0/4.0)*RenderTargetParams.y, (1.0/4.0)*RenderTargetParams.x, (1.0/4.0)*RenderTargetParams.y);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float4 offsets = float4(INTERP(off).xy, min(INTERP(off).zw, ViewportData.zw));
		float4 t0 = tex2D(tex0, offsets.xy, LinearClampPS);
		float4 t1 = tex2D(tex0, offsets.zw, LinearClampPS);
		float4 t2 = tex2D(tex0, offsets.zy, LinearClampPS);
		float4 t3 = tex2D(tex0, offsets.xw, LinearClampPS);
		float4 avg = 0.25 * ( t0 + t1 + t2 + t3 );
		float exposure = tex2DFetchLod(tex1, int2(0, 0), 0).x;
		FRAG_OUT(main) = BrightPass( avg, exposure );
	END_FRAG_SHADER
#endif

// ---------------------------------------------------------------------------
//  BLOOM and TONE MAPPING
// ---------------------------------------------------------------------------
#if defined(PASS_COMPOSE)
	DefineTexture3D(PS, ColorGradingLUT, 3, FLOAT3_FMT);

	DEFINE_INTERPS
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
#if defined(OUTPUT_RAW)
		DECL_FO_RT(unorm_r10g10b10a2, raw, 1);
#endif
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float3 fragment = tex2D(tex1, screen, LinearClampPS).xyz;

		float2 pos = CalculateAdjustedTexCoord(FRAG_POS, ViewportData.xy);
		float radius = length((pos  - 0.5) * ChromaticAberration.PosCorrection) / sqrt(0.5);

		if (ChromaticAberration.Intensity > 0.0f)
		{
			float intensity = smoothstep(ChromaticAberration.Start, ChromaticAberration.End, radius);
			intensity *= ChromaticAberration.Intensity;

			// Rec.2020 primaries wavelengths.
			const float PrimaryR = 630.0f;
			const float PrimaryG = 532.0f;
			const float PrimaryB = 467.0f;

			const float offsetG = 0.01f * (PrimaryR - PrimaryG) * intensity;
			const float offsetB = 0.01f * (PrimaryR - PrimaryB) * intensity;

			const float2 dir = normalize(pos - 0.5f) / 2.0f;

			const float2 referenceResolution = float2(2560.0f, 1440.0f);
			const float referenceScale = length(referenceResolution / 2.0f);

			fragment.r = Rec709ToRec2020(fragment).r;
			fragment.g = Rec709ToRec2020(tex2D(tex1, screen + (dir * offsetG) / referenceScale, LinearClampPS).xyz).g;
			fragment.b = Rec709ToRec2020(tex2D(tex1, screen + (dir * offsetB) / referenceScale, LinearClampPS).xyz).b;
			fragment = Rec2020ToRec709(fragment);
		}

		if (PurkinjeShiftParams.Intensity > 0.0f)
		{
			const float4 lmsr = mul(fragment * PurkinjeShiftParams.Scale, PurkinjeShiftParams.LmsrFromRgb);
			const float3 lmsGain = rsqrt(1.0f + lmsr.xyz);
			const float3x3 C = float3x3(
				PurkinjeShiftParams.RgbFromLmsGain0,
				PurkinjeShiftParams.RgbFromLmsGain1,
				PurkinjeShiftParams.RgbFromLmsGain2
			);
			const float3 rgbGain = mul(lmsGain, C) * PurkinjeShiftParams.Intensity / PurkinjeShiftParams.Scale;
			fragment += rgbGain * lmsr.w;
		}

		float exposure = tex2DFetchLod(tex2, int2(0, 0), 0).x*4;

#if defined(AUTO_EXPOSURE_SPLIT)
		if (screen.x > 0.5f)
			exposure = BloomParams.LMGlobalExposure;
#endif

		fragment *= exposure;
#if defined(PASS_BLOOM)
		float3 bloom = tex2D(tex0, screen, LinearClampPS).xyz;
		fragment += bloom * BloomParams.Strength;
#endif

	const uint colorGradingLUTColorGamma = GetColorGradingLUTColorGamma(ColorGradingColorimetry);
#if defined(OUTPUT_RAW)
		FRAG_OUT(raw) = float4(LinearToGamma(fragment, colorGradingLUTColorGamma), 1.0f);
#endif

		float3 gradingLUTSize = float3(tex3DSize(ColorGradingLUT).xyz);
#if IS_SHADER_MODEL(HLSL_5_0)
		// The compiler for HLSL 5 incorrectly returns 0s, but this seems to fix it, don't touch
		gradingLUTSize.x *= gradingLUTSize.x != 0;
#endif

		fragment = LinearToGamma(fragment, colorGradingLUTColorGamma);
		fragment = tex3DLod(ColorGradingLUT, (fragment * (gradingLUTSize - 1.0f) + 0.5f) / gradingLUTSize, 0.0f, TrilinearClampPS);
		fragment = GammaToLinear(fragment, colorGradingLUTColorGamma);

		fragment = ACESFitted(fragment);
		fragment = pow(fragment, Gamma.xyz);

		fragment = Desaturate(fragment, BloomParams.LMDesaturation);

		radius = length((pos  - 0.5) * Vignette.PosCorrection) / sqrt(0.5);

		if (Vignette.TintColor.w > 0.0f)
		{
			float tint_intensity = smoothstep(Vignette.TintStart, Vignette.TintEnd, radius);
			fragment = lerp(fragment, Vignette.TintColor.xyz, tint_intensity * Vignette.TintColor.w);
		}

		if (Vignette.DarkenOpacity > 0.0f)
		{
			float darken_intensity = smoothstep(Vignette.DarkenEnd, Vignette.DarkenStart, radius);
			fragment *= lerp(1.0f, darken_intensity, Vignette.DarkenOpacity);
		}

		FRAG_OUT(main) = gvec4(fragment);
	END_FRAG_SHADER
#endif


// ---------------------------------------------------------------------------
//  GAUSSIAN BLUR, With arbitrary kernel
// ---------------------------------------------------------------------------

#if defined(PASS_HGAUSS) || defined(PASS_VGAUSS)
	DEFINE_INTERPS
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		#if defined(PASS_HGAUSS_LDR) || defined(PASS_VGAUSS_LDR)
			DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
		#else
			DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
		#endif
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		#if defined(PASS_HGAUSS)
			float3 colour = tex2DLod(tex0, screen, 0, LinearClampPS).xyz * HBlurOffsetsAndWeigths[0].y;
		#else
			float3 colour = tex2DLod(tex0, screen, 0, LinearClampPS).xyz * VBlurOffsetsAndWeigths[0].y;
		#endif
		for(int i = 1; i <= BlurTaps; ++i)
		{
			#if defined(PASS_HGAUSS)
				colour += tex2DLod(tex0, float2(min(screen.x + HBlurOffsetsAndWeigths[i][0], ViewportData.z), screen.y), 0, LinearClampPS).xyz * HBlurOffsetsAndWeigths[i][1];
				colour += tex2DLod(tex0, float2(screen.x - HBlurOffsetsAndWeigths[i][0], screen.y), 0, LinearClampPS).xyz * HBlurOffsetsAndWeigths[i][1];
			#else
				colour += tex2DLod(tex0, float2(screen.x, min(screen.y + VBlurOffsetsAndWeigths[i][0], ViewportData.w)), 0, LinearClampPS).xyz * VBlurOffsetsAndWeigths[i][1];
				colour += tex2DLod(tex0, float2(screen.x, screen.y - VBlurOffsetsAndWeigths[i][0]), 0, LinearClampPS).xyz * VBlurOffsetsAndWeigths[i][1];
			#endif
		}
		#if defined(PASS_HGAUSS_TINT)
			colour = colour * BlurTint;
		#endif
		#if defined(PASS_VGAUSS_ADD)
			colour += tex2D(tex1, screen, LinearClampPS).xyz;
		#endif
		FRAG_OUT(main) = gvec4(colour);
	END_FRAG_SHADER 
#endif

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = PostProcess;
#endif