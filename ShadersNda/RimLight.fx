#define RIM_LIGHT
#define NO_REACTIVE_MASK

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicRepeat, 7);

#include "MeshCommon.fh"
#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
	DECL_INTERP(float3, nnV);
	DECL_FLAT_INTERP(int, instanceId);
ENDDEF_INTERPS

// Keep in sync with HR::RimLightData
struct RimLightData
{
	uint Color;
	float Intensity;
	float Power;
	uint FadeStartTime;
	uint FadeDuration;
	float FadeFrom;
	float FadeTo;
};

RimLightData LoadRimLightData(int dataOffs)
{
	if (dataOffs < 0 || bufferSize(PerObjDataBuffer) < dataOffs + sizeof(RimLightData))
		return (RimLightData)0;
	return rawBufferLoad(PerObjDataBuffer, dataOffs, RimLightData);
}

// Keep in sync with HR::RimLightData::GetFade
float GetRimLightFade(RimLightData data)
{
	int elapsed = int(uint(AnimTimeMS.x) - data.FadeStartTime);
	float t = (elapsed < 0 || uint(elapsed) >= data.FadeDuration) ? 1.0f : float(elapsed) / float(data.FadeDuration);
	return lerp(data.FadeFrom, data.FadeTo, t);
}

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	INTERP(nnV) = v.nnv;
	INTERP(instanceId) = INSTANCE_ID;
	VERT_POS = v.vert_pos;

	#if defined(DEBUG_ENABLED)
		VERT_POS = broadcast4(NaN);
	#endif
END_VERT_SHADER

BEGIN_FRAG_SHADER
	InterpData id = (InterpData)0;
	id.frag_pos = FRAG_POS;
	id.wpos = INTERP(nnV) + EyePosWorld;
	id.frag_front_facing = FRAG_FRONT_FACING;

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);

	RimLightData data = LoadRimLightData(ID_PS.RimLightDataOffset);
	// the fade is linear in time; the inverse gamma makes the perceived brightness follow it
	float fade = pow(GetRimLightFade(data), 2.2f) * UnpackColorModifier(ID_PS.ColorModifier).w;

	float3 view = normalize(INTERP(nnV));
	float rim = pow(saturate(1.0f - dot(-view, material_data.normal)), max(data.Power, 0.01f));
	float3 color = Gamma2Linear(float3(UnpackBGRA_R(data.Color), UnpackBGRA_G(data.Color), UnpackBGRA_B(data.Color)));

	FRAG_OUT(main) = float4(color * (data.Intensity * rim * fade), 0.0f);

	#if defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		// the object already wrote the same id; required since the pass declares the output
		EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
	#endif
END_FRAG_SHADER

#if defined(RENDER_STATE)
	// depth test without write and the culling come from MeshCommon.fh
	BLEND = True;
	BLEND_SRC = One;
	BLEND_DST = One;
	BLEND_FUNC = Add;
	#if defined(PRECISE_SELECTION) && defined(PASS_FORWARD)
		BLEND_RT2 = False;
	#endif

	WIREFRAME_CLASS = Object;
#endif
