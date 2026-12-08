#include "Common.fh"

float3 SampleGradingLUT(const float3 samplePos, RESOURCE_TYPE(TEXTURE_3D, FLOAT3_FMT) GradingLUT)
{
	int3 fetchPos = int3(samplePos - 0.5f);

	const float3 sample000 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(0, 0, 0)));
	const float3 sample100 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(1, 0, 0)));
	const float3 sample010 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(0, 1, 0)));
	const float3 sample110 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(1, 1, 0)));

	const float3 sample001 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(0, 0, 1)));
	const float3 sample101 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(1, 0, 1)));
	const float3 sample011 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(0, 1, 1)));
	const float3 sample111 = GammaToLinear(tex3DFetch(GradingLUT, fetchPos + int3(1, 1, 1)));

	const float3 weights = frac(samplePos + 0.5f);

	const float3 sample00 = lerp(sample000, sample001, weights.z);
	const float3 sample10 = lerp(sample100, sample101, weights.z);
	const float3 sample01 = lerp(sample010, sample011, weights.z);
	const float3 sample11 = lerp(sample110, sample111, weights.z);

	return lerp(
		lerp(sample00, sample10, weights.x), lerp(sample01, sample11, weights.x), weights.y
	);
}

#if defined(UPDATE)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, BlendWeight)
END_CBUFFER

DefineTexture3D(CS, PrevGradingLUT, 0, FLOAT3_FMT);
DefineTexture3D(CS, NextGradingLUT, 1, FLOAT3_FMT);
DefineRWTexture3D(CurrGradingLUT, 0, FLOAT3_FMT, unorm_r10g10b10a2, NON_COHERENT);

BEGIN_COMPUTE_SHADER(4, 4, 4)
	const float3 prevValue = tex3DFetch(PrevGradingLUT, DISPATCH_THREAD_ID.xyz);
	const float3 nextValue = tex3DFetch(NextGradingLUT, DISPATCH_THREAD_ID.xyz);

	const float3 currValue = lerp(prevValue, nextValue, BlendWeight);
	RW_textureStore(CurrGradingLUT, int3(DISPATCH_THREAD_ID.xyz), currValue);
END_COMPUTE_SHADER

#elif defined(PROCESS)

DefineTexture3D(CS, SrcGradingLUT, 0, FLOAT3_FMT);
DefineRWTexture3D(DstGradingLUT, 0, FLOAT3_FMT, unorm_r10g10b10a2, NON_COHERENT);

BEGIN_COMPUTE_SHADER(4, 4, 4)
	const uint3 dstSize = tex3DSize(DstGradingLUT);
	const uint3 srcSize = tex3DSize(SrcGradingLUT).xyz;

	const float3 value = SampleGradingLUT(
		DISPATCH_THREAD_ID.xyz + 0.5,
		TEXTURE_ARG(SrcGradingLUT)
	);

	RW_textureStore(DstGradingLUT, int3(DISPATCH_THREAD_ID.xyz), LinearToGamma(value));
END_COMPUTE_SHADER

#elif defined(EXPORT_TONE_MAPPING) || defined(GENERATE_IDENTITY)

#if defined(EXPORT_TONE_MAPPING)
#	include "Tonemap.fh"
#endif

#if defined(EXPORT_TONE_MAPPING)
	DefineRWTexture3D(OutputLUT, 0, FLOAT4_FMT, float32_c4, NON_COHERENT);
#elif defined(GENERATE_IDENTITY)
	DefineRWTexture3D(OutputLUT, 0, FLOAT4_FMT, unorm_r10g10b10a2, NON_COHERENT);
#endif

BEGIN_COMPUTE_SHADER(4, 4, 4)
	uint3 sizeLUT = tex3DSize(OutputLUT);
	float3 fragment = DISPATCH_THREAD_ID.xyz / float3(sizeLUT - 1);

#if defined(EXPORT_TONE_MAPPING)
	fragment = GammaToLinear(fragment);
	fragment = ACESFitted(fragment);
	fragment = LinearToGamma(fragment);
#endif

	RW_textureStore(OutputLUT, int3(DISPATCH_THREAD_ID.xyz), gvec4(fragment));
END_COMPUTE_SHADER

#endif

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif