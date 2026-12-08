#define regAtmosphereParams    9

#include "Common.fh"
#include "Bindless.fh"
#include "PlanetAtmosphere.fh"

#undef PRECISE_SELECTION
#define NO_MOTION_VECTORS
#define NO_REACTIVE_MASK
#include "MeshFragmentOutputs.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(BindlessDescriptor, MistTexture)
END_CBUFFER
#define TimeScale 0.2
#undef mul

DEFINE_VERT_INP
	DECL_VATTR(float32_c3, pos);
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, SKY_DEPTH, 1.0f);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	const float2 screen = CalculateAdjustedTexCoord(FRAG_POS, rcp(RTSize));

	const float t = abs(LoopTime(AnimTime, LOOP_TIME_PERIOD_3) * 2.0f - 1.0f) * TimeScale;
	float fSin, fCos;
	sincos(t * 2.0f * PI, fSin, fCos);
	const float2x2 rotation = float2x2(
		fCos, -fSin,
		fSin,  fCos
	);

	const float2 mistUV0 = mul(screen - 0.5f, rotation) + 0.5f;
	const float2 mistUV1 = frac(screen - t);

	const float4 mistSample0 = tex2D(GetBindlessUniformTexture(MistTexture), mistUV0, LinearRepeatPS);
	const float4 mistSample1 = tex2D(GetBindlessUniformTexture(MistTexture), mistUV1, LinearRepeatPS);

	FRAG_OUT(main) = gvec4(0.6f * (mistSample0.rgb * mistSample0.a + mistSample1.rgb * mistSample1.a));

	const float3 V = normalize(lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screen.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screen.x),
		screen.y
	).xyz);

	const float3 planetView = ComputePlanetV(float3(0.0f, 0.0f, 300.0f), V);
	FRAG_OUT(main).xyz += sky_light(planetView, -AtmosphereLightDirWorld.xyz);

	#if defined(PASS_SOLID_FORWARD)
		FRAG_OUT(gbuffer0) = broadcast4(0.0f);
		FRAG_OUT(gbuffer1) = broadcast4(0.0f);
		FRAG_OUT(gbuffer2) = broadcast4(0.0f);
		FRAG_OUT(gbuffer3) = broadcast4(0.0f);
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC;

	CULL = CULL_MODE;
	PRIMITIVE_TOPOLOGY = TOPOLOGY_TYPE;
	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Object;
#endif