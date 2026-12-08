#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicClamp, 6);
DefineSampler(PS, AnisotropicRepeat, 7);

#include "MeshCommon.fh"
#include "MeshFragmentOutputs.fh"

// -----------------------------------------------------------------------------
//                         Interpolators
// -----------------------------------------------------------------------------

DEFINE_INTERPS
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
	DECL_INTERP(float3, nnV);
	DECL_FLAT_INTERP(int, instanceId);
ENDDEF_INTERPS

float Hash(float t)
{
    return frac(sin(t * 123.456) * 43758.5453);
}

float GetLightning(
	float time, 
    float burstLength, // Controls the duration of a single event in seconds
    float stormDensity, // 0 to 1 (0.1 = rare strikes, 0.9 = constant storm)
    out int textureID) // Returns 0, 1, or 2 for texture selection
{
    float slot = floor(time / burstLength);
    float slotTime = frac(time / burstLength);
    
    textureID = (int)(Hash(slot + 0.12) * 100.0 + 0.5) % 3;

    float activity = Hash(slot);
    float burstMask = step(1.0 - stormDensity, activity);
    
    float pulseSpeed = 12.0 + (Hash(slot + 0.9) * 15.0);
    float reStrike = step(0.4, sin(time * pulseSpeed));
    float jitter = Hash(time * 60.0);
    
    float envelope = sin(slotTime * 3.14159);
    float intensity = burstMask * envelope * reStrike * jitter;

    return pow(saturate(intensity * 1.8), 2.5);
}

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
	id.frag_front_facing = FRAG_FRONT_FACING;
	#if defined(DEBUG_ENABLED) && defined(FRAG_PRIMITIVE_ID)
		id.frag_primitive_id = FRAG_PRIMITIVE_ID;
	#endif

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);

	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);

	fragmentData.depth = LinearizeDepth(VERT_POS.z);
	const float3 view = INTERP(nnV) / dot(INTERP(nnV), EyeAt);
	fragmentData.wpos = view * fragmentData.depth + EyePosWorld;
	fragmentData.view = normalize(INTERP(nnV));

	material_data.is_custom_specular = true;
	material_data.self_ao = 0.0f;

	#if defined(PASS_SOLID_FORWARD)
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));
	#elif defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
	#endif

	const float NoV = -dot(material_data.normal, fragmentData.view);
	const float3 RV = reflect(fragmentData.view, material_data.normal);

	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));
	DEBUG(material_data, material_data);

	float3 sunLuminance = SceneLights[0].Intensity * UnpackBGRA(SceneLights[0].DiffuseColor).rgb;
	sunLuminance *= GetTransmittance(
		EyePosPlanet + view * fragmentData.depth * PlanetScaleRcp
	);

	float2 lighting_tc = INTERP(mesh_interpolators).tex_coord_data.TC1;
	float3 lighting_bbf = SAMPLE_MTL_MAP(ID_PS, INTERP(mesh_interpolators).tex_coord_data, Normal, AnisotropicRepeatPS).xyz;
	float3 lighting_lrt = SAMPLE_MTL_MAP(ID_PS, INTERP(mesh_interpolators).tex_coord_data, Special, AnisotropicRepeatPS).xyz;
	
	float3 normal = INTERP(mesh_interpolators).normal_geometry_data.normal;
	float3 tangent = INTERP(mesh_interpolators).normal_geometry_data.tangent_sign.xyz;
	float3 bitangent = normalize(cross(normal, tangent)) * INTERP(mesh_interpolators).normal_geometry_data.tangent_sign.w;
	float3x3 worldToTangent = float3x3(normal, -tangent, -bitangent);

	float3 LD = -SceneLights[0].DirWorld;
	// LD.z = lerp(RemapValue(LD.z, 0.0f, 1.0f, -1.0f, 1.0f), RemapValue(LD.z, 0.0f, 1.0f, -2.0f, 2.0f), saturate(pow(dot(normal, SceneLights[0].DirWorld), 5.0f))); // remapping sun altitude so clouds are underlit when sun is at the horizon
	LD = normalize(TRANSFORM3(LD, worldToTangent));

	float xMap;
	if (id.frag_front_facing)
		xMap = (LD.x > 0.0f) ? (lighting_bbf.z) : (lighting_bbf.x); // Picks the correct Front/back Pseudo Map
	else
		xMap = (LD.x > 0.0f) ? (lighting_bbf.x) : (lighting_bbf.z); // Picks the correct Front/back Pseudo Map
	float yMap = (LD.y > 0.0f) ? (lighting_lrt.x) : (lighting_lrt.y); // Picks the correct Horizontal side.
	float zMap = (LD.z > 0.0f) ? (lighting_lrt.z) : (lighting_bbf.y); // Picks the correct Vertical side.
	float lightMap = xMap * LD.x * LD.x + yMap * LD.y * LD.y + zMap * LD.z * LD.z; // Pythagoras!

	material_data.self_ao = 1.0f;
	if (id.frag_front_facing)
		material_data.normal = SceneLights[0].DirWorld;
	else
		material_data.normal = -SceneLights[0].DirWorld;

	fragmentData.diffuse = material_data.base_color.xyz * CloudEnvColorization;
	fragmentData.diffuse *= CloudEnvIntensity;

	// #define LIGHTNING

	#if defined(LIGHTNING)

		float3 lightning_texture = float3(1, 1, 1);
		#if defined(COLORIZATION_MAP)
			lightning_texture = SAMPLE_MTL_MAP(ID_PS, INTERP(mesh_interpolators).tex_coord_data, Colorization, AnisotropicRepeatPS).xyz;
		#endif

		int tex_id;
		float lightning_intensity = GetLightning(AnimTime, 0.9, 0.6, tex_id);
		float lightning = 1;
		switch(tex_id)
	    {
	        case 0:
	            lightning = lightning_texture.x;
	            break;
	        case 1:
	            lightning = lightning_texture.y;
	            break;
	        case 2:
	            lightning = lightning_texture.z;
	            break;
	        default:
	            lightning = lightning_texture.x;
	            break;
	    }

		fragmentData.diffuse += lighting_lrt.z * 5 * lightning_intensity * lightning;
	#endif

	float CloudBrightness = lerp(0,1,CloudSunIntensity);
	float CloudContrast = RemapValue(CloudSunContrast, 0, 2, -1, 1);

	lightMap = max(((lightMap - 0.5) * pow((CloudContrast + 1.0), 2)) + 0.5, 0) * CloudBrightness;

	const float illuminance_diffuse = lightMap;
	float3 sun_diffuse = illuminance_diffuse * sunLuminance * Diffuse_BRDF(illuminance_diffuse * material_data.base_color.w); // base_color is toplight to simulate ambient light from the sky so sun lightmap is used instead
	fragmentData.diffuse += sun_diffuse * CloudSunColorization;

	const float3 skyColor = GetSkyView(
		TEXTURE_ARG(GetSkyViewLUT()), LinearClampPS, EyePosPlanet, fragmentData.view
	);

	fragmentData.diffuse *= INTERP(mesh_interpolators).aerial_perspective.Extinction;
	fragmentData.diffuse = lerp(skyColor, fragmentData.diffuse, CloudOpacity);
	fragmentData.specular = broadcast3(0.0f);

	fragmentData.diffuse *= material_data.self_ao;
	fragmentData.specular *= computeSpecOcclusion(NoV, 1, material_data.roughness);
	
	float opacity = __V2P_OPACITY;
	#if IS_BLENDING(Normal) || IS_BLENDING(Glass) || IS_BLENDING(Overlay)
		material_data.base_color.w *= opacity;
	#elif IS_BLENDING(Additive) || IS_BLENDING(AdditiveLight)
		// opacity is multiplied by fragment below
	#else
		material_data.base_color.w *= opacity;
	#endif

	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	material_data.emissive *= coeff;

	fragmentData.color = fragmentData.diffuse + fragmentData.specular + float3(material_data.emissive, material_data.emissive, material_data.emissive) * material_data.base_color.xyz + fragmentData.lights;

	const TVolumetricFog volumetric_fog = GetVolumetricFog(FRAG_POS, LinearizeDepth(VERT_POS.z));
	#if IS_BLENDING(Additive) || IS_BLENDING(AdditiveLight)
		fragmentData.color *= volumetric_fog.Transmittance;
	#else
		fragmentData.color = fragmentData.color * volumetric_fog.Transmittance + volumetric_fog.Scattering;
	#endif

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