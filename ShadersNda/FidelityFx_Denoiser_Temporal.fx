#include "Common.fh"
#include "GBufferUtils.fh"

#define FFX_DNSR_GLOSSY_ROUGHNESS_THRESHOLD GlossyThreshold
#define FFX_DNSR_MIRROR_ROUGHNESS_THRESHOLD MirrorThreshold

BEGIN_CBUFFER(DenoiserResolveTemporalParams, 0)
	DECL_UNIFORM(uint2,		ReflectionSize)
	DECL_UNIFORM(float2,	InvReflectionSize)
	DECL_UNIFORM(float,		HistoryClipWeight)
	DECL_UNIFORM(float,		_pad)
END_CBUFFER

//prefiltered radiance from Prefilter pass (rgb=radiance, a=variance)
DefineTexture2D(CS, PrefilteredRadiance,	0, FLOAT4_FMT);
DefineTexture2D(CS, DepthBuffer,			1, FLOAT_FMT); // raw hardware depth
//
DefineTexture2D(CS, GBuffer0Map,			2, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, GBuffer2Map,			3, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3Map,			4, SRV_FMT(PROJ_GB3_RT_FMT));

DefineTexture2D(CS, SampleCountCurrent,		5, FLOAT_FMT);
DefineTexture2D(CS, ReprojectedRadiance,	6, FLOAT3_FMT);
DefineTexture2D(CS, AverageRadiance,		7, FLOAT3_FMT);

DefineRWTexture2D(ReflectionOutput,	0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture2D(RadianceHistory,	1, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture2D(NormalHistory,	2, FLOAT4_FMT, float16_c4, NON_COHERENT);
DefineRWTexture2D(DepthHistory,		3, FLOAT_FMT, float32_c1, NON_COHERENT);
DefineRWTexture2D(RoughnessHistory,	4, FLOAT_FMT, float16_c1, NON_COHERENT);

#include "FidelityFx_Denoiser_Common.fh"

min16float3 FFX_DNSR_Reflections_SampleAverageRadiance(float2 uv)
{ return (min16float3)tex2DLod(AverageRadiance, uv, 0, LinearClampCS).xyz; }

min16float3 FFX_DNSR_Reflections_LoadRadiance(int2 dispatchThreadId)
{ return (min16float3)tex2DFetch(PrefilteredRadiance, dispatchThreadId).xyz;}

min16float FFX_DNSR_Reflections_LoadVariance(int2 dispatchThreadId)
{ return (min16float)tex2DFetch(PrefilteredRadiance, dispatchThreadId).w; }

min16float FFX_DNSR_Reflections_LoadNumSamples(int2 dispatchThreadId)
{ return (min16float)tex2DFetch(SampleCountCurrent, dispatchThreadId).x; }

min16float3 FFX_DNSR_Reflections_LoadRadianceReprojected(int2 dispatchThreadId)
{ return (min16float3)tex2DFetch(ReprojectedRadiance, dispatchThreadId).xyz; }

void FFX_DNSR_Reflections_StoreTemporalAccumulation(int2 dispatchThreadId, min16float3 radiance, min16float variance)
{
	float3 val = (float3)radiance;
	// Final SSR output and radiance history share the same accumulated value
	RW_textureStore(ReflectionOutput, dispatchThreadId, val);
	RW_textureStore(RadianceHistory,  dispatchThreadId, val);

	// Write current-frame surface data to history for next frame's reprojection
	float3 world_normal = DecodeWorldSpaceNormal(dispatchThreadId);

	float2 uv = (float2(dispatchThreadId) + 0.5f) / float2(ReflectionSize);
	RW_textureStore(NormalHistory,		dispatchThreadId, float4(world_normal, 0.0));
	RW_textureStore(DepthHistory,		dispatchThreadId, tex2DLod(DepthBuffer, uv, 0, PointClampCS).x);
	RW_textureStore(RoughnessHistory,	dispatchThreadId, tex2DLod(GBuffer2Map, uv, 0, LinearClampCS).x);
}

#if defined(PSSL)
#pragma warning(disable: 3207) // unrecognized pragma 'dxc' (the lines below)
#pragma warning(disable: 6921) // implicit int/uint conversion  — mirrors DXC -Wconversion
#pragma warning(disable: 6928) // implicit precision loss (float→half)
#pragma warning(disable: 6923) // vector type narrowing
#pragma warning(disable: 4200) // variable shadowing
#pragma warning(disable: 6407) // not all control paths return
#endif

#pragma dxc diagnostic push
#pragma dxc diagnostic ignored "-Wambig-lit-shift"
#pragma dxc diagnostic ignored "-Wconversion"
#include "ffx_denoiser_reflections_resolve_temporal.h"
#pragma dxc diagnostic pop


BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 dispatch_thread_id = int2(DISPATCH_THREAD_ID.xy);
	int2 group_thread_id    = int2(GROUP_THREAD_ID.xy);

	if (any(greaterThanEqual(uint2(dispatch_thread_id), ReflectionSize)))
		return;

	FFX_DNSR_Reflections_ResolveTemporal(
		dispatch_thread_id,
		group_thread_id,
		ReflectionSize,
		InvReflectionSize,
		HistoryClipWeight
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
