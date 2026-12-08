
#include "Common.fh"

#define FFX_DNSR_GLOSSY_ROUGHNESS_THRESHOLD 0.95f
#define FFX_DNSR_MIRROR_ROUGHNESS_THRESHOLD 0.1f
// ---- Dynamic CB (slot 0) ----
BEGIN_CBUFFER(DenoiserReprojectParams, 0)
	DECL_UNIFORM(uint2,  ReflectionSize)
	DECL_UNIFORM(float,  TemporalStabilityFactor)
	DECL_UNIFORM(int,    MaxSamples)
END_CBUFFER

// ---- SRVs ----
// t0: noisy SSR radiance
DefineTexture2D(CS, RadianceTmp,         0, FLOAT3_FMT);
// t11: SSR ray hit lengths (view-space distance from surface to hit; 0 = env/miss)
DefineTexture2D(CS, RayLengthsTmp,      11, FLOAT_FMT);
// t1: raw hardware depth
//GBuffers same dimensions as ReflectionTexture
DefineTexture2D(CS, DepthBuffer,         1, FLOAT_FMT);
// t2/t3/t4: GBuffers
DefineTexture2D(CS, GBuffer0Map,         2, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, GBuffer2Map,         3, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3Map,         4, SRV_FMT(PROJ_GB3_RT_FMT));
// t5-t10: history (written by ResolveTemporal each frame), mirrors primary inputs t0-t3
DefineTexture2D(CS, RadianceHistory,     5, FLOAT3_FMT);
DefineTexture2D(CS, DepthHistory,        6, FLOAT_FMT);   // raw hardware depth
DefineTexture2D(CS, NormalHistory,       7, FLOAT4_FMT);  // world-space normals
DefineTexture2D(CS, RoughnessHistory,    8, FLOAT_FMT);
DefineTexture2D(CS, VarianceHistory,     9, FLOAT_FMT);
DefineTexture2D(CS, SampleCountHistory, 10, FLOAT_FMT);
// A single texture float4
//--DefineTexture2D(CS, RoughnessHistory,    7, FLOAT_FMT);
//--DefineTexture2D(CS, DepthHistory,        8, FLOAT_FMT);   // raw hardware depth
//--DefineTexture2D(CS, VarianceHistory,     9, FLOAT_FMT);
//--DefineTexture2D(CS, SampleCountHistory, 10, FLOAT_FMT);

// ---- UAVs ----
//DefineRWTexture2D(ReprojectedRadiance, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
//DefineRWTexture2D(VarianceCurrent,     1, FLOAT_FMT,  float16_c1, NON_COHERENT);
//DefineRWTexture2D(SampleCountCurrent,  2, FLOAT_FMT,  float16_c1, NON_COHERENT);
//DefineRWTexture2D(AverageRadiance,     3, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

DefineRWTexture2D(ReprojectedRadiance, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture2D(VarianceCurrent,     1, FLOAT_FMT,  float16_c1, NON_COHERENT);
DefineRWTexture2D(SampleCountCurrent,  2, FLOAT_FMT,  float16_c1, NON_COHERENT);
DefineRWTexture2D(AverageRadiance,     3, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

#include "FidelityFx_Denoiser_Common.fh"
// ---- FFX callbacks ----


//RS
min16float3 FFX_DNSR_Reflections_LoadRadiance(int2 dispatchThreadId)
{
	return (min16float3)tex2DFetch(RadianceTmp, dispatchThreadId).xyz;
}
//SS
float FFX_DNSR_Reflections_LoadDepth(int2 dispatchThreadId)
{

  float2 uv = (float2(dispatchThreadId) + 0.5f) / float2(ReflectionSize);
  //USED FOR TEX2DLOD for debuggin. BUt name suggests it should be loaded not sampled
	return tex2DLod(DepthBuffer, uv,0,PointClampCS).x;
}

//
min16float FFX_DNSR_Reflections_LoadRayLength(int2 dispatchThreadId)
{
	return (min16float)tex2DFetch(RayLengthsTmp, dispatchThreadId).x;
}

//SS
min16float3 FFX_DNSR_Reflections_LoadWorldSpaceNormal(int2 dispatchThreadId)
{
  //SS
	return (min16float3)DecodeWorldSpaceNormal(dispatchThreadId);
}

//RS
float2 FFX_DNSR_Reflections_LoadMotionVector(int2 dispatchThreadId)
{
  //return float2(0,0);
	float2 uv = (float2(dispatchThreadId) + 0.5f) / float2(ReflectionSize);
  //SS
  //
  /* FROM HORIZAONT WATER
   * 	float4 view;
	view.xy = TexToProjectionCoords(screen);
	view.z = 0.0f;
	view.w = 1.0f;
	view = TRANSFORM(view, ViewProjectionInverse);

   */
	//float  depth = tex2DFetch(DepthBuffer, uv).x;
	float  depth = tex2DLod(DepthBuffer, uv, 0, PointClampCS).x;
	//float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  float4 view;
  view.xy = TexToProjectionCoords(uv);
  view.z = depth;
  view.w = 1.0f;
	float4 world_h = TRANSFORM(view, ViewProjectionInverse);
	float3 world_pos = world_h.xyz / world_h.w;
	float3 motionData;
	FillMotionData(float4(world_pos, 1.0), motionData);
	// FillMotionData+GetMotionVector returns (prev_UV - curr_UV); denoiser expects (curr_UV - prev_UV)
	return -GetMotionVector(uv, motionData);
}

float3 FFX_DNSR_Reflections_ScreenSpaceToViewSpace(float3 uvz)
{
	float2 ndc      = float2(uvz.x * 2.0 - 1.0, 1.0 - uvz.y * 2.0);
	float4 world_h  = TRANSFORM(float4(ndc, uvz.z, 1.0), ViewProjectionInverse);
	float3 world_pos = world_h.xyz / world_h.w;
	// View is affine (rotation+translation), so w = 1 after TRANSFORM
	return TRANSFORM(float4(world_pos, 1.0), View).xyz;
}

float3 FFX_DNSR_Reflections_ViewSpaceToWorldSpace(float4 view_pos)
{
	float4 world_h = TRANSFORM(view_pos, ViewInverse);
	return world_h.xyz / world_h.w;
}

float3 FFX_DNSR_Reflections_WorldSpaceToScreenSpacePrevious(float3 world_pos)
{
	float4 prev_clip = TRANSFORM(float4(world_pos, 1.0), ViewProjectionMotion);
	prev_clip.xyz   /= prev_clip.w;
	return float3(prev_clip.x * 0.5 + 0.5, 0.5 - prev_clip.y * 0.5, prev_clip.z);
}

//Depth is expected to be raw. UV sampling 
float FFX_DNSR_Reflections_GetLinearDepth(float2 uv, float depth)
{
	return LinearizeDepth(depth);
}

// --- History sample callbacks (bilinear) ---
min16float3 FFX_DNSR_Reflections_SampleWorldSpaceNormalHistory(float2 uv)
{
	return (min16float3)tex2DLod(NormalHistory, uv, 0, LinearClampCS).xyz;
}

min16float3 FFX_DNSR_Reflections_SampleRadianceHistory(float2 uv)
{
	return (min16float3)tex2DLod(RadianceHistory, uv, 0, LinearClampCS).xyz;
}

min16float FFX_DNSR_Reflections_SampleRoughnessHistory(float2 uv)
{
	return (min16float)tex2DLod(RoughnessHistory, uv, 0, LinearClampCS).x;
}

float FFX_DNSR_Reflections_SampleDepthHistory(float2 uv)
{
	return tex2DLod(DepthHistory, uv, 0, PointClampCS).x;
}

min16float FFX_DNSR_Reflections_SampleVarianceHistory(float2 uv)
{
	return (min16float)tex2DLod(VarianceHistory, uv, 0, LinearClampCS).x;
}

min16float FFX_DNSR_Reflections_SampleNumSamplesHistory(float2 uv)
{
	return (min16float)tex2DLod(SampleCountHistory, uv, 0, LinearClampCS).x;
}

// min16float3 FFX_DNSR_Reflections_SampleWorldSpaceNormalHistory(float2 uv)
// {
// 	return (min16float3)tex2DLod(NormalHistory, uv, 0, PointClampCS).xyz;
// }
//
// min16float3 FFX_DNSR_Reflections_SampleRadianceHistory(float2 uv)
// {
// 	return (min16float3)tex2DLod(RadianceHistory, uv, 0, PointClampCS).xyz;
// }
//
// min16float FFX_DNSR_Reflections_SampleRoughnessHistory(float2 uv)
// {
// 	return (min16float)tex2DLod(RoughnessHistory, uv, 0, PointClampCS).x;
// }
//
// float FFX_DNSR_Reflections_SampleDepthHistory(float2 uv)
// {
// 	return tex2DLod(DepthHistory, uv, 0, PointClampCS).x;
// }
//
// min16float FFX_DNSR_Reflections_SampleVarianceHistory(float2 uv)
// {
// 	return (min16float)tex2DLod(VarianceHistory, uv, 0, PointClampCS).x;
// }
//
// min16float FFX_DNSR_Reflections_SampleNumSamplesHistory(float2 uv)
// {
// 	return (min16float)tex2DLod(SampleCountHistory, uv, 0, PointClampCS).x;
// }


// --- History load callbacks (point) ---

//ALL RS
min16float3 FFX_DNSR_Reflections_LoadRadianceHistory(int2 dispatchThreadId)
{
	return (min16float3)tex2DFetch(RadianceHistory, dispatchThreadId).xyz;
}

min16float3 FFX_DNSR_Reflections_LoadWorldSpaceNormalHistory(int2 dispatchThreadId)
{
	return (min16float3)tex2DFetch(NormalHistory, dispatchThreadId).xyz;
}

float FFX_DNSR_Reflections_LoadDepthHistory(int2 dispatchThreadId)
{
	return tex2DFetch(DepthHistory, dispatchThreadId).x;
}

// --- Store callbacks ---

void FFX_DNSR_Reflections_StoreRadianceReprojected(int2 dispatchThreadId, min16float3 radiance)
{
	//RW_textureStore(ReprojectedRadiance, dispatchThreadId, float3(radiance));
	RW_textureStore(ReprojectedRadiance, dispatchThreadId, (float3)radiance);
}

void FFX_DNSR_Reflections_StoreVariance(int2 dispatchThreadId, min16float variance)
{
	RW_textureStore(VarianceCurrent, dispatchThreadId, (float)(isnan(variance) || isinf(variance) ? (min16float)1.0 : variance));
}

void FFX_DNSR_Reflections_StoreNumSamples(int2 dispatchThreadId, min16float num_samples)
{
	RW_textureStore(SampleCountCurrent, dispatchThreadId, (float)num_samples);
}

void FFX_DNSR_Reflections_StoreAverageRadiance(int2 dispatchThreadId, float3 radiance)
{
	RW_textureStore(AverageRadiance, dispatchThreadId, radiance);
}

// ---- FFX library ----
#pragma dxc diagnostic push
#pragma dxc diagnostic ignored "-Wambig-lit-shift"
#pragma dxc diagnostic ignored "-Wconversion"
#include "ffx_denoiser_reflections_reproject.h"
#pragma dxc diagnostic pop

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 dispatch_thread_id = int2(DISPATCH_THREAD_ID.xy);
	int2 group_thread_id    = int2(GROUP_THREAD_ID.xy);


// --- DEBUG VIEW MOTION VECTORS ---
//FFX_DNSR_Reflections_StoreRadianceReprojected(dispatch_thread_id, min16float3(FFX_DNSR_Reflections_LoadMotionVector(dispatch_thread_id), 0.0f));


	FFX_DNSR_Reflections_Reproject(
		dispatch_thread_id,
		group_thread_id,
		ReflectionSize, //Pass instead of Screen Size. Screen Size if used only when sampling GBuffers.
		TemporalStabilityFactor,
		MaxSamples
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
