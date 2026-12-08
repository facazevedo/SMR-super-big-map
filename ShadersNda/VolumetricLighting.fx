#include "Common.fh"
#include "VolumetricLightingDefinitions.h"
#include "VolumetricLightingCommon.fh"

#define TEMPORAL_FRAMES 16
#define VOLUME_DENSITY_TAPS 4

#if defined(TEMPORAL)

DefineTexture3D(CS, IntegratedScattering, 0, FLOAT3_FMT);
DefineTexture3D(CS, TemporalScatteringHistory, 1, FLOAT3_FMT);
DefineTexture2D(CS, TileMaxDepth, 2, FLOAT_FMT);
DefineTexture3D(CS, Extinction, 3, FLOAT3_FMT);
DefineTexture3D(CS, TemporalExtinctionHistory, 4, FLOAT3_FMT);

DefineRWTexture3D(TemporalScattering, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture3D(TemporalExtinction, 1, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

float3 TemporalResolve(float3 raw, float3 m1, float3 m2, float3 history, float clampWidth, float blend)
{
	const float3 mean = m1 / 9.0f;
	const float3 sigma = max(sqrt(max(m2 / 9.0f - mean * mean, broadcast3(0.0f))), mean * 0.03f);
	const float3 tamed = lerp(clamp(raw, mean - sigma * TemporalClamp, mean + sigma * TemporalClamp), mean, broadcast3(0.5f));
	if (dot(history, broadcast3(1.0f)) <= 0.0f)
		return tamed;
	return lerp(clamp(history, mean - sigma * clampWidth, mean + sigma * clampWidth), tamed, blend);
}

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const float3 vbufferSize = float3(tex3DSize(IntegratedScattering).xyz);
	const int2 tile = int2(DISPATCH_THREAD_ID.xy);
	if (any(greaterThanEqual(tile, int2(vbufferSize.xy))))
		return;

	const int slice = int(DISPATCH_THREAD_ID.z);
	const float tileMaxDepth = tex2DFetch(TileMaxDepth, tile);
	const int sliceEnd = min(int(vbufferSize.z), int(LinearDepthToVolumetricFogSliceW(tileMaxDepth, vbufferSize.z, RangeStart, RangeLength)) + 3);
	if (slice >= sliceEnd)
	{
		RW_textureStore(TemporalScattering, int3(tile, slice), broadcast3(0.0f));
		RW_textureStore(TemporalExtinction, int3(tile, slice), broadcast3(0.0f));
		return;
	}

	const float2 screen = (float2(tile) + broadcast2(0.5f)) / vbufferSize.xy;
	const float2 clipXY = TexToProjectionCoords(screen);
	const int3 coordMax = int3(vbufferSize) - 1;

	const float3 raw = tex3DFetch(IntegratedScattering, int3(tile, slice));
	const float3 rawExtinction = tex3DFetch(Extinction, int3(tile, slice)).xyz;
	float3 result = raw;
	float3 extinctionResult = rawExtinction;

	if (TemporalBlend < 1.0f)
	{
		float3 m1 = raw;
		float3 m2 = raw * raw;
		float3 e1 = rawExtinction;
		float3 e2 = rawExtinction * rawExtinction;
		UNROLL_LOOP
		for (int y = -1; y <= 1; ++y)
		{
			UNROLL_LOOP
			for (int x = -1; x <= 1; ++x)
			{
				if (x == 0 && y == 0)
					continue;
				const int3 coord = clamp(int3(tile.x + x, tile.y + y, slice), int3(0, 0, 0), coordMax);
				const float3 neighbor = tex3DFetch(IntegratedScattering, coord);
				const float3 neighborExtinction = tex3DFetch(Extinction, coord).xyz;
				m1 += neighbor;
				m2 += neighbor * neighbor;
				e1 += neighborExtinction;
				e2 += neighborExtinction * neighborExtinction;
			}
		}

		const float i = slice + 0.5f;
		const float sliceDepth = VolumetricFogSliceToLinearDepthW(i, vbufferSize.z, RangeStart, RangeLength);
		float4 prevClip = TRANSFORM(float4(clipXY, DelinearizeDepth(sliceDepth), 1.0f), Reprojection);
		const float prevW = prevClip.w;
		prevClip.xyz /= prevClip.w;
		const float2 prevUV = ProjectionToTexCoords(prevClip.xy);
		const float prevSlice = LinearDepthToVolumetricFogSliceW(LinearizeDepth(prevClip.z), vbufferSize.z, RangeStart, RangeLength);
		const float displacement = length((prevUV - screen) * vbufferSize.xy);
		const float clampWidth = TemporalClamp * (1.0f + displacement);
		const float3 prevCoords = float3(prevUV, prevSlice / vbufferSize.z);

		float temporalBlend = TemporalBlend;
		if (!GlobalFogActive())
			temporalBlend = max(temporalBlend, saturate(displacement * 0.5f));

		const bool anyScattering = dot(m1, broadcast3(1.0f)) > 0.0f;
		float3 history = broadcast3(0.0f);
		float3 extinctionHistory = broadcast3(0.0f);
		if (prevW > 0.0f)
		{
			extinctionHistory = tex3DLod(TemporalExtinctionHistory, prevCoords, 0, TrilinearClampCS).xyz;
			if (anyScattering)
				history = tex3DLod(TemporalScatteringHistory, prevCoords, 0, TrilinearClampCS);
		}

		extinctionResult = TemporalResolve(rawExtinction, e1, e2, extinctionHistory, clampWidth, temporalBlend);
		result = anyScattering ? TemporalResolve(raw, m1, m2, history, clampWidth, temporalBlend) : broadcast3(0.0f);
	}

	RW_textureStore(TemporalScattering, int3(tile, slice), result);
	RW_textureStore(TemporalExtinction, int3(tile, slice), extinctionResult);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(FILTER)

DefineTexture3D(CS, TemporalScattering, 0, FLOAT3_FMT);
DefineTexture2D(CS, TileMaxDepth, 1, FLOAT_FMT);

DefineRWTexture3D(IntegratedScattering, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

groupshared float3 ScatteringTile[10][10];
groupshared float ExtinctionTile[10][10];
groupshared uint TileLive;

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int3 vbufferSize = int3(tex3DSize(TemporalScattering).xyz);

	const float slice = DISPATCH_THREAD_ID.z;
	const bool culled = VolumetricFogSliceToLinearDepthW(max(slice - 2.0f, 0.0f), float(vbufferSize.z), RangeStart, RangeLength) > tex2DFetch(TileMaxDepth, int2(DISPATCH_THREAD_ID.xy));
	if (GROUP_THREAD_INDEX == 0)
		TileLive = 0u;
	GroupMemoryBarrierWithGroupSync();
	if (!culled)
		TileLive = 1u;
	GroupMemoryBarrierWithGroupSync();
	if (TileLive == 0u)
		return;

	const int2 tileBase = int2(DISPATCH_GROUP_ID.xy) * 8 - 1;
	const int sliceZ = int(DISPATCH_THREAD_ID.z);
	for (uint i = GROUP_THREAD_INDEX; i < 100; i += 64)
	{
		const int3 coord = clamp(int3(tileBase + int2(i % 10, i / 10), sliceZ), int3(0, 0, 0), vbufferSize - 1);
		ScatteringTile[i / 10][i % 10] = tex3DFetch(TemporalScattering, coord);
		ExtinctionTile[i / 10][i % 10] = dot(ScatteringTile[i / 10][i % 10], broadcast3(1.0f / 3.0f));
	}
	GroupMemoryBarrierWithGroupSync();

	if (culled)
		return;

	const int2 local = int2(GROUP_THREAD_ID.xy) + 1;
	float3 filtered = broadcast3(0.0f);
	float weightSum = 0.0f;
	const float centerExtinction = ExtinctionTile[local.y][local.x];
	UNROLL_LOOP
	for (int y = -1; y <= 1; ++y)
	{
		UNROLL_LOOP
		for (int x = -1; x <= 1; ++x)
		{
			const float neighborExtinction = ExtinctionTile[local.y + y][local.x + x];
			float weight = (2.0f - abs(x)) * (2.0f - abs(y));
			weight *= Square(Square((min(centerExtinction, neighborExtinction) + 1e-4f) / (max(centerExtinction, neighborExtinction) + 1e-4f)));
			filtered += ScatteringTile[local.y + y][local.x + x] * weight;
			weightSum += weight;
		}
	}

	RW_textureStore(IntegratedScattering, int3(DISPATCH_THREAD_ID.xyz), filtered / weightSum);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(MAX_DEPTH)

DefineTexture2D(CS, LinearDepthMap, 0, FLOAT_FMT);

DefineRWTexture2D(TileMaxDepth, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

groupshared float MaxDepthShared[64];

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int2 rtSize = int2(tex2DSize(LinearDepthMap).xy);
	const int2 tileBase = int2(DISPATCH_GROUP_ID.xy * FroxelTileSize);

	float maxDepth = 0.0f;
	for (uint y = GROUP_THREAD_ID.y; y < FroxelTileSize; y += 8)
	{
		for (uint x = GROUP_THREAD_ID.x; x < FroxelTileSize; x += 8)
		{
			const int2 pixPos = min(tileBase + int2(x, y), rtSize - 1);
			maxDepth = max(maxDepth, tex2DFetch(LinearDepthMap, pixPos));
		}
	}
	MaxDepthShared[GROUP_THREAD_INDEX] = maxDepth;
	GroupMemoryBarrierWithGroupSync();

	UNROLL_LOOP
	for (uint stride = 32; stride > 0; stride >>= 1)
	{
		if (GROUP_THREAD_INDEX < stride)
			MaxDepthShared[GROUP_THREAD_INDEX] = max(MaxDepthShared[GROUP_THREAD_INDEX], MaxDepthShared[GROUP_THREAD_INDEX + stride]);
		GroupMemoryBarrierWithGroupSync();
	}

	if (GROUP_THREAD_INDEX == 0)
		RW_textureStore(TileMaxDepth, int2(DISPATCH_GROUP_ID.xy), MaxDepthShared[0]);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(MAX_DEPTH_DILATE)

DefineTexture2D(CS, TileMaxDepth, 0, FLOAT_FMT);

DefineRWTexture2D(TileMaxDepthDilated, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int2 tileCount = int2(tex2DSize(TileMaxDepth).xy);
	const int2 tile = int2(DISPATCH_THREAD_ID.xy);
	if (any(greaterThanEqual(tile, tileCount)))
		return;

	RW_textureStore(TileMaxDepthDilated, tile, DilatedTileMaxDepth(TEXTURE_ARG(TileMaxDepth), tile));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(INTEGRATE) || defined(INTEGRATE_INJECTION)

#define LIGHT_SHADOW
#define COMPUTE_SHADER_SHADOW
#define regLightShadows           3

#define regLightsCB               3
#define regLightShadowParams      4
#define regAtmosphereParams       5
#define regShadowParams           6
#define regTerrainParams          7

#include "ShadowDefinitions.h"
#include "Lights.fh"
#include "AtmosphereScatteringModel.fh"
#include "Terrain.fh"

DefineTexture2D(CS, TileMaxDepth, 2, FLOAT_FMT);
DefineTexture3D(CS, LightsClusterTexture, 4, UINT2_FMT);
DefineTexture2D(CS, LightsIndexTexture, 5, UINT_FMT);
DefineStructBuffer(CS, LightsParamsBuffer, 6, TLightParams);
DefineTexture3D(CS, VolumeClusters, 7, UINT2_FMT);
DefineTexture2D(CS, VolumeClustersIndex, 8, UINT_FMT);
#if defined(FOG_SHADOW_CSM)
DefineTextureArray(CS, EsmShadowMap, 9, FLOAT_FMT);
#else
DefineTexture3D(CS, EsmShadowMap, 9, FLOAT_FMT);
#endif
DefineTexture3D(CS, VolumetricShadowMap, 10, UNORM_FMT);
DefineTexture3D(CS, VolumetricNoise, 11, FLOAT4_FMT);
DefineTexture2D(CS, TransmittanceLUT, 12, FLOAT3_FMT);
DefineTexture3D(CS, OpacityShadowFom, 13, FLOAT4_FMT);

DefineRWTexture3D(IntegratedScattering, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture3D(Extinction, 1, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
#if defined(INTEGRATE_INJECTION)
DefineRWTexture3D(InjectedScatteringExtinction, 2, FLOAT4_FMT, float16_c4, NON_COHERENT);
DefineRWTexture3D(InjectedEmissivePhase, 3, FLOAT4_FMT, float16_c4, NON_COHERENT);
DefineRWTexture3D(InjectedExtinctionGB, 4, FLOAT2_FMT, float16_c2, NON_COHERENT);
#endif

float EsmTap(float3 wpos, uint slice)
{
	const float3 pos = TRANSFORM(float4(wpos, 1.0f), WorldToCascades[slice]).xyz;
#if defined(FOG_SHADOW_CSM)
	const float bias = 0.0005f;
	const float4 occ = tex2DGatherRed(EsmShadowMap, float3(pos.xy, float(slice)), LinearClampCS);
	return dot(step(occ - broadcast4(bias), broadcast4(pos.z)), broadcast4(0.25f));
#else
	const float esm = tex3DLod(EsmShadowMap, float3(pos.xy, (float(slice) + 0.5f) / MAX_CASCADES), 0, LinearClampCS).x;
	return saturate(exp(min(ESM_EXPONENT * pos.z + log(max(esm, 1e-30f)), 0.0f)));
#endif
}

float GetShadowEsm(float3 wpos, float linearDepth)
{
	if (ShadowmapRange <= 0.0f)
		return 1.0f;
	const uint slice = uint(dot(float4(greaterThan(broadcast4(linearDepth), CascadeZRanges)), broadcast4(1.0f)));
	if (slice >= NumCascades)
		return 1.0f;
	const float weight = saturate((CascadeZRanges[slice] - linearDepth) / CascadeFadeRanges[slice]);
	float shadow = EsmTap(wpos, slice);
	if (weight != 1.0f && slice + 1 < NumCascades)
		shadow = lerp(EsmTap(wpos, slice + 1), shadow, weight);
	return lerp(1.0f, shadow, ShadowStrength);
}


float ScatterOctavePhase(float anisotropy, float anisotropy2, float lobeMix, float lobeScale, float cosTheta)
{
	const float lobe = lerp(HenyeyGreensteinPhase(anisotropy * lobeScale, cosTheta),
		HenyeyGreensteinPhase(anisotropy2 * lobeScale, cosTheta), lobeMix);
	return lerp(lobe, 1.0f / (4.0f * PI), PhaseIsotropicFloor);
}

struct TLightEnumCallback
{
	float3 Lighting;
	float3 wpos;
	float3 CenterWpos;
	float3 worldDir;
	float3 ViewDir;
	float PhaseAnisotropy;
	float FroxelRadius;

	float EvaluateLightSample(const in TLightParams lightParams, float3 samplePos, float clampRadius)
	{
		float3 nnL = (lightParams.Position - samplePos);
		float  light_dist_sqr = dot(nnL, nnL);
		float3 L = nnL * rsqrt(light_dist_sqr + MIN_LIGHT_DISTANCE_SQUARED);
		light_dist_sqr = max(light_dist_sqr, Square(clampRadius));
		float  light_inv_dist = rsqrt(light_dist_sqr + MIN_LIGHT_DISTANCE_SQUARED);
		const float attenuation = ComputePointLightAttenuation(
			lightParams, samplePos, nnL, light_dist_sqr, light_inv_dist, L
		);

		const float cosTheta = dot(L, worldDir);
		const float phase = lerp(HenyeyGreensteinPhase(PhaseAnisotropy, -cosTheta), 1.0f / (4.0f * PI), PhaseIsotropicFloor);

		float shadow = 1.0f;
#if defined(LIGHT_SHADOW)
		if (lightParams.GetHasShadowMap() && LightShadowsStrength > 0.05f)
		{
			shadow = GetLightShadow(
				lightParams.Position,
				samplePos,
				broadcast3(0.0f),
				lightParams.GetLightShadowIndex(),
				lightParams.GetIsPointLight(),
				lightParams.GetInLargeAtlas()
			);
		}
#endif

		if (lightParams.GetHasShadowMap() && lightParams.GetLightShadowIndex() < VolShadowLightCount)
		{
			const float3 uvw = lightParams.GetVolumetricShadowUVW(samplePos, float3(tex3DSize(VolumetricShadowMap).xyz));
			shadow *= tex3DLod(VolumetricShadowMap, uvw, 0, TrilinearClampCS);
		}

		return attenuation * shadow * phase;
	}

	void Enum(const in TLightParams lightParams, uint lightIndex)
	{
		const float3 toLight = lightParams.Position - CenterWpos;
		const float clampRadius = max(max(lightParams.SourceRadius, 0.05f), FroxelRadius * (TemporalBlend < 1.0f ? 2.0f / TEMPORAL_FRAMES : 1.0f));
		float lighting = 0.0f;
		if (dot(toLight, toLight) < Square(FroxelRadius * 4.0f))
		{
			for (uint tap = 0; tap < ShadowTaps; ++tap)
			{
				const float offset = (2.0f * (tap + 0.5f) / ShadowTaps - 1.0f) * FroxelRadius;
				lighting += EvaluateLightSample(lightParams, CenterWpos + ViewDir * offset, clampRadius);
			}
			lighting /= ShadowTaps;
		}
		else
		{
			lighting = EvaluateLightSample(lightParams, wpos, clampRadius);
		}

		Lighting += lightParams.Color * lighting;
	}
};

template <typename TLightEnumerator>
void EnumClusterLights(int3 cluster, inout TLightEnumerator lightEnumerator)
{
	uint2 cluster_data = tex3DFetch(LightsClusterTexture, cluster).xy;
	uint  light_index = cluster_data.x;
	uint  radial_lights = cluster_data.y & 0xFFFFFu;
	uint  volume_lights = cluster_data.y >> 20;

	light_index += volume_lights;
	uint end_index = light_index + radial_lights;

	for (; light_index < end_index; ++light_index)
	{
		uint light_params_index = ClusterIndexFetch(TEXTURE_ARG(LightsIndexTexture), light_index);
		TLightParams lightParams = LightsParamsBuffer[light_params_index];
		lightEnumerator.Enum(lightParams, light_params_index);
	}
}

int2 CalculateClusterTile(float2 screen_pos)
{
	return int2(screen_pos * ClusterViewport * ClusterSlices.xy);
}

float CalculateClusterSlice(float linear_depth)
{
	float log_depth = log2(linear_depth);
	return mad(log_depth, ClusterParams.x, ClusterParams.y);
}

float CalculateClusterDepth(int slice)
{
	return pow(2.0f, (slice - ClusterParams.y) / ClusterParams.x);
}

//Halton (2, 3, 5) — low-discrepancy 3D offsets for the density sample jitter. Consecutive frames use a
//point and then its mirror (antithetic pairs): each pair averages to the mean, so the temporal blend's
//residual ripple cancels pairwise instead of throbbing at the cycle frequency in dense fog
GLOBAL_CONST float3 DensityJitterTable[8] = {
	float3(0.5000f, 0.3333f, 0.2000f), float3(0.2500f, 0.6667f, 0.4000f),
	float3(0.7500f, 0.1111f, 0.6000f), float3(0.1250f, 0.4444f, 0.8000f),
	float3(0.6250f, 0.7778f, 0.0400f), float3(0.3750f, 0.2222f, 0.2400f),
	float3(0.8750f, 0.5556f, 0.4400f), float3(0.0625f, 0.8889f, 0.6400f),
};

float3 DensityJitter(uint temporalFrame, uint phase)
{
	const float3 jitter = DensityJitterTable[(temporalFrame / 2u + phase) % 8u];
	return ((temporalFrame + phase) & 1u) != 0u ? broadcast3(1.0f) - jitter : jitter;
}

uint FroxelJitterPhase(uint3 froxel)
{
	//Hashed phases, not an ordered tile — a repeating pattern gives every neighborhood the same phase
	//subset, so their means cycle in lockstep and the temporal clamp drags the whole screen through the
	//jitter cycle together: a global throb in dense fog
	uint seed = froxel.x + (froxel.y << 10) + (froxel.z << 20);
	seed ^= 2747636419u;
	seed *= 2654435769u;
	seed ^= seed >> 16;
	seed *= 2654435769u;
	seed ^= seed >> 16;
	return seed;
}

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const float3 vbufferSize = float3(tex3DSize(IntegratedScattering).xyz);

	float2 screen = float2(DISPATCH_THREAD_ID.xy);
	screen.xy += broadcast2(0.5f);
	screen /= vbufferSize.xy;

	const float3 densityJitter = DensityJitter(TemporalFrame, FroxelJitterPhase(DISPATCH_THREAD_ID.xyz));

	const float3 viewDir = lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screen.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screen.x),
		screen.y
	).xyz;
	const float3 worldDir = normalize(viewDir);

	float i = DISPATCH_THREAD_ID.z + 0.5f;
	if (VolumetricFogSliceToLinearDepthW(max(i - 2.5f, 0.0f), vbufferSize.z, RangeStart, RangeLength) > tex2DFetch(TileMaxDepth, int2(DISPATCH_THREAD_ID.xy)))
	{
		RW_textureStore(IntegratedScattering, int3(DISPATCH_THREAD_ID), broadcast3(0.0f));
		RW_textureStore(Extinction, int3(DISPATCH_THREAD_ID), broadcast3(0.0f));
		return;
	}

	float froxelNearZ = VolumetricFogSliceToLinearDepthW(i - 0.5f, vbufferSize.z, RangeStart, RangeLength);
	float froxelFarZ = VolumetricFogSliceToLinearDepthW(i + 0.5f, vbufferSize.z, RangeStart, RangeLength);
	float froxelCenter = (froxelFarZ + froxelNearZ) / 2.0f;

	const float densityFarZ = (DISPATCH_THREAD_ID.z >= vbufferSize.z - 1 && ExtendLastSlice != 0) ? FrustumFarZ : froxelFarZ;

	//3D-jitter the fog sampling ray within the froxel — fog boundaries dither instead of quantizing to the
	//froxel grid, and the temporal accumulation converges to the true partial coverage; volumes instead
	//integrate deterministically on the center ray with footprint-expanded coverage
	float2 densityScreen = screen;
	float sampleT = 0.5f;
	if (TemporalBlend < 1.0f)
	{
		densityScreen = (float2(DISPATCH_THREAD_ID.xy) + densityJitter.xy) / vbufferSize.xy;
		sampleT = densityJitter.z;
	}
	const float3 densityViewDir = lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], densityScreen.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], densityScreen.x),
		densityScreen.y
	).xyz;

	float4 froxelPosition = float4(TexToProjectionCoords(screen), DelinearizeDepth(froxelNearZ), 1.0f);
	froxelPosition = TRANSFORM(froxelPosition, ViewProjectionInverse);
	froxelPosition.xyz /= froxelPosition.w;
	froxelPosition.w = 1.0f;

	float3 froxelDirection = viewDir * (densityFarZ - froxelNearZ);

	//froxelCenter, not the extended-slice mid-depth — an extended-slice footprint would dilute volumes binned there to invisibility
	const float3 footprintX = lerp(ScreenToWorld[3] - ScreenToWorld[1], ScreenToWorld[2] - ScreenToWorld[0], screen.y).xyz * (froxelCenter / vbufferSize.x);
	const float3 footprintY = (lerp(ScreenToWorld[0], ScreenToWorld[2], screen.x) - lerp(ScreenToWorld[1], ScreenToWorld[3], screen.x)).xyz * (froxelCenter / vbufferSize.y);
	const float footprintSize = max(length(footprintX), length(footprintY));
	const float froxelWorldSize = length(froxelDirection);

	float3 volumeScattering = broadcast3(0.0f);
	float3 volumeExtinction = broadcast3(0.0f);
	float3 emissiveAcc = broadcast3(0.0f);
	float phaseAcc = 0.0f;
	float fogPhaseWeight = 0.0f;

	const int3 volumeCluster = int3(DISPATCH_THREAD_ID.xy / VolumeClusterGroupXY, DISPATCH_THREAD_ID.z / VolumeClusterGroupZ);
	const uint2 volumeClusterData = tex3DFetch(VolumeClusters, volumeCluster).xy;
	for (uint v = 0; v < volumeClusterData.y; ++v)
	{
		const uint volumeIndex = ClusterIndexFetch(TEXTURE_ARG(VolumeClustersIndex), volumeClusterData.x + v);
		const TVolumeData volumeData = Volumes[volumeIndex];
		float3 volumeDirection = TRANSFORM3(froxelDirection, MAT4TO3(volumeData.WorldInverse));
		float3 volumePosition = TRANSFORM(froxelPosition, volumeData.WorldInverse).xyz;

		const float3 expand = 0.5f * (abs(TRANSFORM3(footprintX, MAT4TO3(volumeData.WorldInverse))) + abs(TRANSFORM3(footprintY, MAT4TO3(volumeData.WorldInverse))));
		const float3 expandScale = broadcast3(1.0f) / (broadcast3(1.0f) + 2.0f * expand);

		float froxelSize = length(volumeDirection);
		volumeDirection /= froxelSize;

		float tmin, tmax;
		if (IntersectRayAABB(volumePosition, volumeDirection, broadcast3(-0.5f) - expand, broadcast3(0.5f) + expand, tmin, tmax) && tmin < froxelSize)
		{
			tmax = min(tmax, froxelSize);

			TParticipatingMediumParams mediumParams;
			GetMediumParams(volumeData, mediumParams);

			float tapEdges[VOLUME_DENSITY_TAPS];
			float edgeAvg = 0.0f;
			UNROLL_LOOP
			for (uint tap = 0; tap < VOLUME_DENSITY_TAPS; ++tap)
			{
				const float tapT = lerp(tmin, tmax, (float(tap) + 0.5f) / float(VOLUME_DENSITY_TAPS));
				tapEdges[tap] = VolumeEdge(volumeData, mediumParams, (volumePosition + volumeDirection * tapT) * expandScale);
				edgeAvg += tapEdges[tap];
			}
			edgeAvg /= float(VOLUME_DENSITY_TAPS);

			float density = 0.0f;
			switch (volumeData.DensityFunction)
			{
			case DensityFunctionUniform:
			{
				TDensityUniformParams densityParams;
				GetDensityParams(volumeData, densityParams);
				density = densityParams.Density * edgeAvg * (tmax - tmin);
			} break;
			case DensityFunctionExponential:
			{
				TDensityExponentialParams densityParams;
				GetDensityParams(volumeData, densityParams);
				const float falloff = densityParams.Falloff;
				const float t0 = max(tmin, 0.0f);
				const float dt = tmax - t0;
				//Local Z runs [-0.5, 0.5] inside the unit shape; measure the exponential from the shape floor
				const float z0 = (volumePosition.z + volumeDirection.z * t0) * expandScale.z + 0.5f;
				const float z1 = z0 + volumeDirection.z * expandScale.z * dt;
				const float zA = max(z0, 0.0f);
				const float zB = max(z1, 0.0f);
				const float fdz = falloff * volumeDirection.z * expandScale.z;
				const float above = abs(fdz) * dt > 1e-4f ?
					(exp(-falloff * zA) - exp(-falloff * zB)) / fdz :
					dt * exp(-falloff * 0.5f * (zA + zB));
				density = densityParams.Density * edgeAvg * above;
			} break;
			case DensityFunctionNoise:
			{
				TDensityNoiseParams densityParams;
				GetDensityParams(volumeData, densityParams);
				const float sampleExtent = max((tmax - tmin) * froxelWorldSize / (froxelSize * float(VOLUME_DENSITY_TAPS)), footprintSize);
				float noiseAvg = 0.0f;
				UNROLL_LOOP
				for (uint tap = 0; tap < VOLUME_DENSITY_TAPS; ++tap)
				{
					const float tapT = lerp(tmin, tmax, (float(tap) + 0.5f) / float(VOLUME_DENSITY_TAPS));
					const float3 tapWorld = froxelPosition.xyz + froxelDirection * (tapT / froxelSize);
					noiseAvg += NoiseShape(densityParams, tapWorld, tapEdges[tap], sampleExtent, TEXTURE_ARG(VolumetricNoise));
				}
				density = densityParams.Density * (tmax - tmin) * (noiseAvg / float(VOLUME_DENSITY_TAPS));
			} break;
			}

			density *= expandScale.x * expandScale.y * expandScale.z;
			density *= (densityFarZ - froxelNearZ) / (froxelSize * (froxelFarZ - froxelNearZ));

			volumeScattering += mediumParams.Scattering * density;
			volumeExtinction += mediumParams.Extinction * density;
			phaseAcc += mediumParams.Phase * dot(mediumParams.Scattering, broadcast3(1.0f / 3.0f)) * density;
		}
	}

	if (GlobalFogActive())
	{
		const float density = GlobalFogDensityAt(EyePosWorld + densityViewDir * lerp(froxelNearZ, froxelFarZ, sampleT), EyePosWorld + viewDir * froxelCenter,
			froxelFarZ - froxelNearZ, abs(viewDir.z) * (froxelFarZ - froxelNearZ), true, true, true, TEXTURE_ARG(VolumetricNoise), GetTerrainNormalMap(), GetTerrainHeightMap());
		volumeScattering += GlobalFogScattering * density;
		volumeExtinction += GlobalFogExtinction * density;
		phaseAcc += GlobalFog.Phase * dot(GlobalFogScattering, broadcast3(1.0f / 3.0f)) * density;
		fogPhaseWeight = dot(GlobalFogScattering, broadcast3(1.0f / 3.0f)) * density;
	}

#if defined(INTEGRATE_INJECTION)
	const float4 injectedSE = RW_textureLoad(InjectedScatteringExtinction, int3(DISPATCH_THREAD_ID));
	const float4 injectedEP = RW_textureLoad(InjectedEmissivePhase, int3(DISPATCH_THREAD_ID));
	const float2 injectedEGB = RW_textureLoad(InjectedExtinctionGB, int3(DISPATCH_THREAD_ID));
	volumeScattering += injectedSE.rgb;
	volumeExtinction += float3(injectedSE.a, injectedEGB.x, injectedEGB.y);
	emissiveAcc += injectedEP.rgb;
	phaseAcc += injectedEP.a;
#endif

	//Densities are per meter of path but every downstream dt is a view-Z delta; bake the ray length per view-Z meter
	//into the medium so the integrals measure the actual path (viewDir is z-normalized, so its length is 1/cos)
	const float rayScale = length(viewDir);
	volumeScattering *= rayScale;
	volumeExtinction *= rayScale;
	emissiveAcc *= rayScale;
	phaseAcc *= rayScale;
	fogPhaseWeight *= rayScale;

	RW_textureStore(Extinction, int3(DISPATCH_THREAD_ID), volumeExtinction);

	const float volumeWeight = dot(volumeScattering, broadcast3(1.0f / 3.0f));

	const int2 clusterTile = CalculateClusterTile(screen * RTSize);
	const float clusterNearSlice = max(CalculateClusterSlice(froxelNearZ), 0.0f);
	const float clusterFarSlice = max(CalculateClusterSlice(froxelFarZ), 0.0f);
	const float sliceBegin = min(floor(clusterNearSlice), ClusterSlices.z - 1.0f);
	const float sliceEnd = clamp(ceil(clusterFarSlice), sliceBegin + 1.0f, ClusterSlices.z);

	uint anyLights = 0;
	for (float peekSlice = sliceBegin; peekSlice < sliceEnd; ++peekSlice)
		anyLights |= tex3DFetch(LightsClusterTexture, int3(clusterTile, peekSlice)).y & 0xFFFFFu;

	const float emissiveWeight = dot(emissiveAcc, broadcast3(1.0f / 3.0f));
	if (anyLights == 0 && volumeWeight <= 0.0f && emissiveWeight <= 0.0f)
	{
		RW_textureStore(IntegratedScattering, int3(DISPATCH_THREAD_ID), broadcast3(0.0f));
		return;
	}

	float3 planetPos = EyePosPlanet + viewDir * froxelCenter * PlanetScaleRcp;
	if (length(planetPos) <= (PlanetRadius + PlanetRadiusOffset))
	{
		// Apply a position offset to make sure no artefact are visible close to the earth boundaries for large voxel.
		planetPos = normalize(planetPos) * (PlanetRadius + PlanetRadiusOffset + 0.001f);
	}
	MediumSampleRGB atmosphereMedium = sampleMediumRGB(planetPos);
	//Atmosphere coefficients are per kilometer; the froxel integral and the volume media step in meters
	atmosphereMedium.scattering *= 0.001f * rayScale;
	atmosphereMedium.extinction *= 0.001f * rayScale;

	float3 mediumScattering = atmosphereMedium.scattering + volumeScattering;
	float3 mediumExtinction = atmosphereMedium.extinction + volumeExtinction;

	float atmosphereWeight = dot(atmosphereMedium.scattering, broadcast3(1.0f / 3.0f));
	float phaseAnisotropy = (phaseAcc + MiePhaseG * atmosphereWeight) / max(volumeWeight + atmosphereWeight, 1e-9f);
	const float fogShare = fogPhaseWeight / max(volumeWeight + atmosphereWeight, 1e-9f);
	const float phaseMix = GlobalFog.PhaseMix * fogShare;

	float sampleDepth = froxelCenter;
	if (TemporalBlend < 1.0f)
	{
		//Antithetic table offset, not an index ramp — the ramp swept the sample depth as a slow sawtooth,
		//which throbbed through the temporal blend in dense fog
		const float halfJitter = min((froxelFarZ - froxelNearZ) * 0.5f, JitterCapMeters);
		sampleDepth = froxelCenter + halfJitter * (densityJitter.z * 2.0f - 1.0f);
	}

	TLightEnumCallback lightEnumerator;
	lightEnumerator.worldDir = worldDir;
	lightEnumerator.ViewDir = viewDir;
	lightEnumerator.wpos = EyePosWorld + viewDir * sampleDepth;
	lightEnumerator.CenterWpos = EyePosWorld + viewDir * froxelCenter;
	lightEnumerator.PhaseAnisotropy = phaseAnisotropy;
	lightEnumerator.FroxelRadius = (froxelFarZ - froxelNearZ) * 0.5f;

	float3 sceneLightInScatter = broadcast3(0.0f);
	if (volumeWeight > 0.0f)
	{
		float ambientOcclusion = 1.0f;
		if (GlobalFog.AmbientOcclusion > 0.0f && GlobalFog.Density + GlobalFog.CloudDensity > 0.0f)
		{
			const float3 aoPosition = EyePosWorld + viewDir * froxelCenter;
			const float terrainZ = TerrainWorldZ(aoPosition.xy, GetTerrainHeightMap());
			float bandTop = terrainZ;
			if (GlobalFog.Density > 0.0f)
				bandTop = max(bandTop, terrainZ + GlobalFog.Height);
			if (GlobalFog.CloudDensity > 0.0f)
				bandTop = max(bandTop, terrainZ + GlobalFog.CloudHeight + GlobalFog.CloudThickness);
			const float pathUp = max(bandTop - aoPosition.z, 0.0f);
			if (pathUp > 0.0f)
			{
				const float3 midPosition = float3(aoPosition.xy, aoPosition.z + 0.5f * pathUp);
				const float midDensity = GlobalFogDensityAt(midPosition, midPosition, 0.0f, pathUp, false, true, true,
					TEXTURE_ARG(VolumetricNoise), GetTerrainNormalMap(), GetTerrainHeightMap());
				const float tauUp = dot(GlobalFogExtinction, broadcast3(1.0f / 3.0f)) * midDensity * pathUp;
				ambientOcclusion = exp(-GlobalFog.AmbientOcclusion * tauUp);
			}
		}
		sceneLightInScatter = EnvDiffuseSH[SHc4L00_c5L20].xyz * (AmbientIntensity * ambientOcclusion * (1.0f / PI)) * volumeScattering;
		const float localInterception = 1.0f - exp(-dot(volumeExtinction, broadcast3(1.0f / 3.0f)) / rayScale * 100.0f);
		const float powder = lerp(1.0f, localInterception, GlobalFog.Powder * fogShare);
		if (SunIntensity > 0.0f)
		{
			const float fogShadowGate = smoothstep(0.85f, 0.95f, dot(AtmosphereLightDirWorld, ShadowDirWorld));
			for (uint sceneLight = 0; sceneLight < NumSceneLights; ++sceneLight)
			{
				const float3 toLight = -(sceneLight == 0 ? AtmosphereLightDirWorld : AtmosphereLightDirWorld2);
				const float lightCos = -dot(toLight, worldDir);
				float shadow = 1.0f;
				float fom = 1.0f;
				if (sceneLight != 0)
				{
					fom = lerp(1.0f, SampleOpacityShadow(TEXTURE_ARG(OpacityShadowFom), SAMPLER_ARG(LinearClampCS), lightEnumerator.CenterWpos, froxelCenter, sceneLight), ShadowStrength);
				}
				else if (fogShadowGate > 0.0f)
				{
					shadow = 0.0f;
					for (uint tap = 0; tap < ShadowTaps; ++tap)
						shadow += GetShadowEsm(EyePosWorld + viewDir * lerp(froxelNearZ, froxelFarZ, (tap + 0.5f) / ShadowTaps), froxelCenter);
					shadow /= ShadowTaps;
					shadow = lerp(1.0f, shadow, fogShadowGate);
					fom = lerp(1.0f, SampleOpacityShadow(TEXTURE_ARG(OpacityShadowFom), SAMPLER_ARG(LinearClampCS), lightEnumerator.CenterWpos, froxelCenter, sceneLight), ShadowStrength * fogShadowGate);
				}
				float response = ScatterOctavePhase(phaseAnisotropy, GlobalFog.Phase2, phaseMix, 1.0f, lightCos) * fom * powder;
				if (GlobalFog.MultiScatter > 0.0f)
				{
					const float msGate = 1.0f - fom * (1.0f - localInterception);
					const float amp = 0.5f * GlobalFog.MultiScatter * msGate * fogShare;
					const float fom1 = sqrt(fom);
					response += amp * ScatterOctavePhase(phaseAnisotropy, GlobalFog.Phase2, phaseMix, 0.5f, lightCos) * fom1;
					response += amp * amp * ScatterOctavePhase(phaseAnisotropy, GlobalFog.Phase2, phaseMix, 0.25f, lightCos) * sqrt(fom1);
				}
				const float3 luminance = SceneLights[sceneLight].Intensity * UnpackBGRA(SceneLights[sceneLight].DiffuseColor).rgb *
					GetTransmittance(TEXTURE_ARG(TransmittanceLUT), LinearClampCS, planetPos, toLight);
				sceneLightInScatter += luminance * (shadow * response * SunIntensity) * volumeScattering;
			}
		}
	}

	float3 extinction = broadcast3(1.0f);
	float3 luminance = broadcast3(0.0f);

	{
		if (anyLights == 0)
		{
			const float3 SampleTransmittance = exp(-mediumExtinction * (froxelFarZ - froxelNearZ));
			const float3 S = sceneLightInScatter + emissiveAcc;
			luminance = (S - S * SampleTransmittance) / max(mediumExtinction, broadcast3(1e-6f));
			extinction = SampleTransmittance;
		}
		else
		{
			float previousDepth = froxelNearZ;
			for (float clusterSlice = sliceBegin; clusterSlice < sliceEnd; ++clusterSlice)
			{
				lightEnumerator.Lighting = float3(0, 0, 0);
				float clusterLinearDepth = (clusterSlice >= ClusterSlices.z - 1.0f) ?
					froxelFarZ : clamp(CalculateClusterDepth(int(clusterSlice) + 1), previousDepth, froxelFarZ);
				float dt = clusterLinearDepth - previousDepth;
				previousDepth = clusterLinearDepth;

				EnumClusterLights(int3(clusterTile, clusterSlice), lightEnumerator);

				float3 SampleTransmittance = exp(-mediumExtinction * dt);
				float3 S = lightEnumerator.Lighting * mediumScattering + sceneLightInScatter + emissiveAcc;
				float3 Sint = (S - S * SampleTransmittance) / max(mediumExtinction, broadcast3(1e-6f));

				luminance += Sint * extinction;
				extinction *= SampleTransmittance;
			}
		}
	}

	RW_textureStore(IntegratedScattering, int3(DISPATCH_THREAD_ID), luminance / (froxelFarZ - froxelNearZ));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(ACCUMULATE)

#define regAtmosphereParams       3
#include "AtmosphereScatteringModel.fh"

DefineTexture2D(CS, TileMaxDepth, 0, FLOAT_FMT);
DefineTexture3D(CS, TemporalExtinction, 1, FLOAT3_FMT);

DefineRWTexture3D(IntegratedScattering, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);
DefineRWTexture3D(Extinction, 1, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const uint3 vbufferSize = tex3DSize(IntegratedScattering).xyz;

	const int2 tile = int2(DISPATCH_THREAD_ID.xy);
	if (any(greaterThanEqual(tile, int2(vbufferSize.xy))))
		return;

	float3 luminance = broadcast3(0.0f);
	float3 extinction = broadcast3(1.0f);
	const float tileMaxDepth = tex2DFetch(TileMaxDepth, tile);
	const int sliceEnd = min(int(vbufferSize.z), int(LinearDepthToVolumetricFogSliceW(tileMaxDepth, float(vbufferSize.z), RangeStart, RangeLength)) + 3);
	float froxelNearZ = VolumetricFogSliceToLinearDepthW(0.0f, float(vbufferSize.z), RangeStart, RangeLength);
	for (int slice = 0; slice < sliceEnd; ++slice)
	{
		const float froxelFarZ = VolumetricFogSliceToLinearDepthW(slice + 1.0f, float(vbufferSize.z), RangeStart, RangeLength);
		const float dt = froxelFarZ - froxelNearZ;
		froxelNearZ = froxelFarZ;

		const float3 luminanceSample = RW_textureLoad(IntegratedScattering, int3(tile, slice)).xyz * dt;
		const float3 extinctionSample = exp(-((TemporalBlend < 1.0f) ?
			tex3DFetch(TemporalExtinction, int3(tile, slice)).xyz :
			RW_textureLoad(Extinction, int3(tile, slice)).xyz) * dt);

		luminance += luminanceSample * extinction;
		extinction *= extinctionSample;

		RW_textureStore(IntegratedScattering, int3(tile, slice), luminance);
		RW_textureStore(Extinction, int3(tile, slice), extinction);
	}
	for (int slice = sliceEnd; slice < int(vbufferSize.z); ++slice)
	{
		RW_textureStore(IntegratedScattering, int3(tile, slice), luminance);
		RW_textureStore(Extinction, int3(tile, slice), extinction);
	}
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(COMPOSE) || defined(COMPOSE_UNIFIED)

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture3D(PS, IntegratedScattering, 1, FLOAT3_FMT);
DefineTexture3D(PS, IntegratedExtinction, 2, FLOAT3_FMT);
DefineTexture3D(PS, FarIntegratedScattering, 3, FLOAT3_FMT);
DefineTexture3D(PS, FarIntegratedExtinction, 4, FLOAT3_FMT);
#if defined(COMPOSE_UNIFIED)
DefineTexture2D(PS, AtmosphereInScatter, 5, FLOAT3_FMT);
DefineTexture2D(PS, AtmosphereExtinction, 6, FLOAT3_FMT);
#endif

float3 SampleFogBicubic(uniform RESOURCE_TYPE(TEXTURE_3D, FLOAT3_FMT) volume, float2 screen, float sliceW)
{
	float2 uv0, uv1, g0;
	BicubicSetup(screen, float2(tex3DSize(volume).xy), uv0, uv1, g0);
	const float2 g1 = broadcast2(1.0f) - g0;

	return g0.y * (g0.x * tex3DLod(volume, float3(uv0.x, uv0.y, sliceW), 0, TrilinearClampPS) +
	               g1.x * tex3DLod(volume, float3(uv1.x, uv0.y, sliceW), 0, TrilinearClampPS)) +
	       g1.y * (g0.x * tex3DLod(volume, float3(uv0.x, uv1.y, sliceW), 0, TrilinearClampPS) +
	               g1.x * tex3DLod(volume, float3(uv1.x, uv1.y, sliceW), 0, TrilinearClampPS));
}

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, scattering, 0);
	DECL_FO_BLEND(extinction);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const float rawDepth = tex2DFetch(DepthMap, int2(FRAG_POS));
	const float linearDepth = LinearizeDepth(rawDepth);

	const float2 renderTargetParams = rcp(float2(tex2DSize(DepthMap).xy));
	const float2 screen = CalculateAdjustedTexCoord(FRAG_POS, renderTargetParams);

	const float sliceCount = float(tex3DSize(IntegratedScattering).z);
	float sliceZ0, sliceZ1, sliceFraction;
	bool firstSlice;
	VolumetricFogSliceCoords(linearDepth, sliceCount, RangeStart, RangeLength, sliceZ0, sliceZ1, sliceFraction, firstSlice);
	const float3 scattering0 = firstSlice ? broadcast3(0.0f) : SampleFogBicubic(TEXTURE_ARG(IntegratedScattering), screen, sliceZ0);
	const float3 transmittance0 = firstSlice ? broadcast3(1.0f) : tex3DLod(IntegratedExtinction, float3(screen, sliceZ0), 0, TrilinearClampPS);
	float3 scatteringSample, extinctionSample;
	ReconstructVolumetricFog(
		scattering0, SampleFogBicubic(TEXTURE_ARG(IntegratedScattering), screen, sliceZ1),
		transmittance0, tex3DLod(IntegratedExtinction, float3(screen, sliceZ1), 0, TrilinearClampPS),
		sliceFraction, scatteringSample, extinctionSample);

	if (linearDepth > FarWindow.x)
	{
		const float farSliceCount = float(tex3DSize(FarIntegratedScattering).z);
		VolumetricFogSliceCoords(linearDepth, farSliceCount, FarWindow.x, FarWindow.y, sliceZ0, sliceZ1, sliceFraction, firstSlice);
		const float3 farScattering0 = firstSlice ? broadcast3(0.0f) : SampleFogBicubic(TEXTURE_ARG(FarIntegratedScattering), screen, sliceZ0);
		const float3 farTransmittance0 = firstSlice ? broadcast3(1.0f) : tex3DLod(FarIntegratedExtinction, float3(screen, sliceZ0), 0, TrilinearClampPS);
		float3 farInScatter, farTransmittance;
		ReconstructVolumetricFog(
			farScattering0, SampleFogBicubic(TEXTURE_ARG(FarIntegratedScattering), screen, sliceZ1),
			farTransmittance0, tex3DLod(FarIntegratedExtinction, float3(screen, sliceZ1), 0, TrilinearClampPS),
			sliceFraction, farInScatter, farTransmittance);
		scatteringSample += farInScatter * extinctionSample;
		extinctionSample *= farTransmittance;
	}

#if defined(COMPOSE_UNIFIED)
	//Sky already carries the full atmosphere via SKY_ONLY, so it only gets the fog prefix in front of it.
	if (rawDepth > SKY_DEPTH)
	{
		const float3 atmosphereScattering = tex2DFetch(AtmosphereInScatter, int2(FRAG_POS));
		const float3 atmosphereTransmittance = tex2DFetch(AtmosphereExtinction, int2(FRAG_POS));
		const TParticipatingMedia media = CombineFogAtmosphere(scatteringSample, extinctionSample, atmosphereScattering, atmosphereTransmittance);
		scatteringSample = media.Scattering;
		extinctionSample = media.Transmittance;
	}
#endif

	FRAG_OUT(scattering) = gvec4(scatteringSample);
	FRAG_OUT(extinction) = gvec4(extinctionSample);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = Src1Color;

	STENCIL = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(INJECT)

#include "Bindless.fh"

DefineStructBuffer(VS, RasterParticles, 0, TVolumetricRasterParticle);
DefineStructBuffer(VS, RasterInstances, 1, uint);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
	DECL_INTERP(float2, lateral);
	DECL_INTERP(float4, payloadSE);
	DECL_INTERP(float4, payloadEP);
	DECL_INTERP(float2, payloadExtGB);
	DECL_FLAT_INTERP(uint, textureHandle);
	DECL_RT_SLICE(slice_id);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	const uint instanceWord = RasterInstances[INSTANCE_ID];
	const TVolumetricRasterParticle particle = RasterParticles[instanceWord >> 8];
	const uint slice = instanceWord & 0xFFu;
	INTERP(slice_id) = slice;

	const float sliceNearZ = VolumetricFogSliceToLinearDepthW(float(slice), float(SliceCount), RangeStart, RangeLength);
	const float sliceFarZ = VolumetricFogSliceToLinearDepthW(float(slice) + 1.0f, float(SliceCount), RangeStart, RangeLength);
	const float particleViewZ = TRANSFORM(float4(particle.Position, 1.0f), View).z;
	const float filterHalf = 0.5f * VOLUMETRIC_PARTICLE_FILTER * (sliceFarZ - sliceNearZ);
	const float radiusZ = sqrt(particle.Radius * particle.Radius + filterHalf * filterHalf);
	const float u0 = clamp((sliceNearZ - particleViewZ) / radiusZ, -1.0f, 1.0f);
	const float u1 = clamp((sliceFarZ - particleViewZ) / radiusZ, -1.0f, 1.0f);
	const float zFactor = (particle.Radius / radiusZ) * radiusZ *
		((u1 - u1 * u1 * u1 / 3.0f) - (u0 - u0 * u0 * u0 / 3.0f)) / max(sliceFarZ - sliceNearZ, 1e-4f);

	float2 corner;
	corner.x = (VERTEX_ID == 1 || VERTEX_ID == 3 || VERTEX_ID == 4) ? 1.0f : -1.0f;
	corner.y = (VERTEX_ID == 2 || VERTEX_ID == 4 || VERTEX_ID == 5) ? 1.0f : -1.0f;
	INTERP(lateral) = corner;

	const float rotSin = sin(particle.Rotation);
	const float rotCos = cos(particle.Rotation);
	const float2 rotated = float2(corner.x * rotCos - corner.y * rotSin, corner.x * rotSin + corner.y * rotCos);
	const float3 right = TRANSFORM(float4(1.0f, 0.0f, 0.0f, 0.0f), ViewInverse).xyz;
	const float3 up = TRANSFORM(float4(0.0f, 1.0f, 0.0f, 0.0f), ViewInverse).xyz;
	const float3 worldCorner = particle.Position + (right * rotated.x + up * rotated.y) * particle.Radius;
	VERT_POS = TRANSFORM(float4(worldCorner, 1.0f), ViewProjection);

	const float2 frame = float2(float(particle.TexFrame & 0xFFFFu), float(particle.TexFrame >> 16));
	const float2 frameCounts = float2(float(particle.TexFrameCounts & 0xFFFFu), float(particle.TexFrameCounts >> 16));
	INTERP(uv) = (frame + float2(0.5f + 0.5f * corner.x, 0.5f - 0.5f * corner.y)) / frameCounts;

	const float2 se0 = UnpackHalf2(particle.ScatteringExtinction.x);
	const float2 se1 = UnpackHalf2(particle.ScatteringExtinction.y);
	const float2 ep0 = UnpackHalf2(particle.EmissivePhase.x);
	const float2 ep1 = UnpackHalf2(particle.EmissivePhase.y);
	INTERP(payloadSE) = float4(se0.x, se0.y, se1.x, se1.y) * zFactor;
	INTERP(payloadEP) = float4(ep0.x * zFactor, ep0.y * zFactor, ep1.x * zFactor, ep1.y);
	INTERP(payloadExtGB) = UnpackHalf2(particle.ExtinctionGB) * zFactor;
	INTERP(textureHandle) = particle.TextureHandle;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float16_c4, scatteringExtinction, 0);
	DECL_FO_RT(float16_c4, emissivePhase, 1);
	DECL_FO_RT(float16_c2, extinctionGB, 2);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const float2 lateral = INTERP(lateral);
	float3 tint;
	float shape;
	BRANCH
	if (IsEmptyBindlessHandle(INTERP(textureHandle)))
	{
		const float k = saturate(1.0f - dot(lateral, lateral));
		tint = broadcast3(1.0f);
		shape = k * k;
	}
	else
	{
		RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) tex = GetBindlessResourceRaw< RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) >(INTERP(textureHandle));
		const float4 texel = tex2DLod(tex, INTERP(uv), 0, TrilinearClampPS);
		tint = texel.rgb;
		shape = texel.a;
	}
	const float3 scattering = INTERP(payloadSE).rgb * tint * shape;
	FRAG_OUT(scatteringExtinction) = float4(scattering, INTERP(payloadSE).a * shape);
	FRAG_OUT(emissivePhase) = float4(INTERP(payloadEP).rgb * tint * shape, INTERP(payloadEP).a * dot(scattering, broadcast3(1.0f / 3.0f)));
	FRAG_OUT(extinctionGB) = float4(INTERP(payloadExtGB) * shape, 0.0f, 0.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	CULL = None;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = One;

	WRITE_MASK = 15;

	STENCIL = False;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#else

#error Unknown pass!

#endif