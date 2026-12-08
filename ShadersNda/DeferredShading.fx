#define ENABLE_PCF_BIAS
#define ENABLE_NORMAL_BIAS 2.0f
#define ENABLE_PCSS

#include "Common.fh"
#include "Bindless.fh"
#include "Deferred.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "AtmosphereCommon.fh"
#include "VolumetricLightingCommon.fh"
#include "DeferredGameSpecific.fh"
#include "MeshDebugModes.h"
#include "DL_Mesh_Flags.h"

struct DeferredCB
{
	float2 RenderTargetParams;
	uint Flags;
};

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(DeferredCB, Deferred)
	DECL_UNIFORM(ParamsCB, Params)
END_CBUFFER

DefineTexture2D(PS,  DepthMap, regDepthMap, FLOAT_FMT);
DefineTexture2D(PS,  GBuffer0, regGBuffer0, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(PS,  GBuffer1, regGBuffer1, SRV_FMT(PROJ_GB1_RT_FMT));
DefineTexture2D(PS,  GBuffer2, regGBuffer2, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(PS,  GBuffer3, regGBuffer3, SRV_FMT(PROJ_GB3_RT_FMT));

DefineTexture2D(PS, OcclusionBuffer, regOcclusionBuffer, FLOAT_FMT);
DefineTexture2D(PS, ContactShadowMap, regContactShadow, UNORM_FMT);

// ----------------------------------------------------------------------------------------------------------------------------
//   Vertex shader
// ----------------------------------------------------------------------------------------------------------------------------

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID);
END_VERT_SHADER

// ----------------------------------------------------------------------------------------------------------------------------
//   Pixel shader
// ----------------------------------------------------------------------------------------------------------------------------
DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

float3 DoCrash()
{
	float3 res = float3(0, 0, 0);
	float2 coord = float2(1, 10);
	while (coord.y > 0) {
		res += tex2DFetch(DepthMap, coord).x;
		coord /= 1.01;
		coord += 1;
	}
	return res;
}

BEGIN_FRAG_SHADER
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, Deferred.RenderTargetParams);
	//screen.xy += DoCrash().xy;

	float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	
	float linear_depth = LinearizeDepth( depth );
	float3 nnV = INTERP(view)*linear_depth;  // not-normalized view

	FragmentData fragment_data;
	InitializeFragmentData(fragment_data);

	fragment_data.wpos = EyePosWorld + nnV;
	fragment_data.view = normalize(INTERP(view));
	fragment_data.depth = linear_depth;

	SDR_FMT(PROJ_GB0_RT_FMT) gb0 = tex2DFetch(GBuffer0, int2(FRAG_POS));
	SDR_FMT(PROJ_GB1_RT_FMT) gb1 = tex2DFetch(GBuffer1, int2(FRAG_POS));
	SDR_FMT(PROJ_GB2_RT_FMT) gb2 = tex2DFetch(GBuffer2, int2(FRAG_POS));
	SDR_FMT(PROJ_GB3_RT_FMT) gb3 = tex2DFetch(GBuffer3, int2(FRAG_POS));

	DEBUG(encoded_normal, float3(gb0.xyz));
	
	MaterialData material_data = DecodeGBuffers(
		gb0, gb1, gb2, gb3
	);

	float mixed_shadow = 1.0f;
#ifdef SHADOW
	float sun_shadow = GetShadow(fragment_data.wpos, linear_depth, material_data.depth_displacement
#if defined(ENABLE_PCF_BIAS) || defined(ENABLE_NORMAL_BIAS)
		, material_data.geometry_normal
#endif
	);
	sun_shadow = ApplyOpacityShadow(fragment_data.wpos, linear_depth, sun_shadow);
	float contact_shadow = 1.0f;
	if(Deferred.Flags & dsf_ContactShadows)
	{
		contact_shadow = tex2DFetch(ContactShadowMap, int2(FRAG_POS)).x;
		DEBUG(contact_shadow, contact_shadow);
		contact_shadow = lerp(1.0f, contact_shadow, ShadowStrength);
	}
	mixed_shadow = min(sun_shadow, contact_shadow);
	DEBUG(shadow_diff, float3(sun_shadow, contact_shadow, 0.0f));
#endif

	float translucent = GetTranslucency(material_data);
	if (material_data.is_translucent)
		DEBUG(translucency, translucent);
	PreShading(Params, material_data, fragment_data);

	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));

	const ShadingData shading = GetShadingData(fragment_data, material_data.normal);

#if 1
	int3 cluster = GetClusterPos(linear_depth, FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
	//material_data.is_exterior = ComputeIsExterior(fragment_data.wpos, cluster);
	//if (cluster.z < LCZ)
	{
#ifdef LIGHT_SHADOW
		bool has_light_shadow = true;
#else
		bool has_light_shadow = false;
#endif
		fragment_data.lights = ComputeLights(fragment_data.wpos, -fragment_data.view, shading.R, cluster, material_data, has_light_shadow);

		ApplyThreePointLighting(material_data, fragment_data);
		PostLights(Params, material_data, fragment_data);
		DEBUG(lights_cluster, fragment_data.lights + 0.5*ClusterPosDebug(cluster.z, screen, Deferred.RenderTargetParams.xy, ClusterSlices));
	}
#endif

	if ((EnabledFeatures & AMBIENT_OCCLUSION_ENABLED) != 0)
	{
		material_data.self_ao = min(tex2DFetch(OcclusionBuffer, int2(FRAG_POS)), material_data.self_ao);
	}
	material_data.self_ao = pow(max(material_data.self_ao, 1.0e-10), AmbientOcclusionIntensity);
	float sun_intensity_upper_bound = 300.0f * 0.01f;
	float sun_intensity_multiplier = min(1.0f, SceneLights[0].Intensity / sun_intensity_upper_bound);
	float ao_strength = saturate(min(mixed_shadow, dot(-SceneLights[0].DirWorld, material_data.normal)) * sun_intensity_multiplier);
	material_data.self_ao = lerp(material_data.self_ao, 1.0f, ao_strength);
	DEBUG(material_data, material_data);

	ComputeEnvLight(fragment_data.diffuse, fragment_data.specular, material_data, shading.NoV, shading.R, material_data.is_exterior);

	float3 translucentEmissive = float3(0, 0, 0);
	for (uint l = 0; l < NumSceneLights; ++l) {
		float3 lightLuminance = SceneLights[l].Intensity * UnpackBGRA(SceneLights[l].DiffuseColor).rgb;
		lightLuminance *= GetTransmittance(shading.planet_pos, -SceneLights[l].DirWorld);
		ComputeDiskLight(fragment_data.diffuse, fragment_data.specular, SceneLights[l], material_data, -fragment_data.view, shading.R, lightLuminance, l == 0 ? mixed_shadow : 1.0);

		if (material_data.is_translucent) {
			float3 vSun = SceneLights[l].DirWorld + material_data.normal * TranslucencySunDirDistort;
			float sunDot = pow(saturate(dot(fragment_data.view, -vSun)), TranslucencySunFalloff) * TranslucencySunScale;
			float intensity = (sunDot + TranslucencyAmbientScale) * TranslucencyScale * translucent * mixed_shadow;

			// figure out translucency color
			float3 transBaseColor = material_data.base_color.xyz;
			float3 clrTemp = max(0.001, KelvinToRGB(TranslucencyBaseK));
			float3 clrNoTemp = transBaseColor.xyz / clrTemp;
			float modifiedK = max(1000, TranslucencyBaseK - TranslucencyReduceK);
			float3 clrWarmTemp = KelvinToRGB(max(1000, modifiedK));
			float3 transColor = clrNoTemp * clrWarmTemp;
			transColor = transColor * TranslucencyBaseLuminance / max(0.0001, LumLinear(transColor));

			float3 translucentDiffuse = Desaturate(transColor, -TranslucencyDesaturate);
			translucentEmissive += translucentDiffuse * lightLuminance * intensity;
		}
	}
	
	fragment_data.diffuse *= material_data.self_ao;
	fragment_data.specular *= computeSpecOcclusion(shading.NoV, material_data.self_ao, material_data.roughness);

	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	float emissive = material_data.emissive * coeff;

	fragment_data.color = fragment_data.diffuse.xyz + fragment_data.specular + emissive * material_data.base_color.xyz + fragment_data.lights + translucentEmissive;
	
	PostShading(Params, material_data, fragment_data);

	#if defined(RENDER_IN_SSS)
		fragment_data.color = fragment_data.diffuse + fragment_data.lights;
	#else
		if (material_data.is_sss)
			fragment_data.color = float3(fragment_data.color - fragment_data.diffuse - fragment_data.lights);
	#endif

	DEBUG(fragment_data, fragment_data);
	FRAG_OUT(main) = gvec4(fragment_data.color);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));
END_FRAG_SHADER

#ifdef RENDER_STATE
#if !defined(DEBUG_ENABLED)
	DEPTH = TRUE;
	DEPTH_WRITE = FALSE;
	DEPTH_FUNC = D_FUNC_INV;
#else
	DEPTH = FALSE;
#endif

#ifdef RENDER_IN_SSS
	STENCIL = True;
	STENCIL_REF = 0x01;
	STENCIL_READ_MASK = 0x01;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;
#endif

	BLEND = False;
	WRITE_MASK = 7;
	CULL = None;
	SLOTS_LAYOUT = DeferredShading;
#endif
