#include "Common.fh"

#if !defined(RENDER)

DefineTexture2D(CS, PrevRipplesHeight, 0, FLOAT_FMT);
DefineTexture2D(CS, NewRipplesMap, 1, UINT_FMT);

#if defined(UPDATE)
	struct TRipple
	{
		int2 Position;
		uint NextRippleIndex;
		float Size;
	};

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(uint, NewRipplesCount)
		DECL_UNIFORM(uint, NewRipplesMapCellSize)
		DECL_UNIFORM_ARR(TRipple, NewRipples, DUMMY_ARRAY_SIZE)
	END_CBUFFER

	DefineRWTexture2D(RipplesHeight, 0, SNORM_FMT, snorm16_c1, NON_COHERENT);
	DefineRWTexture2D(RipplesVelocity, 1, SNORM_FMT, snorm16_c1, NON_COHERENT);
#endif

#if defined(GENERATE_NORMALS)
	#if defined(UPDATE)
		DefineRWTexture2D(RipplesNormals, 2, SNORM2_FMT, snorm8_c2, NON_COHERENT);
	#else
		DefineRWTexture2D(RipplesNormals, 0, SNORM2_FMT, snorm8_c2, NON_COHERENT);
	#endif
#endif

#define RipplesSide 0.2f // Meters
#define TimeStep 0.5f

BEGIN_COMPUTE_SHADER(8, 8, 1)
	uint2 heightSize = tex2DSize(PrevRipplesHeight, 0).xy;

	uint2 lastPixel = heightSize - 1u;
	float4 prevHeights = float4(
		tex2DFetch(PrevRipplesHeight, int2((DISPATCH_THREAD_ID.x == 0u ? lastPixel.x : DISPATCH_THREAD_ID.x - 1u), DISPATCH_THREAD_ID.y)).x,
		tex2DFetch(PrevRipplesHeight, int2(DISPATCH_THREAD_ID.x, (DISPATCH_THREAD_ID.y == 0u ? lastPixel.y : DISPATCH_THREAD_ID.y - 1u))).x,
		tex2DFetch(PrevRipplesHeight, int2((DISPATCH_THREAD_ID.x == lastPixel.x ? 0u : DISPATCH_THREAD_ID.x + 1u), DISPATCH_THREAD_ID.y)).x,
		tex2DFetch(PrevRipplesHeight, int2(DISPATCH_THREAD_ID.x, (DISPATCH_THREAD_ID.y == lastPixel.y ? 0u : DISPATCH_THREAD_ID.y + 1u))).x
	);

#if defined(UPDATE)
	float h = rcp(heightSize.x);
	// wave speed formula ensures numerical stability
	float waveSpeed = h / TimeStep * 0.5f;

	float prevHeight = tex2DFetch(PrevRipplesHeight, int2(DISPATCH_THREAD_ID.xy)).x;

	// f = c^2 * (u[i+1,j] + u[i-1,j] + u[i,j+1] + u[i,j-1] – 4u[i,j]) / h^2
	float f = (dot(prevHeights, broadcast4(1.0f)) - 4.0f * prevHeight) * Square(waveSpeed / h);

	// v[i,j] = v[i,j] + f * ∆t
	float v = (RW_textureLoad(RipplesVelocity, int2(DISPATCH_THREAD_ID.xy)).x) + f * TimeStep;

	// unew[i,j] = u[i,j] + v[i] * ∆t
	float u = prevHeight + v * TimeStep;

	// Attenuation
	v *= 0.997f;
	u *= 0.93f;

	const float dropRadius = 5.0f;
	const float dropRadius2 = Square(dropRadius);

	int2 newRipplesMapSize = tex2DSize(NewRipplesMap, 0).xy;
	int2 cellMin = max(int2(0, 0), int2((DISPATCH_THREAD_ID.xy - dropRadius) / NewRipplesMapCellSize));
	int2 cellMax = min(int2(newRipplesMapSize - 1), int2((DISPATCH_THREAD_ID.xy + dropRadius) / NewRipplesMapCellSize));

	for (int cy = cellMin.y; cy <= cellMax.y; ++cy) {
		for (int cx = cellMin.x; cx <= cellMax.x; ++cx) {
			uint rippleIndex = tex2DFetch(NewRipplesMap, int2(cx, cy)).x;
			while (rippleIndex < NewRipplesCount) {
				TRipple ripple = NewRipples[rippleIndex];
				rippleIndex = ripple.NextRippleIndex;

				float2 wrap = sign(heightSize * 0.5f - ripple.Position) * float2(heightSize);
				float2 diff0 = ripple.Position - int2(DISPATCH_THREAD_ID.xy);
				float2 diff1 = diff0 + wrap;

				float2 diff = float2(min(abs(diff0), abs(diff1)));
				float dist2 = dot(diff, diff);

				if (dist2 <= dropRadius2)
				{
					float x2 = dist2 / dropRadius2;
					// Note this is a purpose built polinomial with specific roots and integral
					u += ripple.Size * (Square(x2) - 1.2f * x2 + 0.2f) / 0.2f;
				}
			}
		}
	}

	RW_textureStore(RipplesVelocity, int2(DISPATCH_THREAD_ID.xy), v);	
	RW_textureStore(RipplesHeight, int2(DISPATCH_THREAD_ID.xy), u);
#endif

#if defined(GENERATE_NORMALS)
	float dx = prevHeights[2] - prevHeights[0];
	float dy = prevHeights[3] - prevHeights[1];
	float3 normal = normalize(float3(dx, dy, 2.0f));
	RW_textureStore(RipplesNormals, int2(DISPATCH_THREAD_ID.xy), normal.xy);
#endif
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#else

#include "GBufferUtils.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, Wetness)
END_CBUFFER

DefineSamplerCmp(PS, RainOcclusionSampler, 6);

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(PS, GBuffer1, 1, SRV_FMT(PROJ_GB1_RT_FMT));
DefineTexture2D(PS, GBuffer3, 2, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(PS, RainRipples, 3, FLOAT2_FMT);
DefineTexture2D(PS, RainOcclusionMap, 4, FLOAT_FMT);

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).x, VATTR(pos).y, 0.0f, 1.0f);
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_GB0_RT_FMT, gbuffer0, 0);
	DECL_FO_RT(PROJ_GB2_RT_FMT, gbuffer2, 1);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	float linear_depth = LinearizeDepth(depth);
	float3 nnV = INTERP(view) * linear_depth;
	float3 wpos = EyePosWorld + nnV;

	MaterialData rainMaterial;
	InitializeMaterialData(rainMaterial);

	rainMaterial.normal = float3(tex2D(
		RainRipples, wpos.xy * RipplesScale * 0.75f, TrilinearRepeatPS // scaled rain Ripples by 25%; probably should be per project const
	).xy, 0.0f);
	rainMaterial.normal.z = sqrt(saturate(1.0f - dot(rainMaterial.normal.xy, rainMaterial.normal.xy)));

	MaterialData materialData = DecodeGBuffers(
		broadcast4(0.0f),
		tex2DFetch(GBuffer1, int2(FRAG_POS)),
		broadcast4(0.0f),
		tex2DFetch(GBuffer3, int2(FRAG_POS))
	);

	float3 tc_shadow = TRANSFORM(float4(wpos, 1.0f), WorldToRainOcclusionMap).xyz;
	float occlusion = tex2DCmp(RainOcclusionMap, tc_shadow, RainOcclusionSamplerPS);
	
	float nmAlpha = smoothstep(materialData.is_terrain ? 0.8f : 0.99f, 1, materialData.geometry_normal.z) * occlusion;
	float rmAlpha = lerp(0.8, 1.0, occlusion);
	
	if (materialData.is_terrain)
	{
		rmAlpha *= 0.5; // probably should be LM parameter
		nmAlpha = 1 - (materialData.normal.z);
	}
	if (materialData.is_translucent)
	{
		rmAlpha *= 0.5; // probably should be LM parameter
		materialData.geometry_normal.z = 0.5; // using it as multiplier as geometry normals of clutter objects generate a lot of noise
	}
	
	float attenuation = saturate(Square(1.0f - saturate(linear_depth / 100.0f))); // attenuation is now global to the whole effect
	nmAlpha *= attenuation;
	rmAlpha *= attenuation;

	rainMaterial.normal_encode_base = materialData.normal_encode_base;
	rainMaterial.roughness = 0.0f;

	rainMaterial.base_color.a = nmAlpha * materialData.is_exterior * Wetness;
	EncodeGBuffer0Blend(rainMaterial, FRAG_OUT(gbuffer0));

	rainMaterial.base_color.a = rmAlpha * materialData.geometry_normal.z * materialData.is_exterior * Wetness;
	EncodeGBuffer2Blend(rainMaterial, FRAG_OUT(gbuffer2));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	CULL = None;
	STENCIL = False;

	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;

	WRITE_MASK_RT0 = 3;
	WRITE_MASK_RT1 = 1;

	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif