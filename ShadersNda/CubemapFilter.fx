#include "Common.fh"
#include "Shading.fh"
#include "Tonemap.fh"

#if defined(EQUIRECTANGULAR_TO_CUBEMAP)
	DefineTexture2D(CS, PanoEnvMap, 0, FLOAT3_FMT);
#else
	DefineTextureCube(CS, SrcEnvMap, 0, FLOAT3_FMT);
#endif

#if defined(SPECULAR_DFG)
	DefineRWTexture2D(result, 0, FLOAT2_FMT, float32_c2, NON_COHERENT);
#elif defined(SPECULAR_LD) || defined(SPECULAR_LD_MIP0) || defined(EQUIRECTANGULAR_TO_CUBEMAP)
	DefineRWTextureArray(result, 0, FLOAT3_FMT, NOT_USED, NON_COHERENT);
#else
	DefineRWTexture2D(result, 0, FLOAT3_FMT, NOT_USED, NON_COHERENT);
#endif

BEGIN_CBUFFER(MainParams, 0)
#if defined(SPECULAR_LD)
	DECL_UNIFORM_ARR(float4, SampleDirections, 128)
	DECL_UNIFORM(int, NumSamples)
#elif defined(CUBEMAP_TO_EQUIRECTANGULAR)
	DECL_UNIFORM(int, OutputColorGamma)
#endif
END_CBUFFER

#if defined(SPECULAR_LD) || defined(SPECULAR_LD_MIP0)
BEGIN_CBUFFER(FaceParams, 1)
	DECL_UNIFORM(int, Face)
	DECL_UNIFORM(float3, Tint)
END_CBUFFER
#endif

#if defined(SPECULAR_LD)
// IS env lighting from L leads to this:
//   1/N Sum(NoL Spec BRDF * L(i) / pdf)
// ~ 1/N Sum(NoL Spec BRDF * Lconst / pdf) * ([1/Sum(NoL)] * Sum( L(i) * [ NoL] )) // Lconst = 1
// = DFG * LD  // split sum approximation
// Note: [1/Sum(NoL)] and [NoL] -> different weight and extra NoL in LD are empirical terms to 
//       help the split sum approximation. There is no math derivation for them.


// LD should be calculated for each light probe
// the simple IS version from the last equation needs only the 0 mip of the source cubemap
// but also much more samples for high quality integration
// here we use the prefiltered IS version as the source cubemap has all its mips generated
float3 IntegrateSpecularLD(float3 N)
{

	// branchless orthonormal basis courtesy of https://jcgt.org/published/0006/01/01/
	float  sz = N.z >= 0.0 ? 1.0 : -1.0;
	float  ia = -1.0 / (sz + N.z);
	float  ib = N.x * N.y * ia;
	float3 Tp = float3(1.0 + sz * N.x * N.x * ia, sz * ib, -sz * N.x);
	float3 Bp = float3(ib, sz + N.y * N.y * ia, -N.y);
 
 	float3 acc = float3(0.0, 0.0, 0.0);

	const uint num_samples = uint(NumSamples);
	for (uint i = 0u; i < num_samples; i += 4u)
	{
		float4 S0 = SampleDirections[i];
		float4 S1 = SampleDirections[i + 1u];
		float4 S2 = SampleDirections[i + 2u];
		float4 S3 = SampleDirections[i + 3u];
		float3 L0 = S0.x * Tp + S0.y * Bp + S0.z * N;
		float3 L1 = S1.x * Tp + S1.y * Bp + S1.z * N;
		float3 L2 = S2.x * Tp + S2.y * Bp + S2.z * N;
		float3 L3 = S3.x * Tp + S3.y * Bp + S3.z * N;

		// the NoL(cosTheta) weight baked into S.z is Karis' empirical fit, no math derivation
		// https://cdn2.unrealengine.com/Resources/files/2013SiggraphPresentationsNotes-26915738.pdf
		acc += texCubeLod(SrcEnvMap, L0, S0.w, TrilinearClampCS).xyz * S0.z;
		acc += texCubeLod(SrcEnvMap, L1, S1.w, TrilinearClampCS).xyz * S1.z;
		acc += texCubeLod(SrcEnvMap, L2, S2.w, TrilinearClampCS).xyz * S2.z;
		acc += texCubeLod(SrcEnvMap, L3, S3.w, TrilinearClampCS).xyz * S3.z;
	}
	return acc * Tint;
}
#endif

#if defined(SPECULAR_DFG)
// DFG is equivalent to integrating with constant env lighting (Lconst)
// can be reused for all light probes
float2 IntegrateSpecularDFG(float base_NoV, float roughness)
{
	float3 N = float3(0.0f, 0.0f, 1.0f);
	float3 V = float3(sqrt(1.0f - Square(base_NoV)), 0.0f, base_NoV);
	float3 Up = abs(N.z) < 0.999 ? float3 (0, 0, 1) : float3 (1, 0, 0);
	float3 Tp = normalize(cross(Up, N));
	float3 Bp = cross(N, Tp);

	float2 acc = float2(0, 0);
	const uint num_samples = uint(1024);
	for (uint i = uint(0); i < num_samples; i++)
	{
		float2 Xi = hammersley2D(i, num_samples);
		float3 H = importanceSampleGGX(Xi, Tp, Bp, N, roughness);
		float3 L = reflect(-V, H); //2.0f * dot(V, H) * H - V;

		float NoL = saturate(L.z);
		float NoH = saturate(H.z);
		float VoH = saturate(dot(V, H));
		float NoV = saturate(dot(N, V));
		if (NoL > 0)
		{
			// = NoL [ Spec BRDF ] / pdf 
			// = NoL [ D  F  G / (4 NoL NoV)] / pdf
			// = NoL [ D  F  V ] / pdf
			// pdf = D(h,a) * NoH * J(h) = D NoH / ( 4 VoH )
			// = NoL D  F  V  4 VoH / ( D NoH )
			// = F NoL V 4 VoH / NoH
			float Vis = NoL * Vis_SchlickSmith_IS(NoV, NoL, roughness) * 4 * VoH / NoH;
			float F = pow(1 - VoH, 5);
			acc.x += (1.0 - F) * Vis;
			acc.y += F * Vis;
		}
	}

	acc.x = (acc.x / float(num_samples));
	acc.y = (acc.y / float(num_samples));

	return acc;
}
#endif

BEGIN_COMPUTE_SHADER(8, 8, 1)
	float2 tc = (DISPATCH_THREAD_ID.xy + 0.5f) / float2(tex2DSize(result).xy);
	if (any(greaterThanEqual(tc, broadcast2(1.0f))))
		COMPUTE_RETURN;

#if defined(SPECULAR_LD)
	float3 V = ComputeCubeTexelVector(tc, Face);
	RW_textureStore(result, int3(DISPATCH_THREAD_ID.xy, 0),
		IntegrateSpecularLD(V)
	);
#elif defined(SPECULAR_LD_MIP0)
	// at roughness 0 the GGX lobe collapses to a single sample
	float3 V = ComputeCubeTexelVector(tc, Face);
	RW_textureStore(result, int3(DISPATCH_THREAD_ID.xy, 0),
		texCubeLod(SrcEnvMap, V, 0, PointClampCS).xyz * Tint
	);
#elif defined(SPECULAR_DFG)
	float  NoV = tc.x;
	float  roughness = tc.y;
	RW_textureStore(result, int2(DISPATCH_THREAD_ID.xy),
		IntegrateSpecularDFG(NoV, roughness)
	);
#elif defined(CUBEMAP_TO_EQUIRECTANGULAR)
	float3 direction = EquirectangularTCToView(tc);
	RW_textureStore(result, int2(DISPATCH_THREAD_ID.xy),
		LinearToGamma(texCubeLod(SrcEnvMap, direction, 0, LinearClampCS), OutputColorGamma)
	);
#elif defined(EQUIRECTANGULAR_TO_CUBEMAP)
	int face = DISPATCH_THREAD_ID.z;
	float3 V = ComputeCubeTexelVector(tc, face);
	RW_textureStore(result, int3(DISPATCH_THREAD_ID),
		tex2DLod(PanoEnvMap, ViewToEquirectangularTC(V), 0, LinearRepeatCS)
	);
#endif
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
