#if defined(PASS_DEFER)
#	define PASS_DECAL
#endif
#define DECAL
#define SKINNED_DECAL

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DynShaders.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicRepeat, 7);

// ======== Interpolators ===========================================================

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float4, decal_local_pos);
#if defined( NORMAL_MAP)
	DECL_INTERP(TTangentSpaceGeometryData, normal_geometry_data);
#endif
ENDDEF_INTERPS

// ======== Vertex shader ===========================================================

BEGIN_VERT_SHADER
	PROCESS_VERTEX
	float4 wpos = Transform( IN.pos, ID_VS.World );
	VERT_POS = TRANSFORM( wpos, ViewProjection );

	float scale = length(MatrixRow(ID_VS.DecalObjToGeometry, 0).xyz); // Assumes uniform scale
	scale = 1.0f / (scale * scale); 
	float3 basis0 = MatrixRow(ID_VS.DecalObjToGeometry, 0).xyz * scale; // We take rows instead of Cols, which is an implicit Transpose (inverse for orthonormal transforms)
	float3 basis1 = MatrixRow(ID_VS.DecalObjToGeometry, 1).xyz * scale;
	float3 basis2 = MatrixRow(ID_VS.DecalObjToGeometry, 2).xyz * scale;
	float3 toCenter = MatrixRow(ID_VS.DecalObjToGeometry, 3).xyz - IN.unskinned_pos;

	float3 PosInDecalLocalSpace;
	PosInDecalLocalSpace.x = dot(toCenter, basis0);
	PosInDecalLocalSpace.y = dot(toCenter, basis1);
	PosInDecalLocalSpace.z = dot(toCenter, basis2);
	float normal_dot = dot(IN.unskinned_normal, normalize(MatrixRow(ID_VS.DecalObjToGeometry, 2).xyz));
	INTERP(decal_local_pos) = float4(PosInDecalLocalSpace, normal_dot);

	INTERP(instanceId) = INSTANCE_ID;

	#if defined( NORMAL_MAP)
		#if defined(TANGENT_SPACE)
			FillNormalGeometryData(IN, ID_VS, INTERP(normal_geometry_data));
		#else
			FillNormalGeometryData(MatrixRow(ID_VS.DecalObjToGeometry, 2).xyz, MatrixRow(ID_VS.DecalObjToGeometry, 0).xyz, 1.0f, ID_VS, INTERP(normal_geometry_data));
		#endif
	#endif
END_VERT_SHADER

// ======== Pixel shader ===========================================================

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_GB0_RT_FMT, gbuffer0, 0);
	DECL_FO_RT(PROJ_GB1_RT_FMT, gbuffer1, 1);
	DECL_FO_RT(PROJ_GB2_RT_FMT, gbuffer2, 2);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float3 tc3;
	tc3.x = INTERP(decal_local_pos).y; // Switch from DecalObjSpace to TextureSpace
	tc3.y = INTERP(decal_local_pos).x;
	tc3.z = INTERP(decal_local_pos).z;
	tc3 *= NonInstanceData._1_Over_Dimensions.xyz;
	float3 clip_val = 0.25 - tc3*tc3;
	if (clip_val.x < 0 || clip_val.y < 0 || clip_val.z < 0) DISCARD;


	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.normal = float3(0.0f, 0.0f, 1.0f);
	material_data.blend_type = ID_PS.GetBlendType();

	float4 ColorModifier = UnpackColorModifier(ID_PS.ColorModifier);

	TTexCoordData texCoordData = (TTexCoordData)0;
	texCoordData.TC1 = 0.5f - tc3.xy;
	
	texCoordData.TC1 = RemapTexCoords(texCoordData.TC1, NonInstanceData.DecalScaleOffset);
	#ifdef UV_MODIFICATION 
		texCoordData.TC1 = GetModifiedTexCoord(texCoordData.TC1, ID_PS.UVModificationParams);
	#endif

	#if defined(DUST)
		float layer_blend = Roughstep(0, 1, ID_PS.DustParams.y * 0.4f);
	#endif
	
	#if defined(BASECOLOR_MAP)
		if (DYNAMIC_CONDITION(BASECOLOR_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.BaseColorMap))) {
			float2 diff_tc = GetMaterialMapTCByIndex(texCoordData, NonInstanceData.GetTexCoordIndices(), mapBaseColor);
			float2 ddx_tc = ddx(diff_tc);
			float2 ddy_tc = ddy(diff_tc);
			ddx_tc = clamp(ddx_tc, -0.03, 0.03);
			ddy_tc = clamp(ddy_tc, -0.03, 0.03);
			material_data.base_color = MeshDebugOverrideBaseColor(diff_tc, tex2DGrad(GetBindlessTexture(NonInstanceData.MaterialTextures.BaseColorMap), diff_tc, ddx_tc, ddy_tc, AnisotropicRepeatPS));
			#if defined(DUST)
				if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
					float4 dust_basecolor = tex2D(GetBindlessTexture(TerrainTypeInfo[(int)ID_PS.DustParams.x].material_maps.BaseColorMap), diff_tc, AnisotropicRepeatPS);
					material_data.base_color.xyz = lerp(material_data.base_color.xyz, dust_basecolor.xyz, layer_blend);
				}
			#endif
		}
	#endif

	bool double_sided_decal_enabled = (ID_PS.Flags & dlm_DoubleSidedDecal) != 0;
	bool alpha_test_ref_from_colormod = (ID_PS.Flags & dlm_AlphaTestRefFromColorModifier) != 0;
	
	float decal_fade_threshold = 0.50f;
	float min_angle = double_sided_decal_enabled ? -1.0f : 0.0f;

	float angle = INTERP(decal_local_pos).w; // normal_dot
	angle = abs(max(min_angle, angle));
	float decal_slope_fade = pow(saturate(angle / decal_fade_threshold), 2.0f);
	material_data.base_color.w *= decal_slope_fade;

	float alpha_test_ref = 0.1f;
	#if defined(ALPHA_TEST)
		alpha_test_ref = NonInstanceData.AlphaTestValue;
	#endif
	float alpha = 1.0f;
	if (alpha_test_ref_from_colormod)
	{
		float alpha_test_edge = 0.05f;
		float ref = 1.0f - ColorModifier.w;

		float edge_min = max(ref, 0.0001f);
		float edge_max = min(ref + alpha_test_edge, 1.0f);
		alpha = smoothstep(edge_min, edge_max, material_data.base_color.w);

		alpha_test_ref = edge_min;
	}else{
		alpha = ColorModifier.w;
		#ifdef DEPTHSMOOTH	
			alpha *= clip_val.z * 6;
		#endif
		if (DYNAMIC_IS_BLENDING(Normal, material_data.blend_type))
			alpha *= material_data.base_color.w;
	}
	#if defined(ALPHA_TEST)
		if (material_data.base_color.w < alpha_test_ref) DISCARD;
	#endif

	#if defined(NORMAL_MAP)
		if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.NormalMap))) {
			float3 input_normal = SAMPLE_MTL_NORMALMAP(ID_PS, texCoordData, Normal, AnisotropicRepeatPS);
			FillMaterialNormals(input_normal, INTERP(normal_geometry_data), material_data);
		}
	#endif

#if defined(RM_MAP)
	if (DYNAMIC_CONDITION(RM_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.RMMap))) {
		float2 rm = SAMPLE_MTL_MAP(ID_PS, texCoordData, RM, AnisotropicRepeatPS).xz;
		material_data.roughness = rm.x;
		SetMetallic(material_data, rm.y);
		#if defined(DUST)
			if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
				float2 dust_rm = tex2D(GetBindlessTexture(TerrainTypeInfo[(int)ID_PS.DustParams.x].material_maps.RMMap), texCoordData.TC1, AnisotropicRepeatPS).xy;
				material_data.roughness = lerp(material_data.roughness, dust_rm.x, layer_blend);
				float metallic = GetMetallic(material_data);
				metallic = lerp(metallic, dust_rm.y, layer_blend / 4);
				SetMetallic(material_data, metallic);
			}
		#endif
	}
#endif

#if defined(COLORIZATION_MAP)
	if (DYNAMIC_CONDITION(COLORIZATION_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.ColorizationMap))) {
		Colorize(material_data, SAMPLE_MTL_COLORIZATION_MAP(ID_PS, texCoordData, Colorization, AnisotropicRepeatPS), ID_PS.ColorizationPalette, 0);
	}
#endif

#if defined(SI_MAP)
	if (DYNAMIC_CONDITION(SI_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.SIMap))) {
		material_data.emissive = SAMPLE_MTL_MAP(ID_PS, texCoordData, SI, AnisotropicRepeatPS).x;

		#if 0
			float emissive_modulation = UnpackEmissiveModulation(ID_PS);
			if (emissive_modulation > 0 && material_data.emissive > 31.0f / 32.0f)
				material_data.emissive = 1.0f;
			else
				material_data.emissive = min(material_data.emissive * emissive_modulation, 254.0f / 255.0f);
		#endif

		#if defined(DUST)
			if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
				material_data.emissive = lerp(material_data.emissive, 0.0f, layer_blend);
			}
		#endif
	}
#endif

	material_data.base_color.xyz *= ColorModifier.xyz;

	MeshDebugOverrideMaterialData(ID_PS, texCoordData, material_data);

	EncodeGBuffersBlend(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = EQUAL;
	FRONT_FACE = CW;
	CULL = Back;
	STENCIL = True;
	STENCIL_READ_MASK = 0x0E;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = GreaterOrEqual;
	STENCIL_PASS = Keep;
	STENCIL_DFAIL = Keep;

#if defined(BLENDING)
	USE_BLEND_TYPE = -1
#endif

#if defined(PASS_DEFER)
	WRITE_MASK_RT0 = dl_rt0_mask;
	WRITE_MASK_RT1 = dl_rt1_mask;
	WRITE_MASK_RT2 = dl_rt2_mask;
#else
	WRITE_MASK_RT0 = 7;
#endif

	WIREFRAME_CLASS = Decal;
	SLOTS_LAYOUT = DeferredObject;
#endif