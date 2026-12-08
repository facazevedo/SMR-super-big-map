#include "Common.fh"
#include "GBufferUtils.fh"

#define WAVE_SIZE 64
#define SAMPLE_COUNT 60
#define HARD_SHADOW_SAMPLES 4
#define FADE_OUT_SAMPLES 8

#if defined(PSSL)
#	define RWTexture2D RW_Texture2D
#	define WaveGetLaneCount wave::GetLaneCount
#	define WaveActiveAnyTrue wave::AllActiveLanes
#	define SampleLevel SampleLOD
#endif

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, LightCoordinate)
	DECL_UNIFORM(int2, WaveOffset)
	DECL_UNIFORM(float2, DepthLinearizationParams)
	DECL_UNIFORM(uint, IgnoreEdgePixelsFlag)
	DECL_UNIFORM(float, SurfaceThicknessParam)
	DECL_UNIFORM(float, BilinearThresholdParam)
END_CBUFFER

DefineSampler(CS, PointBorderSampler, 6);
DefineTexture2D(CS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(CS, GBuffer0, 1, SRV_FMT(PROJ_GB0_RT_FMT));
DefineRWTexture2D(ContactShadowMap, 0, UNORM_FMT, unorm8_c1, NON_COHERENT);

#define USE_CUSTOM_DEPTH_SAMPLING 1

void CustomDepthSample(out float depth, out bool cast_shadow, float2 tc)
{
	uint2 texSize = tex2DSize(GBuffer0).xy;
	uint2 pixOffs = clamp(uint2(tc * texSize), uint2(0, 0), texSize);
	
	MaterialData material_data;
	DecodeGBuffer0(tex2DFetch(GBuffer0, pixOffs), material_data);

	cast_shadow = !material_data.is_disable_contact_shadows;
	depth = tex2DLod(DepthMap, tc, 0, PointBorderSamplerCS);
#if defined(DEPTH_DISPLACEMENT)
	depth = LinearizeDepth(depth, DepthLinearizationParams);
	depth = DelinearizeDepth(depth - material_data.depth_displacement, DepthLinearizationParams);
#endif // defined(DEPTH_DISPLACEMENT)
}

#include "bend_sss_gpu.h"

// Keep in sync with EContactShadowDebugMode in hrContactShadow.cpp
#define DEBUG_MODE_NONE 0
#define DEBUG_MODE_EDGE_MASK 1
#define DEBUG_MODE_THREAD_INDEX 2
#define DEBUG_MODE_WAVE_INDEX 3

#if !defined(DEBUG_MODE)
#	define DEBUG_MODE DEBUG_MODE_NONE
#endif

BEGIN_COMPUTE_SHADER(WAVE_SIZE, 1, 1)
	DispatchParameters dispatchParameters;
	
	dispatchParameters.SetDefaults();
	dispatchParameters.FarDepthValue = 0.0f;
	dispatchParameters.NearDepthValue = 1.0f;
	dispatchParameters.IgnoreEdgePixels = IgnoreEdgePixelsFlag != 0;
	dispatchParameters.SurfaceThickness = SurfaceThicknessParam;
	dispatchParameters.BilinearThreshold = BilinearThresholdParam;

#if DEBUG_MODE == DEBUG_MODE_EDGE_MASK
	dispatchParameters.DebugOutputEdgeMask = true;
#elif DEBUG_MODE == DEBUG_MODE_THREAD_INDEX
	dispatchParameters.DebugOutputThreadIndex = true;
#elif DEBUG_MODE == DEBUG_MODE_WAVE_INDEX
	dispatchParameters.DebugOutputWaveIndex = true;
#endif

	UNROLL_LOOP
	for (int i = 0; i < 4; ++i) {
		dispatchParameters.LightCoordinate[i] = LightCoordinate[i];
	}

	dispatchParameters.WaveOffset = WaveOffset;
	dispatchParameters.InvDepthTextureSize = 1.0 / (tex2DSize(DepthMap).xy);

	dispatchParameters.DepthTexture = DepthMap;
	dispatchParameters.OutputTexture = ContactShadowMap;
	dispatchParameters.PointBorderSampler = PointBorderSamplerCS;

	WriteScreenSpaceShadow(dispatchParameters, DISPATCH_GROUP_ID, GROUP_THREAD_ID.x);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = ContactShadows;
#endif