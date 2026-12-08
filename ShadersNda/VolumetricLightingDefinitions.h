#ifndef __VOLUMETRIC_LIGHTING_DEFINITIONS_H
#define __VOLUMETRIC_LIGHTING_DEFINITIONS_H

#include "CppSharedIncludeHeader.h"
#include "VolumetricLightingLayout.h"

#define MAX_VOLUMETRIC_SHADOWS 256
#define MAX_VOLUMETRIC_SHADOW_VOLUMES 256
#define VOLUMETRIC_SHADOW_ATLAS_MAX_DIM 2048
#define VOLUMETRIC_NOISE_SIZE 64
#define ESM_SHADOW_RES 256

enum EShapeType
{
	ShapeTypeSphere,
	ShapeTypeBox,
	ShapeTypeCylinder,
};

enum EDensityFunction
{
	DensityFunctionUniform,
	DensityFunctionExponential,
	DensityFunctionNoise,
};

// Needed for looping over classes as children using HSL::TypeInfo.
struct TVolumeDensityBase {};
struct TVolumeParamsBase {};
struct TVolumeShapeBase {};

struct TParticipatingMediumParams
{
	float3 Scattering;
	float Phase;
	float3 Extinction;
	float EdgeFade;

#if defined(__cplusplus)
	TParticipatingMediumParams() :
		Scattering(0.9f), Phase(0.8f), Extinction(1.0f), EdgeFade(0.0f) {}
#endif
};

template <typename TDensityParams>
EDensityFunction GetDensityFunction();

struct INHERIT_EMPTY_BASES TDensityUniformParams : TVolumeDensityBase
{
	float Density;
	float3 __padding;

#if defined(__cplusplus)
	TDensityUniformParams() : Density(0.1f) {}
#endif
};

template <>
inline EDensityFunction GetDensityFunction<TDensityUniformParams>() {
	return DensityFunctionUniform;
}

struct INHERIT_EMPTY_BASES TDensityExponentialParams : TVolumeDensityBase
{
	float Density;
	float Falloff;
	float2 __padding;

#if defined(__cplusplus)
	TDensityExponentialParams() : Density(0.1f), Falloff(1.0f) {}
#endif
};

template <>
inline EDensityFunction GetDensityFunction<TDensityExponentialParams>() {
	return DensityFunctionExponential;
}

struct INHERIT_EMPTY_BASES TDensityNoiseParams : TVolumeDensityBase
{
	float Density;
	float Frequency;
	float Coverage;
	float DetailStrength;

#if defined(__cplusplus)
	TDensityNoiseParams() : Density(0.1f), Frequency(0.05f), Coverage(0.6f), DetailStrength(0.35f) {}
#endif
};

template <>
inline EDensityFunction GetDensityFunction<TDensityNoiseParams>() {
	return DensityFunctionNoise;
}

struct TGlobalFogParams
{
	float Phase;
	float Phase2;
	float PhaseMix;
	float MultiScatter;
	float Powder;
	float Density;
	float Coverage;
	float ChunkSize;
	float Height;
	float Falloff;
	float HeightClamp;
	float Slope;
	float Softness;
	float AmbientOcclusion;
	float CloudDensity;
	float CloudCoverage;
	float CloudSize;
	float CloudHeight;
	float CloudThickness;
	float CloudTexture;
	float CloudSoftness;
	float CloudShaping;
	float CloudChurn;
	float WindGustOpacity;
	float WindGustScale;
	float WindGustDistance;
	float WindGustHeight;
	float WindGustSpeed;
	float WindSpeed;
	float3 __padding;

#if defined(__cplusplus)
	TGlobalFogParams() :
		Phase(0.2f), Phase2(-0.3f), PhaseMix(0.0f), MultiScatter(0.0f), Powder(0.0f),
		Density(0.55f), Coverage(1.0f), ChunkSize(200.0f), Height(20.0f), Falloff(1.0f), HeightClamp(100.0f), Slope(0.5f), Softness(0.4f), AmbientOcclusion(0.0f),
		CloudDensity(0.0f), CloudCoverage(0.5f), CloudSize(200.0f), CloudHeight(0.0f), CloudThickness(60.0f), CloudTexture(0.5f), CloudSoftness(0.3f), CloudShaping(0.0f), CloudChurn(0.0f),
		WindGustOpacity(0.0f), WindGustScale(8.0f), WindGustDistance(100.0f), WindGustHeight(25.0f), WindGustSpeed(3.0f),
		WindSpeed(2.0f) {}
#endif
};

#if defined(__cplusplus)
static_assert(sizeof(TGlobalFogParams) % 16 == 0, "pad TGlobalFogParams to a multiple of 4 floats");
#endif

BEGIN_CBUFFER(VolumetricLightingParams, 0)
	DECL_UNIFORM(float2, FarWindow)
	DECL_UNIFORM(int, VolumesCount)
	DECL_UNIFORM(uint, TemporalFrame)
	DECL_UNIFORM(float, PhaseIsotropicFloor)
	DECL_UNIFORM(uint, ShadowTaps)
	DECL_UNIFORM(uint, FroxelTileSize)
	DECL_UNIFORM(float, TemporalBlend)
	DECL_UNIFORM(uint, VolumeClusterGroupXY)
	DECL_UNIFORM(uint, VolumeClusterGroupZ)
	DECL_UNIFORM(float, SunIntensity)
	DECL_UNIFORM(float, AmbientIntensity)
	DECL_UNIFORM(float, RangeStart)
	DECL_UNIFORM(float, RangeLength)
	DECL_UNIFORM(uint, ExtendLastSlice)
	DECL_UNIFORM(float, TemporalClamp)
	DECL_UNIFORM(float3, GlobalFogScattering)
	DECL_UNIFORM(float, JitterCapMeters)
	DECL_UNIFORM(float3, GlobalFogExtinction)
	DECL_UNIFORM(float, GlobalFogWindDistance)
	DECL_UNIFORM(TGlobalFogParams, GlobalFog)
	DECL_UNIFORM(float2, GlobalFogWindOffset)
	DECL_UNIFORM(float2, GlobalFogWindDir)
	DECL_UNIFORM(float4, GustWind)
	DECL_UNIFORM(matrix, Reprojection)
	DECL_UNIFORM(uint, VolShadowLightCount)
	DECL_UNIFORM(uint, VolShadowResolution)
	DECL_UNIFORM(uint, VolShadowVolumeIndexCount)
	DECL_UNIFORM(uint, VolShadowSteps)
	DECL_UNIFORM_ARR(float4, VolShadowLights, MAX_VOLUMETRIC_SHADOWS)
	DECL_UNIFORM_ARR(uint4, VolShadowVolumeIndices, MAX_VOLUMETRIC_SHADOW_VOLUMES / 4)
	DECL_UNIFORM(uint, SliceCount)
	DECL_UNIFORM(uint, ParticleCount)
	DECL_UNIFORM(uint2, __cbpadding)
END_CBUFFER

template <typename TShapeParams>
EShapeType GetShapeType();

struct INHERIT_EMPTY_BASES TShapeSphereParams : TVolumeShapeBase
{
	float Radius;
	float3 __padding;

#if defined(__cplusplus)
	TShapeSphereParams() : Radius(5.0f) {}
#endif
};

template <>
inline EShapeType GetShapeType<TShapeSphereParams>() {
	return ShapeTypeSphere;
}

struct INHERIT_EMPTY_BASES TShapeBoxParams : TVolumeShapeBase
{
	float3 Size;
	float __padding;

#if defined(__cplusplus)
	TShapeBoxParams() : Size(10.0f) {}
#endif
};

template <>
inline EShapeType GetShapeType<TShapeBoxParams>() {
	return ShapeTypeBox;
}

struct INHERIT_EMPTY_BASES TShapeCylinderParams : TVolumeShapeBase
{
	float Radius;
	float Height;
	float EdgeRound;
	float ScaleX;
	float ScaleY;
	float3 __padding;

#if defined(__cplusplus)
	TShapeCylinderParams() : Radius(5.0f), Height(10.0f), EdgeRound(0.0f), ScaleX(1.0f), ScaleY(1.0f) {}
#endif
};

template <>
inline EShapeType GetShapeType<TShapeCylinderParams>() {
	return ShapeTypeCylinder;
}

template <typename TDensityParams, typename TShapeParams>
struct INHERIT_EMPTY_BASES TVolumeParams : TVolumeParamsBase
{
	TParticipatingMediumParams MediumParams;
	TDensityParams DensityParams;
	TShapeParams ShapeParams;
};

struct TVolumeData
{
	float4x4 WorldInverse;
	uint ShapeType;
	uint DensityFunction;
	uint VolumeParamsOffset;
	float EdgeRound;
};

#define VOLUMETRIC_PARTICLE_FILTER 2.0f

struct TVolumetricParticleData
{
	float3 Position;
	float Radius;
	uint2 ScatteringExtinction;
	uint2 EmissivePhase;
};

struct TVolumetricRasterParticle
{
	float3 Position;
	float Radius;
	uint2 ScatteringExtinction;
	uint2 EmissivePhase;
	uint ExtinctionGB;
	float Rotation;
	uint TexFrame;
	uint TexFrameCounts;
	uint TextureHandle;
};

#include "CppSharedIncludeFooter.h"

#endif // __VOLUMETRIC_LIGHTING_DEFINITIONS_H