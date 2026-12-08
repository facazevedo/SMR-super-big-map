#ifndef MESH_DEBUG_MODES_H
#define MESH_DEBUG_MODES_H

enum EMeshDebugMode
{
	MeshDebugModeInvalid = -1,

	MeshDebugModeDisableMap,
	MeshDebugModeVisualizeUV,
	MeshDebugModeTextureDensity,
	MeshDebugModeTextureStreaming,
	MeshDebugModeUVDensity,
	MeshDebugModeContactShadow,
	MeshDebugModeObjMask,
	MeshDebugModeEnvMapOnly,

	MeshDebugModeNormal,
	MeshDebugModeTangentSpace,
	MeshDebugModeGeometryNormal,
	MeshDebugModeEncodedNormal,
	MeshDebugModeBaseColor,
	MeshDebugModeColorization,
	MeshDebugModeRoughness,
	MeshDebugModeMetallic,
	MeshDebugModeAmbientOcclusion,
	MeshDebugModeSelfIllumination,
	MeshDebugModeTranslucency,
	MeshDebugModeSpecial,
	MeshDebugModeDepth,
	MeshDebugModeTerrainHeight,

	MeshDebugModeBrdf,
	MeshDebugModeEnvIrrad,
	MeshDebugModeEnvDiffuse,
	MeshDebugModeSunDiffuse,
	MeshDebugModeDiffuse,
	MeshDebugModeEnvSpecular,
	MeshDebugModeSunSpecular,
	MeshDebugModeSpecular,
	MeshDebugModeSunShadow,
	MeshDebugModeShadowDiff,
	MeshDebugModePcssSearchRadius,

	MeshDebugModeExterior,
	MeshDebugModeLights,
	MeshDebugModeLightsDiffuse,
	MeshDebugModeLightsSpecular,
	MeshDebugModeLightsShadow,
	MeshDebugModeLightsCount,
	MeshDebugModeLightsAttenuation,
	MeshDebugModeLightsCluster,

	MeshDebugModeVFColor,
	MeshDebugModeDisplacement,
	MeshDebugModeTriangles,
};

#if !defined(__cplusplus)

#if defined(DEBUG_ENABLED)

// Random saturated color per primitive; the ID is hashed so neighbouring triangles get unrelated hues
float3 GetTriangleDebugColor(uint primitiveId)
{
	uint h = primitiveId * 0x9E3779B1u;
	h ^= h >> 15;
	h *= 0x2C1B3C6Du;
	h ^= h >> 12;
	float hue = frac(h * (1.0f / 4294967296.0f));
	float3 rgb = saturate(abs(frac(hue + float3(0.0f, 2.0f, 1.0f) / 3.0f) * 6.0f - 3.0f) - 1.0f);
	return lerp(broadcast3(0.15f), broadcast3(1.0f), rgb);
}

float4 GetDensityCheckerboard(float2 tc, int gridSize)
{
	const int smallerGrid = gridSize / 8;
	const int smallerGridOffset = smallerGrid / 2;

	const float colorEven = 0.42f;
	const float colorOdd = 0.85f;

	const float smallColorEvenMod = 0.83f;
	const float smallColorOddMod = 1.0f;
	
	float gridCoordX = floor(tc.x / gridSize);
	float gridCoordY = floor(tc.y / gridSize);

	bool evenX = gridCoordX % 2 == 0;
	bool evenY = gridCoordY % 2 == 0;

	float color = evenX ?
		(evenY ? colorEven : colorOdd) :
		(evenY ? colorOdd : colorEven);

	if (tc.x >= smallerGridOffset && tc.y >= smallerGridOffset)
	{
		float smallGridX = floor((tc.x - smallerGridOffset) / smallerGrid);
		float smallGridY = floor((tc.y - smallerGridOffset) / smallerGrid);

		bool smallEvenX = smallGridX % 2 == 0;
		bool smallEvenY = smallGridY % 2 == 0;

		if (smallEvenY)
		{
			float smallGridModifier = smallEvenX ? smallColorEvenMod : smallColorOddMod;
			color *= smallGridModifier;
		}
	}

	return float4(broadcast3(color), 1.0f);
}

void MeshDebugOverrideMainSceneColor(inout float4 mainSceneColor)
{
#if defined(ALPHA_BLENDING)
	float transparencyModifier = MeshDebugParam0 / 100.0f;
	if (transparencyModifier <= 1.0f)
		mainSceneColor.a *= transparencyModifier;
	else
		mainSceneColor.a = lerp(mainSceneColor.a, 1.0f, transparencyModifier - 1.0f);
#endif

	if (_Dbg.fragment_data.depth >= FrustumFarZ &&
		MeshDebugMode != MeshDebugModeObjMask &&
		MeshDebugMode != MeshDebugModeEnvMapOnly &&
		MeshDebugMode != MeshDebugModeDepth)
	{
		mainSceneColor.xyz = broadcast3(0.0f);
		return;
	}

	switch (MeshDebugMode)
	{
	case MeshDebugModeNormal:
	case MeshDebugModeTangentSpace: {
		if (abs(1.0f - length(_Dbg.material_data.normal)) > 0.000001f)
			mainSceneColor.xyz = broadcast3(1.0f);
		else
			mainSceneColor.xyz = (_Dbg.material_data.normal + 1.0f) / 2.0f;
	} break;
	case MeshDebugModeGeometryNormal: {
		if (abs(1.0f - length(_Dbg.material_data.geometry_normal)) > 0.000001f)
			mainSceneColor.xyz = broadcast3(1.0f);
		else
			mainSceneColor.xyz = (_Dbg.material_data.geometry_normal + 1.0f) / 2.0f;
	} break;
	case MeshDebugModeEncodedNormal: {
	#ifdef NORMAL_MULTIPLE_BASES
		if(
			min(_Dbg.encoded_normal.x, _Dbg.encoded_normal.y) < 0.0001f || 
			max(_Dbg.encoded_normal.x, _Dbg.encoded_normal.y) > 0.9999f) 
			mainSceneColor.xyz = broadcast3(1.0f);
		else if (_Dbg.material_data.normal_encode_base == 0)
			mainSceneColor.xyz = float3(_Dbg.encoded_normal.x, _Dbg.encoded_normal.y, 0.0f);
		else if (_Dbg.material_data.normal_encode_base == 1)
			mainSceneColor.xyz = float3(_Dbg.encoded_normal.x, 0.0f, _Dbg.encoded_normal.y);
		else if (_Dbg.material_data.normal_encode_base == 2)
			mainSceneColor.xyz = float3(_Dbg.encoded_normal.x, 1.0f, _Dbg.encoded_normal.y);
		else
			mainSceneColor.xyz = float3(_Dbg.encoded_normal.x, _Dbg.encoded_normal.y, 1.0f);
	#else
		mainSceneColor.xyz = _Dbg.encoded_normal;
	#endif
	} break;
	case MeshDebugModeBaseColor:
	case MeshDebugModeColorization:
	case MeshDebugModeSpecial: {
		mainSceneColor.xyz = LinearTosRGB(_Dbg.material_data.base_color.xyz);
	} break;
	case MeshDebugModeTerrainHeight: {
		if (_Dbg.material_data.is_terrain)
			mainSceneColor.xyz = _Dbg.material_data.base_color.xyz;
	} break;
	case MeshDebugModeVFColor:
	case MeshDebugModeTriangles: {
		mainSceneColor.xyz = _Dbg.material_data.base_color.xyz;
	} break;
	case MeshDebugModeRoughness: {
		mainSceneColor.xyz = broadcast3(_Dbg.material_data.roughness);
	} break;
	case MeshDebugModeMetallic: {
		mainSceneColor.xyz = broadcast3(_Dbg.material_data.shared_param);
	} break;
	case MeshDebugModeAmbientOcclusion: {
		mainSceneColor.xyz = broadcast3(_Dbg.material_data.self_ao);
	} break;
	case MeshDebugModeSelfIllumination: {
		mainSceneColor.xyz = broadcast3(_Dbg.material_data.emissive);
	} break;
	case MeshDebugModeDisplacement: {
		mainSceneColor.xyz = broadcast3(_Dbg.material_data.depth_displacement);
	} break;
	case MeshDebugModeTranslucency: {
		mainSceneColor.xyz = broadcast3(_Dbg.translucency);
	} break;
	case MeshDebugModeDepth: {
		mainSceneColor.xyz = broadcast3(_Dbg.fragment_data.depth / (FrustumFarZ - FrustumNearZ));
	} break;
	case MeshDebugModeObjMask: {
		if (_Dbg.fragment_data.depth >= FrustumFarZ)
			mainSceneColor.xyz = float3(0.1f, 0.2f, 0.7f); // sky
		else if(_Dbg.material_data.is_terrain)
			mainSceneColor.xyz = float3(0.8f, 0.2f, 0.2f); // terrain
		else
			mainSceneColor.xyz = float3(0.8f, 0.9f, 0.8f); // objects
	} break;
	case MeshDebugModeBrdf: {
		mainSceneColor.xyz = gvec3(_Dbg.brdf);
	} break;
	case MeshDebugModeEnvIrrad: {
		mainSceneColor.xyz = _Dbg.env_diffuse_irrad;
	} break;
	case MeshDebugModeEnvDiffuse: {
		mainSceneColor.xyz = _Dbg.env_diffuse;
	} break;
	case MeshDebugModeSunDiffuse: {
		mainSceneColor.xyz = _Dbg.sun_diffuse;
	} break;
	case MeshDebugModeDiffuse: {
		mainSceneColor.xyz = _Dbg.fragment_data.diffuse;
	} break;
	case MeshDebugModeSpecular: {
		mainSceneColor.xyz = _Dbg.fragment_data.specular;
	} break;
	case MeshDebugModeSunSpecular: {
		mainSceneColor.xyz = _Dbg.sun_specular;
	} break;
	case MeshDebugModeSunShadow: {
		mainSceneColor.xyz = _Dbg.sun_shadow;
	} break;
	case MeshDebugModeContactShadow: {
		mainSceneColor.xyz = broadcast3(_Dbg.contact_shadow);
	} break;
	case MeshDebugModeShadowDiff: {
		mainSceneColor.xyz = _Dbg.shadow_diff;
	} break;
	case MeshDebugModePcssSearchRadius: {
		mainSceneColor.xyz = _Dbg.pcss_search_radius;
	} break;
	case MeshDebugModeEnvSpecular: {
		mainSceneColor.xyz = _Dbg.env_specular.xyz;
	} break;
	case MeshDebugModeExterior: {
		float _dbg_shading = abs(dot(-SceneLights[0].DirWorld, _Dbg.material_data.geometry_normal));
		mainSceneColor.xyz = _dbg_shading * (_Dbg.material_data.is_exterior > 0.5f ?
			float3(1.0f, 0.0f, 0.0f) : float3(0.0f, 1.0f, 0.0f));
	} break;
	case MeshDebugModeLights:
	case MeshDebugModeLightsDiffuse:
	case MeshDebugModeLightsSpecular: {
		mainSceneColor.xyz = _Dbg.lights;
	} break;
	case MeshDebugModeLightsShadow: {
		mainSceneColor.xyz = _Dbg.lights_shadow;
	} break;
	case MeshDebugModeLightsCount: {
		mainSceneColor.xyz = _Dbg.lights_count;
	} break;
	case MeshDebugModeLightsAttenuation: {
		mainSceneColor.xyz = _Dbg.lights_attenuation;
	} break;
	case MeshDebugModeLightsCluster: {
		mainSceneColor.xyz = _Dbg.lights_cluster;
	} break;
#if defined(__SHADING_FH) && defined(regEnvSpecular)
	case MeshDebugModeEnvMapOnly: {
		mainSceneColor.xyz = texCubeLod(EnvSpecular, _Dbg.fragment_data.view, 0, TrilinearClampPS);
	} break;
#endif // defined(__SHADING_FH) && defined(regEnvSpecular)
	}
}

#else // defined(DEBUG_ENABLED)

#define MeshDebugOverrideMainSceneColor(x)

#endif // defined(DEBUG_ENABLED)

float4 MeshDebugOverrideBaseColor(float2 tc, float4 baseColor)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeColorization)
	{
		return broadcast4(1.0f);
	}
	else if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapBaseColor)
	{
		return UnpackBGRA(MeshDebugParam1);
	}
	else if (MeshDebugMode == MeshDebugModeUVDensity)
	{
		return GetDensityCheckerboard(tc * 4096, MeshDebugParam1);
	}
#endif // defined(DEBUG_ENABLED)
	return baseColor;
}

float3 MeshDebugOverrideNormal(float3 normal)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapNormal)
		return UnpackBGRA(MeshDebugParam1).xyz;
#endif // defined(DEBUG_ENABLED)
	return normal;
}

float3 MeshDebugOverrideRM(float4 rm)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapRM)
		return UnpackBGRA(MeshDebugParam1).xyz;
#endif // defined(DEBUG_ENABLED)
	return rm.xyz;
}

float MeshDebugOverrideAO(float4 ao)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapAO)
		return MeshDebugParam1 / 255.0f;
#endif // defined(DEBUG_ENABLED)
	return ao.x;
}

float MeshDebugOverrideSI(float4 si)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapSI)
		return MeshDebugParam1 / 255.0f;
#endif // defined(DEBUG_ENABLED)
	return si.x;
}

float4 MeshDebugOverrideColorization(float4 colorization)
{
#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeDisableMap && MeshDebugParam0 == mapColorization)
		return UnpackBGRA(MeshDebugParam1);
#endif // defined(DEBUG_ENABLED)
	return colorization;
}

float4 MeshDebugOverrideSpecial(float4 special)
{
	return special;
}

float MeshDebugOverrideDisplacement(float4 displacement)
{
	return displacement.a;
}

#endif // !defined(__cplusplus)

#endif // MESH_DEBUG_MODES_H