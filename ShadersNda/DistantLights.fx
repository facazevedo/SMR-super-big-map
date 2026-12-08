#define RESOURCE_REGISTERS

#include "Common.fh"
#include "GBufferUtils.fh"
#include "Shading.fh"
#include "Lights.fh"

#if defined(PSSL) && defined(DEBUG_MODE)
#	pragma warning(disable : 6202)
#endif

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float3, CameraXAxis)
	DECL_UNIFORM(float3, CameraYAxis)
END_CBUFFER

DefineStructBuffer(VS, DistantLightsVS, 0, TLightParams);
DefineStructBuffer(PS, DistantLightsPS, 0, TLightParams);
DefineTexture2D(PS, GBuffer0, 1, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(PS, GBuffer1, 2, SRV_FMT(PROJ_GB1_RT_FMT));
DefineTexture2D(PS, GBuffer2, 3, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(PS, GBuffer3, 4, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(PS, DepthMap, 5, FLOAT_FMT);

// ----------------------------------------------------------------------------------------------------------------------------
//   Vertex shader
// ----------------------------------------------------------------------------------------------------------------------------
DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	uint   param_idx = INSTANCE_ID;
	INTERP(instanceId) = param_idx;

	// construct camera facing quad
	float3 light_pos = DistantLightsVS[param_idx].Position;
	float  light_r   = rcp(DistantLightsVS[param_idx].AttenuationRadiusInv);

	float3 L = light_pos - EyePosWorld;
	float  lenL = length(L);

	if (lenL < light_r * 1.01) {
		// camera is inside the light's sphere, the whole screen is affected
		VERT_POS = float4(VATTR(pos).xy, 1.0, 1.0); //  use (VATTR(pos).xy, 0.0, 1.0) for non-inverted depth
		INTERP(view) = TransformScreenToWorldView(VERTEX_ID);
		VERT_RETURN;
	}

	float sinA = light_r / lenL;

	float3 center = L * (1 - sinA);

	float LdotCamX = dot(CameraXAxis, L);
	float LdotCamY = dot(CameraYAxis, L);
	float3 axisX = abs(LdotCamX) < abs(LdotCamY)
		? normalize(CameraXAxis - LdotCamX / dot(L, L) * L)
		: normalize(CameraYAxis - LdotCamY / dot(L, L) * L);
	float3 axisY = cross(L / lenL, axisX);

	float cosA = sqrt(1 - sinA * sinA);
	float side = sinA / cosA * lenL * (1 - sinA);

	float3 nnV = center + axisX * side * VATTR(pos).x + axisY * side * VATTR(pos).y;

	VERT_POS = TRANSFORM(float4(nnV + EyePosWorld, 1), ViewProjection);
	INTERP(view) = nnV;
END_VERT_SHADER

// ----------------------------------------------------------------------------------------------------------------------------
//   Pixel shader
// ----------------------------------------------------------------------------------------------------------------------------
DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	float linear_depth = LinearizeDepth(depth);

	float3 V = -normalize(INTERP(view));
	float3 nnV = V / dot(V, EyeAt) * linear_depth;
	float3 wpos = EyePosWorld + nnV;

	uint light_index = INTERP(instanceId);
	float3 light_pos = DistantLightsPS[light_index].Position;
	float  light_r = rcp(DistantLightsPS[light_index].AttenuationRadiusInv);

	float3 fragment = float3(0.0, 0.0, 0.0);
	float3 nnL = light_pos - wpos;
	float  light_dist_sqr = dot(nnL, nnL);

#if defined(DEBUG_MODE) && defined(LIGHTS_ATTENUATION)
	FRAG_OUT(main) = float4(0.2, 0.0, 0.0, 0.0);
	if (light_dist_sqr < light_r * light_r)
		FRAG_OUT(main) = float4(0.0, 0.2, 0.0, 0.0); 
	FRAG_RETURN;
#endif

	BRANCH
	if (depth > 1 - 1e-5 || light_dist_sqr > light_r * light_r)
		DISCARD;

	float  light_clip_dist = DistantLightsPS[light_index].ClipDistance;
	float3 light_dir = DistantLightsPS[light_index].Direction;
	if(dot(nnL, light_dir) >= light_clip_dist)
	{
		DISCARD;
	}

	MaterialData material_data = DecodeGBuffers(
		tex2DFetch(GBuffer0, int2(FRAG_POS)),
		tex2DFetch(GBuffer1, int2(FRAG_POS)),
		tex2DFetch(GBuffer2, int2(FRAG_POS)),
		tex2DFetch(GBuffer3, int2(FRAG_POS))
	);

	bool is_interior = DistantLightsPS[light_index].GetStaticIsInterior();
	bool is_exterior = DistantLightsPS[light_index].GetStaticIsExterior();
	if ((material_data.is_exterior && !is_exterior) || (!material_data.is_exterior && !is_interior))
		DISCARD;

	material_data.diffuse_color = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
	material_data.specular_color = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));
	
	float  light_inv_attenuation_radius = DistantLightsPS[light_index].AttenuationRadiusInv;
	float3 light_color = DistantLightsPS[light_index].Color;
	float2 light_spot_attenuation = DistantLightsPS[light_index].SpotAttenuation;
	float light_attenuation_constant = DistantLightsPS[light_index].GetAttenuationConstant();
	float light_attenuation_square_shape = DistantLightsPS[light_index].GetAttenuationSquareShape();

	// Inverse square law, artificial fade out at attenuation radius distance and spot attenuation		
	float  light_inv_dist = rsqrt(light_dist_sqr + MIN_LIGHT_DISTANCE_SQUARED);
	float3 L = nnL * light_inv_dist;
	float  inv_sqr_law = rcp(light_dist_sqr + MIN_LIGHT_DISTANCE_SQUARED);
	
	#if defined(PROJ_QUADRANTIC_LIGHT_FORMULA)
		float  distance_attenuation = inv_sqr_law;
	#else
		float  distance_attenuation = light_attenuation_constant + 
			(1 - light_attenuation_square_shape) * light_inv_dist * INTENSITY_EQUIVALENCE_DISTANCE +
			(    light_attenuation_square_shape) * inv_sqr_law    * INTENSITY_EQUIVALENCE_DISTANCE * INTENSITY_EQUIVALENCE_DISTANCE;
	#endif

	float  fade_radius_mask = Square(saturate(1 - Square(light_dist_sqr * Square(light_inv_attenuation_radius))));
	float  spot_attenuation = SpotAttenuation(L, light_dir, light_spot_attenuation.x, light_spot_attenuation.y);
	float  attenuation = distance_attenuation * fade_radius_mask * spot_attenuation;
	
	#if !defined(PROJ_QUADRANTIC_LIGHT_FORMULA)
		attenuation *= INTENSITY_MULTIPLIER;
	#endif

	BRANCH
	if (attenuation > 0.0)
	{
		float3 R = broadcast3(0.0f);
		float3 N = AdjustNormalsToTranslucency(material_data, V, L, R);
		float  NoL = saturate(dot(N, L));

		float2 energy_factors = float2(1.0, 1.0);
	#if defined(DEBUG_MODE) && defined(LIGHTS_SPECULAR) 
		energy_factors.x = 0.0;
	#endif
	#if defined(DEBUG_MODE) && defined(LIGHTS_DIFFUSE)
		energy_factors.y = 0.0;
	#endif
		fragment = light_color * (NoL * attenuation) * StandardShading(N, V, L, material_data, energy_factors);
	}

	FRAG_OUT(main) = gvec4(fragment);
END_FRAG_SHADER

#ifdef RENDER_STATE	
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC;
	DEPTH_CLIP = False;
	BLEND = True;
	BLEND_SRC = One;
	BLEND_DST = One;
	BLEND_FUNC = Add;
	WRITE_MASK = 7;
	CULL = None;
	SLOTS_LAYOUT = MiscGraphics;
#endif

