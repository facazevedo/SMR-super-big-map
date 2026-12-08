#define regAtmosphereParams 3

#include "Common.fh"
#include "AtmosphereCommon.fh"

uint WangHash(uint seed)
{
	seed = (seed ^ 61u) ^ (seed >> 16u);
	seed *= 9u;
	seed ^= seed >> 4u;
	seed *= 0x27D4EB2Du;
	seed ^= seed >> 15u;
	return seed;
}

uint2 WangHash(uint2 seed)
{
	return uint2(WangHash(seed.x), WangHash(seed.y));
}

uint3 WangHash(uint3 seed)
{
	return uint3(WangHash(seed.x), WangHash(seed.y), WangHash(seed.z));
}

#define STRIDE                256u
#define SHUTTER_SPEED         rcp(60.0f)

// Keep values in sync with c++ rain file
#define DRAG_COEFFICIENT      0.450f
#define AIR_DENSITY           1.225f
#define WATER_DENSITY         998.0f
#define GRAVITY               9.807f

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(matrix, WorldToOcclusionMap)
	DECL_UNIFORM(float4, BaseColor)

	DECL_UNIFORM(float2, WindDirection)
	DECL_UNIFORM(float2, InvTargetSize)

	DECL_UNIFORM(float, Scale)
	DECL_UNIFORM(float, DeltaTime) // seconds
	DECL_UNIFORM(uint, UniqueDrops)
	DECL_UNIFORM(uint, Emanate)

	DECL_UNIFORM(float, DropRadiusMean)
	DECL_UNIFORM(float, DropRadiusDiv)

	DECL_UNIFORM(int, CameraViews)
	DECL_UNIFORM(int, OscillationTypes)

	DECL_UNIFORM(float, StreaksRatio00)
	DECL_UNIFORM(float, StreaksRatio20)
	DECL_UNIFORM(float, StreaksRatio40)
	DECL_UNIFORM(float, StreaksRatio60)
	DECL_UNIFORM(float, StreaksRatio80)

	DECL_UNIFORM(int, LoDStep)
	DECL_UNIFORM(int, VoLStep)

	DECL_UNIFORM(int, LoDSegments)
	DECL_UNIFORM(int, VoLSegments)
END_CBUFFER

float InverseCDF(float p)
{ // This is an aproximation with precision of 1.3e-4
	float root = 0.8426f;
	float a = 0.147f;
	float coef = 2.0f / (PI * a);

	float invert = sign(p - 0.5f);
	float x = (p - 0.5f) * 2.0f * root;
	float ln = log(1.0f - Square(x));

	float erfinv = invert * sqrt(sqrt(Square(coef + ln * 0.5f) - ln / a) - ln * 0.5f - coef);
	return DropRadiusMean + DropRadiusDiv * erfinv;
}

float3 ComputeRainDropVelocity(uint RainDropID) // Meters per second
{
	float2 randomVelocity = (WangHash(RainDropID * 4u + uint2(0u, 2u)) & 0xFFFFFu) / float(0xFFFFFu);
	randomVelocity = (randomVelocity * 2.0f - 1.0f);

	float randomRadius = InverseCDF(RainDropID / float(UniqueDrops)) * 0.001f * 0.001f;
	float terminalVelocity = -sqrt(randomRadius * ((8.0f * WATER_DENSITY * GRAVITY) / (3.0f * AIR_DENSITY * DRAG_COEFFICIENT)));

	float3 velocity = float3(0.0f, 0.0f, 0.0f);
	velocity.xy  += randomVelocity;
	velocity.xy  += WindDirection / 4.0f;
	velocity.z    = terminalVelocity;
	return velocity;
}

float3 GetRainDropDisplacement(in uint RainDropID, in float4 pos)
{
	return ComputeRainDropVelocity(RainDropID) * (pos.w * 4.0f + 1.0f) * DeltaTime / Scale;
}

#if !defined(UPDATE)

BEGIN_CBUFFER(StreaksScale, 5)
	DECL_UNIFORM_ARR(float4, RainStreaksScale, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineTexture2D(VS, RainPositions, 0, FLOAT4_FMT);

DefineSamplerCmp(VS, RainOcclusionSampler, 4);
DefineTexture2D(VS, RainOcclusionMap, 1, FLOAT_FMT);

DefineTexture2D(VS, ExtinctionLUT_VS, 2, FLOAT3_FMT);
DefineTexture3D(VS, ScatteringLUT_VS, 3, FLOAT3_FMT);

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT)

DefineTextureArray(PS, RainStreaks00, 1, FLOAT_FMT);

#if defined(ULTRA)
	DefineTextureArray(PS, RainStreaks20, 2, FLOAT_FMT);
	DefineTextureArray(PS, RainStreaks40, 3, FLOAT_FMT);
	DefineTextureArray(PS, RainStreaks60, 4, FLOAT_FMT);
	DefineTextureArray(PS, RainStreaks80, 5, FLOAT_FMT);
#endif


DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(float3, velocity);
	DECL_FLAT_INTERP(float3, view);
	DECL_FLAT_INTERP(int, type);
	DECL_INTERP(float2, tc);
	DECL_INTERP(TAerialPerspective, aerial_perspective);
	DECL_INTERP(float3, wpos);
ENDDEF_INTERPS

float3 RainDropOffset(float3 pos, uint RainDropID)
{
#if !defined(ULTRA)
	return pos + ((WangHash(RainDropID * 3u + uint3(0u, 1u, 2u)) & 0xFFFFFu) / float(0xFFFFFu) * 2.0f - 1.0f) * 10.0f;
#else
	return pos;
#endif
}

float GetStreaksRatio(int cv)
{
#if defined(ULTRA)
	switch (cv)
	{
		case 1: return StreaksRatio20;
		case 2: return StreaksRatio40;
		case 3: return StreaksRatio60;
		case 4: return StreaksRatio80;
		default: return StreaksRatio00;
	};
#endif
	return StreaksRatio00;
}

struct VertexData {
	float3 velocity;
	float3 view;
	int type;
	float2 tc;
	float3 wpos;
};

VertexData GetVertexData(uint instanceId, uint vertexId, bool motion)
{
	VertexData vd = (VertexData)0;

	float3 eyePosWorld = motion ? EyePosWorldMotion : EyePosWorld;
	float3 tile = floor(eyePosWorld.xyz / Scale + 0.5f);
	float3 end = frac(eyePosWorld.xyz / Scale + 0.5f);
	uint RainDropID = instanceId / Emanate;

	float4 rainDropData = tex2DFetch(RainPositions, int2(uint2(RainDropID % STRIDE, RainDropID / STRIDE)));
	if (motion)
		rainDropData.xyz -= GetRainDropDisplacement(RainDropID, rainDropData);

	vd.type = int((uint(rainDropData.w * 0xFFFF) & 0xFu + instanceId % Emanate) % uint(OscillationTypes));

	vd.wpos.xyz = rainDropData.xyz;
	vd.wpos.xyz += tile - float3(greaterThan(vd.wpos.xyz, end));

	vd.wpos.xyz = RainDropOffset(vd.wpos.xyz * Scale, instanceId);

	{
		float3 eyeVec = vd.wpos.xyz - eyePosWorld;
		vd.view = normalize(eyeVec);
		vd.velocity = ComputeRainDropVelocity(RainDropID);
		float streakLength = length(vd.velocity) * 0.5 * SHUTTER_SPEED;
		vd.velocity = normalize(vd.velocity);

#if defined(ULTRA)
		float3 Vp = normalize(vd.view - dot(vd.view, vd.velocity) * vd.velocity);
		float cv = acos(clamp(dot(Vp, vd.view), -1.0f, 1.0f)) * 180.0f / PI;
		cv = cv / 20.0f;

		int cvIndex1 = int(floor(cv));
		float streakRatio = GetStreaksRatio(cvIndex1);

		if (cvIndex1 < CameraViews)
		{
			float r = frac(cv);
			int cvIndex2 = cvIndex1 + 1;
			streakRatio = lerp(streakRatio, GetStreaksRatio(cvIndex2), r);
		}
#else
		float streakRatio = GetStreaksRatio(0);
#endif

		float height = streakLength;
		float width = streakLength * streakRatio;

		float3 eyeOnVelVecPlane = eyePosWorld - dot(eyeVec, vd.velocity) * vd.velocity;
		float3 projectedEyeVec = eyeOnVelVecPlane - vd.wpos.xyz;
		float3 sideVec = normalize(cross(projectedEyeVec, vd.velocity));

		if (vertexId < 2u)
		{
			vd.wpos.xyz += sideVec * width;
			vd.tc.x = 0.0f;
		}
		else
		{
			vd.wpos.xyz -= sideVec * width;
			vd.tc.x = 1.0f;
		}

		if (vertexId % 2u != 0u)
		{
			vd.wpos.xyz -= vd.velocity * height;
			vd.tc.y = 0.0f;
		}
		else
		{
			vd.wpos.xyz += vd.velocity * height;
			vd.tc.y = 1.0f;
		}
	}

	return vd;
}

BEGIN_VERT_SHADER
	VertexData vd = GetVertexData(INSTANCE_ID, VERTEX_ID, false);

	INTERP(velocity) = vd.velocity;
	INTERP(view) = vd.view;
	INTERP(type) = vd.type;
	INTERP(tc) = vd.tc;
	INTERP(wpos) = vd.wpos;

	VERT_POS.xyz = vd.wpos;
	VERT_POS.w = 1;

#if !defined(VERYLOW)
	float3 tc_shadow = TRANSFORM(VERT_POS, WorldToOcclusionMap).xyz;
	float occlusion = tex2DCmp(RainOcclusionMap, tc_shadow, RainOcclusionSamplerVS);
	if (occlusion != 1.0f) VERT_POS = broadcast4(NaN);
#endif

	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);	

	INTERP(aerial_perspective) = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS, VERT_POS, vd.view
	);
END_VERT_SHADER

int ConvertToTextureIdx(int LoD, int VoL, int type)
{
	return (LoD * (VoLSegments + 1) + VoL) * OscillationTypes + type;
}

float SampleStreaks(int cv, float3 tc)
{
#if defined(ULTRA)
	switch (cv)
	{
		case 1: return tex2D(RainStreaks20, tc, TrilinearClampPS).x;
		case 2: return tex2D(RainStreaks40, tc, TrilinearClampPS).x;
		case 3: return tex2D(RainStreaks60, tc, TrilinearClampPS).x;
		case 4: return tex2D(RainStreaks80, tc, TrilinearClampPS).x;
		default: return tex2D(RainStreaks00, tc, TrilinearClampPS).x;
	};
#endif
	return tex2D(RainStreaks00, tc, TrilinearClampPS).x;
}

float GetStreakScale(int cv, int tex_index)
{
	int index = cv * (VoLSegments + 1) * (LoDSegments + 1) * OscillationTypes + tex_index;
	return RainStreaksScale[index / 4u][index % 4u];
}

float rainResponse(float2 tc, int type, float3 L, float3 V, float3 D)
{
	float LoD = abs(acos(dot(L, D)) * 180.0f / PI - 90.0f);
	LoD = LoD / 30.0f;

	float3 Lp = normalize(L - dot(L, D) * D);
	float3 Vp = normalize(V - dot(V, D) * D);

	float VoL = acos(clamp(dot(Vp, Lp), -1.0f, 1.0f)) * 180.0f / PI;
	bool is_VpLp_angle_ccw = dot(D, cross(Vp, Lp)) > 0.0f;
	VoL = (VoL - 10.0f) / 20.0f;

	float cv = acos(clamp(dot(Vp, V), -1.0f, 1.0f)) * 180.0f / PI;
	cv = cv / 20.0f;

	int cvIndex1 = int(floor(cv));

	float t = frac(LoD);
	int LoDIndex1 = int(floor(LoD));
	int LoDIndex2 = min(LoDIndex1 + 1, LoDSegments);

	float s = frac(VoL);
	int VoLIndex1 = int(floor(VoL));
	int VoLIndex2 = VoLIndex1 + 1;
	if (VoLIndex1 < 0) VoLIndex1 = VoLIndex2 = 0;

	float tcVoL1x = tc.x;
	float tcVoL2x = tc.x;

	if (is_VpLp_angle_ccw)
	{
		if (VoLIndex2 > VoLSegments)
			tcVoL2x = 1.0 - tcVoL2x;
	}
	else
	{
		tcVoL1x = 1.0 - tcVoL1x;
		if (VoLIndex2 < VoLSegments)
			tcVoL2x = 1.0 - tcVoL2x;
	}
	if (VoLIndex2 > VoLSegments) VoLIndex2 = VoLSegments;

	float2 tex1 = float2(tcVoL1x, tc.y); int tex1_idx = ConvertToTextureIdx(LoDIndex1, VoLIndex1, type);
	float2 tex2 = float2(tcVoL2x, tc.y); int tex2_idx = ConvertToTextureIdx(LoDIndex1, VoLIndex2, type);
	float2 tex3 = float2(tcVoL1x, tc.y); int tex3_idx = ConvertToTextureIdx(LoDIndex2, VoLIndex1, type);		
	float2 tex4 = float2(tcVoL2x, tc.y); int tex4_idx = ConvertToTextureIdx(LoDIndex2, VoLIndex2, type);
	
	float cv1_LoD1_VoL1 = SampleStreaks(cvIndex1, float3(tex1, tex1_idx)) * GetStreakScale(cvIndex1, tex1_idx);
	float cv1_LoD1_VoL2 = SampleStreaks(cvIndex1, float3(tex2, tex2_idx)) * GetStreakScale(cvIndex1, tex2_idx);
	float cv1_LoD2_VoL1 = SampleStreaks(cvIndex1, float3(tex3, tex3_idx)) * GetStreakScale(cvIndex1, tex3_idx);
	float cv1_LoD2_VoL2 = SampleStreaks(cvIndex1, float3(tex4, tex4_idx)) * GetStreakScale(cvIndex1, tex4_idx);

	float LoD1_VoL1 = cv1_LoD1_VoL1;
	float LoD1_VoL2 = cv1_LoD1_VoL2;
	float LoD2_VoL1 = cv1_LoD2_VoL1;
	float LoD2_VoL2 = cv1_LoD2_VoL2;

#if defined(ULTRA)
	if (cvIndex1 < CameraViews)
	{
		float r = frac(cv);
		int cvIndex2 = cvIndex1 + 1;

		float cv2_LoD1_VoL1 = SampleStreaks(cvIndex2, float3(tex1, tex1_idx)) * GetStreakScale(cvIndex2, tex1_idx);
		float cv2_LoD1_VoL2 = SampleStreaks(cvIndex2, float3(tex2, tex2_idx)) * GetStreakScale(cvIndex2, tex2_idx);
		float cv2_LoD2_VoL1 = SampleStreaks(cvIndex2, float3(tex3, tex3_idx)) * GetStreakScale(cvIndex2, tex3_idx);
		float cv2_LoD2_VoL2 = SampleStreaks(cvIndex2, float3(tex4, tex4_idx)) * GetStreakScale(cvIndex2, tex4_idx);

		LoD1_VoL1 = lerp(LoD1_VoL1, cv2_LoD1_VoL1, r);
		LoD1_VoL2 = lerp(LoD1_VoL2, cv2_LoD1_VoL2, r);
		LoD2_VoL1 = lerp(LoD2_VoL1, cv2_LoD2_VoL1, r);
		LoD2_VoL2 = lerp(LoD2_VoL2, cv2_LoD2_VoL2, r);
	}
#endif

	float LoD1 = lerp(LoD1_VoL1, LoD1_VoL2, s);
	float LoD2 = lerp(LoD2_VoL1, LoD2_VoL2, s);
	float opacity = lerp(LoD1, LoD2, t);
	return pow(opacity, 0.7f); // inverse gamma correction (expand dynamic range)
}

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float sceneDepth = tex2D(DepthMap, FRAG_POS * InvTargetSize, PointClampPS);
	if (VERT_POS.z <= sceneDepth)
		DISCARD;

	FRAG_OUT(main).xyz = float3(
		(INTERP(type) & 1) != 0 ? 1.0f : 0.0f,
		(INTERP(type) & 2) != 0 ? 1.0f : 0.0f,
		(INTERP(type) & 4) != 0 ? 1.0f : 0.0f
	);

	float rain_opacity = rainResponse(INTERP(tc), INTERP(type), AtmosphereLightDirWorld, INTERP(view), INTERP(velocity));
	float rain_opacity_modifier = abs(1 - RainLightingContrast) * 0.25f;
	rain_opacity = RemapValue(rain_opacity, 0.0f, 1.0f, rain_opacity_modifier, 1.0f);

	FRAG_OUT(main).w = BaseColor.w * rain_opacity;
	FRAG_OUT(main).w *= pow(saturate(distance(EyePosWorld.xyz, INTERP(wpos)) / 3.0f), 4.0f);
	FRAG_OUT(main).w = pow(FRAG_OUT(main).w, 0.85);
	FRAG_OUT(main).xyz = BaseColor.xyz * UnpackBGRA(SceneLights[0].DiffuseColor).rgb * max(SceneLights[0].Intensity, 1.0f);
	FRAG_OUT(main).xyz = FRAG_OUT(main).xyz * INTERP(aerial_perspective).Extinction + FRAG_OUT(main).w * INTERP(aerial_perspective).Scattering;
	FRAG_OUT(main).xyz = LinearTosRGB(FRAG_OUT(main).xyz);
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = False;
	DEPTH = False;
	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;
	WRITE_MASK = 7;

	CULL = None;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#else

float4 UpdateRain(in uint RainDropID, in float4 pos)
{
	pos.xyz += GetRainDropDisplacement(RainDropID, pos);
	return frac(pos);
}

#if !defined(GL41)

DefineRWTexture2D(RainPositions, 0, UNORM4_FMT, unorm16_c4, NON_COHERENT);

BEGIN_COMPUTE_SHADER(STRIDE, 1, 1)
	uint RainDropID = DISPATCH_THREAD_ID.x;
	if (RainDropID >= UniqueDrops) return;
	int2 dropPos = int2(uint2(RainDropID % STRIDE, RainDropID / STRIDE));
	RW_textureStore(RainPositions, dropPos, UpdateRain(RainDropID, RW_textureLoad(RainPositions, dropPos)));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#else

DefineTexture2D(PS, RainPositions, 0, FLOAT4_FMT);

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm16_c4, pos, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	uint RainDropID = uint(FRAG_POS.y) * STRIDE + uint(FRAG_POS.x);
	if (RainDropID >= UniqueDrops) DISCARD;
	FRAG_OUT(pos) = UpdateRain(RainDropID, tex2DFetch(RainPositions, int2(FRAG_POS.xy)));
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = False;
	DEPTH = False;
	DEPTH_WRITE = False;
	BLEND = False;
	WRITE_MASK = 15;
	CULL = None;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif

#endif
