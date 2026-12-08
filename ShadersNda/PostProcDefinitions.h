#ifndef __POST_PROC_DEFINITIONS_H
#define __POST_PROC_DEFINITIONS_H

#include "CppSharedIncludeHeader.h"

struct TVignetteParams
{
	float4 TintColor;
	float2 PosCorrection;
	float TintStart;
	float TintEnd;
	float DarkenOpacity;
	float DarkenStart;
	float DarkenEnd;
};

struct TChromaticAberration
{
	float2 PosCorrection;
	float Intensity;
	float Start;
	float End;
};

struct TBloomParams
{
	float Strength;
	float Threshold;
	float Contrast;
	float LMGlobalExposure;
	float LMDesaturation;
};

struct TPurkinjeShiftParams
{
	float3x4 LmsrFromRgb;
	float3 RgbFromLmsGain0;
	float Scale;
	float3 RgbFromLmsGain1;
	float Intensity;
	float3 RgbFromLmsGain2;
};

struct TContourInnerParams
{
	uint FillerColor;
	uint ContourColor;
	uint GrainAndAberration;
	uint Misc;
};

struct TGeometryHeatmapParams
{
	uint ColorMax;
	uint ColorMin;
	uint VertexPerPixelThreshold;
};

#include "CppSharedIncludeFooter.h"

#endif // __POST_PROC_DEFINITIONS_H