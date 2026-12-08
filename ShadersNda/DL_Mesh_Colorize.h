float3 ColorFromPalette(in int4 ColorizationPalette, int i)
{
#if defined(DEBUG_ENABLED)
	const float3 ForcedColorRGB[4] = {
		float3(1.0f, 0.0f, 0.0f),
		float3(0.0f, 1.0f, 0.0f),
		float3(0.0f, 0.0f, 1.0f),
		float3(1.0f, 1.0f, 1.0f)
	};

	if (MeshDebugMode == MeshDebugModeColorization)
		return ForcedColorRGB[i];
#endif

	return pow(float3(
		((ColorizationPalette[i]) & 0xFF) / PROJ_COLORIZATION_WHITEPOINT,
		((ColorizationPalette[i] >> 8) & 0xFF) / PROJ_COLORIZATION_WHITEPOINT,
		((ColorizationPalette[i] >> 16) & 0xFF) / PROJ_COLORIZATION_WHITEPOINT
	), broadcast3(PROJ_COLORIZATION_GAMMA));
}

float2 RoughnessMetallicFromPalette(in int4 ColorizationPalette, int i)
{
	int cp_roughness = (ColorizationPalette[i] >> 24) & 0xFF;
	int cp_metallic = (ColorizationPalette[3] >> (8 * i)) & 0xFF;
	return float2(cp_roughness / 256.0f, cp_metallic / 256.0f);
}

void Colorize3(inout MaterialData material_data, in float4 ColorMapData, in int4 ColorizationPalette)
{
	float3 coefs = ColorMapData.xyz;
	float coefs_sum = coefs.x + coefs.y + coefs.z;
	if (coefs_sum > 1.0f)
		coefs /= coefs_sum;
	material_data.base_color.xyz = material_data.base_color.xyz *
		(coefs.xxx * (ColorFromPalette(ColorizationPalette, 0) - float3(1, 1, 1)) +
			coefs.yyy * (ColorFromPalette(ColorizationPalette, 1) - float3(1, 1, 1)) +
			coefs.zzz * (ColorFromPalette(ColorizationPalette, 2) - float3(1, 1, 1)) +
			float3(1, 1, 1));

	float2 roughness_metallic =
		coefs.x * (RoughnessMetallicFromPalette(ColorizationPalette, 0) - 0.5f) +
		coefs.y * (RoughnessMetallicFromPalette(ColorizationPalette, 1) - 0.5f) +
		coefs.z * (RoughnessMetallicFromPalette(ColorizationPalette, 2) - 0.5f);
	material_data.roughness += roughness_metallic.x;
	float metallic = GetMetallic(material_data);
	metallic = saturate(metallic + roughness_metallic.y * 2);
	SetMetallic(material_data, metallic);
 }

void Colorize4(inout MaterialData material_data, in float4 ColorMapData, in int4 ColorizationPalette)
{
	float4 coefs = ColorMapData.xyzw;
	float coefs_sum = coefs.x + coefs.y + coefs.z + coefs.w;
	if (coefs_sum > 1.0f)
		coefs /= coefs_sum;
	material_data.base_color.xyz = ((material_data.base_color.xyz) *
		(coefs.xxx * (ColorFromPalette(ColorizationPalette, 0) - float3(1, 1, 1)) +
			coefs.yyy * (ColorFromPalette(ColorizationPalette, 1) - float3(1, 1, 1)) +
			coefs.zzz * (ColorFromPalette(ColorizationPalette, 2) - float3(1, 1, 1)) +
			coefs.www * (ColorFromPalette(ColorizationPalette, 3) - float3(1, 1, 1)) +
			float3(1, 1, 1)));

	float2 roughness_metallic =
		coefs.x * (RoughnessMetallicFromPalette(ColorizationPalette, 0) - 0.5f) +
		coefs.y * (RoughnessMetallicFromPalette(ColorizationPalette, 1) - 0.5f) +
		coefs.z * (RoughnessMetallicFromPalette(ColorizationPalette, 2) - 0.5f) +
		coefs.w * (RoughnessMetallicFromPalette(ColorizationPalette, 3) - 0.5f);
	material_data.roughness += roughness_metallic.x;
}

void LegacyColorize(inout MaterialData material_data, in float4 ColorMapData, in int4 ColorizationPalette, int colors)
{
	material_data.base_color.xyz = sqrt(material_data.base_color.xyz);
	for (int i = 0; i < colors; ++i)
	{
		float3 cp_basecolor = float3(
			((ColorizationPalette[i]) & 127) / 127.0f,
			((ColorizationPalette[i] >> 7) & 127) / 127.0f,
			((ColorizationPalette[i] >> 14) & 127) / 127.0f
		);
		int cp_roughness = ((ColorizationPalette[i] >> 21) & 63);
		int cp_metallic = ((ColorizationPalette[i] >> 27) & 31);
		// Application
		material_data.base_color.xyz += ColorMapData[i] * (cp_basecolor - 1);

		if (cp_roughness < 32)
		{
			material_data.roughness = lerp(material_data.roughness, 0.0f, (31 - cp_roughness) * ColorMapData[i] / 31.0f);
		}
		else if (cp_roughness > 32)
		{
			material_data.roughness = lerp(material_data.roughness, 1.0f, (cp_roughness - 32) * ColorMapData[i] / 31.0f);
		}

		if (cp_metallic < 16)
		{
			float metallic = GetMetallic(material_data);
			metallic = lerp(metallic, 0.0f, (15 - cp_metallic) * ColorMapData[i] / 15.0f);
			SetMetallic(material_data, metallic);
		}
		else if (cp_metallic > 16)
		{
			float metallic = GetMetallic(material_data);
			metallic = lerp(metallic, 1.0f, (cp_metallic - 16) * ColorMapData[i] / 15.0f);
			SetMetallic(material_data, metallic);
		}
	}
	material_data.base_color.xyz = Square(max(material_data.base_color.xyz, float3(0.0f, 0.0f, 0.0f)));
}

void Colorize(inout MaterialData material_data, in float4 ColorMapData, in int4 ColorizationPalette, uint flags)
{
	uint use4Components = flags & dlm_ColorizationWith4Components;
	if ((flags & dlm_LegacyColorization) != 0
#if defined(DEBUG_ENABLED)
		&& MeshDebugMode != MeshDebugModeColorization
#endif
		)
	{
		LegacyColorize(material_data, ColorMapData, ColorizationPalette, use4Components ? 4 : 3);
	}
	else
	{
		if (use4Components)
			Colorize4(material_data, ColorMapData, ColorizationPalette);
		else
			Colorize3(material_data, ColorMapData, ColorizationPalette);
	}
}