#include "Common.fh"
#include "GBufferUtils.fh"

#define FFX_DNSR_GLOSSY_ROUGHNESS_THRESHOLD GlossyThreshold
#define FFX_DNSR_MIRROR_ROUGHNESS_THRESHOLD MirrorThreshold

// ---- CB ----
BEGIN_CBUFFER(DenoiserPrefilterParams, 0)
	DECL_UNIFORM(uint2, ReflectionSize)
END_CBUFFER

DefineTexture2D(CS, TempRadiance,		0, FLOAT3_FMT);
DefineTexture2D(CS, DepthBuffer,		1, FLOAT_FMT);

DefineTexture2D(CS, GBuffer0Map,		2, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, GBuffer2Map,		3, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3Map,		4, SRV_FMT(PROJ_GB3_RT_FMT));

DefineTexture2D(CS, VarianceCurrent, 5, FLOAT_FMT);
DefineTexture2D(CS, AverageRadiance, 6, FLOAT3_FMT);

DefineRWTexture2D(PrefilteredRadiance, 0, FLOAT4_FMT, float16_c4, NON_COHERENT);

#include "FidelityFx_Denoiser_Common.fh"

min16float3 FFX_DNSR_Reflections_SampleAverageRadiance(float2 uv)
{
	return (min16float3)tex2DLod(AverageRadiance, uv, 0, LinearClampCS).xyz;
}

void FFX_DNSR_Reflections_LoadNeighborhood(
	int2 coord,
	out min16float3 radiance,
	out min16float variance,
	out min16float3 normal,
	out float depth,
	int2 screen_size)
{
	coord = clamp(coord, int2(0, 0), screen_size - 1);

	radiance = (min16float3)tex2DFetch(TempRadiance, coord).xyz;
	variance = (min16float)tex2DFetch(VarianceCurrent, coord).x;

	float2 uv = (float2(coord) + 0.5f) / float2(screen_size);
	depth = tex2DLod(DepthBuffer, uv, 0, PointClampCS).x;

	MaterialData md = DecodeGBuffers(
		tex2DLod(GBuffer0Map, uv, 0, LinearClampCS),
		broadcast4(0.0f),
		broadcast4(0.0f),
		tex2DLod(GBuffer3Map, uv, 0, LinearClampCS)
	);
	normal = (min16float3)md.normal;
}

bool FFX_DNSR_Reflections_IsMirrorReflection(min16float roughness)
{
	return roughness < (min16float)FFX_DNSR_MIRROR_ROUGHNESS_THRESHOLD;
}

void FFX_DNSR_Reflections_StorePrefilteredReflections(int2 coord, min16float3 radiance, min16float variance)
{
	RW_textureStore(PrefilteredRadiance, coord, float4((float3)radiance, (float)variance));
}

#ifdef PSSL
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
#include "ffx_denoiser_reflections_prefilter.h"
#pragma dxc diagnostic pop

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 dispatch_thread_id = int2(DISPATCH_THREAD_ID.xy);
	int2 group_thread_id    = int2(GROUP_THREAD_ID.xy);

	if (any(greaterThanEqual(uint2(dispatch_thread_id), ReflectionSize)))
		return;

	FFX_DNSR_Reflections_Prefilter(dispatch_thread_id, group_thread_id, int2(ReflectionSize));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
