#if defined(PASS_DEFER)
#	define PASS_DECAL
#endif
#define DECAL
#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DynShaders.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"
#include "Shading.fh"
#include "Normals.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicRepeat, 7);

#if defined(PASS_POST_LIGHTING) || defined(PASS_SOLID_POST_LIGHTING)
	DefineTexture2D(VS, ExtinctionLUT_VS, regExtinctionLUT_VS, FLOAT3_FMT);
	DefineTexture3D(VS, ScatteringLUT_VS, regScatteringLUT_VS, FLOAT3_FMT);
#endif

DefineTexture2D(PS,  DepthMap, regDepthMap, FLOAT_FMT );
DefineTexture2D(PS,  GBuffer3, regGBuffer3, SRV_FMT(PROJ_GB3_RT_FMT) );

// ======== Interpolators ===========================================================

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float4, view);
	DECL_INTERP(float4, tr1);
	DECL_INTERP(float4, tr2);
	DECL_INTERP(float4, tr3);
ENDDEF_INTERPS

// ======== Vertex shader ===========================================================

BEGIN_VERT_SHADER
	PROCESS_VERTEX
	float4 wpos = Transform( IN.pos, ID_VS.World );
	VERT_POS = TRANSFORM( wpos, ViewProjection );

	float inv_scale = 1/length(MatrixCol(ID_VS.World, 0).xyz);

	INTERP(tr1).xyz = MatrixRow(ID_VS.World, 0) * inv_scale;
	INTERP(tr2).xyz = MatrixRow(ID_VS.World, 1) * inv_scale;
	INTERP(tr3).xyz = MatrixRow(ID_VS.World, 2) * inv_scale;

	INTERP(view).xyz = wpos.xyz - EyePosWorld;
	INTERP(view).w = dot(INTERP(view).xyz, EyeAt);

	float3 center = MatrixRow(ID_VS.World, 3);
	INTERP(tr1).w = center.x;
	INTERP(tr2).w = center.y;
	INTERP(tr3).w = center.z;

	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER


float4 CalcBaseColor(const InstanceDataStruct instanceData, uint texCoordIndices, const TTexCoordData texCoordData, RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) BaseColorMap, DECL_SAMPLER(SAMPLER, BaseColorSampler))
{
	float2 diff_tc = GetMaterialMapTCByIndex(texCoordData, texCoordIndices, mapBaseColor);
	float2 ddx_tc = ddx(diff_tc);
	float2 ddy_tc = ddy(diff_tc);
	ddx_tc = clamp(ddx_tc, -0.03, 0.03);
	ddy_tc = clamp(ddy_tc, -0.03, 0.03);
	float4 result = MeshDebugOverrideBaseColor(instanceData, texCoordIndices, texCoordData, tex2DGrad(BaseColorMap, diff_tc, ddx_tc, ddy_tc, BaseColorSampler));
	return result;
}

// ======== Pixel shader ===========================================================

DEFINE_FRAG_OUTP
#if defined(PASS_DEFER)
	DECL_FO_RT(PROJ_GB0_RT_FMT, gbuffer0, 0);
	DECL_FO_RT(PROJ_GB1_RT_FMT, gbuffer1, 1);
	DECL_FO_RT(PROJ_GB2_RT_FMT, gbuffer2, 2);
#else
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
#endif
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	float linear_depth = LinearizeDepth(depth);
	float3 wpos = linear_depth / INTERP(view).w * INTERP(view).xyz + EyePosWorld;

#if !defined(WRONG_DECAL_TC)
	float3 to_center = float3(INTERP(tr1).w, INTERP(tr2).w, INTERP(tr3).w) - wpos;
#else
	float3 to_center = wpos - float3(INTERP(tr1).w, INTERP(tr2).w, INTERP(tr3).w);
#endif

	float3 tc3;
	tc3.y = dot(to_center, INTERP(tr1).xyz);
	tc3.x = dot(to_center, INTERP(tr2).xyz);
	tc3.z = dot(to_center, INTERP(tr3).xyz);
	tc3 *= NonInstanceData._1_Over_Dimensions.xyz * ID_PS.DecalScaleInv;
	float3 clip_val = 0.25 - tc3*tc3;
	if (clip_val.x < 0 || clip_val.y < 0 || clip_val.z < 0) DISCARD;

	MaterialData fragment_material_data = DecodeGBuffers(
		broadcast4(0.0f),
		broadcast4(0.0f),
		broadcast4(0.0f),
		tex2DFetch(GBuffer3, int2(FRAG_POS))
	);

	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.normal = fragment_material_data.geometry_normal;
	material_data.blend_type = ID_PS.GetBlendType();

	float4 ColorModifier = UnpackColorModifier(ID_PS.ColorModifier);

	float alpha = 1.0f;
	TTexCoordData texCoordData = (TTexCoordData)0;
	if (!DYNAMIC_CONDITION(TRIPLANAR, ID_PS.Flags & dlm_Triplanar)) {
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
				material_data.base_color = CalcBaseColor(ID_PS, NonInstanceData.GetTexCoordIndices(), texCoordData, TEXTURE_ARG(GetBindlessTexture(NonInstanceData.MaterialTextures.BaseColorMap)), AnisotropicRepeatPS);
				#if defined(DUST)
					if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
						float4 dust_basecolor = tex2D(GetBindlessTexture(TerrainTypeInfo[uint(ID_PS.DustParams.x)].material_maps.BaseColorMap), texCoordData.TC1, AnisotropicRepeatPS);
						material_data.base_color.xyz = lerp(material_data.base_color.xyz, dust_basecolor.xyz, layer_blend);
					}
				#endif
			}
		#endif

		bool double_sided_decal_enabled = (ID_PS.Flags & dlm_DoubleSidedDecal) != 0;
		bool alpha_test_ref_from_colormod = (ID_PS.Flags & dlm_AlphaTestRefFromColorModifier) != 0;

		float min_angle = double_sided_decal_enabled ? -1.0f : 0.0f;
		float angle = dot(fragment_material_data.geometry_normal, INTERP(tr3).xyz);
		angle = abs(max(min_angle, angle));

		float decal_fade_threshold = 0.70f;
		float decal_slope_fade = pow(saturate(angle / decal_fade_threshold), 2.4f);
		material_data.base_color.w *= decal_slope_fade;

		float alpha_test_ref = 0.1f;
		#if defined(ALPHA_TEST)
			alpha_test_ref = NonInstanceData.AlphaTestValue;
		#endif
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
			if (DYNAMIC_IS_BLENDING(Normal, material_data.blend_type))
				alpha *= material_data.base_color.w;
		}
		#if defined(ALPHA_TEST)
			if (material_data.base_color.w < alpha_test_ref) DISCARD;
		#endif

		#if defined(NORMAL_MAP)
			if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.NormalMap))) {
				const float front_face_normals = sign(dot(INTERP(tr3).xyz, fragment_material_data.geometry_normal));

				float3 normal = SAMPLE_MTL_NORMALMAP(ID_PS, texCoordData, Normal, AnisotropicRepeatPS);
				normal = float3(normal.y, -normal.x, normal.z); // texture to local space(see editor gizmos with "Local CS" checked")
		
				float3x3 worldInverse = float3x3(INTERP(tr1).xyz, INTERP(tr2).xyz, INTERP(tr3).xyz * front_face_normals);
				float3 local_geometry_normal = TRANSFORM3(
						fragment_material_data.geometry_normal, 
						worldInverse);
		
				normal = CorrectNormalOnSurface(local_geometry_normal, normal);
				material_data.normal = TRANSFORM3(normal, Transpose(worldInverse));
			}
		#endif

	#if defined(RM_MAP)
		if (DYNAMIC_CONDITION(RM_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.RMMap))) {
			float2 rm = SAMPLE_MTL_MAP(ID_PS, texCoordData, RM, AnisotropicRepeatPS).xz;
			material_data.roughness = rm.x;
			SetMetallic(material_data, rm.y);
			#if defined(DUST)
				if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
					float2 dust_rm = tex2D(GetBindlessTexture(TerrainTypeInfo[uint(ID_PS.DustParams.x)].material_maps.RMMap), texCoordData.TC1, AnisotropicRepeatPS).xy;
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
				float emissive_modulation =  UnpackEmissiveModulation(ID_PS);
				if (emissive_modulation > 0 && material_data.emissive > 31.0f / 32.0f)
					material_data.emissive = 1.0f;
				else
					material_data.emissive = min(emissive*emissive_modulation, 254.0f / 255.0f);
			#endif

			#if defined(DUST)
				if (DYNAMIC_CONDITION(DUST, ID_PS.Flags & dlm_Dust)) {
					material_data.emissive = lerp(material_data.emissive, 0.0f, layer_blend);
				}
			#endif
		}
	#endif

	} else {
		// ------------ TRIPLANAR DECAL ------------
		float3 local_normal_dd;
		local_normal_dd.x = dot(fragment_material_data.geometry_normal, INTERP(tr1).xyz);
		local_normal_dd.y = dot(fragment_material_data.geometry_normal, INTERP(tr2).xyz);
		local_normal_dd.z = dot(fragment_material_data.geometry_normal, INTERP(tr3).xyz);

		TTexCoordData uv1 = (TTexCoordData)0, uv2 = (TTexCoordData)0, uv3 = (TTexCoordData)0;
		uv1.TC1 = 0.5f - tc3.xz * float2(1, -1);
		uv2.TC1 = 0.5f - tc3.yz * float2(1, -1);
		uv3.TC1 = 0.5f - tc3.xy * float2(1,  1);// up

		uv1.TC1 = RemapTexCoords(uv1.TC1, NonInstanceData.DecalScaleOffset);
		#ifdef UV_MODIFICATION 
			uv1.TC1 = GetModifiedTexCoord(uv1.TC1, ID_PS.UVModificationParams);
		#endif
		uv2.TC1 = RemapTexCoords(uv2.TC1, NonInstanceData.DecalScaleOffset);
		#ifdef UV_MODIFICATION
			uv2.TC1 = GetModifiedTexCoord(uv2.TC1, ID_PS.UVModificationParams);
		#endif
		uv3.TC1 = RemapTexCoords(uv3.TC1, NonInstanceData.DecalScaleOffset);
		#ifdef UV_MODIFICATION 
			uv3.TC1 = GetModifiedTexCoord(uv3.TC1, ID_PS.UVModificationParams);
		#endif

		texCoordData = uv3;

		float3 blend_normal = abs(local_normal_dd);
		blend_normal = pow(lerpstep(broadcast3(0.25f), broadcast3(1.0f), blend_normal), 2.0f);
		float3 blend_normal_rgb = blend_normal;

		if (DYNAMIC_CONDITION(BASECOLOR_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.BaseColorMap))) {
			const uint texCoordIndices = NonInstanceData.GetTexCoordIndices();
			RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) baseColorMap = GetBindlessUniformTexture(NonInstanceData.MaterialTextures.BaseColorMap);
			float4 tex_basecolor1 = CalcBaseColor(ID_PS, texCoordIndices, uv1, TEXTURE_ARG(baseColorMap), AnisotropicRepeatPS);
			float4 tex_basecolor2 = CalcBaseColor(ID_PS, texCoordIndices, uv2, TEXTURE_ARG(baseColorMap), AnisotropicRepeatPS);
			float4 tex_basecolor3 = CalcBaseColor(ID_PS, texCoordIndices, uv3, TEXTURE_ARG(baseColorMap), AnisotropicRepeatPS);

			blend_normal_rgb *= float3(tex_basecolor1.w, tex_basecolor2.w, tex_basecolor3.w);
			float sum = blend_normal_rgb.x + blend_normal_rgb.y + blend_normal_rgb.z;
			blend_normal_rgb = sum > 0.0001f ? blend_normal_rgb / sum : float3(0, 0, 1);

			material_data.base_color.x = saturate(dot(blend_normal_rgb, float3(tex_basecolor1.x, tex_basecolor2.x, tex_basecolor3.x)));
			material_data.base_color.y = saturate(dot(blend_normal_rgb, float3(tex_basecolor1.y, tex_basecolor2.y, tex_basecolor3.y)));
			material_data.base_color.z = saturate(dot(blend_normal_rgb, float3(tex_basecolor1.z, tex_basecolor2.z, tex_basecolor3.z)));
			material_data.base_color.w = saturate(dot(blend_normal, float3(tex_basecolor1.w, tex_basecolor2.w, tex_basecolor3.w)));
		}

		#ifdef ALPHA_TEST
			if (material_data.base_color.w < 0.1f && NonInstanceData.AlphaTestValue > 0) DISCARD;
		#endif
	
		material_data.base_color.xyz *= ColorModifier.xyz;

		#if defined(NORMAL_MAP)
			if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.NormalMap))) {
				float3 normal1 = SAMPLE_MTL_NORMALMAP(ID_PS, uv1, Normal, AnisotropicRepeatPS);
				float3 normal2 = SAMPLE_MTL_NORMALMAP(ID_PS, uv2, Normal, AnisotropicRepeatPS);
				float3 normal3 = SAMPLE_MTL_NORMALMAP(ID_PS, uv3, Normal, AnisotropicRepeatPS);
				normal1 = float3(normal1.y, -normal1.x, normal1.z); // texture to local space
				normal2 = float3(normal2.y, -normal2.x, normal2.z);
				normal3 = float3(normal3.y, -normal3.x, normal3.z);
		
				float3x3 worldInverse = float3x3(INTERP(tr1).xyz, INTERP(tr2).xyz, INTERP(tr3).xyz);
				float3 local_geometry_normal = TRANSFORM3(
						fragment_material_data.geometry_normal, 
						worldInverse);
		
				float s1 = sign(local_normal_dd[0]);
				float s2 = sign(local_normal_dd[1]);
				float s3 = sign(local_normal_dd[2]);

				// rotate geometry normals with the inverses of the latter decal rotations
				float3 geometry_normal1 = float3(
						-local_geometry_normal.z,
						local_geometry_normal.y,
						local_geometry_normal.x * s1);
				float3 geometry_normal2 = float3(
						-local_geometry_normal.z,
						-local_geometry_normal.x,
						local_geometry_normal.y * s2);
				float3 geometry_normal3 = float3(
						local_geometry_normal.x,
						local_geometry_normal.y,
						local_geometry_normal.z * s3);

				normal1 = CorrectNormalOnSurface(geometry_normal1, normal1);
				normal2 = CorrectNormalOnSurface(geometry_normal2, normal2);
				normal3 = CorrectNormalOnSurface(geometry_normal3, normal3);

				// thre three decal rotations
				normal1 = float3(
							normal1.z * s1,
							normal1.y, 
						-normal1.x);
				normal2 = float3(
						-normal2.y, 
							normal2.z * s2, 
						-normal2.x);
				normal3 = float3(
							normal3.x, 
							normal3.y,  
							normal3.z * s3);

				material_data.normal = normalize(
					abs(blend_normal_rgb[0]) * normal1 +
					abs(blend_normal_rgb[1]) * normal2 + 
					abs(blend_normal_rgb[2]) * normal3
				);
				material_data.normal = TRANSFORM3(material_data.normal, Transpose(worldInverse));
			}
		#endif

		alpha = ColorModifier.w;
		if (DYNAMIC_IS_BLENDING(Normal, material_data.blend_type))
			alpha *= material_data.base_color.w;
		
		#if defined(RM_MAP)
			if (DYNAMIC_CONDITION(RM_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.RMMap))) {
				float2 rm1 = SAMPLE_MTL_MAP(ID_PS, uv1, RM, AnisotropicRepeatPS).xz;
				float2 rm2 = SAMPLE_MTL_MAP(ID_PS, uv2, RM, AnisotropicRepeatPS).xz;
				float2 rm3 = SAMPLE_MTL_MAP(ID_PS, uv3, RM, AnisotropicRepeatPS).xz;

				material_data.roughness = dot(blend_normal_rgb, float3(rm1.x, rm2.x, rm3.x));
				SetMetallic(material_data, dot(blend_normal_rgb, float3(rm1.y, rm2.y, rm3.y)));
			}
		#endif

	#if defined(COLORIZATION_MAP) // Colorization at the end is OK as it is doing linear calcs.
		if (DYNAMIC_CONDITION(COLORIZATION_MAP, !IsEmptyBindlessHandle(NonInstanceData.MaterialTextures.ColorizationMap))) {
			float4 colorcoeffs1 = SAMPLE_MTL_COLORIZATION_MAP(ID_PS, uv1, Colorization, AnisotropicRepeatPS);
			float4 colorcoeffs2 = SAMPLE_MTL_COLORIZATION_MAP(ID_PS, uv2, Colorization, AnisotropicRepeatPS);
			float4 colorcoeffs3 = SAMPLE_MTL_COLORIZATION_MAP(ID_PS, uv3, Colorization, AnisotropicRepeatPS);
			float4 colorcoeffs = colorcoeffs1 * blend_normal_rgb.x + colorcoeffs2 * blend_normal_rgb.y + colorcoeffs3 * blend_normal_rgb.z;
			Colorize(material_data, colorcoeffs, ID_PS.ColorizationPalette, 0);
		}
	#endif
	} //  ------------  END OF TRIPLANAR DECAL ------------

	material_data.base_color.xyz *= ColorModifier.xyz;

	MeshDebugOverrideMaterialData(ID_PS, texCoordData, material_data);

#if defined(PASS_DEFER)
	material_data.base_color.w = alpha;
	material_data.normal_encode_base = fragment_material_data.normal_encode_base;

	EncodeGBuffersBlend(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2));
#else
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	float3 fragment = material_data.diffuse_color + material_data.base_color.xyz * broadcast3(material_data.emissive);

// 	INTERP(aerial_perspective) = GetAerialPerspective(
// 		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS,
// 		float4(v.vert_pos.xy, v.vert_pos.z, v.vert_pos.w), ws_view
// 	);

// #if !defined(BADD) && !defined(BADDLIGHT)
// 	fragment.xyz = FOG_APPLY(fragment.xyz, INTERP(fog));
// #else
// 	fragment.xyz *= opacity;
// 	fragment.xyz *= INTERP(fog);
// #endif

	FRAG_OUT(main) = float4(fragment, material_data.base_color.w);
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC_INV;
	WRITE_MASK = 7;
	FRONT_FACE = CW; // Can be overriden by rfMirrored from C!
	CULL = Front;
	STENCIL = True;
	STENCIL_READ_MASK = 0x0E;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = GreaterOrEqual;
	STENCIL_PASS = Keep;
	STENCIL_DFAIL = Keep;

#if defined(BLENDING)
	USE_BLEND_TYPE = -1;
#endif

	WIREFRAME_CLASS = Decal;
#if defined(PASS_DEFER)
	SLOTS_LAYOUT = DeferredObject;
#else
	SLOTS_LAYOUT = ForwardObject;
#endif
#endif
