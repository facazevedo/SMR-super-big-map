#ifndef PADDING
	#define PADDING(size)
#endif

#ifndef BOOL
	#define BOOL bool
#endif

#define THREE_POINT_LIGHTING_ENABLED (1 << 0)
#define LIGHT_SHADOWS_ENABLED (1 << 1)
#define AMBIENT_OCCLUSION_ENABLED (1 << 2)
#define VOLUMETRIC_LIGHTING_ENABLED (1 << 3)

#include "VolumetricLightingLayout.h"

#define MAX_SCENE_LIGHTS 2

#ifndef SHADE_VARIANT_MAX
#define SHADE_VARIANT_MAX 4
#endif

#ifndef __SCENE_PARAMS_STRUCTS
#define __SCENE_PARAMS_STRUCTS
enum ETemperatureVisualizationParams 
{
	TemperatureVisualizationParamsDefault,
	TemperatureVisualizationParamsWorldSpace,
	TemperatureVisualizationParamsTerrain,

	TemperatureVisualizationParamsCount
};

struct TFrostParams
{
	uint Strength;
	uint Metallic;
	uint Roughness;
	uint _free;
};

struct TTemperatureVisualizationParams
{
	uint Iterations : 31;
	uint IsWorldSpace : 1;
	float BaseFrequency;
	float BaseAmplitude;
	float Persistance;
	
	void SetIterations(uint iterations) {
		Iterations = iterations;
	}
	uint GetIterations() METHOD_CONST {
		return Iterations;
	}

	void SetIsWorldSpace(bool isWorldSpace) {
		IsWorldSpace = isWorldSpace;
	}
	bool GetIsWorldSpace() METHOD_CONST {
		return IsWorldSpace;
	}
};

struct TSunModifiers
{
	uint DiffuseAndSpecular;

	void SetDiffuse(uint value) {
		DiffuseAndSpecular &= ~0xFFFFu;
		DiffuseAndSpecular |= value;
	}
	uint GetDiffuse() METHOD_CONST {
		return DiffuseAndSpecular & 0xFFFF;
	}
	
	void SetSpecular(uint value) {
		DiffuseAndSpecular &= ~0xFFFF0000u;
		DiffuseAndSpecular |= (value << 16u);
	}
	uint GetSpecular() METHOD_CONST {
		return (DiffuseAndSpecular >> 16u ) & 0xFFFF;
	}
};

struct DiskLightParams
{
	float3 DirWorld;
	float AngularRadius;
	TSunModifiers Modifiers;
	float Intensity;
	uint DiffuseColor;
	float PeakLuminance;
};

struct TShadeVariant
{
	float4 NoiseColor;
	float4 RimLight;
	float4 FillColor1;
	float4 FillColor2;
	float NoiseFrequency;
	float NoiseDistance;
	float RimStrength;
	float NoiseStrength;
	float GradientStartPercent;
	float GradientEndPercent;
	float NoiseSpeed;
	float FillOpacity;
	float RimOpacity;
	// Explicit tail padding: HLSL rounds the cbuffer array stride up to a float4 row, C++ would not.
	float _pad0;
	float _pad1;
	float _pad2;
};
#ifdef __cplusplus
static_assert(sizeof(TShadeVariant) % 16 == 0, "ShadeVariant must be 16-byte aligned to match HLSL cbuffer array stride");
#endif

struct TDissolveParams
{
	float3 EdgeColor;
	float EdgeStrength;		// emissive of the edge band
	float EdgeSoftness;		// width of the edge band above the cut, in alpha-test units (0..1); 0 = no edge
	float NoiseScale;		// noise frequency, per object-space unit
	float _pad0;
	float _pad1;
};
#ifdef __cplusplus
static_assert(sizeof(TDissolveParams) % 16 == 0, "TDissolveParams must be 16-byte aligned to match HLSL cbuffer layout");
#endif
#endif // __SCENE_PARAMS_STRUCTS

// This parameters tend to be updated at lower frequency
#define CBUFFER_NAME FrameParams
BEGIN_CBUFFER(FrameParams, 1)
	DECL_UNIFORM_ARR(float4, ScreenToWorld, 4)

	// Color grading
	DECL_UNIFORM(float3, Gamma)
	DECL_UNIFORM(float, BaseColorDesat)

	// Scene params
	DECL_UNIFORM(float3, AtmosphereLightDirWorld)
	DECL_UNIFORM(float, AmbientOcclusionIntensity)

	DECL_UNIFORM(float3, AtmosphereLightDirWorld2)
	DECL_UNIFORM(float, AtmosphereLightDirWorld2Pad)

	DECL_UNIFORM(float3, ShadowDirWorld)
	DECL_UNIFORM(uint, EnabledFeatures)

	DECL_UNIFORM_ARR(DiskLightParams, SceneLights, MAX_SCENE_LIGHTS)
	DECL_UNIFORM(DiskLightParams, SkyObjLight)

	DECL_UNIFORM(float, LMParticleExposure)
	DECL_UNIFORM(uint, BrdfTexture)
	DECL_UNIFORM(uint, DitherTexture)
	DECL_UNIFORM(float, Pad)

	// Spherical harmonics data

#define SHc1L22			0
#define SHc3L20			1
#define SHc4L00_c5L20	2
#define SH2c1L2_2		3
#define SH_2c1L21		4
#define SH_2c1L2_1		5
#define SH_c2L11		6
#define SH_c2L1_1		7
#define SHc2L10			8
#define SH_NumCoefs		9

	DECL_UNIFORM_ARR(float4, EnvDiffuseSH, 2 * SH_NumCoefs)

	DECL_UNIFORM(float3, KeyLightDirection)
	DECL_UNIFORM(uint, KeyLightColor)
	DECL_UNIFORM(float3, FillLightDirection)
	DECL_UNIFORM(uint, FillLightColor)
	DECL_UNIFORM(float3, BackLightDirection)
	DECL_UNIFORM(uint, BackLightColor)

	DECL_UNIFORM(float2, ClusterViewport)
	DECL_UNIFORM(float2, ClusterParams)
	DECL_UNIFORM(float3, ClusterSlices)

	DECL_UNIFORM(float, EmissiveBoost)

	DECL_UNIFORM(float3, MainCameraWorldPos)
	DECL_UNIFORM(float, ReflectionPeakLuminance)

	DECL_UNIFORM(float2, DepthLinearization)
	DECL_UNIFORM(float, FrustumNearZ)
	DECL_UNIFORM(float, FrustumFarZ)

	DECL_UNIFORM(int2,  AnimTimeMS)
	DECL_UNIFORM(float, GameTime) // In seconds
	DECL_UNIFORM(float, AnimTime) // In seconds

	DECL_UNIFORM(float3, CursorPos)
	DECL_UNIFORM(float, ParticleBlendExposure)

	DECL_UNIFORM(float4, SnowData)

	DECL_UNIFORM(float3, SnowColor)
	DECL_UNIFORM(float, WaterFlowSize)

	DECL_UNIFORM(uint4, SecondaryColorizationPalette)

	DECL_UNIFORM(float4, GameSpecificData)

	DECL_UNIFORM(float3, TerrainWaterColor)
	DECL_UNIFORM(float, TerrainWaterAbsorptionCoef)

	DECL_UNIFORM(float, TerrainWaterMinimumDepth)
	DECL_UNIFORM(float, TerrainNodeSize)
	DECL_UNIFORM(float, TerrainTreeSize)
	DECL_UNIFORM(float, TerrainScale)

	DECL_UNIFORM(float, TerrainRoadmapOffset)
	DECL_UNIFORM(float, TerrainTexturesScale)
	DECL_UNIFORM(float, TerrainChunkSizeInPixels)
	DECL_UNIFORM(float, TerrainHeightScale)

	DECL_UNIFORM(float2, WindScale)
	DECL_UNIFORM(float2, WindPerturbScale)

	DECL_UNIFORM(float2, WindGrassScale)
	DECL_UNIFORM(float2, WindGrassSideScale)

	DECL_UNIFORM(float2, WindGrassSidePhase)
	DECL_UNIFORM(float2, WindGrassNoiseScale)

	DECL_UNIFORM(float2, WindGrassNoiseGranularity)
	DECL_UNIFORM(float2, WindGrassNoiseAnimTime)

	DECL_UNIFORM(float2, WindTimeScale)
	DECL_UNIFORM(float2, WindRadialTimeScale)

	DECL_UNIFORM(float2, WindRadialPerturbScale)
	DECL_UNIFORM(float2, WindPhaseShift)

	DECL_UNIFORM(float2, WindRadialPhaseShift)
	DECL_UNIFORM(float2, WindTreeFrequencyScale)

	DECL_UNIFORM(float2, WindGrassSideAnimTime)
	DECL_UNIFORM(float2, WindMapSlice)

	DECL_UNIFORM(float2, WindGrassSideShuffle)
	DECL_UNIFORM(float2, WindVerticalPerturbScale)

	DECL_UNIFORM(float2, WindVerticalPhaseShift)
	DECL_UNIFORM(float2, WindVerticalTimeScale)

	DECL_UNIFORM(float, TerrainDistortedMinNormalRange)
	DECL_UNIFORM(float, TerrainDistortedMaxNormalRange)
	DECL_UNIFORM(float, RainLightingContrast)
	DECL_UNIFORM(float, RipplesScale)
	

	DECL_UNIFORM(float3, HeatHazeColorization)
	DECL_UNIFORM(float, HeatHazeHeightFalloff)

	DECL_UNIFORM(float, HeatHazeIntensity)
	DECL_UNIFORM(float, HeatHazeSpeed)
	DECL_UNIFORM(float, HeatHazeSize)
	DECL_UNIFORM(float, HeatHazeStartDistance)

	DECL_UNIFORM(float, CloudSunIntensity)
	DECL_UNIFORM(float, CloudSunContrast)
	DECL_UNIFORM(float, CloudEnvIntensity)
	DECL_UNIFORM(float, CloudOpacity)
	DECL_UNIFORM(float3, CloudEnvColorization)
	DECL_UNIFORM(float, SkyObjectEnvIntensity)
	DECL_UNIFORM(float3, CloudSunColorization)
	DECL_UNIFORM(float, VolumetricFogRange)

	DECL_UNIFORM(matrix, WorldToRainOcclusionMap)

	DECL_UNIFORM(float, ConstructionStripe1Thickness)
	DECL_UNIFORM(float, ConstructionStripe1Scale)
	DECL_UNIFORM(float, ConstructionStripe1Weight)
	DECL_UNIFORM(float, ConstructionStripe2Thickness)

	DECL_UNIFORM(float, ConstructionStripe2Scale)
	DECL_UNIFORM(float, ConstructionStripe2Weight)
	DECL_UNIFORM(float, ConstructionStripesFadeoutStart)
	DECL_UNIFORM(float, ConstructionStripesFadeoutRange)

	DECL_UNIFORM(float3, ConstructionColorDelta)
	DECL_UNIFORM(float, ConstructionColorDeltaSpeed)

	DECL_UNIFORM(float, ConstructionPulseSpeed1)
	DECL_UNIFORM(float, ConstructionPulseStrength1)
	DECL_UNIFORM(float, ConstructionPulseSpeed2)
	DECL_UNIFORM(float, ConstructionPulseStrength2)

	DECL_UNIFORM(float, SnowLowerBound)
	DECL_UNIFORM(float, SnowUpperBound)
	DECL_UNIFORM(float, SnowBaseFreq)
	DECL_UNIFORM(float, SnowRoughness)

	DECL_UNIFORM(float, DepthDisplacementScale)
	DECL_UNIFORM(float, ConstructionExposure)
	DECL_UNIFORM(uint, FrostNoiseTexture)
	DECL_UNIFORM(uint, FrostColor)

	DECL_UNIFORM(uint, NumSceneLights)
	DECL_UNIFORM(uint, FrostHeatGrid)
	DECL_UNIFORM(float, FrostHeatGridScale)
	DECL_UNIFORM(float, FrostHeatGridOffset)

	DECL_UNIFORM(float4, FrostCurveX)
	DECL_UNIFORM(float4, FrostCurveY)
	
	DECL_UNIFORM(TFrostParams, FrostPackedParams)
	DECL_UNIFORM_ARR(TTemperatureVisualizationParams, TemperatureVisualizationParams, TemperatureVisualizationParamsCount)

	DECL_UNIFORM(float, TranslucencySunDirDistort)
	DECL_UNIFORM(float, TranslucencySunFalloff)
	DECL_UNIFORM(float, TranslucencySunScale)
	DECL_UNIFORM(float, TranslucencyAmbientScale)

	DECL_UNIFORM(float, TranslucencyScale)
	DECL_UNIFORM(float, TranslucencyBaseLuminance)
	DECL_UNIFORM(float, TranslucencyBaseK)
	DECL_UNIFORM(float, TranslucencyReduceK)

	DECL_UNIFORM(float, TranslucencyDesaturate)
	DECL_UNIFORM(float, MotionVectorAlphaCutoff)
	DECL_UNIFORM(float, PostProcMotionReactivity)
	DECL_UNIFORM(float, UIMotionReactivity)

	DECL_UNIFORM(int, MeshDebugMode)
	DECL_UNIFORM(int, MeshDebugParam0)
	DECL_UNIFORM(int, MeshDebugParam1)
	DECL_UNIFORM(int, MeshDebugParam2)
	
	DECL_UNIFORM_ARR(TShadeVariant, ShadeVariants, SHADE_VARIANT_MAX)
	DECL_UNIFORM(TDissolveParams, DissolveParams)

	DECL_UNIFORM(float, FilmGrainStrength)
	DECL_UNIFORM(int, FilmGrainDebugMode) // authoring aid: 0 = off, 1 = show grain, 2 = show luminance-based strength multiplier
	DECL_UNIFORM(float, VolumetricFogFarRange)
	DECL_UNIFORM(uint, VolumetricFogScattering)

	DECL_UNIFORM(uint, VolumetricFogExtinction)
	DECL_UNIFORM(uint, VolumetricFogFarScattering)
	DECL_UNIFORM(uint, VolumetricFogFarExtinction)
	DECL_UNIFORM(uint, OpacityShadowHandle)

	DECL_UNIFORM_ARR(matrix, OpacityShadowWorldToFrame, OPACITY_SHADOW_FRAMES)
	DECL_UNIFORM_ARR(matrix, OpacityShadowFrameToWorld, OPACITY_SHADOW_FRAMES)
	DECL_UNIFORM(float4, OpacityShadowCascadeZRanges)
	DECL_UNIFORM(uint, OpacityShadowNumCascades)
	DECL_UNIFORM(float3, OpacityShadowLightAxis)
	DECL_UNIFORM(float3, OpacityShadowLightAxis1)
	DECL_UNIFORM(float, OpacityShadowCloudDz)
	DECL_UNIFORM_ARR(float4, OpacityShadowFrameSizeMeters, 2)
	DECL_UNIFORM_ARR(float4, OpacityShadowWindowStart, 2)
	DECL_UNIFORM_ARR(float4, OpacityShadowWindowInvLen, 2)

	// 8-point luminance LUT for film grain: Y values only (X is fixed at evenly-spaced 0..1)
	DECL_UNIFORM(float4, FilmGrainLumCurveY0)
	DECL_UNIFORM(float4, FilmGrainLumCurveY1)

	DECL_UNIFORM(float, WaterSeaLevel)

	DECL_UNIFORM(float, SentinelEnd)
END_CBUFFER
#undef CBUFFER_NAME

// These are updated at higher frequency
#define CBUFFER_NAME SceneParams
BEGIN_CBUFFER(SceneParams, 2)
	DECL_UNIFORM(matrix, View)
	DECL_UNIFORM(matrix, ViewInverse)
	DECL_UNIFORM(matrix, ViewProjection)
	DECL_UNIFORM(matrix, Projection)
	DECL_UNIFORM(matrix, ViewProjectionInverse)
	DECL_UNIFORM(matrix, ViewProjectionMotion)
	DECL_UNIFORM(float3, EyePosWorld) DECL_UNIFORM(float, Pad_10_)
	DECL_UNIFORM(float3, EyePosWorldMotion) DECL_UNIFORM(float, Pad_12_)
	DECL_UNIFORM(float3, EyeAt) DECL_UNIFORM(float, Pad_11_)
	DECL_UNIFORM(int2  , RTSize) 
	DECL_UNIFORM(float2, JitterCancel)
	DECL_UNIFORM(float2, JitterOffset)
	DECL_UNIFORM(float2, JitterOffsetMotion)
	DECL_UNIFORM(float2, ViewportSizeInv)
	DECL_UNIFORM(float2, ScreenTexelSizeInMeters)
	DECL_UNIFORM(uint, SceneCascadeIndex)
	DECL_UNIFORM(float3, Pad_13_)
END_CBUFFER
#undef CBUFFER_NAME

// If you need another contant buffer -- just put it afterwards with consecutive number; the
// code is going to do the rest of the magic.
