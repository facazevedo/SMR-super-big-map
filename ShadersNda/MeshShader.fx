#define ENABLE_PCF_BIAS
#define ENABLE_NORMAL_BIAS 2.0f
#define ENABLE_PCSS

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "Terrain.fh"

// -----------------------------------------------------------------------------
//                 Shader variables
// -----------------------------------------------------------------------------

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicClamp, 6);
DefineSampler(PS, AnisotropicRepeat, 7);

#if IS_BLENDING(Overlay) || IS_BLENDING(Refraction)
	DefineTexture2D(PS,  SceneCopyMap, regSceneCopyMap, FLOAT3_FMT);
#endif

#if defined(DEPTH_SOFTNESS) || IS_BLENDING(Refraction)
	DefineTexture2D(PS, DepthMap, regDepthMap, FLOAT_FMT);
#endif

#if defined(DEPOSITION)
	#undef DEPOSITION
#endif

#define	USE_TERRAIN_NORMALS
#include "MeshCommon.fh"
#include "MeshFragmentOutputs.fh"
#include "TransparentDecal.fh"

// -----------------------------------------------------------------------------
//                         Interpolators
// -----------------------------------------------------------------------------

DEFINE_INTERPS
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
	DECL_INTERP(float3, nnV);
	DECL_FLAT_INTERP(int, instanceId);
ENDDEF_INTERPS

// -----------------------------------------------------------------------------
//                        Vertex shader
// -----------------------------------------------------------------------------

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	INTERP(nnV) = v.nnv;
	INTERP(instanceId) = INSTANCE_ID;
	VERT_POS = v.vert_pos;
END_VERT_SHADER

// -----------------------------------------------------------------------------
//                         Pixel shader
// -----------------------------------------------------------------------------

#define __V2P_OPACITY                 UnpackColorModifier(ID_PS.ColorModifier).w

BEGIN_FRAG_SHADER
	InterpData id = (InterpData)0;

	id.frag_pos = FRAG_POS;
	id.wpos = INTERP(nnV) + EyePosWorld;
	id.frag_front_facing = FRAG_FRONT_FACING;
	#if defined(DEBUG_ENABLED) && defined(FRAG_PRIMITIVE_ID)
		id.frag_primitive_id = FRAG_PRIMITIVE_ID;
	#endif

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);

	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);

	fragmentData.depth = LinearizeDepth(VERT_POS.z);
	fragmentData.wpos = id.wpos;
	fragmentData.view = normalize(INTERP(nnV));

	#if defined(TRANSPARENT_DECAL)
		ApplyTransparentDecals(ID_PS.TransparentDecalDataOffset, fragmentData.wpos, material_data, AnisotropicClampPS);
	#endif

	float self_ao = material_data.self_ao;

	#if defined(PASS_SOLID_FORWARD)
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));
	#elif defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
	#endif
	
	material_data.self_ao = self_ao;

	const ShadingData shading = GetShadingData(fragmentData, material_data.normal);

	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));

	const int3 cluster = GetClusterPos(fragmentData.depth, FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
	material_data.is_exterior = ComputeIsExterior(fragmentData.wpos, cluster);
	const bool light_shadows_enabled = DYNAMIC_CONDITION(LIGHT_SHADOW, ID_PS.Flags & dlm_ReceiveShadow) && (EnabledFeatures & LIGHT_SHADOWS_ENABLED) != 0;
	fragmentData.lights = ComputeLights(fragmentData.wpos, -fragmentData.view, shading.R, cluster, material_data, light_shadows_enabled);
	ApplyThreePointLighting(material_data, fragmentData);
	DEBUG(material_data, material_data);

	float sun_shadow = 1.0f;
	if (DYNAMIC_CONDITION(SHADOW, ID_PS.Flags & dlm_ReceiveShadow))
		sun_shadow = GetShadow(fragmentData.wpos, fragmentData.depth, material_data.depth_displacement, material_data.geometry_normal);

	ComputeEnvLight(fragmentData.diffuse, fragmentData.specular, material_data, shading.NoV, shading.R);
	ComputeDiskLights(fragmentData, material_data, shading, sun_shadow);

	fragmentData.diffuse *= material_data.self_ao;

	fragmentData.specular *= computeSpecOcclusion(shading.NoV, 1, material_data.roughness);
	
	float opacity = __V2P_OPACITY;
	#if defined(DEPTH_SOFTNESS)
		opacity *= DepthSoftness(FetchSceneLinearDepth(DepthMap, int2(FRAG_POS)), fragmentData.depth, NonInstanceData.DepthSoftness);
	#endif
	if (DYNAMIC_IS_BLENDING(Glass, material_data.blend_type))
		fragmentData.specular = fragmentData.specular / material_data.base_color.w;
	if (DYNAMIC_IS_BLENDING(Normal, material_data.blend_type) ||
		DYNAMIC_IS_BLENDING(Glass, material_data.blend_type) ||
		DYNAMIC_IS_BLENDING(Overlay, material_data.blend_type)) {
		material_data.base_color.w *= opacity;
	} else if (DYNAMIC_IS_BLENDING(Additive, material_data.blend_type) ||
			 DYNAMIC_IS_BLENDING(AdditiveLight, material_data.blend_type)) {
		// opacity is multiplied by fragment below
	} else {
		material_data.base_color.w *= opacity;
	}

	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	material_data.emissive *= coeff;

	fragmentData.color = fragmentData.diffuse + fragmentData.specular + float3(material_data.emissive, material_data.emissive, material_data.emissive) * material_data.base_color.xyz + fragmentData.lights;

	#if defined(PASS_POST_LIGHTING) || defined(PASS_SOLID_POST_LIGHTING)
		fragmentData.color = material_data.diffuse_color + material_data.base_color.xyz * broadcast3(material_data.emissive);
	#endif

	if (DYNAMIC_IS_BLENDING(Overlay, material_data.blend_type)) {
		#if IS_BLENDING(Overlay)
			float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
			fragmentData.color = Overlay(
				tex2D(SceneCopyMap, screen, PointClampPS),
				fragmentData.color
			);
		#endif
	}

	const TVolumetricFog volumetricFog = GetVolumetricFog(FRAG_POS, fragmentData.depth);
	if (DYNAMIC_IS_BLENDING(Additive, material_data.blend_type) ||
		DYNAMIC_IS_BLENDING(AdditiveLight, material_data.blend_type)) {
		fragmentData.color *= opacity;
		fragmentData.color *= volumetricFog.Transmittance;
	} else {
		TAerialPerspective aerialPerspective = INTERP(mesh_interpolators).aerial_perspective;
		fragmentData.color = ApplyFogAtmosphere(fragmentData.color, volumetricFog, aerialPerspective.Scattering, aerialPerspective.Extinction);
	}

	if (DYNAMIC_IS_BLENDING(Refraction, material_data.blend_type)) {
		#if IS_BLENDING(Refraction)
			const float2 background_tc = RefractedScreenTC(TEXTURE_ARG(DepthMap), CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy), fragmentData, material_data, NonInstanceData.IndexOfRefraction);
			const float3 background = tex2D(SceneCopyMap, background_tc, LinearClampPS).xyz;
			fragmentData.color = lerp(background, fragmentData.color, material_data.base_color.w);
		#endif
	}

	DEBUG(fragment_data, fragmentData);
	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

	#if defined(MOTION_DATA)
		EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	WIREFRAME_CLASS = Object;
#endif