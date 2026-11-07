// Super Big Map -- the overview's Mars globe. A copy of the game's PlanetObject.fx (Packs/Shaders.fpk)
// with its own sun: the globe is lit from SbmSun (xyz: the direction the light travels, w: intensity
// scale of the scene's key light) instead of the scene's light, so the map keeps the game's light
// while the globe shows the sun the mod places (Background: Rotating Mars / Static Mars). The
// atmosphere glow follows the globe's own centre and radius (SbmGlobe, metres) instead of the colony
// screen's fixed planet at (0, 0, 300); SbmLook.x scales that glow and SbmLook.y the scene's ambient
// light, SbmLook.z the output alpha (the cloud layer's opacity). The scene lightmodel's base-colour desaturation is not applied (the colony screen's lightmodel
// has none). Everything else, the terraforming inputs included, is the game's shader unchanged.
#define TANGENT_SPACE
#define VA_TC1

#define CUSTOM_VERTEX_FORMAT
#if defined(DEPOSITION)
#define regChunkInfo		4
#endif

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"
#include "Shading.fh"
#include "PlanetAtmosphere.fh"

float3 SbmComputePlanetV(float3 planet_pos, float planet_radius, float3 V)
{
	float3 planet_offset = EyePosWorld.xyz - planet_pos + V * dot(planet_pos - EyePosWorld.xyz, V);
	float3 Oz = normalize(EyePosWorld.xyz - planet_pos);
	float3 Oy = normalize(cross(Oz, float3(1.0f, 0.0f, 0.0f)));
	float3 Ox = cross(Oy, Oz);
	float2 phi = normalize(float2(dot(planet_offset, Ox), dot(planet_offset, Oy)));

	float theta = clamp((length(planet_offset) + planet_radius) / (2.0f * planet_radius) - 1.0f, -1.0f, 1.0f) * PI_2;
	return float3(
		cos(theta) * phi.x,
		cos(theta) * phi.y,
		sin(theta)
	);
}

float3 SbmPlanetSurfaceSunlight(float3 skyV, float3 normal, float3 light_dir)
{
	float bfactor = max(0, skyV.z + 0.5);
	float3 sky = sky_light(skyV, -light_dir);
	bfactor *= max(0, dot(normal, -light_dir));
	return sky * bfactor;
}

#define CUSTOM_PARAMS \
	DECL_UNIFORM(float4, UnpackCoef) \
	DECL_UNIFORM(float4, PlanetCoords0) \
	DECL_UNIFORM(float4, PlanetCoords1) \
	DECL_UNIFORM(float, PlanetWater) \
	DECL_UNIFORM(float, PlanetVegetation) \
	DECL_UNIFORM(float, PlanetTemperature) \
	DECL_UNIFORM(float, PlanetAtmosphere) \
	DECL_UNIFORM(float4, SbmSun) \
	DECL_UNIFORM(float4, SbmGlobe) \
	DECL_UNIFORM(float4, SbmLook) \
	DECL_UNIFORM(BindlessDescriptor, BaseColorMap) \
	DECL_UNIFORM(BindlessDescriptor, NormalMap) \
	DECL_UNIFORM(BindlessDescriptor, RMMap) \
	DECL_UNIFORM(BindlessDescriptor, SIMap) \
	DECL_UNIFORM(BindlessDescriptor, HeightMap)

DefineSampler(PS, AnisotropicClamp, 6);
DefineSampler(PS, AnisotropicRepeat, 7);

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float2, tc1);
	DECL_INTERP(float3, model_pos);
	DECL_INTERP(float3, nnV);
	DECL_INTERP(TTangentSpaceGeometryData, normal_geometry_data);
#if defined(MOTION_DATA)
	DECL_INTERP(float3, motion_data);
#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	StdVertex IN = UnpackStdVertex(VATTR_IN_VALUE(_in)); IN.pos.xyz = IN.pos.xyz * UnpackCoef.www + UnpackCoef.xyz; IN.prev_pos = IN.pos; StdVertex UNSKINNED_IN = IN; SkinVertex(IN);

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

	INTERP(model_pos) = IN.pos.xyz;
	INTERP(instanceId) = INSTANCE_ID;
	INTERP(tc1) = IN.tc1;
	INTERP(nnV) = TRANSFORM(IN.pos, World).xyz - EyePosWorld;
END_VERT_SHADER

BEGIN_FRAG_SHADER
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.base_color.xyzw = tex2D(GetBindlessUniformTexture(BaseColorMap), INTERP(tc1), AnisotropicRepeatPS);
	float2 tex_rm = tex2D(GetBindlessUniformTexture(RMMap), INTERP(tc1), AnisotropicRepeatPS).xz;
	material_data.roughness = tex_rm.x;
	material_data.metallic = tex_rm.y;
	material_data.normal = FetchCompressedNormalmap(GetBindlessUniformTexture(NormalMap), INTERP(tc1), AnisotropicRepeatPS);
	if (!IsEmptyBindlessHandle(SIMap))
	{
		material_data.emissive = tex2D(GetBindlessUniformTexture(SIMap), INTERP(tc1), AnisotropicRepeatPS).x;
	}
	FillMaterialNormals(material_data.normal, INTERP(normal_geometry_data), material_data);

#if defined(TERRAFORM)
	float height = tex2D(GetBindlessUniformTexture(HeightMap), INTERP(tc1), AnisotropicRepeatPS).x;

	float3 pixel_pos = INTERP(model_pos);
	float2 pixel_spherical_coords;
	pixel_spherical_coords.x = atan2(pixel_pos.y, pixel_pos.x);
	pixel_spherical_coords.y = atan2(sqrt(pixel_pos.x * pixel_pos.x + pixel_pos.y * pixel_pos.y), pixel_pos.z);

	float2 dparams[4];
	dparams[0] = PlanetCoords0.xy;
	dparams[1] = PlanetCoords0.zw;
	dparams[2] = PlanetCoords1.xy;
	dparams[3] = PlanetCoords1.zw;

	float distance = 10000.0f;
	UNROLL_LOOP
	for(int i = 0; i < 4; ++i)
	{  
		float2 colony_coord = dparams[i];
		colony_coord.x = -colony_coord.x;

		float2 diff = colony_coord - pixel_spherical_coords;
		if (abs(diff.x) >= PI)
		{
			diff.x = 2*PI - abs(diff.x);
		}

		float new_distance = diff.x * diff.x + diff.y * diff.y;
		distance = min(distance, new_distance);
	}
	float effective_height = height;
	
	// Define various consts & values
	float water_param = 1.0f - pow(1.0 - PlanetWater, 3);
	float water_height = lerp(0.0f, 0.50f, water_param);

	float water_transparency_range = 0.02f;
	float effective_height_for_water = max(height, lerp( water_height + water_transparency_range, height, clamp(distance * 16.0f - 0.15f, 0, 1)));

	float dist_from_polar_caps = 1.0f - abs(pixel_spherical_coords.y / PI - 0.5f) * 2; // from 0 to 1 to 0, top to center to bottom

	// WATER;
	float water_deepness = water_height - effective_height;
	float3 water_color = lerp(float3(0.1f, 0.1f, 0.5f), float3(0, 0, 0.4f), clamp(water_deepness * 10, 0, 1));
	float water_factor = 1.0 - REMAP_CLAMP(water_height, water_height + water_transparency_range, effective_height_for_water);
	float is_water = step(0, water_deepness);
	
	// VEGETATION
	float low = pow(PlanetVegetation, 1.0f);
	float high = pow(PlanetVegetation, 5.0f);
	float vegetation_param = lerp(low, high, PlanetVegetation);

	float vegetation_transparency_range = 0.08f;
	float vegetation_height = lerp(water_height - vegetation_transparency_range, 1.0f, vegetation_param);

	float vegetation = 1.0 - REMAP_CLAMP(vegetation_height, vegetation_height + vegetation_transparency_range, effective_height_for_water);
	vegetation = clamp(vegetation, 0, 1);
	float3 vegetation_color_on_top = float3(0.0f, 0.04f, 0.0f);
	float3 vegetation_color_on_bottom = float3(0.20f, 0.20f, 0.0f);

	// Apply vegetation before water.
	material_data.base_color.xyz = lerp(material_data.base_color.xyz, lerp(vegetation_color_on_bottom, vegetation_color_on_top, clamp(-water_deepness * 10.0f, 0, 1) ), vegetation);
	material_data.base_color.xyz = lerp(material_data.base_color.xyz, water_color, water_factor);
	material_data.normal = lerp(material_data.normal, material_data.geometry_normal, water_factor);

	// ---- ICE -----

	// freeze contants
	float temperature_rescaled = REMAP_CLAMP( 0, 0.25f, PlanetTemperature) * 0.50f;
	temperature_rescaled += REMAP_CLAMP(0.25f, 1.0f, PlanetTemperature) * 0.50f;

	float polar_cap_range = lerp(0.70f, 0.25f, temperature_rescaled);
	float polar_coldness_range = lerp(0.60f, 0.40f, temperature_rescaled);

	float coldness_freeze_threshold = 0.51f;
	float coldness_freeze_range = 0.50f;
	float coldness_freeze_high_bound = coldness_freeze_threshold + coldness_freeze_range;
	
	float coldness_to_water_deepness_ice_ratio = 0.083f;
	float coldness_to_water_inv_deepness_ice_ratio = 0.023f;

	float coldness = 1.0 - REMAP_CLAMP(polar_cap_range, polar_cap_range + polar_coldness_range, dist_from_polar_caps);
	coldness = smoothstep(0, 1, coldness);
	
	float ice_due_to_freeze_threshold = REMAP_CLAMP(coldness_freeze_threshold, coldness_freeze_high_bound, coldness);
	float ice_due_to_thin_water = clamp(coldness_to_water_deepness_ice_ratio * coldness / (abs(water_deepness)) + water_transparency_range, 0, 1);

	float ice = max(ice_due_to_freeze_threshold, ice_due_to_thin_water);
	ice *= max( water_factor * 0.75f, vegetation * 0.19f ); // Is there anything that can freeze?

	material_data.base_color.xyz = lerp(material_data.base_color.xyz, float3(0.83, 0.85, 0.93), ice);
	material_data.roughness = 1.0f;
	material_data.metallic = 0.0f;
#endif

#if defined(PRECISE_SELECTION)
	material_data.precise_selection_id = PreciseSelectionID;
#endif

#if defined(PASS_SOLID_FORWARD)
	EncodeGBuffers(
		material_data,
		FRAG_OUT(gbuffer0),
		FRAG_OUT(gbuffer1),
		FRAG_OUT(gbuffer2),
		FRAG_OUT(gbuffer3)
	);
#elif defined(PRECISE_SELECTION)
	EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
#endif

	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);

	fragmentData.depth = LinearizeDepth(VERT_POS.z);
	fragmentData.view = normalize(INTERP(nnV));
	fragmentData.wpos = EyePosWorld + INTERP(nnV);

	const ShadingData shading = GetShadingData(fragmentData, material_data.normal);

	// Super Big Map: no LightModelDesatBaseColor -- the globe keeps the colony screen's colours.
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, material_data.metallic);
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, material_data.metallic);

	DiskLightParams sbm_sun = SceneLights[0];
	sbm_sun.DirWorld.xyz = normalize(SbmSun.xyz);

	// The scene's ambient (environment) light, scaled by SbmLook.y, so the globe's night side is dark.
	float3 sbm_env_diffuse = 0, sbm_env_specular = 0;
	ComputeEnvLight(sbm_env_diffuse, sbm_env_specular, material_data, shading.NoV, shading.R);
	fragmentData.diffuse += sbm_env_diffuse * SbmLook.y;
	fragmentData.specular += sbm_env_specular * SbmLook.y;
	ComputeDiskLight(fragmentData.diffuse, fragmentData.specular, sbm_sun, material_data, -fragmentData.view, shading.R, broadcast3(SceneLights[0].Intensity * SbmSun.w), 1.0f);

	fragmentData.diffuse *= material_data.self_ao;
	fragmentData.specular *= computeSpecOcclusion(shading.NoV, 1, material_data.roughness);
	
	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	material_data.emissive *= coeff;

	fragmentData.color = fragmentData.diffuse + fragmentData.lights;
	
	float mp = 0.5f;
	float base = 1.0812f;
	float3 em_color = float3(0.456, 0.217, 0.036);
	if (material_data.emissive >= mp)
		material_data.emissive = mp + pow(base, (material_data.emissive - mp) * 255.0) / 255.0;

	float dotNL = max(0, pow(3, dot(material_data.normal, sbm_sun.DirWorld.xyz)) - 1);
	fragmentData.color += 2.0 * em_color * material_data.emissive * dotNL;

	const float3 skyV = SbmComputePlanetV(SbmGlobe.xyz, SbmGlobe.w, fragmentData.view);
	fragmentData.color += SbmPlanetSurfaceSunlight(skyV, material_data.normal, sbm_sun.DirWorld.xyz) * SbmSun.w * SbmLook.x;

	//fragmentData.color = fragmentData.view;

	DEBUG(fragment_data, fragmentData);
	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w * SbmLook.z);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

#if defined(MOTION_DATA)
	material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(motion_data));
	EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
#endif
END_FRAG_SHADER