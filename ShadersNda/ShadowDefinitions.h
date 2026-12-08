#ifndef __SHADOW_DEFINITIONS_H
#define __SHADOW_DEFINITIONS_H

#include "CppSharedIncludeHeader.h"

struct TCloudsData
{
	float Strength;
	float CoverageMin;
	float CoverageMax;
	float Oscillation;

	float2 Offset;
	float Scale;
	uint CloudsTexture;
};

BEGIN_CBUFFER(ShadowParams, regShadowParams)
	DECL_UNIFORM_ARR(matrix, WorldToCascades, MAX_CASCADES)
	DECL_UNIFORM_ARR(matrix, WorldToCascadeView, MAX_CASCADES)
	DECL_UNIFORM(float4, CascadeTexelSizeInMeters)
	DECL_UNIFORM(float4, CascadeFadeRanges)
	DECL_UNIFORM(float4, CascadeZRanges)
	DECL_UNIFORM(float, ShadowmapRange)
	DECL_UNIFORM(float, ShadowStrength)
	DECL_UNIFORM(uint, NumCascades)
	DECL_UNIFORM(float, SunTanAngularRadius)
	DECL_UNIFORM(float4, CascadeDepthInMeters)
	DECL_UNIFORM(float4, CascadeSizeInMeters)
	DECL_UNIFORM(float, PCSSMinRadiusTexels)
	DECL_UNIFORM(float, PCSSMaxRadiusTexels)
	DECL_UNIFORM(float2, _padding) // fills the row; anything after it must start on a 16-byte boundary to match the C++ mirror

#if defined(PROJ_USE_CLOUDS)
	DECL_UNIFORM(TCloudsData, Clouds)
#endif
END_CBUFFER

#include "CppSharedIncludeFooter.h"

#endif // __SHADOW_DEFINITIONS_H