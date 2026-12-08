#include "Common.fh"
#include "GBufferUtils.fh"

#define LOG_MAX_OFFSET (3)

#if defined(ULTRA)
	#define NUM_SAMPLES (32)
#elif defined(HIGH) || defined(MEDIUM)
	#define NUM_SAMPLES (16)
#elif defined(LOW)
	#define NUM_SAMPLES (10)
#endif
#define NUM_SPIRAL_TURNS (7)
#define EDGE_SHARPNESS (7.0)
#define DIR_EPSILON  (0.01)
#define LIGHT_BIAS   (0.02)
#define BILATERAL_STEP (2)

#define KERNEL_RADIUS (4)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, Viewport)
	#if defined(PASS_SAO)
		DECL_UNIFORM(float4, InverseProjectParams)
		DECL_UNIFORM(float2, RenderTargetParams)
		DECL_UNIFORM(float, ProjScale)
		DECL_UNIFORM(float, SphereRadius)
		DECL_UNIFORM(uint, MipScaleCoef)
	#elif defined(PASS_BILATERAL)
		DECL_UNIFORM(int2, Axis)
	#endif
END_CBUFFER

#if defined(PASS_SAO)
	
	DefineTexture2D(CS, LinearDepthMap, 0, FLOAT_FMT);
	DefineTexture2D(CS, GBuffer0, 1, SRV_FMT(PROJ_GB0_RT_FMT));
	DefineTexture2D(CS, GBuffer3, 2, SRV_FMT(PROJ_GB3_RT_FMT));
	DefineRWTexture2D(AO, 0, FLOAT2_FMT, float16_c2, NON_COHERENT);

	// scalar GPU friendly
	float3 InverseProject(float3 screen)
	{
		float3 result = float3(
			screen.x * InverseProjectParams.x + InverseProjectParams.y,
			screen.y * InverseProjectParams.z + InverseProjectParams.w,
			screen.z
		);
		result.xy *= screen.z;
		return result;
	}

	float2 ComputeAO(float2 fragPos)
	{
		int2 frag_pos = int2(fragPos);

		float2 screen = CalculateAdjustedTexCoord(fragPos, RenderTargetParams);

		float depth00 = tex2DFetchLod(LinearDepthMap, frag_pos, 0).x;
		float3 cpos00 = InverseProject(float3(fragPos, depth00));

		int2 adjustedScreenCoords = frag_pos * MipScaleCoef + MipScaleCoef / 2;

		float3 norm_cam = DecodeGBuffers(
			tex2DFetchLod(GBuffer0, adjustedScreenCoords, 0),
			broadcast4(0.0f),
			broadcast4(0.0f),
			tex2DFetchLod(GBuffer3, adjustedScreenCoords, 0),
			DECODE_VIEWSPACE_NORMAL
		).normal;

		float ao = 0.0;

		float hash = (
			float(((frag_pos.x & 0xffff) * ((frag_pos.y & 0xff) + 1)) ^ (frag_pos.x >> 16) +
				(((frag_pos.x + 127) & 0xffff) * ((frag_pos.y + 128) & 0xff)))
			) * 2.39996;

		float mod_hash = mod(hash, 1.0f);

		float sphere_radius = ProjScale * SphereRadius / cpos00.z;
		float neg_inv_radius2 = -1.0 / (SphereRadius * SphereRadius);

		for (int j = 0; j < NUM_SAMPLES; ++j)
		{
			// Compute sample location
			float index_norm = (float(j) + mod_hash + 0.5) * (1.0 / NUM_SAMPLES);
			index_norm *= index_norm;
			// using `mod_hash` because `hash` can become very large, causing precision issues
			float angle = index_norm * (NUM_SPIRAL_TURNS * 6.2831853f) + mod_hash * 6.2831853f;

			float2 unit_vec;
			sincos(angle, unit_vec.y, unit_vec.x);

			float cur_radius = sphere_radius * index_norm;

			int mip = clamp(int(floor(log2(cur_radius))) - LOG_MAX_OFFSET, 0, PROJ_MAX_SAO_MIPS);

			float2 ray_end_float = cur_radius * unit_vec + fragPos;

			float2 ray_end = CalculateAdjustedTexCoord(ray_end_float, RenderTargetParams.xy);
			ray_end = min(ray_end, Viewport.zw - RenderTargetParams.xy * (1u << (mip + 1)));

			float ray_depth = tex2DLod(LinearDepthMap, ray_end, mip, LinearClampCS).x;

			float3 ray_end_cpos = InverseProject(float3(ray_end_float, ray_depth));

			// That's approximating the rendering equation by using a light sphere to lit the screen pixels

			float3 dir = ray_end_cpos - cpos00;

			float dir_len = dot(dir, dir);
			float dotNL = dot(dir, norm_cam);

			float f = saturate(dir_len * neg_inv_radius2 + 1.0);
			const float epsilon = 0.0002;
			f = f * saturate(dotNL - LIGHT_BIAS) / (epsilon + dir_len);

			// Enhance dark areas
			ao += f * lerp(f, 0.9 + 0.5 * AmbientOcclusionIntensity, 1.1 - AmbientOcclusionIntensity * 0.15);
		}

		//	ao *= 1.0/(SphereRadius*SphereRadius*SphereRadius*SphereRadius*SphereRadius*SphereRadius);

		ao = saturate(1.0 - sqrt(ao * (1.0 / NUM_SAMPLES)));

		// this normalization seems to reduce object-edge flickering.
		float bilateralKey = saturate(depth00 * (1.0 / FrustumFarZ));
		return float2(ao, bilateralKey);
	}

	BEGIN_COMPUTE_SHADER(8, 8, 1)
		int2 pixPos = int2(DISPATCH_THREAD_ID.xy);
		if (any(greaterThanEqual(pixPos, Viewport.xy)))
			COMPUTE_RETURN;
		float2 fragPos = pixPos + 0.5f;
		float2 ao = ComputeAO(fragPos);
		RW_textureStore(AO, pixPos, ao);
	END_COMPUTE_SHADER

#elif defined(PASS_BILATERAL)

	DefineTexture2D(CS, OcclusionBuffer, 0, FLOAT2_FMT);
	DefineRWTexture2D(AO, 0, FLOAT2_FMT, float16_c2, NON_COHERENT);

	float2 ComputeBilateral(float2 fragPos)
	{
		int2 frag_pos = int2(fragPos);

		float off2, coef;

		float sigma2 = KERNEL_RADIUS * (1 / 1.5); // three-sigma rule/ empirical rule
		sigma2 *= 2 * sigma2;

		float2 this_sample = tex2DFetch(OcclusionBuffer, frag_pos).xy;

		float total = 1;
		float ao = this_sample.x;

		int2 axis = Axis * BILATERAL_STEP;

		UNROLL_LOOP
		for (int off = -KERNEL_RADIUS; off <= KERNEL_RADIUS; ++off)
		{
			if (off != 0)
			{
				int2 tc = int2(frag_pos + axis * off);
				tc = int2(min(tc, Viewport.xy));
				float2 smp = tex2DFetch(OcclusionBuffer, tc).xy;

				off2 = float(off);
				off2 *= off2;
				coef = exp(-abs(this_sample.y - smp.y) * EDGE_SHARPNESS * FrustumFarZ - off2 / sigma2);
				ao += coef * smp.x;
				total += coef;
			}
		}
		ao = min(1.01f * ao / total, 1.0f);
		return float2(ao, this_sample.y);
	}

	BEGIN_COMPUTE_SHADER(8, 8, 1)
		int2 pixPos = int2(DISPATCH_THREAD_ID.xy);
		if (any(greaterThanEqual(pixPos, Viewport.xy)))
			COMPUTE_RETURN;
		float2 fragPos = pixPos + 0.5;
		float2 ao = ComputeBilateral(fragPos);
		RW_textureStore(AO, pixPos, ao);
	END_COMPUTE_SHADER

#elif defined(PASS_FINAL_FILTER)

	DefineTexture2D(CS, LinearDepthMap, 0, FLOAT_FMT);
	DefineTexture2D(CS, OcclusionBuffer, 1, FLOAT2_FMT);
	DefineRWTexture2D(AO, 0, FLOAT_FMT, NOT_USED, NON_COHERENT);

	BEGIN_COMPUTE_SHADER(8, 8, 1)
		int2 pixPos = int2(DISPATCH_THREAD_ID.xy);
		if (any(greaterThanEqual(pixPos, Viewport.xy)))
			COMPUTE_RETURN;
		
		float2 tc = (pixPos + 0.5f) / tex2DSize(AO).xy;
		float4 occlusion = tex2DGatherRed(OcclusionBuffer, tc, PointClampCS);
		float4 ao_depth = tex2DGatherGreen(OcclusionBuffer, tc, PointClampCS) * FrustumFarZ;

		float linear_depth = tex2DFetchLod(LinearDepthMap, pixPos, 0);
		float clamped_linear_depth = clamp(linear_depth, min(ao_depth), max(ao_depth));
		float4 weights = exp(-abs(clamped_linear_depth - ao_depth));
		float4 weighted_ao = weights * occlusion;

		float total_weight = (weights.x + weights.y + weights.z + weights.w);
		float ao = 0.0f;
		if (total_weight > 1e-3f)
			ao = (weighted_ao.x + weighted_ao.y + weighted_ao.z + weighted_ao.w) / total_weight;

		RW_textureStore(AO, pixPos, ao);
	END_COMPUTE_SHADER

#endif

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
