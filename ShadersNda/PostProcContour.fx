#include "Common.fh"
#include "PostProcDefinitions.h"

#if defined(PASS_CONTOUR_INNER_MOTION_DATA)
	#define MOTION_DATA
#endif

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(TContourInnerParams, ContourInnerParams)
END_CBUFFER

#define FillerColor UnpackBGRA(ContourInnerParams.FillerColor)
#define ContourColor UnpackBGRA(ContourInnerParams.ContourColor)
#define GrainStrength UnpackBGRA_R(ContourInnerParams.GrainAndAberration)
#define AberrationShift (UnpackBGRA_G(ContourInnerParams.GrainAndAberration) * 255.0f)
#define AberrationStrength UnpackBGRA_B(ContourInnerParams.GrainAndAberration)
#define EffectStrength UnpackBGRA_R(ContourInnerParams.Misc)
#define InterlacingStrength UnpackBGRA_G(ContourInnerParams.Misc)

DefineTexture2D(PS, SceneDepth, 0, FLOAT_FMT);
DefineTexture2D(PS, ContourInnerDepth, 1, FLOAT_FMT);
DefineTexture2D(PS, SceneCopyMap, 2, FLOAT3_FMT);

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
	#if defined(MOTION_DATA)
		DECL_FO_RT(unorm8_c1, reactive_mask, 1);
		DECL_FO_RT(unorm8_c1, transparent_mask, 2);
	#endif
ENDDEF_FRAG_OUTP

float GrainRand(float2 uv)
{
	float a  = 12.9898f;
	float b  = 78.233f;
	float c  = 43758.5453f;
	float dt = dot(uv.xy, float2(a, b));
	float sn = mod(dt, PI);
	return frac(sin(sn) * c + AnimTime * 4.0f * 0.05);
}

float3 FilmGrain(float2 uv)
{
	return float3(
		GrainRand(uv),
		GrainRand(uv + 1.0),
		GrainRand(uv + 2.0)
	);
}

BEGIN_FRAG_SHADER
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
	float mainDepth = tex2D(ContourInnerDepth, screen, LinearClampPS).x;

	float3 sceneColor = tex2DFetch(SceneCopyMap, int2(FRAG_POS)).xyz;
	float sceneDepth = tex2DFetch(SceneDepth, int2(FRAG_POS)).x;

	BRANCH
	if (IsSkyDepth(mainDepth) || mainDepth <= sceneDepth)
	{
		FRAG_OUT(main).xyz = sceneColor;
		FRAG_OUT(main).w = 1.0f;
		#if defined(MOTION_DATA)
			FRAG_OUT(reactive_mask) = broadcast4(0.0);
			FRAG_OUT(transparent_mask) = broadcast4(0.0);
		#endif
		FRAG_RETURN;
	}

	mainDepth = LinearizeDepth(mainDepth);
	float2 kernelSizeInMeters = mainDepth * ScreenTexelSizeInMeters / FrustumNearZ;

	float4 kernel = float4(
		LinearizeDepth(tex2DOffset(ContourInnerDepth, screen, int2(-1,  0), LinearClampPS).x),
		LinearizeDepth(tex2DOffset(ContourInnerDepth, screen, int2( 0, -1), LinearClampPS).x),
		LinearizeDepth(tex2DOffset(ContourInnerDepth, screen, int2( 1,  0), LinearClampPS).x),
		LinearizeDepth(tex2DOffset(ContourInnerDepth, screen, int2( 0,  1), LinearClampPS).x)
	);

	float3 bottomRightNormal = normalize(
		cross(
			float3(kernelSizeInMeters.x, 0.0f, mainDepth - kernel[2]),
			float3(0.0f, kernelSizeInMeters.y, mainDepth - kernel[3])
		)
	);
	float3 topLeftNormal = normalize(
		cross(
			float3(kernelSizeInMeters.x, 0.0f, kernel[0] - mainDepth),
			float3(0.0f, kernelSizeInMeters.y, kernel[1] - mainDepth)
		)
	);

	float reactivity = 0;
	if (all(notEqual(kernel, broadcast4(FrustumFarZ))) && dot(bottomRightNormal, topLeftNormal) > 0.99f)
	{
		FRAG_OUT(main) = FillerColor;
		float3 crtTVDefects = float3(
			lerp(sceneColor.x, tex2DFetch(SceneCopyMap, int2(FRAG_POS.x - AberrationShift, FRAG_POS.y)).x, AberrationStrength),
			sceneColor.y,
			lerp(sceneColor.z, tex2DFetch(SceneCopyMap, int2(FRAG_POS.x + AberrationShift, FRAG_POS.y)).z, AberrationStrength)
		);
		crtTVDefects = lerp(crtTVDefects, crtTVDefects * FilmGrain(screen), GrainStrength);

		float interlaced =
			(uint(FRAG_POS.y) / 2) % 3u == 0u ? InterlacingStrength : 0.0f;
		crtTVDefects = lerp(crtTVDefects, sceneColor, interlaced);

		reactivity = FRAG_OUT(main).w * interlaced;
		FRAG_OUT(main).xyz = lerp(crtTVDefects, crtTVDefects * FRAG_OUT(main).xyz, FRAG_OUT(main).w);
		FRAG_OUT(main).w = 1.0f;
	}
	else
	{
		reactivity = 1.0f;
		FRAG_OUT(main) = ContourColor;
	}

	FRAG_OUT(main).xyz = lerp(sceneColor, FRAG_OUT(main).xyz, FRAG_OUT(main).w * EffectStrength);
	#if defined(MOTION_DATA)
		FRAG_OUT(reactive_mask) = broadcast4(reactivity * PostProcMotionReactivity);
		FRAG_OUT(transparent_mask) = broadcast4(reactivity * PostProcMotionReactivity);
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	BLEND = False;
	DEPTH = False;
	STENCIL = False;
	WRITE_MASK = 15;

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

	SLOTS_LAYOUT = PostProcess;
#endif