#define OBJECT_MARKING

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

struct TParamID
{
	uint Color;
	uint InterlacedColor;
	uint RimLightColor;
	uint ScanlineColor;
};

BEGIN_CBUFFER(ObjectMarkingParams, 6)
	DECL_UNIFORM(float, ScanlineDuration)
	DECL_UNIFORM(float, ScanlineActiveFrac)
	DECL_UNIFORM(float, ScanlineHeight)
	DECL_UNIFORM(float, GrainStrength)
	DECL_UNIFORM_ARR(TParamID, PerID, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineSampler(PS, AnisotropicRepeat, 7);

DefineTexture2D(PS, SceneCopyMap, regSceneCopyMap, FLOAT3_FMT);

#define DONT_USE_TANGENTS
#define USE_DITHER
#include "MeshCommon.fh"

DEFINE_INTERPS
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	INTERP(instanceId) = INSTANCE_ID;

	VERT_POS = v.vert_pos;
	
	#if defined(DEBUG_ENABLED)
		VERT_POS = broadcast4(NaN);
	#endif
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, color, 0);
ENDDEF_FRAG_OUTP

float GrainRand(float2 uv)
{
	float a  = 12.9898f;
	float b  = 78.233f;
	float c  = 43758.5453f;
	float dt = dot(uv.xy, float2(a, b));
	float sn = mod(dt, PI);
	return frac(sin(sn) * c + AnimTime * 4.0f);
}

float3 FilmGrain(float2 uv)
{
	return float3(
		GrainRand(uv),
		GrainRand(uv + 1.0),
		GrainRand(uv + 2.0)
	);
}

BEGIN_FRAG_SHADER
	float2 screenPos = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);
	float3 nnv = lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screenPos.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screenPos.x),
		screenPos.y
	).xyz;

	InterpData id = (InterpData)0;
	id.wpos = EyePosWorld + nnv * LinearizeDepth(VERT_POS.z);
	id.frag_pos = FRAG_POS;
	id.frag_front_facing = FRAG_FRONT_FACING;

	MaterialData material_data = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, AnisotropicRepeatPS);

	// Unpack params
	float baseHeight = (ID_PS.ObjectMarkingParams >> 16u) * TerrainHeightScale;
	float objectHeight = ((ID_PS.ObjectMarkingParams >> 4u) & BIT_MASK(12u)) / float(BIT_MASK(6));
	uint markId = ID_PS.ObjectMarkingParams & 0xFu;
	float4 color = UnpackBGRA(PerID[markId].Color);
	float4 interlacedColor = UnpackBGRA(PerID[markId].InterlacedColor);
	float4 rimLightColor = UnpackBGRA(PerID[markId].RimLightColor);
	float4 scanlineColor = UnpackBGRA(PerID[markId].ScanlineColor);

	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, 1.0f / RTSize);
	float3 sceneColor = tex2D(SceneCopyMap, screen, LinearRepeatPS);

	FRAG_OUT(color).xyz = sceneColor;
	FRAG_OUT(color).xyz = lerp(FRAG_OUT(color).xyz, color.xyz, color.w);

	// Scanline effect
	float scanlineTime = frac(AnimTime / ScanlineDuration);
	if (scanlineTime < ScanlineActiveFrac)
	{
		scanlineTime /= ScanlineActiveFrac;
		// Add/Remove ScanlineHeight for smooth fade-in/fade-out
		float scanline = (baseHeight - ScanlineHeight) + scanlineTime * (objectHeight + 2 * ScanlineHeight);
		FRAG_OUT(color).xyz = lerp(FRAG_OUT(color).xyz, scanlineColor.xyz, scanlineColor.w * smoothstep(1.0f, 0.0f, saturate(abs(id.wpos.z - scanline) / ScanlineHeight)));
	}

	FRAG_OUT(color).xyz = lerp(FRAG_OUT(color).xyz, FRAG_OUT(color).xyz * FilmGrain(screen), GrainStrength);

	// Interlaced effect
	if ((uint(FRAG_POS.y) / 2) % 3u == 0u)
		 FRAG_OUT(color).xyz = lerp(FRAG_OUT(color).xyz, interlacedColor.xyz, interlacedColor.w);

	// Rimlight effect
	FRAG_OUT(color).xyz = lerp(FRAG_OUT(color).xyz, rimLightColor.xyz, pow(1 - dot(-normalize(nnv), material_data.geometry_normal), 2.0) * rimLightColor.w);

	// Fade-in with height
	FRAG_OUT(color).xyz = lerp(sceneColor, FRAG_OUT(color).xyz, clamp((id.wpos.z - baseHeight) / objectHeight, 0.05, 1.0f));
	FRAG_OUT(color).w = 1.0f;
END_FRAG_SHADER

#if defined(RENDER_STATE)
	DEPTH = True;
	DEPTH_WRITE = True;
	DEPTH_FUNC = D_FUNC;

	BLEND = False;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;

	WRITE_MASK = 15;
	DATA_FORMAT_DS = fmt_unorm16_c1;
	WIREFRAME_CLASS = Object;
#endif