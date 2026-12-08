#define regAtmosphereParams 3

#include "Common.fh"
#include "AtmosphereScatteringModel.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, StarsTemperatureMin)
	DECL_UNIFORM(float, StarsTemperatureRange)
	DECL_UNIFORM(float, StarsMagnitudeMin)
	DECL_UNIFORM(float, StarsMagnitudeRange)
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(float, StarsLumScale)
	DECL_UNIFORM(float, StarsGlareWidth)
	DECL_UNIFORM(matrix, ViewNoTransProjection)
	DECL_UNIFORM(matrix, WorldNoTrans)
END_CBUFFER

#ifdef CUSTOM_DEPTH
	DefineTextureArray(PS, EnvProbeDepthMap, 1, FLOAT_FMT);
#endif

// ----------------------------------------------------------------------------------------------------------------------------
//   Vertex shader
// ----------------------------------------------------------------------------------------------------------------------------
DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES // Quad
	DECL_VATTR_EXTRA(unorm16_c1, right_ascension, STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm16_c1, declination, STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm16_c1, temperature, STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm16_c1, magnitude, STREAM = 1; STEP_RATE = 1);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(float4, color);
	DECL_INTERP(float2, dist);
ENDDEF_INTERPS

// Courtesy of https://www.shadertoy.com/view/tlc3zM
float FastAiry(float r)
{
	const float one_over_r_cubed = 1.0f / pow(r, 3.0f);
	const float gauss_r_over_1_4 = exp(-0.5f * (0.71428571428f * r) * (0.71428571428f * r));
	return r < 1.88f ? gauss_r_over_1_4 : r > 6.0f ? 1.35f * one_over_r_cubed : (gauss_r_over_1_4 + 2.7f * one_over_r_cubed) * 0.5f;
}

GLOBAL_CONST float MagnitudeBrightnessRatio = 1.41f; // real world value is pow(100, rcp(5)) or 2.512
GLOBAL_CONST float MeanStellarMagnitude = 6.5f;
GLOBAL_CONST float AiryScale = 20.0f;

BEGIN_VERT_SHADER
	const float temperature = mad(VATTR(temperature), StarsTemperatureRange, StarsTemperatureMin);
	const float stellarMagnitude = mad(VATTR(magnitude), StarsMagnitudeRange, StarsMagnitudeMin);

	float sin_phi, cos_phi;
	sincos(VATTR(right_ascension) * 2.0f * PI, sin_phi, cos_phi);
	float sin_theta, cos_theta;
	sincos(VATTR(declination) * PI, sin_theta, cos_theta);
	
	const float3 dir = float3(
		sin_theta * cos_phi,
		cos_theta,
		sin_theta * sin_phi
	);
	
	float3 starColor = KelvinToRGB(temperature);
#ifdef BLINKING
	float t = frac(frac(LoopTime(AnimTime, LOOP_TIME_PERIOD_1) * 2.0f) + frac(INSTANCE_ID * (dir.x * dir.y + dir.z)));
	starColor = starColor * clamp(abs(t * 4 - 2), 0.0, 1.0);
#endif

	const float deltaStellarMagnitude = pow(MagnitudeBrightnessRatio, MeanStellarMagnitude - stellarMagnitude);
	starColor *= deltaStellarMagnitude * StarsLumScale;

	const float3 worldDir = normalize(TRANSFORM3(dir, MAT4TO3(WorldNoTrans)));
	starColor *= GetTransmittance(
		TEXTURE_ARG(GetTransmittanceLUT()), LinearClampVS, EyePosPlanet, worldDir, true
	);

	if (all(equal(starColor, broadcast3(0.0f))))
   	{ // Kill invisible stars.
		VERT_POS = broadcast4(NaN);
		VERT_RETURN;
	}

	VERT_POS = TRANSFORM(float4(dir, 0.0), ViewNoTransProjection);
	if (VERT_POS.w <= 0.0f)
   	{ // Kill stars behind projection near plane
		VERT_POS = broadcast4(NaN);
		VERT_RETURN;
	}

	VERT_POS.xy /= VERT_POS.w;
	VERT_POS.xy = ProjectionToTexCoords(VERT_POS.xy) / RenderTargetParams;

	const float luminace = LumLinear(starColor);
	INTERP(color).xyz = starColor;
	INTERP(color).w = max(ceil(StarsGlareWidth * max(sqrt(luminace), 1.0f)), 2.0f);

	// Snap to closest texel.
	const float2 centerTexel = round(VERT_POS.xy - 0.5f) + 0.5f;

	// Make sure interpolator results match star projection position.
	INTERP(dist).xy = VATTR(pos).xy - (VERT_POS.xy - centerTexel) / INTERP(color).w;

	VERT_POS.xy = centerTexel + VATTR(pos).xy * INTERP(color).w;

	// This is needed because of rasterization top-left rule.
	// The constant used for bias is the minimum harware texel difference.
	VERT_POS.xy += float2(VATTR(pos).xy > 0.0f) / 256.0;

	VERT_POS.xy = TexToProjectionCoords(VERT_POS.xy * RenderTargetParams);
	VERT_POS.zw = float2(0.0f, 1.0f);
END_VERT_SHADER

// ----------------------------------------------------------------------------------------------------------------------------
//   Pixel shader
// ----------------------------------------------------------------------------------------------------------------------------
DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, color, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#ifdef CUSTOM_DEPTH
	const float2 tc = float2(FRAG_POS.xy * RenderTargetParams);
	if (!IsSkyDepth(tex2DLod(EnvProbeDepthMap, float3(tc, 0), 0, PointClampPS).x))
		DISCARD;
#endif

	//relative aliasing error for gaussian = E = exp(-2 PI^2 stdDeviation^2/ stepSize ^2) -> ~1.44%
	const float airyPerTexel = AiryScale / StarsGlareWidth;
	const float texelDomain	 = 1.0f;
	// 1.4 is the base standard deviation of the unscaled FastAiry
	const float stdDeviation = (1.4f * StarsGlareWidth / AiryScale);
	const float stepSize	 = 2.0f * stdDeviation;
	const float taps		 = clamp(ceil(texelDomain / stepSize), 4, 24);
	const float inverseTaps	 = 1.0f / taps;

	const float2 distToCenter = INTERP(dist).xy * INTERP(color).w;
	float accumulator = 0.0f;
	for (float ix = 0.0f; ix < taps; ix += 1.0f)
	{
		for (float iy = 0.0f; iy < taps; iy += 1.0f)
		{
			const float2 relOffset = (float2(ix, iy) + 0.5f) * inverseTaps - 0.5f;
			accumulator += FastAiry(length(distToCenter + relOffset) * airyPerTexel);
		}
	}

	FRAG_OUT(color) = gvec4(INTERP(color) * (accumulator * inverseTaps * inverseTaps));
END_FRAG_SHADER

#ifdef RENDER_STATE
	#ifdef CUSTOM_DEPTH
		DEPTH = False;
	#else
		DEPTH = True;
		DEPTH_WRITE = False;
		DEPTH_FUNC = D_FUNC;
	#endif
	STENCIL = False;
	BLEND = True;
	BLEND_SRC = One; 
	BLEND_DST = One;
	BLEND_FUNC = Add;
	WRITE_MASK = 15;
	CULL = None;
	SLOTS_LAYOUT = MiscGraphics;
#endif