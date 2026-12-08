#ifndef __ATMOSPHERE_DEFINITIONS_H
#define __ATMOSPHERE_DEFINITIONS_H

#include "CppSharedIncludeHeader.h"

#define CASCADE_PROCESSING_MODE_SINGLE_PASS 0
#define CASCADE_PROCESSING_MODE_MULTI_PASS 1
#define CASCADE_PROCESSING_MODE_MULTI_PASS_INSTANCING 2

#define NONLINEARSKYVIEWLUT

#if defined (__cplusplus)
#define DECL_ATMOSPHERE_DEBUG_MODE(mode, value) AtmosphereDebugMode##mode = value,
enum EAtmosphereDebugMode : HSL::uint32 {
#else // !defined (__cplusplus)

#define DECL_ATMOSPHERE_DEBUG_MODE(mode, value) GLOBAL_CONST int AtmosphereDebugMode##mode = value;

#endif // defined (__cplusplus)

DECL_ATMOSPHERE_DEBUG_MODE(None, 0)
DECL_ATMOSPHERE_DEBUG_MODE(Extinction, 1)
DECL_ATMOSPHERE_DEBUG_MODE(Scattering, 2)
DECL_ATMOSPHERE_DEBUG_MODE(VisualizeEpipolarSamples, 3)
DECL_ATMOSPHERE_DEBUG_MODE(VisualizeDepthBreaks, 4)

#if defined (__cplusplus)
};
#endif // defined (__cplusplus)

#undef DECL_ATMOSPHERE_DEBUG_MODE

BEGIN_CBUFFER(AtmosphereSimulationParams, regAtmosphereParams)
	// Radius of the planet (center to ground)
	DECL_UNIFORM(float, PlanetRadius)
	// Maximum considered atmosphere height (center to atmosphere top)
	DECL_UNIFORM(float, AtmosphereRadius)
	DECL_UNIFORM(float, PlanetScale)
	DECL_UNIFORM(uint, TransmittanceLUTHandle)

	DECL_UNIFORM(float3, EyePosPlanet)
	DECL_UNIFORM(float, PlanetScaleRcp)

	// Rayleigh scattering coefficients
	DECL_UNIFORM(float3, RayleighScattering)
	// Rayleigh scattering exponential distribution scale in the atmosphere
	DECL_UNIFORM(float, RayleighDensityExpScale)

	// Mie scattering coefficients
	DECL_UNIFORM(float3, MieScattering)
	// Mie scattering exponential distribution scale in the atmosphere
	DECL_UNIFORM(float, MieDensityExpScale)
	// Mie extinction coefficients
	DECL_UNIFORM(float3, MieExtinction)
	// Mie phase function excentricity
	DECL_UNIFORM(float, MiePhaseG)
	// Mie absorption coefficients
	DECL_UNIFORM(float3, MieAbsorption)
	DECL_UNIFORM(float, MultipleScatteringFactor)

	// This other medium only absorb light, e.g. useful to represent ozone in the earth atmosphere
	DECL_UNIFORM(float3, AbsorptionExtinction)
	// Another medium type in the atmosphere
	DECL_UNIFORM(float, AbsorptionDensity0LayerWidth)
	DECL_UNIFORM(float, AbsorptionDensity0ConstantTerm)
	DECL_UNIFORM(float, AbsorptionDensity0LinearTerm)
	DECL_UNIFORM(float, AbsorptionDensity1ConstantTerm)
	DECL_UNIFORM(float, AbsorptionDensity1LinearTerm)

	// The albedo of the ground.
	DECL_UNIFORM(float3, GroundAlbedo)
	DECL_UNIFORM(uint, SkyViewLUTHandle)

	DECL_UNIFORM(float3, DirOnLight)
	DECL_UNIFORM(uint, DebugMode)

	DECL_UNIFORM(float2, ScreenTexelSize)
	DECL_UNIFORM(float2, ScreenResolution)
	DECL_UNIFORM(float2, ShadowMapTexelSize)
	DECL_UNIFORM(float2, LightScreenPos)

	DECL_UNIFORM(float, RayMarchMinSPP)
	DECL_UNIFORM(float, RayMarchMaxSPP)

	DECL_UNIFORM(BOOL, IsLightOnScreen)
	DECL_UNIFORM(float, NumEpipolarSlices)
	DECL_UNIFORM(float, MaxSamplesInSlice)
	DECL_UNIFORM(uint, InitialSampleStepInSlice)
	DECL_UNIFORM(uint, EpipoleSamplingDensityFactor)
	DECL_UNIFORM(float, RefinementThreshold)
	DECL_UNIFORM(uint, InitialSampleStep)
	DECL_UNIFORM(float, FirstCascade)
	DECL_UNIFORM(float, MaxStepsAlongRay)
	DECL_UNIFORM(float, MaxShadowMapStep)
END_CBUFFER

#include "CppSharedIncludeFooter.h"

#endif // __ATMOSPHERE_DEFINITIONS_H