#include "Common.fh"

#define FXAA_PC 1

#ifdef GLSL
	#define FXAA_GLSL_130 1
#elif defined(PSSL)
	#define FXAA_HLSL_5 1
	#define SampleLevel SampleLOD
#elif defined(HLSL)
	#define FXAA_HLSL_4 1
#endif
#define FXAA_GREEN_AS_LUMA 1

#if defined(HLSL) // https://www.gamedev.net/topic/641457-error-x4000-use-of-potentially-uninitialized-variable-how-to-fix/
	#pragma warning(disable : 4000) // The return false generates bogus warning X4000 that can't be prevented in any way
	#include "Fxaa13.fh"
	#pragma warning(enable : 4000)
#else
	#include "Fxaa13.fh"
#endif

#if defined(HLSL) || defined(PSSL)
	FxaaTex CreateFXAATex(Texture2D tex, SamplerState ts) { FxaaTex fxaa_tex = { ts, tex }; return fxaa_tex; }
	#define HG_FXAA_TEX(tex) CreateFXAATex(tex, LinearClampPS)
#elif defined(GLSL)
	#define HG_FXAA_TEX(tex) getSampler(tex, LinearClampPS)
#endif

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float4, ViewportData) // x=1/rviewport_width, y=1/rviewport_height, z=rviewport_width/rtarget_width, w=rviewport_height/rtarget_height
	DECL_UNIFORM(float4, FxaaParams)
	DECL_UNIFORM(float2, RenderTargetParams)
END_CBUFFER

DefineTexture2D(PS, tex0, 0, FLOAT4_FMT);

#define SceneMap			tex0

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float4, tc1);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
	INTERP(tc1) = INTERP(tc).xyxy + float4(-0.5*RenderTargetParams.xy, 0.5*RenderTargetParams.xy);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float2 params = FxaaParams.xy;

	FRAG_OUT(main) = FxaaPixelShader(
							INTERP(tc), //pos
							INTERP(tc1), //fxaaConsolePosPos
							HG_FXAA_TEX(SceneMap), //tex
							HG_FXAA_TEX(SceneMap), // unused - fxaaConsole360TexExpBiasNegOne
							HG_FXAA_TEX(SceneMap), // unused - fxaaConsole360TexExpBiasNegTwo
							0.5*params, //fxaaQualityRcpFrame
							float4(-0.25*params, 0.25*params), //fxaaConsoleRcpFrameOpt
							float4(-params, params), //fxaaConsoleRcpFrameOpt2
							float4(4.0*params, -2.0*params),
							0.75, //fxaaQualitySubpix
							0.166, //fxaaQualityEdgeThreshold
							0.0833, //fxaaQualityEdgeThresholdMin
							8.0, //fxaaConsoleEdgeSharpness
							0.125, //fxaaConsoleEdgeThreshold
							0.05, //fxaaConsoleEdgeThresholdMin
							float4(0, 0, 0, 0)
							);

END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = PostProcess;
#endif