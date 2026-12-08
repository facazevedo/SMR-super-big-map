#define TERRAIN_PROCESS
#define regTerrainParams 3
#include "Common.fh"
#include "Terrain.fh"
#include "DL_Mesh_Flags.h"
#include "DL_Mesh_Colorize.h"

#if defined(HLSL)
#pragma warning(disable: 4803)
#pragma warning(disable: 3595)
#endif

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, RectStart)
	DECL_UNIFORM(float2, RectEnd)
	DECL_UNIFORM(int2, ChunkCoords)
	DECL_UNIFORM(int, ChunkSize)
	DECL_UNIFORM(float, MetersToPixel)
	DECL_UNIFORM_ARR(int4, TextureIds, 256 / 4)
	DECL_UNIFORM(float, SplatMapSize)
	DECL_UNIFORM(int, TexturesSize)
	DECL_UNIFORM(uint, NumberOfTextures)
	DECL_UNIFORM(float, ForcedSkirtExtension)
	DECL_UNIFORM(float, ColorizationScale)
	DECL_UNIFORM(float, TerrainSizeScale)
END_CBUFFER

DefineTextureArray(PS, SplatMaps, 0, FLOAT_FMT);
DefineStructBuffer(PS, TypeRects, 1, int4);

#include "Bindless.fh"

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float2, wpos);
ENDDEF_INTERPS

#define SPLAT_MASK_TC INTERP(tc).xy

DEFINE_VERT_INP
ENDDEF_VERT_INP

BEGIN_VERT_SHADER
	float2 rect_size = RectEnd - RectStart;
	float2 used_splat_map;
	used_splat_map.x = min(SplatMapSize, rect_size.x + ForcedSkirtExtension * 2) / SplatMapSize;
	used_splat_map.y = min(SplatMapSize, rect_size.y + ForcedSkirtExtension * 2) / SplatMapSize;
	float2 meter_to_pixel = 1.0f / max(broadcast2(SplatMapSize), rect_size);
	float2 skirt_length = ForcedSkirtExtension * meter_to_pixel;

	float2 vert_start;
	vert_start.x = -1 + ((RectStart.x - ChunkCoords.x) / ChunkSize) * 2;
	vert_start.y =  1 - ((RectStart.y - ChunkCoords.y) / ChunkSize) * 2;
	float2 vert_end;
	vert_end.x = vert_start.x + (rect_size.x / ChunkSize) * 2;
	vert_end.y = vert_start.y - (rect_size.y / ChunkSize) * 2;

	float2 splat_mask_start;
	splat_mask_start.y = skirt_length.x;
	splat_mask_start.x = skirt_length.y;
	float2 splat_mask_end;
	splat_mask_end.x = used_splat_map.x - skirt_length.x;
	splat_mask_end.y = used_splat_map.y - skirt_length.y;

	float2 wpos_start = float2(RectStart * TerrainSizeScale);
	float2 wpos_end = float2(RectEnd * TerrainSizeScale);
	
	if (VERTEX_ID % 2u == 0u) {
		VERT_POS.x = vert_start.x;
		SPLAT_MASK_TC.x = splat_mask_start.x;
		INTERP(wpos).x = wpos_start.x;
	}
	else {
		VERT_POS.x = vert_end.x;
		SPLAT_MASK_TC.x = splat_mask_end.x;
		INTERP(wpos).x = wpos_end.x;
	}
	if (VERTEX_ID < 2u) {
		VERT_POS.y = vert_start.y;
		SPLAT_MASK_TC.y = splat_mask_start.y;
		INTERP(wpos).y = wpos_start.y;
	}
	else {
		VERT_POS.y = vert_end.y;
		SPLAT_MASK_TC.y = splat_mask_end.y;
		INTERP(wpos).y = wpos_end.y;
	}

	VERT_POS.z = 1;
	VERT_POS.w = 1;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(TR_SPLAT_GB0_RT_FMT, splat_gb0, 0);
	DECL_FO_RT(TR_SPLAT_GB1_RT_FMT, splat_gb1, 1);
	DECL_FO_RT(TR_SPLAT_GB2_RT_FMT, splat_gb2, 2);
ENDDEF_FRAG_OUTP


BEGIN_FRAG_SHADER
	MaterialData materialData;
	InitializeMaterialData(materialData);

	materialData.base_color = float4(0.0f, 0.0f, 0.0f, 1.0f);
	materialData.normal = float3(0.0f, 0.0f, 0.0f);
	materialData.roughness = 0.0f;
	SetMetallic(materialData, 0.0f);
	materialData.emissive = 0.0f;
	materialData.special = 0.0f;
	materialData.depth_displacement = 0.0f;

	float max_strength = 0;

#if defined(SAMPLE_SPIRAL)
	GLOBAL_CONST int number_of_samples = 14;
	float2 directions[number_of_samples];
	directions[0] = float2(0.000000f, 0.000000f);
	directions[1] = float2(0.023591f, 0.067420f);
	directions[2] = float2(-0.111690f, 0.089070f);
	directions[3] = float2(-0.181441f, -0.114006f);
	directions[4] = float2(0.063576f, -0.278551f);
	directions[5] = float2(0.354897f, -0.039989f);
	directions[6] = float2(0.185952f, 0.386129f);
	directions[7] = float2(-0.353551f, 0.353556f);
	directions[8] = float2(-0.514841f, -0.247930f);
	directions[9] = float2(0.071972f, -0.638816f);
	directions[10] = float2(0.696376f, -0.158950f);
	directions[11] = float2(0.418032f, 0.665279f);
	directions[12] = float2(-0.534412f, 0.670147f);
	directions[13] = float2(-0.876467f, -0.306677f);

	//Hash the world pos and rotate a precomputed angle	
	uint2 hash = uint2(
		uint(INTERP(wpos).x * 10000.0f),
		uint(INTERP(wpos).y * 10000.0f)
	);
	hash *= uint2(1597334677u, 3812015801u);
	hash.x = (hash.x ^ hash.y) * 1597334677u;
	float fhash = float(hash.x) * (1.0 / float(0xffffffffU));

	float2 curr_sincos;
	sincos(fhash * 2.0f * PI, curr_sincos.x, curr_sincos.y);
	for (int k = 0; k < number_of_samples; ++k)
	{
		directions[k] = float2(directions[k].x * curr_sincos.y - directions[k].y * curr_sincos.x, directions[k].x * curr_sincos.x + directions[k].y * curr_sincos.y);
		directions[k] *= 1 + fhash * 0.125;
	}
#endif
	
	float strength_so_far = 0;

	LOOP
	for (uint t = 0; t < NumberOfTextures; ++t)
	{
		uint i = TextureIds[t / 4][t % 4];

		int4 typeRect = TypeRects[i];
		int blurRadius = int(TerrainTypeInfo[i].blur_radii * MetersToPixel * SplatMapSize + 1.0f);
		int2 coordPix = int2(SPLAT_MASK_TC * SplatMapSize);
		if (any(lessThan(coordPix, typeRect.xy - blurRadius)) || any(lessThan(typeRect.zw + blurRadius, coordPix)))
			continue;

#if defined(SAMPLE_SPIRAL)
		float terrain_spread = TerrainTypeInfo[i].blur_radii * MetersToPixel;

		float strength = 0;
		for (int j = 0; j < number_of_samples; ++j)
		{
			float2 coord = SPLAT_MASK_TC + directions[j] * terrain_spread;
			strength += tex2DLod(SplatMaps, float3(coord, i), 0, LinearClampPS).x * ((number_of_samples - j) / float(number_of_samples));
		}
		strength /= 7.499999f;
#elif defined(SAMPLE_BLUR)
		float strength = tex2DLod(SplatMaps, float3(SPLAT_MASK_TC, i), 0, LinearClampPS).x * 0.75f;
#endif
		if (strength > 0.0001f) 
		{
			float2 rotated = float2(
				INTERP(wpos).x * TerrainTypeInfo[i].cos - INTERP(wpos).y * TerrainTypeInfo[i].sin,
				INTERP(wpos).x * TerrainTypeInfo[i].sin + INTERP(wpos).y * TerrainTypeInfo[i].cos
			);
			float2 tc = (TerrainTypeInfo[i].offset + rotated) / TerrainTypeInfo[i].GetSize();
			
			MaterialTexSet material_maps = TerrainTypeInfo[i].material_maps;
			
			MaterialData currMaterialData;
			InitializeMaterialData(currMaterialData);
			
			currMaterialData.base_color.xyz = tex2D(GetBindlessUniformTexture(material_maps.BaseColorMap), tc, LinearRepeatPS).xyz;
			currMaterialData.normal = FetchCompressedNormalmap(GetBindlessUniformTexture(material_maps.NormalMap), tc, LinearRepeatPS);
			
float height = tex2D(GetBindlessUniformTexture(material_maps.DisplacementMap), tc, LinearRepeatPS).x;
			currMaterialData.depth_displacement = height + TerrainTypeInfo[i].base_height;
			currMaterialData.depth_displacement = (currMaterialData.depth_displacement - 0.5f) * TerrainTypeInfo[i].height_scale + 0.5f;
						
			float2 rm = tex2D(GetBindlessUniformTexture(material_maps.RMMap), tc, LinearRepeatPS).xz;
			currMaterialData.roughness = rm.x;
			SetMetallic(currMaterialData, rm.y);
			
			float4 colorization = tex2D(GetBindlessUniformTexture(material_maps.ColorizationMap), tc, LinearRepeatPS);
			Colorize(currMaterialData, colorization, TerrainTypeInfo[i].palette, 0);
			
#ifdef MATERIAL_SI_MAPS
			currMaterialData.emissive = tex2D(GetBindlessUniformTexture(material_maps.EmissiveMap), tc, LinearRepeatPS).x;
#else
			currMaterialData.emissive = 0.0f;
#endif

#ifdef SAMPLE_SPIRAL
			float strength_value = 1 / (strength + strength_so_far);
			float influence = strength_value * strength;

			float max_blend = max((1 - influence) + materialData.special, influence + height) - 0.5;

			float blend_factor_curr = max(influence + height - max_blend, 0.0);
			float blend_factor_prev = max(1 - influence + materialData.special - max_blend, 0.0);
#else
			strength *= max(height, 0.01);
			float strength_value = 1 / (strength + strength_so_far);
			float influence = strength_value * strength;

			float max_blend = max((1 - influence), influence) - 0.5;

			float blend_factor_curr = max(influence - max_blend, 0.0);
			float blend_factor_prev = max(1 - influence - max_blend, 0.0);
#endif

			float blend_sum = blend_factor_curr + blend_factor_prev;
			blend_factor_curr /= blend_sum;
			blend_factor_prev /= blend_sum;

			materialData.normal = materialData.normal * blend_factor_prev + currMaterialData.normal * blend_factor_curr;
			materialData.base_color.xyz = materialData.base_color.xyz * blend_factor_prev + currMaterialData.base_color.xyz * blend_factor_curr;
			materialData.roughness = materialData.roughness * blend_factor_prev + currMaterialData.roughness * blend_factor_curr;
			float metallic = GetMetallic(materialData);
			metallic = metallic * blend_factor_prev + GetMetallic(currMaterialData) * blend_factor_curr;
			SetMetallic(materialData, metallic);
			materialData.emissive = materialData.emissive * blend_factor_prev + currMaterialData.emissive * blend_factor_curr;
			materialData.depth_displacement = materialData.depth_displacement * blend_factor_prev + currMaterialData.depth_displacement * blend_factor_curr;

#ifdef SAMPLE_SPIRAL
			strength_so_far += strength + height * influence;
			materialData.special = max(materialData.special, height * strength);
#else
			strength_so_far += strength;
#endif
		}
	}

	#ifdef COLORIZATION_BC_ONLY
		float3 colorization = tex2D(Colorization, INTERP(wpos) * ColorizationScale, TrilinearClampPS).xyz;
		materialData.base_color.xyz *= colorization * COLORIZATION_BASE_VALUE;
	#elif COLORIZATION_BC_ROUGHNESS
		float4 colorization = tex2D(Colorization, INTERP(wpos) * ColorizationScale, TrilinearClampPS);
		materialData.base_color.xyz *= colorization.zyx * COLORIZATION_BASE_VALUE;
		materialData.roughness += (colorization.w - 0.5f) * 2.0f;
	#elif COLORIZATION_BC_GRAYSCALE
		float3 colorization = tex2D(Colorization, INTERP(wpos) * ColorizationScale, TrilinearClampPS).x;
		materialData.base_color.xyz *= colorization * COLORIZATION_BASE_VALUE;
	#endif

	EncodeSplatGBuffers(materialData, FRAG_OUT(splat_gb0), FRAG_OUT(splat_gb1), FRAG_OUT(splat_gb2));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	CULL = None;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = TerrainProcess;
#endif
