#include "Common.fh"

#if defined(PASS_PACK_GBUFFERS)
#	include "GBufferUtils.fh"
#else
#	include "Bindless.fh"
#	include "Deferred.fh"
#	include "Shading.fh"
#	include "Lights.fh"
#	include "AtmosphereCommon.fh"
#	include "AtmosphereScatteringModel.fh"
#endif

#include "Normals.fh"

float4 EnvMapEncodeNormal(float3 n_world)
{
	return float4(float32x3_to_oct(n_world) * 0.5f + 0.5f, 0.0f, 1.0f);
}

float3 EnvMapDecodeNormal(float4 t1)
{
	return oct_to_float32x3(t1.rg * 2.0f - 1.0f);
}

float4 EnvMapEncodeBaseColor(float3 base_color)
{
	return float4(base_color, 1.0f);
}

float3 EnvMapDecodeBaseColor(float4 t2) 
{ 
	return t2.rgb; 
}

float4 EnvMapEncodeMaterial(float3 rough_metal_emissive)
{
	return float4(rough_metal_emissive, 0.0f);
}

float EnvMapDecodeRoughness(float4 t3) 
{ 
	return t3.r; 
}

float EnvMapDecodeMetallic(float4 t3)  
{ 
	return t3.g; 
}

#if defined(PASS_PACK_GBUFFERS)
	DefineTexture2D(CS, GBuffer0, 0, SRV_FMT(PROJ_GB0_RT_FMT));
	DefineTexture2D(CS, GBuffer1, 1, SRV_FMT(PROJ_GB1_RT_FMT));
	DefineTexture2D(CS, GBuffer2, 2, SRV_FMT(PROJ_GB2_RT_FMT));
	DefineTexture2D(CS, GBuffer3, 3, SRV_FMT(PROJ_GB3_RT_FMT));
	DefineTexture2D(CS, DepthMap, 4, FLOAT_FMT);

	DefineRWTexture2D(Texture1, 0, FLOAT4_FMT, NOT_USED, NON_COHERENT);
	DefineRWTexture2D(Texture2, 1, FLOAT4_FMT, NOT_USED, NON_COHERENT);
	DefineRWTexture2D(Texture3, 2, FLOAT4_FMT, NOT_USED, NON_COHERENT);
	DefineRWTexture2D(Texture4, 3, FLOAT_FMT, float32_c1, NON_COHERENT);
#elif defined(PASS_RELIGHT)
	DefineTextureArray(PS, Normal,     regGBuffer0, FLOAT4_FMT);
	DefineTextureArray(PS, BaseColor,  regGBuffer1, SRV_FMT(PROJ_GB1_RT_FMT));
	DefineTextureArray(PS, RoughMetal, regGBuffer2, SRV_FMT(PROJ_GB2_RT_FMT));
	DefineTextureArray(PS, Depth,      regGBuffer3, FLOAT_FMT);
#endif

#if !defined(PASS_PACK_GBUFFERS)
BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM_ARR(float4, FaceScreenToWorld, 4)
	DECL_UNIFORM(float, SkyDims)
	DECL_UNIFORM(float, EnvDims)
	DECL_UNIFORM(int, Face)
	DECL_UNIFORM(uint, SiteIndex)           // site index, 0 = exterior, 1 = interior
END_CBUFFER

float3 EnvMapFaceNormalToWorld(float3 n_view)
{
	const float3 v0 = FaceScreenToWorld[0].xyz; // (-1, -1)
	const float3 v1 = FaceScreenToWorld[1].xyz; // (-1, +1)
	const float3 v2 = FaceScreenToWorld[2].xyz; // (+1, -1)
	const float3 v3 = FaceScreenToWorld[3].xyz; // (+1, +1)

	const float3 right   = v2 + v3 - v0 - v1;
	const float3 up      = v1 + v3 - v0 - v2;
	const float3 forward = v0 + v1 + v2 + v3;

	return normalize(n_view.x * right + n_view.y * up + n_view.z * forward);
}
#endif

#if defined(PASS_PACK_GBUFFERS)

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 px   = int2(DISPATCH_THREAD_ID.xy);
	int2 edge = int2(tex2DSize(Texture1));
	if (px.x >= edge.x || px.y >= edge.y)
		COMPUTE_RETURN;

	SDR_FMT(PROJ_GB0_RT_FMT) gb0 = tex2DFetch(GBuffer0, px);
	SDR_FMT(PROJ_GB3_RT_FMT) gb3 = tex2DFetch(GBuffer3, px);
	float4 baseColor  = tex2DFetch(GBuffer1, px);
	float4 roughMetal = tex2DFetch(GBuffer2, px);
	float  depth      = tex2DFetch(DepthMap, px).x;

	uint   normalBase = uint(gb3.w * 255.0f) & 0x3u;
	float3 n_view  = DecodeGBufferNormal(gb0.xy, normalBase);

	RW_textureStore(Texture1, px, EnvMapEncodeNormal(n_view));
	RW_textureStore(Texture2, px, EnvMapEncodeBaseColor(baseColor.rgb));
	RW_textureStore(Texture3, px, EnvMapEncodeMaterial(roughMetal.rgb));
	RW_textureStore(Texture4, px, depth);
END_COMPUTE_SHADER

#else // graphics passes

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(view) = FaceScreenToWorld[VERTEX_ID].xyz;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#if defined(PASS_SKY)
	float2 uv  = FRAG_POS.xy * SkyDims;
	float3 dir = ComputeCubeTexelVector(uv, Face);
	float3 sky = GetSkyView(TEXTURE_ARG(GetSkyViewLUT()), LinearClampPS, EyePosPlanet, dir);
	FRAG_OUT(main) = gvec4(sky);
#else // PASS_RELIGHT
	float2 uv  = FRAG_POS.xy * EnvDims;
	float3 dir = ComputeCubeTexelVector(uv, Face);
	int3   px  = int3(int2(FRAG_POS.xy), 0);

	float stored = tex2DFetch(Depth, px).x;

	if (IsSkyDepth(stored))
	{
		float3 color = texCubeLod(EnvSpecular, dir, 0, PointClampPS).xyz;

		FRAG_OUT(main) = float4(color, 1);
		FRAG_RETURN;
	}

	float  linear_depth = LinearizeDepth(stored);
	float3 nnV          = INTERP(view) * linear_depth; // not-normalized view

	FragmentData fragment_data;
	InitializeFragmentData(fragment_data);
	fragment_data.wpos  = nnV; // face views are site-relative, so the eye sits at the origin
	fragment_data.view  = normalize(INTERP(view));
	fragment_data.depth = linear_depth;

	const float4 normalSample = tex2DFetch(Normal, px);
	const float4 baseColorSample = tex2DFetch(BaseColor, px);
	const float4 roughMetalSample = tex2DFetch(RoughMetal, px);

	MaterialData material_data;
	InitializeMaterialData(material_data);
	material_data.base_color      = float4(EnvMapDecodeBaseColor(baseColorSample), 1.0f);
	material_data.roughness       = EnvMapDecodeRoughness(roughMetalSample);
	SetMetallic(material_data, EnvMapDecodeMetallic(roughMetalSample));

	material_data.normal          = EnvMapFaceNormalToWorld(EnvMapDecodeNormal(normalSample));
	material_data.geometry_normal = material_data.normal;
	material_data.special         = 0.0f;

	material_data.base_color.xyz  = LightModelDesatBaseColor(material_data.base_color.xyz);
	material_data.diffuse_color   = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color  = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.is_exterior	  = !SiteIndex;

	const ShadingData shading = GetShadingData(fragment_data, material_data.normal);

	ComputeEnvLight(fragment_data.diffuse, fragment_data.specular, material_data, shading.NoV, shading.R, material_data.is_exterior);

	for (uint l = 0; l < NumSceneLights; ++l)
	{
		float3 lightLuminance = SceneLights[l].Intensity * UnpackBGRA(SceneLights[l].DiffuseColor).rgb;
		lightLuminance *= GetTransmittance(shading.planet_pos, -SceneLights[l].DirWorld);
		ComputeDiskLight(fragment_data.diffuse, fragment_data.specular, SceneLights[l], material_data, -fragment_data.view, shading.R, lightLuminance, 1.0f);
	}

	float3 color = fragment_data.diffuse.xyz + fragment_data.specular;

	FRAG_OUT(main) = float4(color, 1);
#endif
END_FRAG_SHADER

#endif // graphics passes

#ifdef RENDER_STATE
#	if defined(PASS_PACK_GBUFFERS)
		SLOTS_LAYOUT = MiscCompute;
#	else
		DEPTH = False;
		STENCIL = False;
		BLEND = False;
		CULL = None;
		WRITE_MASK = 7;
		SLOTS_LAYOUT = MiscGraphics;
#	endif
#endif
