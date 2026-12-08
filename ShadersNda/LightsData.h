#ifndef __LIGHTSDATA_H
#define __LIGHTSDATA_H

#include "CppSharedIncludeHeader.h"

struct LightVolumeData {
	float3 boxMin;
	uint   special_params;
	float3 boxMax;
	uint   _pad0;
};

struct TLightParams {
	static const uint LightTypeMask           = 0b111u;
	static const uint StaticInteriorLightMask = 1u << 3u;
	static const uint StaticExteriorLightMask = 1u << 4u;
	static const uint DynInteriorLightMask    = 1u << 5u;
	static const uint DynExteriorLightMask    = 1u << 6u;
	static const uint HasShadowMapMask        = 1u << 7u;
	static const uint InLargeAtlasMask        = 1u << 8u;

	float3 Position;
	float AttenuationRadiusInv;
	float3 Direction;
	float ClipDistance;
	float3 Color;
	float SourceRadius;
	float2 SpotAttenuation;
	uint PackedData;
	uint LightShadowIndex : 16;
	uint Flags : 16;

	float GetAttenuationConstant() METHOD_CONST {
		return (PackedData & 0xFF) / 128.0f - 1.0f;
	}
	float GetAttenuationSquareShape() METHOD_CONST {
		return ((PackedData >> 8) & 0xFF) / 255.0f;
	}
	uint GetVolumeIndex() METHOD_CONST {
		return (PackedData >> 16) & 0xFFFF;
	}
	uint GetLightShadowIndex() METHOD_CONST {
		return LightShadowIndex;
	}
	bool GetHasShadowMap() METHOD_CONST {
		return (Flags & HasShadowMapMask) != 0;
	}
	bool GetInLargeAtlas() METHOD_CONST {
		return (Flags & InLargeAtlasMask) != 0;
	}
#if !defined(__cplusplus)
	float3 GetVolumetricShadowUVW(float3 wpos, float3 vsmSize) METHOD_CONST {
		float3 uvw = (wpos - Position) * (0.5f * AttenuationRadiusInv) + broadcast3(0.5f);
		const float resolution = vsmSize.y;
		const uint slotsPerColumn = uint(vsmSize.z / resolution);
		const float2 clamped = clamp(uvw.xz, 0.5f / resolution, 1.0f - 0.5f / resolution);
		uvw.x = (float(LightShadowIndex / slotsPerColumn) + clamped.x) * (resolution / vsmSize.x);
		uvw.z = (float(LightShadowIndex % slotsPerColumn) + clamped.y) * (resolution / vsmSize.z);
		return uvw;
	}
#endif
	bool GetIsPointLight() METHOD_CONST {
		return (Flags & LightTypeMask) == 0;
	}
	bool GetStaticIsInterior() METHOD_CONST {
		return (Flags & StaticInteriorLightMask) != 0;
	}
	bool GetStaticIsExterior() METHOD_CONST {
		return (Flags & StaticExteriorLightMask) != 0;
	}
	bool GetDynIsInterior() METHOD_CONST {
		return (Flags & DynInteriorLightMask) != 0;
	}
	bool GetDynIsExterior() METHOD_CONST {
		return (Flags & DynExteriorLightMask) != 0;
	}
};

#if defined(HAS_LIGHTS_DATA) || defined(__cplusplus)

BEGIN_CBUFFER(LightsCB, regLightsCB)
	DECL_UNIFORM(uint, LightVolumeCount)
	DECL_UNIFORM(uint, ClusterLightsCount)
	DECL_UNIFORM(uint, DistantLightsCount)
	DECL_UNIFORM(uint, LightsCluster)
	DECL_UNIFORM(uint, LightsIndex)
	DECL_UNIFORM(uint, LightsParams)
	DECL_UNIFORM(uint, LightsVolumetricShadowmap)
	DECL_UNIFORM(uint, LightsVolumetricShadowCount)
	DECL_UNIFORM_ARR(LightVolumeData, LightVolumes, 1024)
END_CBUFFER

#endif

#include "CppSharedIncludeFooter.h"

#endif // #ifndef __LIGHTSDATA_H