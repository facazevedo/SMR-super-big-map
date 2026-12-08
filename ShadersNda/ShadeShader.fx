#define USE_DITHER
#define ENABLE_PCF_BIAS
#define ENABLE_NORMAL_BIAS 2.0f
#define SHADE_GRADIENT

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

#if IS_BLENDING(Overlay)
	DefineTexture2D(PS,  SceneCopyMap, regSceneCopyMap, FLOAT3_FMT);
#endif

#if defined(DEPTH_SOFTNESS)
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
	DECL_INTERP(float3, local_pos_scaled);
	DECL_FLAT_INTERP(int, instanceId);
ENDDEF_INTERPS

// -----------------------------------------------------------------------------
//                        Procedural flow noise
// -----------------------------------------------------------------------------
#define USE_FAST_NOISE

#include "Noise.fh"
#define ShadeGradientNoise(p) GradientNoise3(p)

#if defined(USE_FAST_NOISE)
	#define ShadeNoise(p) ShadeGradientNoise(p)
#else
	#define ShadeNoise(p) simplex_noise(p)
#endif

struct ShadeData
{
    float ShadeBBoxMinZ;
    float ShadeBBoxMaxZ;
    uint ShadeVariant;
};

ShadeData LoadShadeData(RAW_BUFFER DataBuffer, int shadeDataOffs)
{
    if (shadeDataOffs < 0 || bufferSize(DataBuffer) < shadeDataOffs + sizeof(ShadeData))
        return (ShadeData)0;
    return rawBufferLoad(DataBuffer, shadeDataOffs, ShadeData);
}

float3x3 rotation(float3 axis, float angle)
{
	float sin_theta, cos_theta;
	sincos(angle, sin_theta, cos_theta);
	float3 t = (1.0f - cos_theta) * axis;
	return float3x3(
		t.x * axis + float3( cos_theta         , -sin_theta * axis.z,  sin_theta * axis.y),
		t.y * axis + float3( sin_theta * axis.z,  cos_theta         , -sin_theta * axis.x),
		t.z * axis + float3(-sin_theta * axis.y,  sin_theta * axis.x,  cos_theta));
}

// Fractal noise (fBM): each octave is scaled up and rotated in 3D so all three
// axes decorrelate, hiding axis-aligned banding. Returns roughly [-1, 1].
float ShadeFBM(float3 p)
{
	// Off-axis rotation so no axis stays aligned across octaves. Shader compilers will most likely be able to optimize it away
	const float3x3 rot = rotation(normalize(float3(0.4f, 0.8f, 0.45f)), 2.4f);
	float sum = 0.0f, amplitude = 0.5f;
	for (int octave = 0; octave < 8; octave++)
	{
		sum += amplitude * ShadeNoise(p);
		p = TRANSFORM3(p, rot) * 2.02f;
		amplitude *= 0.5f;
	}
	return sum;
}

float ProceduralFlowMap(TShadeVariant sv, float3 wpos, float2 uv)
{
	// Slow bulk drift so the whole field flows; the domain warp below supplies the swirl.
	float3 drift = float3(0, 0, 1) * AnimTime * sv.NoiseSpeed;

	float3 p = wpos * sv.NoiseFrequency + drift;


	float3 warp1 = float3(
		ShadeFBM(p),
		ShadeFBM(p + float3(5.2f, 1.3f, 2.7f)),
		ShadeFBM(p + float3(1.7f, 9.2f, 4.4f)));

	float3 warp2 = float3(
		ShadeFBM(p + sv.NoiseDistance * warp1),
		ShadeFBM(p + sv.NoiseDistance * warp1 + float3(8.3f, 2.8f, 5.1f)),
		ShadeFBM(p + sv.NoiseDistance * warp1 + float3(2.1f, 6.3f, 1.9f)));

	float sn = ShadeFBM(p + warp2);

	return pow(saturate(sn), sv.NoiseStrength);
}

float4 UVFlowMap(float3 flowMap, float flowPhase, float flowScale, float2 tc)
{
	float phase0 = frac(flowPhase);
	float phase1 = frac(flowPhase + 0.5f);
	float2 flow = flowMap.xy;
	flow.x = RemapValue(flow.x, -1.0f, 1.0f, -0.50f, 0.50f);
	flow.y = RemapValue(flow.y, -1.0f, 1.0f, -0.50f, 0.50f);
	flow *= flowScale;
	float flowLerp = abs((0.5f - phase0) / 0.5f);
	float2 tc1 = tc + flow * phase0;
	float2 tc2 = tc + flow * phase1;
	float3 tex1 = tex2D(GetBindlessUniformTexture(NonInstanceData.MaterialTextures.SIMap), tc1, LinearClampPS).xyz;
	float3 tex2 = tex2D(GetBindlessUniformTexture(NonInstanceData.MaterialTextures.SIMap), tc2, LinearClampPS).xyz;
	float3 tex = lerp(tex1,tex2,flowLerp);
	return float4(tex,1);
}

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	// Scale the noise domain by the object's world scale so flow feature density
	// stays constant in world units regardless of how large the instance is.
	float3 world_scale = float3(
		length(MatrixRow(ID_VS.World, 0).xyz),
		length(MatrixRow(ID_VS.World, 1).xyz),
		length(MatrixRow(ID_VS.World, 2).xyz));
	INTERP(local_pos_scaled) = IN.unskinned_pos * world_scale;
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

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);
	material_data.depth_displacement = 0.0f;
	material_data.special = 1.0f;
	material_data.is_exterior = 0.0f;
	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);

	//Disable dithering for blend enabled modes
	//if (IsDithered(id.frag_pos, JitterOffset, __V2P_OPACITY))
	//	DISCARD;

	fragmentData.depth = LinearizeDepth(VERT_POS.z);
	fragmentData.wpos = id.wpos;
	fragmentData.view = normalize(INTERP(nnV));

	#if defined(TRANSPARENT_DECAL)
		ApplyTransparentDecals(ID_PS.TransparentDecalDataOffset, fragmentData.wpos, material_data, AnisotropicClampPS);
	#endif

	#if defined(PASS_SOLID_FORWARD)
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));
	#elif defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
	#endif

	const ShadingData shading = GetShadingData(fragmentData, material_data.normal);

	float4 ColorModifier = UnpackColorModifier(ID_PS.ColorModifier);
	float2 RmModifier = UnpackRoughnessMetallicModifier(ID_PS);

	float2 uv = float2(0, 0);
	#if defined(BASECOLOR_MAP)
		uv = INTERP(mesh_interpolators).tex_coord_data.tc.xy;
	#endif

	ShadeData shadeData = LoadShadeData(PerObjDataBuffer, ID_PS.ShadeDataOffset);

	TShadeVariant sv = ShadeVariants[min(shadeData.ShadeVariant, (uint)(SHADE_VARIANT_MAX - 1))];
	float flow = ProceduralFlowMap(sv, INTERP(local_pos_scaled), uv);
	float2 heightBounds = lerp(shadeData.ShadeBBoxMinZ,
		shadeData.ShadeBBoxMaxZ,
		float2(sv.GradientStartPercent, sv.GradientEndPercent));
	float gradient = saturate(RemapValue(id.wpos.z, heightBounds.x, heightBounds.y, 1.0f, 0.0f));
	material_data.base_color.xyz = lerp(material_data.base_color.xyz, sv.FillColor2.xyz, sv.FillColor2.w);

	float rimFalloff = pow(1 - dot(-fragmentData.view, material_data.normal), sv.RimStrength);

	float fillWeight = sv.FillColor1.w * pow(gradient, sv.RimStrength);

	material_data.base_color.xyz = lerp(material_data.base_color.xyz, sv.RimLight.xyz, sv.RimLight.w * rimFalloff * gradient);
	material_data.base_color.xyz = lerp(material_data.base_color.xyz, sv.FillColor1.xyz, fillWeight);

	float rimVisibility = saturate(rimFalloff) * (1 - fillWeight);

	material_data.base_color.xyz = lerp(material_data.base_color.xyz, sv.NoiseColor.xyz, sv.NoiseColor.w * flow);

	//material_data.base_color.xyz = material_data.normal.xyz;
	//material_data.base_color.w = 1.0f; 
	//material_data.roughness = 1.0f;



	material_data.base_color.xyz *= ColorModifier.xyz;
	#if defined(DISCARDABLE)
		material_data.base_color.xyz = lerp(material_data.base_color.xyz, sv.RimLight.xyz, material_data.dissolve_edge);
		material_data.emissive = max(material_data.emissive, DissolveParams.EdgeStrength * material_data.dissolve_edge);
	#endif
	material_data.roughness += RmModifier.x;
	float metallic = GetMetallic(material_data);
	metallic = saturate(metallic + RmModifier.y * 2);
	SetMetallic(material_data, metallic);

	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));

	const int3 cluster = GetClusterPos(fragmentData.depth, FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
	material_data.is_exterior = ComputeIsExterior(fragmentData.wpos, cluster);
	fragmentData.lights = ComputeLights(fragmentData.wpos, -fragmentData.view, shading.R, cluster, material_data, (EnabledFeatures & LIGHT_SHADOWS_ENABLED) != 0);
	ApplyThreePointLighting(material_data, fragmentData);
	DEBUG(material_data, material_data);

	float3 transmittance = UnpackBGRA(SceneLights[0].DiffuseColor).rgb * GetTransmittance(
		EyePosPlanet + INTERP(nnV) * PlanetScaleRcp
	);
	transmittance *= SceneLights[0].Intensity;

	fragmentData.diffuse = material_data.base_color.xyz * material_data.self_ao;
	fragmentData.specular *= computeSpecOcclusion(shading.NoV, 1, material_data.roughness);
	
	float opacity = __V2P_OPACITY * lerp(sv.FillOpacity, sv.RimOpacity, rimVisibility);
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

	DEBUG(fragment_data, fragmentData);
	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

	#if defined(MOTION_DATA)
		EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER


#if defined(RENDER_STATE)
	CULL = Back;

	//DEPTH = True;
	//DEPTH_WRITE = False;
	//DEPTH_FUNC = EQUAL;

	WIREFRAME_CLASS = Object;
#endif