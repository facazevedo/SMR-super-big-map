#include "Common.fh"
#include "GBufferUtils.fh"
#include "Normals.fh"
#include "NvidiaRealTime_Denoiser_EngineBindings.hlsli"

BEGIN_CBUFFER(NRDPrepareParams, 0)
	DECL_UNIFORM(uint2,  ReflectionSize)        // w,h of the SSR / NRD buffer
	DECL_UNIFORM(float2, InvReflectionSize)     // 1/w, 1/h
	// REBLUR hit-distance normalisation params – must match nrd::ReblurHitDistanceParameters
	// set on the CPU side. See REBLUR_FrontEnd_GetNormHitDist / _REBLUR_GetHitDistanceNormalization.
	DECL_UNIFORM(float,  HitDistParamA)         // constant term (metres),   default 3.0
	DECL_UNIFORM(float,  HitDistParamB)         // viewZ linear scale,       default 0.1
	DECL_UNIFORM(float,  HitDistParamC)         // roughness clamp scale,    default 20.0
	DECL_UNIFORM(float,  MaxTraceRoughness)     // no rays traced above this roughness; those pixels bypass the denoiser
	DECL_UNIFORM(int2,   ScaleCoef)             // main RT size / SSR size, same as Reflections.fx
	DECL_UNIFORM(int,    CheckerboardFrame)     // frame index when checkerboarding, -1 when off
END_CBUFFER

DefineTexture2D(CS, RadianceTmp,	0, FLOAT3_FMT);            // noisy SSR radiance  (R11G11B10)
DefineTexture2D(CS, RayLengthTmp,	1, FLOAT_FMT);             // SSR ray hit lengths  (R16F)
DefineTexture2D(CS, LinearDepth,	2, FLOAT_FMT);             // linear (view-space) depth, mip 0 of HiZ
DefineTexture2D(CS, GBuffer0Map,	3, SRV_FMT(PROJ_GB0_RT_FMT)); 
DefineTexture2D(CS, GBuffer2Map,	4, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3Map,	5, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(CS, MotionVectors,	6, FLOAT2_FMT)

DefineRWTexture2D(OutSpecRadianceHitDist,	0, FLOAT4_FMT, float16_c4, NON_COHERENT); // RGBA16F
DefineRWTexture2D(OutNormalRoughness,		1, FLOAT4_FMT, unorm8_c4,  NON_COHERENT); // RGBA8_UNORM
DefineRWTexture2D(OutMV,					2, FLOAT3_FMT, float16_c4, NON_COHERENT); // RGBA16F (NRD validation requires float3 MV; z=0 for 2D screen-space MVs)
DefineRWTexture2D(OutViewZ,					3, FLOAT_FMT, float32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 id = int2(DISPATCH_THREAD_ID.xy);
	if (any(int2(id) >= int2(ReflectionSize)))
		return;


	int2 srcId = id * ScaleCoef;

	// depth / viewZ
	float viewZ = tex2DFetch(LinearDepth, srcId).x;

	MaterialData material_data = DecodeGBuffers(
		tex2DFetch(GBuffer0Map, srcId),
		broadcast4(0.0f),
		tex2DFetch(GBuffer2Map, srcId),
		tex2DFetch(GBuffer3Map, srcId));

	float roughness = material_data.roughness;
	float3 worldNormal = material_data.normal;

	// noisy radiance + normalised hit distance
	float3 radiance = tex2DFetch(RadianceTmp, id).xyz;
	float hitDist = tex2DFetch(RayLengthTmp, id).x;

	float3 hitDistParams = float3(HitDistParamA, HitDistParamB, HitDistParamC);
	float normHit = (hitDist <= 0.0f) ? NRD_INF : REBLUR_FrontEnd_GetNormHitDist(hitDist, viewZ, hitDistParams, roughness);
	RW_textureStore(OutViewZ, id, roughness > MaxTraceRoughness ? NRD_INF : viewZ);

	int2 checkerboardedPosition = id;
	bool storeRadiance = true;
	if (CheckerboardFrame >= 0)
	{
		storeRadiance = (((id.x ^ id.y) ^ CheckerboardFrame) & 1) == 0;
		checkerboardedPosition.x >>= 1;
	}

	if (storeRadiance)
		RW_textureStore(OutSpecRadianceHitDist, checkerboardedPosition, REBLUR_FrontEnd_PackRadianceAndNormHitDist(radiance, normHit, true));

	RW_textureStore(OutNormalRoughness, id, NRD_FrontEnd_PackNormalAndRoughness(worldNormal, roughness, 0));

	// motion vector: prev_uv - curr_uv (NRD convention)
	float2 mv = tex2DFetch(MotionVectors, srcId).xy;
	RW_textureStore(OutMV, id, float3(mv, 0.0));

END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
