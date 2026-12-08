#include "Common.fh"
#include "VolumetricLightingDefinitions.h"

DefineRWTexture3D(VolumetricNoise, 0, FLOAT4_FMT, unorm8_c4, NON_COHERENT);

uint NoiseCellHash(int3 cell, int period)
{
	const uint3 wrapped = uint3((cell % period + period) % period);
	uint seed = wrapped.x + (wrapped.y << 8) + (wrapped.z << 16);
	seed ^= 2747636419u;
	seed *= 2654435769u;
	seed ^= seed >> 16;
	seed *= 2654435769u;
	seed ^= seed >> 16;
	seed *= 2654435769u;
	return seed;
}

float3 NoiseCellPoint(int3 cell, int period)
{
	const uint h = NoiseCellHash(cell, period);
	return float3(h & 1023u, (h >> 10) & 1023u, (h >> 20) & 1023u) / 1023.0f;
}

float PerlinGradient(int3 cell, float3 toSample, int period)
{
	const float3 g = NoiseCellPoint(cell, period) * 2.0f - broadcast3(1.0f);
	return dot(g, toSample) * rsqrt(max(dot(g, g), 1e-4f));
}

float PeriodicPerlin(float3 p, int period)
{
	const int3 base = int3(floor(p));
	const float3 f = frac(p);
	const float3 u = f * f * (3.0f - 2.0f * f);

	const float n000 = PerlinGradient(base + int3(0, 0, 0), f - float3(0, 0, 0), period);
	const float n100 = PerlinGradient(base + int3(1, 0, 0), f - float3(1, 0, 0), period);
	const float n010 = PerlinGradient(base + int3(0, 1, 0), f - float3(0, 1, 0), period);
	const float n110 = PerlinGradient(base + int3(1, 1, 0), f - float3(1, 1, 0), period);
	const float n001 = PerlinGradient(base + int3(0, 0, 1), f - float3(0, 0, 1), period);
	const float n101 = PerlinGradient(base + int3(1, 0, 1), f - float3(1, 0, 1), period);
	const float n011 = PerlinGradient(base + int3(0, 1, 1), f - float3(0, 1, 1), period);
	const float n111 = PerlinGradient(base + int3(1, 1, 1), f - float3(1, 1, 1), period);

	const float n = lerp(
		lerp(lerp(n000, n100, u.x), lerp(n010, n110, u.x), u.y),
		lerp(lerp(n001, n101, u.x), lerp(n011, n111, u.x), u.y), u.z);
	return saturate(n * 0.7f + 0.5f);
}

float PeriodicWorley(float3 p, int period)
{
	const int3 base = int3(floor(p));
	const float3 f = frac(p);
	float minDistSqr = 1e5f;
	for (int z = -1; z <= 1; ++z)
	{
		for (int y = -1; y <= 1; ++y)
		{
			for (int x = -1; x <= 1; ++x)
			{
				const int3 cell = int3(x, y, z);
				const float3 feature = float3(cell) + NoiseCellPoint(base + cell, period);
				const float3 delta = feature - f;
				minDistSqr = min(minDistSqr, dot(delta, delta));
			}
		}
	}
	return 1.0f - saturate(sqrt(minDistSqr));
}

float PerlinFbm(float3 uvw, int period)
{
	return (PeriodicPerlin(uvw * period, period) * 4.0f
		+ PeriodicPerlin(uvw * (period * 2), period * 2) * 2.0f
		+ PeriodicPerlin(uvw * (period * 4), period * 4)) / 7.0f;
}

float WorleyFbm(float3 uvw, int period)
{
	return (PeriodicWorley(uvw * period, period) * 4.0f
		+ PeriodicWorley(uvw * (period * 2), period * 2) * 2.0f
		+ PeriodicWorley(uvw * (period * 4), period * 4)) / 7.0f;
}

BEGIN_COMPUTE_SHADER(4, 4, 4)
	const float3 uvw = (float3(DISPATCH_THREAD_ID) + broadcast3(0.5f)) / float(VOLUMETRIC_NOISE_SIZE);

	const float perlin = PerlinFbm(uvw, 4);
	const float worleyBase = WorleyFbm(uvw, 4);
	const float worleyMid = WorleyFbm(uvw, 8);
	const float worleyHigh = WorleyFbm(uvw, 16);
	const float worleyFine = WorleyFbm(uvw, 32);

	const float perlinWorley = saturate((perlin - (worleyBase - 1.0f)) / (2.0f - worleyBase));

	RW_textureStore(VolumetricNoise, int3(DISPATCH_THREAD_ID), float4(perlinWorley, worleyMid, worleyHigh, worleyFine));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
