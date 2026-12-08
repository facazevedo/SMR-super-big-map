#include "Common.fh"
#include "VolumetricLightingDefinitions.h"
#include "VolumetricLightingCommon.fh"

#if defined(OPACITY_SHADOW_INJECT)

DefineStructBuffer(VS, VolumetricParticles, 0, TVolumetricParticleData);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, lateral);
	DECL_INTERP(float, amplitude);
	DECL_INTERP(float2, window);
	DECL_RT_SLICE(slice_id);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	const uint perParticle = uint(MAX_CASCADES) + 1u;
	const TVolumetricParticleData particle = VolumetricParticles[INSTANCE_ID / perParticle];
	const uint frameIdx = INSTANCE_ID % perParticle;
	const uint frame = frameIdx < uint(MAX_CASCADES) ? frameIdx : uint(OPACITY_SHADOW_FRAME_NEAR1);

	const float3 texPos = TRANSFORM(float4(particle.Position, 1.0f), OpacityShadowWorldToFrame[frame]).xyz;
	const float invLen = OpacityShadowWindowInvLenAt(frame);
	const float valid = (frame < uint(MAX_CASCADES) ? frame < OpacityShadowNumCascades : invLen > 0.0f) ? 1.0f : 0.0f;
	INTERP(slice_id) = frame;

	const float3 axis = frame == uint(OPACITY_SHADOW_FRAME_NEAR1) ? OpacityShadowLightAxis1 : OpacityShadowLightAxis;
	const float dc = (dot(particle.Position, axis) - OpacityShadowWindowStartAt(frame)) * invLen;
	const float dr = particle.Radius * invLen;
	INTERP(window) = float2(dc - dr, dc + dr);

	const float texelHalf = 0.5f * OpacityShadowFrameSizeAt(frame) / OPACITY_SHADOW_RES;
	const float radiusW = sqrt(particle.Radius * particle.Radius + texelHalf * texelHalf);
	INTERP(amplitude) = UnpackHalf2(particle.ScatteringExtinction.y).y * ((16.0f / 15.0f) * particle.Radius);
	const float radiusTC = radiusW / OpacityShadowFrameSizeAt(frame);

	float2 corner;
	corner.x = (VERTEX_ID == 1 || VERTEX_ID == 3 || VERTEX_ID == 4) ? 1.0f : -1.0f;
	corner.y = (VERTEX_ID == 2 || VERTEX_ID == 4 || VERTEX_ID == 5) ? 1.0f : -1.0f;
	INTERP(lateral) = corner;

	const float2 clipCenter = float2(texPos.x * 2.0f - 1.0f, 1.0f - texPos.y * 2.0f);
	VERT_POS = float4(clipCenter + corner * (radiusTC * 2.0f * valid), 0.5f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float16_c4, q0, 0);
	DECL_FO_RT(float16_c4, q1, 1);
	DECL_FO_RT(float16_c4, q2, 2);
	DECL_FO_RT(float16_c4, q3, 3);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const float a2 = saturate(1.0f - dot(INTERP(lateral), INTERP(lateral)));
	const float tau = INTERP(amplitude) * (a2 * a2 * sqrt(a2));
	float4 q[OPACITY_SHADOW_FOM_QUADS];
	FomSegment(INTERP(window).x, INTERP(window).y, tau, q);
	FRAG_OUT(q0) = q[0];
	FRAG_OUT(q1) = q[1];
	FRAG_OUT(q2) = q[2];
	FRAG_OUT(q3) = q[3];
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	CULL = None;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = One;

	WRITE_MASK = 15;

	STENCIL = False;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(OPACITY_SHADOW_VOLUMES)

DefineStructBuffer(VS, OpacityShadowVolumeBounds, 0, float4);
DefineTexture3D(PS, VolumetricNoise, 2, FLOAT4_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, volume_id);
	DECL_FLAT_INTERP(int, cascade_id);
	DECL_RT_SLICE(slice_id);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	const uint volume = INSTANCE_ID / uint(OPACITY_SHADOW_FRAMES);
	const uint frame = INSTANCE_ID % uint(OPACITY_SHADOW_FRAMES);
	const float4 bounds = OpacityShadowVolumeBounds[volume];

	const float3 texPos = TRANSFORM(float4(bounds.xyz, 1.0f), OpacityShadowWorldToFrame[frame]).xyz;
	const float valid = (frame != uint(OPACITY_SHADOW_FRAME_CLOUD) && (frame < uint(MAX_CASCADES) ? frame < OpacityShadowNumCascades : OpacityShadowWindowInvLenAt(frame) > 0.0f)) ? 1.0f : 0.0f;
	INTERP(slice_id) = frame;
	INTERP(volume_id) = int(volume);
	INTERP(cascade_id) = int(frame);

	const float invDiv = 1.0f / float(OpacityShadowFrameDiv(int(frame)));
	const float radiusTC = bounds.w / OpacityShadowFrameSizeAt(frame) * invDiv;

	float2 corner;
	corner.x = (VERTEX_ID == 1 || VERTEX_ID == 3 || VERTEX_ID == 4) ? 1.0f : -1.0f;
	corner.y = (VERTEX_ID == 2 || VERTEX_ID == 4 || VERTEX_ID == 5) ? 1.0f : -1.0f;

	const float2 uvCenter = texPos.xy * invDiv;
	const float2 clipCenter = float2(uvCenter.x * 2.0f - 1.0f, 1.0f - uvCenter.y * 2.0f);
	VERT_POS = float4(clipCenter + corner * (radiusTC * 2.0f * valid), 0.5f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float16_c4, q0, 0);
	DECL_FO_RT(float16_c4, q1, 1);
	DECL_FO_RT(float16_c4, q2, 2);
	DECL_FO_RT(float16_c4, q3, 3);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const int frame = INTERP(cascade_id);
	const TVolumeData volume = Volumes[INTERP(volume_id)];

	const float2 uv = FRAG_POS.xy / OpacityShadowFrameRes(frame);
	const float3 columnPos = TRANSFORM(float4(uv, 0.0f, 1.0f), OpacityShadowFrameToWorld[frame]).xyz;
	const float3 axis = (frame == OPACITY_SHADOW_FRAME_FAR1 || frame == OPACITY_SHADOW_FRAME_NEAR1) ? OpacityShadowLightAxis1 : OpacityShadowLightAxis;
	const float windowLen = 1.0f / OpacityShadowWindowInvLenAt(frame);
	const float3 rayStart = columnPos - axis * (dot(columnPos, axis) - OpacityShadowWindowStartAt(frame) + windowLen);
	const float3 rayDir = axis * (2.0f * windowLen);

	const float3 localOrigin = TRANSFORM(float4(rayStart, 1.0f), volume.WorldInverse).xyz;
	const float3 localDir = TRANSFORM(float4(rayDir, 0.0f), volume.WorldInverse).xyz;
	float tmin, tmax;
	if (!IntersectRayAABB(localOrigin, localDir, broadcast3(-0.5f), broadcast3(0.5f), tmin, tmax))
		discard;
	tmax = min(tmax, 1.0f);
	if (tmax <= tmin)
		discard;

	const float chordMeters = (tmax - tmin) * 2.0f * windowLen;

	float4 acc[OPACITY_SHADOW_FOM_QUADS];
	UNROLL_LOOP
	for (int i = 0; i < OPACITY_SHADOW_FOM_QUADS; ++i)
		acc[i] = broadcast4(0.0f);
	const int SUB_SEGMENTS = 4;
	UNROLL_LOOP
	for (int s = 0; s < SUB_SEGMENTS; ++s)
	{
		const float t0 = lerp(tmin, tmax, s / float(SUB_SEGMENTS));
		const float t1 = lerp(tmin, tmax, (s + 1) / float(SUB_SEGMENTS));
		const float3 samplePos = rayStart + rayDir * ((t0 + t1) * 0.5f);
		const float tau = VolumePointExtinction(volume, samplePos, chordMeters / float(SUB_SEGMENTS), TEXTURE_ARG(VolumetricNoise)) * (chordMeters / SUB_SEGMENTS);
		if (tau <= 0.0f)
			continue;
		float4 q[OPACITY_SHADOW_FOM_QUADS];
		FomSegment(t0 * 2.0f - 1.0f, t1 * 2.0f - 1.0f, tau, q);
		UNROLL_LOOP
		for (int i = 0; i < OPACITY_SHADOW_FOM_QUADS; ++i)
			acc[i] += q[i];
	}

	FRAG_OUT(q0) = acc[0];
	FRAG_OUT(q1) = acc[1];
	FRAG_OUT(q2) = acc[2];
	FRAG_OUT(q3) = acc[3];
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	CULL = None;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = One;

	WRITE_MASK = 15;

	STENCIL = False;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(OPACITY_SHADOW_GLOBAL)

#define regTerrainParams 3
#include "Bindless.fh"
#include "Terrain.fh"

DefineTexture3D(PS, VolumetricNoise, 0, FLOAT4_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, frame_id);
	DECL_RT_SLICE(slice_id);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	const int frame = INSTANCE_ID < 2u ? OPACITY_SHADOW_FRAME_FAR0 + int(INSTANCE_ID) : OPACITY_SHADOW_FRAME_CLOUD;
	const float density = frame == OPACITY_SHADOW_FRAME_CLOUD ? GlobalFog.CloudDensity : GlobalFog.Density;
	const float valid = OpacityShadowWindowInvLenAt(frame) > 0.0f && density > 0.0f ? 1.0f : 0.0f;
	INTERP(frame_id) = frame;
	INTERP(slice_id) = uint(frame);

	float2 corner;
	corner.x = (VERTEX_ID == 1 || VERTEX_ID == 3 || VERTEX_ID == 4) ? 1.0f : 0.0f;
	corner.y = (VERTEX_ID == 2 || VERTEX_ID == 4 || VERTEX_ID == 5) ? 1.0f : 0.0f;
	const float2 uv = corner * (valid / float(OpacityShadowFrameDiv(frame)));
	VERT_POS = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.5f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float16_c4, q0, 0);
	DECL_FO_RT(float16_c4, q1, 1);
	DECL_FO_RT(float16_c4, q2, 2);
	DECL_FO_RT(float16_c4, q3, 3);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const int frame = INTERP(frame_id);
	const float frameRes = OpacityShadowFrameRes(frame);
	const float2 uv = FRAG_POS.xy / frameRes;
	const float3 rayStart = TRANSFORM(float4(uv, 1.0f, 1.0f), OpacityShadowFrameToWorld[frame]).xyz;
	const float3 rayDir = TRANSFORM(float4(uv, 0.0f, 1.0f), OpacityShadowFrameToWorld[frame]).xyz - rayStart;

	const float segMeters = length(rayDir) / OPACITY_SHADOW_GLOBAL_FOG_STEPS;
	const float extinction = dot(GlobalFogExtinction, broadcast3(1.0f / 3.0f)) * segMeters;

	const bool cloudFrame = (frame == OPACITY_SHADOW_FRAME_CLOUD);
	const float sampleExtent = OpacityShadowFrameSizeAt(frame) / frameRes;

	float4 acc[OPACITY_SHADOW_FOM_QUADS];
	UNROLL_LOOP
	for (int i = 0; i < OPACITY_SHADOW_FOM_QUADS; ++i)
		acc[i] = broadcast4(0.0f);
	for (int s = 0; s < OPACITY_SHADOW_GLOBAL_FOG_STEPS; ++s)
	{
		const float d0 = s / float(OPACITY_SHADOW_GLOBAL_FOG_STEPS);
		const float d1 = (s + 1) / float(OPACITY_SHADOW_GLOBAL_FOG_STEPS);
		const float3 samplePos = rayStart + rayDir * ((d0 + d1) * 0.5f);
		const float tau = GlobalFogDensityAt(samplePos, samplePos, sampleExtent, abs(rayDir.z) / OPACITY_SHADOW_GLOBAL_FOG_STEPS, false, !cloudFrame, cloudFrame,
			TEXTURE_ARG(VolumetricNoise), GetTerrainNormalMap(), GetTerrainHeightMap()) * extinction;
		if (tau <= 0.0f)
			continue;
		float4 q[OPACITY_SHADOW_FOM_QUADS];
		FomSegment(d0, d1, tau, q);
		UNROLL_LOOP
		for (int i = 0; i < OPACITY_SHADOW_FOM_QUADS; ++i)
			acc[i] += q[i];
	}

	const float total = 0.5f * acc[0].x;
	const float TauCap = 6.0f;
	if (total > TauCap)
	{
		const float s = TauCap / total;
		UNROLL_LOOP
		for (int i = 0; i < OPACITY_SHADOW_FOM_QUADS; ++i)
			acc[i] *= s;
	}

	FRAG_OUT(q0) = acc[0];
	FRAG_OUT(q1) = acc[1];
	FRAG_OUT(q2) = acc[2];
	FRAG_OUT(q3) = acc[3];
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	CULL = None;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = One;

	WRITE_MASK = 15;

	STENCIL = False;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(ESM_BUILD)

#define regShadowParams 3
#include "ShadowDefinitions.h"

DefineTextureArray(CS, ShadowMap, 0, FLOAT_FMT);

DefineRWTexture3D(EsmShadowMap, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const uint slice = DISPATCH_THREAD_ID.z;
	if (slice >= NumCascades)
	{
		RW_textureStore(EsmShadowMap, int3(DISPATCH_THREAD_ID.xyz), 1.0f);
		return;
	}
	const float2 uv = (float2(DISPATCH_THREAD_ID.xy) + broadcast2(0.5f)) / ESM_SHADOW_RES;
	const float2 offset = broadcast2(1.0f) / float2(tex2DSize(ShadowMap, 0).xy);
	float sum = 0.0f;
	UNROLL_LOOP
	for (int y = -1; y <= 1; y += 2)
	{
		UNROLL_LOOP
		for (int x = -1; x <= 1; x += 2)
		{
			const float4 depths = tex2DGatherRed(ShadowMap, float3(uv + float2(x, y) * offset, float(slice)), LinearClampCS);
			sum += dot(exp(-ESM_EXPONENT * depths), broadcast4(1.0f));
		}
	}
	RW_textureStore(EsmShadowMap, int3(DISPATCH_THREAD_ID.xyz), sum / 16.0f);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(ESM_BLUR_H) || defined(ESM_BLUR_V)

DefineTexture3D(CS, EsmSource, 0, FLOAT_FMT);

DefineRWTexture3D(EsmShadowMap, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
#if defined(ESM_BLUR_H)
	const int3 step = int3(1, 0, 0);
#else
	const int3 step = int3(0, 1, 0);
#endif
	const float weights[4] = { 0.235f, 0.201f, 0.124f, 0.058f };
	const int3 base = int3(DISPATCH_THREAD_ID.xyz);
	const int3 coordMax = int3(ESM_SHADOW_RES - 1, ESM_SHADOW_RES - 1, MAX_CASCADES - 1);
	float sum = tex3DFetch(EsmSource, base) * weights[0];
	UNROLL_LOOP
	for (int i = 1; i <= 3; ++i)
	{
		sum += tex3DFetch(EsmSource, clamp(base + step * i, int3(0, 0, 0), coordMax)) * weights[i];
		sum += tex3DFetch(EsmSource, clamp(base - step * i, int3(0, 0, 0), coordMax)) * weights[i];
	}
	RW_textureStore(EsmShadowMap, int3(DISPATCH_THREAD_ID.xyz), sum);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#endif
