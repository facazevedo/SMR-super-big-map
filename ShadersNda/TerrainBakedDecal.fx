#define PASS_DECAL
#define DECAL
#define BAKED_DECAL

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DynShaders.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

DefineTexture2D(PS, TypesMap, regTerrainTypes, UINT_FMT);

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData);
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

BEGIN_CBUFFER(ChunkDecalParams, 3)
	DECL_UNIFORM(float2, ChunkCoords)
	DECL_UNIFORM(float, ChunkSize)
END_CBUFFER

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float4, tr1);
	DECL_INTERP(float4, tr2);
	DECL_INTERP(float4, tr3);
	DECL_INTERP(float3, wpos);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	PROCESS_VERTEX
	float4 wpos = Transform( IN.pos, ID_VS.World );

	float2 chunk_pos_uv = (wpos.xy - ChunkCoords) / ChunkSize;
	VERT_POS.xy = TexToProjectionCoords(chunk_pos_uv);
	VERT_POS.zw = float2(1, 1);

	float inv_scale = 1/length(MatrixCol(ID_VS.World, 0).xyz);

	INTERP(tr1).xyz = MatrixRow(ID_VS.World, 0) * inv_scale;
	INTERP(tr2).xyz = MatrixRow(ID_VS.World, 1) * inv_scale;
	INTERP(tr3).xyz = MatrixRow(ID_VS.World, 2) * inv_scale;

	float3 center = MatrixRow(ID_VS.World, 3);
	INTERP(tr1).w = center.x;
	INTERP(tr2).w = center.y;
	INTERP(tr3).w = center.z;

	INTERP(wpos) = wpos.xyz;

	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(TR_SPLAT_GB0_RT_FMT, splat_gb0, 0);
	DECL_FO_RT(TR_SPLAT_GB1_RT_FMT, splat_gb1, 1);
	DECL_FO_RT(TR_SPLAT_GB2_RT_FMT, splat_gb2, 2);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#if defined(PROJ_USE_BAKED_TERRAIN_DECALS_EXTERIOR)
	if ((ID_PS.Flags & dlm_BakedTerrainDecalExterior) != 0)
	{
		int2 coord[3];
		coord[0] = int2(INTERP(wpos.xy));
		coord[1] = coord[0] + int2(frac(INTERP(wpos).x) < 0.5f ? -1 : 1, 0);
		coord[2] = coord[0] + int2(0, frac(INTERP(wpos).y) < 0.5f ? -1 : 1);

		float3 inside;
		UNROLL_LOOP
		for (int j = 0; j < 3; ++j)
		{
			uint typeId = tex2DFetch(TypesMap, coord[j]).x;
			bool test = TerrainTypeInfo[typeId].IsInside();
			inside[j] = test ? 1.0f : 0.0f;
		}

		float visible = lerp(inside[0], inside[1], (frac(INTERP(wpos).x) - 0.5f) * 2.0f); 
		visible = 1 - lerp(visible, inside[2], (frac(INTERP(wpos).y) - 0.5f) * 2.0f);
		if (visible < 0.01f)
			DISCARD;
	}
#endif

	float3 to_center = float3(INTERP(tr1).w, INTERP(tr2).w, INTERP(tr3).w) - INTERP(wpos);

	float3 tc3;
	tc3.y = dot(to_center, INTERP(tr1).xyz);
	tc3.x = dot(to_center, INTERP(tr2).xyz);
	tc3.z = dot(to_center, INTERP(tr3).xyz);
	tc3 *= NonInstanceData._1_Over_Dimensions.xyz * ID_PS.DecalScaleInv;

	TTexCoordData texCoordData = (TTexCoordData)0;
	texCoordData.TC1 = 0.5f - tc3.xy;

	texCoordData.TC1 = RemapTexCoords(texCoordData.TC1, NonInstanceData.DecalScaleOffset);
	#if defined(UV_MODIFICATION)
		texCoordData.TC1 = GetModifiedTexCoord(texCoordData.TC1, ID_PS.UVModificationParams);
	#endif
	
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.blend_type = ID_PS.GetBlendType();
	material_data.normal = float3(0.0f, 0.0f, 1.0f);
	float4 ColorModifier = UnpackColorModifier(ID_PS.ColorModifier);
	
	#if defined(BASECOLOR_MAP)
		if (DYNAMIC_CONDITION(BASECOLOR_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.BaseColorMap))) {
			material_data.base_color = SAMPLE_MTL_MAP(ID_PS, texCoordData, BaseColor, TrilinearClampPS);
			material_data.special = material_data.base_color.a;
		}
	#endif

	bool alpha_test_ref_from_colormod = (ID_PS.Flags & dlm_AlphaTestRefFromColorModifier) != 0;

	float alpha_test_ref = 0.1f;
	#if defined(ALPHA_TEST)
		alpha_test_ref = NonInstanceData.AlphaTestValue;
	#endif
	material_data.base_color.a = 1.0f;
	if (alpha_test_ref_from_colormod)
	{
		float alpha_test_edge = 0.05f;
		float ref = 1.0f - ColorModifier.w;

		float edge_min = max(ref, 0.0001f);
		float edge_max = min(ref + alpha_test_edge, 1.0f);
		material_data.base_color.a = smoothstep(edge_min, edge_max, material_data.base_color.w);

		alpha_test_ref = edge_min;
	}
	else
	{
		material_data.base_color.a = ColorModifier.w;
		if (DYNAMIC_IS_BLENDING(Normal, material_data.blend_type))
			material_data.base_color.a *= material_data.special;
	}

	#if defined(ALPHA_TEST)
		if (material_data.special < alpha_test_ref) DISCARD;
	#endif

	#if defined(NORMAL_MAP)
		if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.NormalMap))) {
			float3 normal = SAMPLE_MTL_NORMALMAP(ID_PS, texCoordData, Normal, TrilinearClampPS);
			normal = float3(normal.y, -normal.x, normal.z); // texture to local space(see editor gizmos with "Local CS" checked")

			float3x3 worldInverse = float3x3(INTERP(tr1).xyz, INTERP(tr2).xyz, INTERP(tr3).xyz);
			material_data.normal = TRANSFORM3(normal, Transpose(worldInverse));
		}
	#endif

	#if defined(RM_MAP)
		if (DYNAMIC_CONDITION(RM_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.RMMap))) {
			float2 rm = SAMPLE_MTL_MAP(ID_PS, texCoordData, RM, TrilinearClampPS).xz;
			material_data.roughness = rm.x;
			SetMetallic(material_data, rm.y);
		}
	#endif

	#if defined(COLORIZATION_MAP)
		if (DYNAMIC_CONDITION(COLORIZATION_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.ColorizationMap))) {
			Colorize(material_data, SAMPLE_MTL_COLORIZATION_MAP(ID_PS, texCoordData, Colorization, TrilinearClampPS), ID_PS.ColorizationPalette, 0);
		}
	#endif
	
	#if defined(SI_MAP)
		if (DYNAMIC_CONDITION(SI_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.SIMap))) {
			material_data.emissive = SAMPLE_MTL_MAP(ID_PS, texCoordData, SI, TrilinearClampPS).x;
		}
	#endif
	
	#if defined(DISPLACEMENT_MAP)
		if (DYNAMIC_CONDITION(DISPLACEMENT_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.DisplacementMap))) {
			material_data.depth_displacement = SAMPLE_MTL_MAP(ID_PS, texCoordData, Displacement, TrilinearClampPS).x;
		}
	#endif
	
	material_data.base_color.xyz *= ColorModifier.xyz;

	MeshDebugOverrideMaterialData(ID_PS, texCoordData, material_data);

	EncodeSplatGBuffers(material_data, FRAG_OUT(splat_gb0), FRAG_OUT(splat_gb1), FRAG_OUT(splat_gb2));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	FRONT_FACE = CW; // Can be overriden by rfMirrored from C!
	CULL = Front;
	STENCIL = False;
	WRITE_MASK_RT0 = 7;
	WRITE_MASK_RT1 = 7;
	#if defined(DISPLACEMENT_MAP)
		WRITE_MASK_RT2 = 7;
	#else
		WRITE_MASK_RT2 = 5;
	#endif

	USE_BLEND_TYPE = -1;

	SLOTS_LAYOUT = DeferredObject;
#endif
