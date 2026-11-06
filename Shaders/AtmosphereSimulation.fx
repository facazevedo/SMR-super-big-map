#include "Common.fh"
#include "AtmosphereScatteringModel.fh"
#include "SbmSkyClamp.fh"

DEFINE_VERT_INP
ENDDEF_VERT_INP

#if defined(BUILD_TRANSMITTANCE_LUT)

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS, INTERP(uv));
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float16_c4, transmittance_lut, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	// Compute camera position from LUT coords
	// TODO: use GetUnitRangeFromTextureCoord
	const float2 uv = INTERP(uv);//CalculateAdjustedTexCoord(FRAG_POS, TransmittanceLUTSize);

	float viewHeight, viewZenithCosAngle;
	UVsToTransmittanceLUTRMu(viewHeight, viewZenithCosAngle, INTERP(uv));

	TAtmosphereResources resources;

	// A few extra needed constants
	const float3 worldPos = float3(0.0f, 0.0f, viewHeight);
	const float3 worldDir = float3(0.0f, sqrt(1.0 - viewZenithCosAngle * viewZenithCosAngle), viewZenithCosAngle);

	const bool ground = false;
	const float SampleCountIni = 40.0f;	// Can go as low as 10 sample but energy lost starts to be visible.
	const bool VariableSampleCount = false;
	const bool MieRayPhase = false;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase
	);

	//const float SampleCount = 40.0f;	// Can go a low as 10 sample but energy lost starts to be visible.
	//const float3 transmittance = exp(-IntegrateTransmittance(worldPos, worldDir, SampleCount));

	// Optical depth to transmittance
	FRAG_OUT(transmittance_lut) = gvec4(exp(-scattering.OpticalDepth));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(BUILD_EXTINCTION_LUT)

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS, INTERP(uv));
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float32_c4, extinction_lut, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	// Compute camera position from LUT coords
	// TODO: use GetUnitRangeFromTextureCoord
	const float2 uv = INTERP(uv);//CalculateAdjustedTexCoord(FRAG_POS, TransmittanceLUTSize);

	float viewZenithCosAngle = (uv.y - 0.5f) * 2.0f;
	float tMax = uv.x * FrustumFarZ * PlanetScaleRcp;

	TAtmosphereResources resources;

	// A few extra needed constants
	const float3 worldPos = EyePosPlanet;
	const float3 worldDir = float3(0.0f, sqrt(1.0 - viewZenithCosAngle * viewZenithCosAngle), viewZenithCosAngle);

	const bool ground = false;
	const float SampleCountIni = 30.0f;
	const bool VariableSampleCount = true;
	const bool MieRayPhase = false;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, tMax
	);

	//const float SampleCount = 40.0f;	// Can go a low as 10 sample but energy lost starts to be visible.
	//const float3 transmittance = exp(-IntegrateTransmittance(worldPos, worldDir, SampleCount));

	FRAG_OUT(extinction_lut) = gvec4(scattering.Transmittance);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(BUILD_SKY_VIEW_LUT)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float3, SunDir)
	DECL_UNIFORM(float, ZenithHorizonAngle)
	// the second light in the same LUT-relative frame as SunDir (light 0 at azimuth 0)
	DECL_UNIFORM(float3, SunDir2)
	DECL_UNIFORM(float, ViewHeight)
END_CBUFFER

DefineTexture2D(PS, TransmittanceLUT, 0, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 1, FLOAT3_FMT);
#endif

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS, INTERP(uv));
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float_r11g11b10, sky_view_lut, 0);
ENDDEF_FRAG_OUTP

// Super Big Map: the horizon angle is a parameter (the vanilla uniform, or the one for the clamped
// camera height of SbmSkyClamp.fh); the body is otherwise vanilla.
void UvToSkyViewLutParams(out float viewZenithCosAngle, out float lightViewAzimuth, in float2 uv, in float sbmZenithHorizonAngle)
{
	// Constrain uvs to valid sub texel range (avoid zenith derivative issue making LUT usage visible)
	uv = fromSubUvsToUnit(uv, float2(192.0f, 108.0f));
	const float Beta = PI - sbmZenithHorizonAngle;

	if (uv.y < 0.5f)
	{
		float coord = 2.0f * uv.y;
#if defined(NONLINEARSKYVIEWLUT)
		coord = 1.0f - coord;
		coord *= coord;
		coord = 1.0f - coord;
#endif
		viewZenithCosAngle = cos(sbmZenithHorizonAngle * coord);
	}
	else
	{
		float coord = uv.y * 2.0f - 1.0f;
#if defined(NONLINEARSKYVIEWLUT)
		coord *= coord;
#endif
		viewZenithCosAngle = cos(sbmZenithHorizonAngle + Beta * coord);
	}

	float coord = uv.x * 2.0f - 1.0f;
	lightViewAzimuth = coord * abs(coord) * PI;
}

BEGIN_FRAG_SHADER
	float viewZenithCosAngle;
	float lightViewAzimuth;
	// Super Big Map: build the table for the clamped camera height (identity with the flag off).
	const float sbmViewHeight = SbmSkyViewHeight(ViewHeight);
	const float sbmZenithHorizonAngle = SbmSkyZenithHorizonAngle(ZenithHorizonAngle, ViewHeight, sbmViewHeight);
	UvToSkyViewLutParams(viewZenithCosAngle, lightViewAzimuth, INTERP(uv), sbmZenithHorizonAngle);

	const float viewZenithSinAngle = sqrt(1.0f - viewZenithCosAngle * viewZenithCosAngle);
	const float3 worldDir = float3(
		viewZenithSinAngle * cos(lightViewAzimuth),
		viewZenithSinAngle * sin(lightViewAzimuth),
		viewZenithCosAngle
	);

	float3 worldPos = float3(0.0f, 0.0f, sbmViewHeight);

	// Move to top atmospehre
	if (!MoveToTopAtmosphere(worldPos, worldDir.xyz, AtmosphereRadius))
	{
		// Ray is not intersecting the atmosphere
		FRAG_OUT(sky_view_lut) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		FRAG_RETURN;
	}

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

	const bool ground = false;
	const float SampleCountIni = 30;
	const bool VariableSampleCount = true;
	const bool MieRayPhase = true;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		SunDir, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, 9e+6f, NumSceneLights, SunDir2
	);

	FRAG_OUT(sky_view_lut) = gvec4(scattering.Luminance);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(BUILD_SCATTERING_LUT)

DefineTexture2D(PS, TransmittanceLUT, 0, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 1, FLOAT3_FMT);
#endif

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
	DECL_RT_SLICE(slice_id);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS, INTERP(uv));
	INTERP(slice_id) = INSTANCE_ID;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float_r11g11b10, scattering_lut, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float3 worldDir = normalize(GetScreenTexCoordWorldDir(INTERP(uv)));
	const float3 camPos = EyePosPlanet;

	float Slice = ((INTERP(slice_id) + 0.5f) / AP_SLICE_COUNT);
	Slice *= Slice;	// squared distribution
	Slice *= AP_SLICE_COUNT;

	float3 worldPos = camPos;
	float viewHeight;

	// Compute position from froxel information
	float tMax = AerialPerspectiveSliceToDepth(Slice);
	float3 newWorldPos = worldPos + tMax * worldDir.xyz;

	// If the voxel is under the ground, make sure to offset it out on the ground.
	viewHeight = length(newWorldPos);
	if (viewHeight <= (PlanetRadius + PlanetRadiusOffset))
	{
		// Apply a position offset to make sure no artefact are visible close to the earth boundaries for large voxel.
		newWorldPos = normalize(newWorldPos) * (PlanetRadius + PlanetRadiusOffset + 0.001f);
		worldDir.xyz = normalize(newWorldPos - camPos);
		tMax = length(newWorldPos - camPos);
	}
	float tMaxMax = tMax;

	// Move ray marching start up to top 
	viewHeight = length(worldPos);
	if (viewHeight >= AtmosphereRadius)
	{
		float3 prevWorlPos = worldPos;
		if (!MoveToTopAtmosphere(worldPos, worldDir.xyz, AtmosphereRadius))
		{
			// Ray is not intersecting the atmosphere
			FRAG_OUT(scattering_lut) = float4(0.0f, 0.0f, 0.0f, 1.0f);
			FRAG_RETURN;
		}
		float LengthToAtmosphere = length(prevWorlPos - worldPos);
		if (tMaxMax < LengthToAtmosphere)
		{
			// tMaxMax for this voxel is not within earth atmosphere
			FRAG_OUT(scattering_lut) = float4(0.0f, 0.0f, 0.0f, 1.0f);
			FRAG_RETURN;
		}
		// Now world position has been moved to the atmosphere boundary: we need to reduce tMaxMax accordingly. 
		tMaxMax = max(0.0, tMaxMax - LengthToAtmosphere);
	}

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

	const bool ground = false;
	const float SampleCountIni = max(1.0, float(INTERP(slice_id) + 1.0) * 2.0f);
	const bool VariableSampleCount = false;
	const bool MieRayPhase = true;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, tMaxMax, NumSceneLights, GetDirOnAtmosphereLight(1u)
	);

	FRAG_OUT(scattering_lut) = gvec4(scattering.Luminance);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif