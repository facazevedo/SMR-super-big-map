#include "Common.fh"
#include "VolumetricLightingDefinitions.h"
#include "VolumetricLightingCommon.fh"

#if defined(EXTINCTION_VOLUMES)

#define regTerrainParams 3
#include "Bindless.fh"
#include "Terrain.fh"

DefineTexture3D(CS, VolumetricNoise, 2, FLOAT4_FMT);
DefineStructBuffer(CS, VolumetricParticles, 3, TVolumetricParticleData);

DefineRWTexture3D(ExtinctionVolumes, 0, FLOAT_FMT, float16_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(4, 4, 4)
	const uint slotsPerColumn = min(MAX_VOLUMETRIC_SHADOWS, VOLUMETRIC_SHADOW_ATLAS_MAX_DIM / VolShadowResolution);
	const uint slot = (DISPATCH_THREAD_ID.x / VolShadowResolution) * slotsPerColumn + DISPATCH_THREAD_ID.z / VolShadowResolution;
	if (slot >= VolShadowLightCount)
		return;

	const float4 lightData = VolShadowLights[slot];
	if (lightData.w <= 0.0f)
		return;

	const float3 uvw = (float3(DISPATCH_THREAD_ID % VolShadowResolution) + broadcast3(0.5f)) / float(VolShadowResolution);
	const float3 wpos = lightData.xyz + (uvw * 2.0f - broadcast3(1.0f)) * lightData.w;

	float extinction = 0.0f;
	const float voxelSize = 2.0f * lightData.w / float(VolShadowResolution);

	for (uint v = 0; v < VolShadowVolumeIndexCount; ++v)
	{
		const uint volumeIndex = VolShadowVolumeIndices[v >> 2][v & 3];
		if (volumeIndex >= (uint)VolumesCount)
		{
			const TVolumetricParticleData particle = VolumetricParticles[volumeIndex - (uint)VolumesCount];
			const float voxelHalf = 0.5f * voxelSize;
			const float radius = sqrt(particle.Radius * particle.Radius + voxelHalf * voxelHalf);
			const float radiusRatio = particle.Radius / radius;
			const float renorm = radiusRatio * radiusRatio * radiusRatio;
			const float3 toParticle = wpos - particle.Position;
			const float x2 = dot(toParticle, toParticle) / (radius * radius);
			if (x2 < 1.0f)
				extinction += UnpackHalf2(particle.ScatteringExtinction.y).y * Square(1.0f - x2) * renorm;
			continue;
		}
		extinction += VolumePointExtinction(Volumes[volumeIndex], wpos, voxelSize, TEXTURE_ARG(VolumetricNoise));
	}

	if (GlobalFogActive())
		extinction += dot(GlobalFogExtinction, broadcast3(1.0f / 3.0f)) *
			GlobalFogDensityAt(wpos, wpos, voxelSize, voxelSize, true, true, true, TEXTURE_ARG(VolumetricNoise), GetTerrainNormalMap(), GetTerrainHeightMap());

	RW_textureStore(ExtinctionVolumes, int3(DISPATCH_THREAD_ID), extinction);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(VOLUMETRIC_SHADOW)

DefineTexture3D(CS, ExtinctionVolumes, 0, FLOAT_FMT);

DefineRWTexture3D(VolumetricShadowMap, 0, UNORM_FMT, unorm8_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(4, 4, 4)
	const uint slotsPerColumn = min(MAX_VOLUMETRIC_SHADOWS, VOLUMETRIC_SHADOW_ATLAS_MAX_DIM / VolShadowResolution);
	const uint column = DISPATCH_THREAD_ID.x / VolShadowResolution;
	const uint zslot = DISPATCH_THREAD_ID.z / VolShadowResolution;
	const uint slot = column * slotsPerColumn + zslot;
	if (slot >= VolShadowLightCount || VolShadowLights[slot].w <= 0.0f)
		return;

	const float resolution = float(VolShadowResolution);
	const float3 atlasSize = float3(tex3DSize(ExtinctionVolumes).xyz);
	const float3 uvw = (float3(DISPATCH_THREAD_ID % VolShadowResolution) + broadcast3(0.5f)) / resolution;
	const float3 toTexel = uvw - broadcast3(0.5f);

	const float dt = length(toTexel) * 2.0f * VolShadowLights[slot].w / float(VolShadowSteps);
	float opticalDepth = 0.0f;
	for (uint stepIndex = 0; stepIndex < VolShadowSteps; ++stepIndex)
	{
		const float3 samplePos = broadcast3(0.5f) + toTexel * ((stepIndex + 0.5f) / float(VolShadowSteps));
		const float2 clamped = clamp(samplePos.xz, 0.5f / resolution, 1.0f - 0.5f / resolution);
		const float3 atlasUVW = float3(
			(float(column) + clamped.x) * (resolution / atlasSize.x),
			samplePos.y,
			(float(zslot) + clamped.y) * (resolution / atlasSize.z));
		opticalDepth += tex3DLod(ExtinctionVolumes, atlasUVW, 0, TrilinearClampCS) * dt;
	}

	RW_textureStore(VolumetricShadowMap, int3(DISPATCH_THREAD_ID), exp(-opticalDepth));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#endif
