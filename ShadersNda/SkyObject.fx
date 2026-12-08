#define ENABLE_PCF_BIAS
#define ENABLE_NORMAL_BIAS 2.0f

#define MAX_TC 1
#define TANGENT_SPACE
#define NORMAL_MAP 1

#define CUSTOM_VERTEX_FORMAT

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "Terrain.fh"
#include "VolumetricLightingCommon.fh"

// -----------------------------------------------------------------------------
//                 Shader variables
// -----------------------------------------------------------------------------

#define CUSTOM_PARAMS \
	DECL_UNIFORM(float4, UnpackCoef) \
	DECL_UNIFORM(BindlessDescriptor, BaseColorMap) \
	DECL_UNIFORM(BindlessDescriptor, NormalMap) \
	DECL_UNIFORM(BindlessDescriptor, RMMap) \
	DECL_UNIFORM(BindlessDescriptor, SIMap)


DefineSampler(PS, AnisotropicClamp, 6);
DefineSampler(PS, AnisotropicRepeat, 7);

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

// -----------------------------------------------------------------------------
//                         Interpolators
// -----------------------------------------------------------------------------

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float2, tc1);
	DECL_INTERP(float3, nnV);
	DECL_INTERP(TTangentSpaceGeometryData, normal_geometry_data);
#if defined(MOTION_DATA)
	DECL_INTERP(float3, motion_data);
#endif
ENDDEF_INTERPS

// -----------------------------------------------------------------------------
//                        Vertex shader
// -----------------------------------------------------------------------------

BEGIN_VERT_SHADER
	StdVertex IN = UnpackStdVertex(VATTR_IN_VALUE(_in)); IN.pos.xyz = IN.pos.xyz * UnpackCoef.www + UnpackCoef.xyz; IN.prev_pos = IN.pos; SkinVertex(IN);

	VERT_POS = TRANSFORM(IN.pos, WorldViewProjection);

#if defined(MOTION_DATA)
	float4 motionWpos = TRANSFORM(IN.pos, WorldMotion);
	FillMotionData(motionWpos, INTERP(motion_data));
#endif

	float4 world[3];
	world[0] = float4(MAT_ROW3(World, 0), 0.0f);
	world[1] = float4(MAT_ROW3(World, 1), 0.0f);
	world[2] = float4(MAT_ROW3(World, 2), 0.0f);
	FillNormalGeometryData(IN.normal, IN.tangent.xyz, IN.tangent.w, world, INTERP(normal_geometry_data));

	INTERP(instanceId) = INSTANCE_ID;
	INTERP(tc1) = IN.tc1;
	INTERP(nnV) = TRANSFORM(IN.pos, World).xyz - EyePosWorld;
END_VERT_SHADER

// -----------------------------------------------------------------------------
//                         Pixel shader
// -----------------------------------------------------------------------------

BEGIN_FRAG_SHADER
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.base_color = tex2D(GetBindlessUniformTexture(BaseColorMap), INTERP(tc1), AnisotropicRepeatPS);
	float2 tex_rm = tex2D(GetBindlessUniformTexture(RMMap), INTERP(tc1), AnisotropicRepeatPS).xz;
	material_data.roughness = tex_rm.x;
	SetMetallic(material_data, tex_rm.y);
	float3 input_normal = FetchCompressedNormalmap(GetBindlessUniformTexture(NormalMap), INTERP(tc1), AnisotropicRepeatPS);
	if (!IsEmptyBindlessHandle(SIMap))
	{
		material_data.emissive = tex2D(GetBindlessUniformTexture(SIMap), INTERP(tc1), AnisotropicRepeatPS).x;
	}
	FillMaterialNormals(input_normal, INTERP(normal_geometry_data), material_data);

	material_data.base_color.xyz *= ColorModifier.xyz;

	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);

	fragmentData.depth = LinearizeDepth(VERT_POS.z);
	fragmentData.wpos = EyePosWorld + INTERP(nnV);
	fragmentData.view = normalize(INTERP(nnV));

	float self_ao = material_data.self_ao;

	// Turn off reflections being applied to these pixels
	material_data.is_custom_specular = true;
	material_data.self_ao = 0.0f;

	#if defined(PASS_SOLID_FORWARD)
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));
	#elif defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
	#endif

	material_data.self_ao = self_ao;

	const float NoV = -dot(material_data.normal, fragmentData.view);
	const float3 RV = reflect(fragmentData.view, material_data.normal);

	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));

	const int3 cluster = GetClusterPos(fragmentData.depth, FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
	material_data.is_exterior = ComputeIsExterior(fragmentData.wpos, cluster);
	DEBUG(material_data, material_data);

	const float sun_shadow = 1.0;

	ComputeEnvLight(fragmentData.diffuse, fragmentData.specular, material_data, NoV, RV);

	fragmentData.diffuse *= SkyObjectEnvIntensity;
	fragmentData.specular *= SkyObjectEnvIntensity;

	float3 transmittance = UnpackBGRA(SkyObjLight.DiffuseColor).rgb;
	transmittance *= SkyObjLight.Intensity;

	ComputeDiskLight(fragmentData.diffuse, fragmentData.specular, SkyObjLight, material_data, -fragmentData.view, RV, transmittance, sun_shadow);

	fragmentData.diffuse *= material_data.self_ao;

	fragmentData.specular *= computeSpecOcclusion(NoV, 1, material_data.roughness);

	float opacity = ColorModifier.w;

	// opacity is multiplied by fragment below

	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	material_data.emissive *= coeff;

	fragmentData.color = fragmentData.diffuse + fragmentData.specular + float3(material_data.emissive, material_data.emissive, material_data.emissive) * material_data.base_color.xyz;

	#if defined(PASS_POST_LIGHTING) || defined(PASS_SOLID_POST_LIGHTING)
		fragmentData.color = material_data.diffuse_color + material_data.base_color.xyz * broadcast3(material_data.emissive);
	#endif

	const float3 skyColor = GetSkyView(
		TEXTURE_ARG(GetSkyViewLUT()), LinearClampPS, EyePosPlanet, fragmentData.view
	);
	fragmentData.color = fragmentData.color * opacity * GetTransmittance(
		EyePosPlanet, fragmentData.view, true
	) + skyColor;

	const TVolumetricFog fog = GetVolumetricFog(FRAG_POS, fragmentData.depth);
	fragmentData.color = fragmentData.color * fog.Transmittance + fog.Scattering;

	DEBUG(fragment_data, fragmentData);
	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

	#if defined(MOTION_DATA)
		material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(motion_data));
		EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	WIREFRAME_CLASS = Object;
#endif
