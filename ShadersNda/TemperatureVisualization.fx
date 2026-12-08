#define regHeatGrid 2

#include "Common.fh"
#include "GBufferUtils.fh"
#include "TemperatureVisualization.fh"

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(PS, GBuffer3, 1, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(PS, HeatGrid, 2, UNORM_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_GB0_RT_FMT, gbuffer0, 0);
	DECL_FO_RT(PROJ_GB1_RT_FMT, gbuffer1, 1);
	DECL_FO_RT(PROJ_GB2_RT_FMT, gbuffer2, 2);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float const depth = tex2DFetch(DepthMap, int2(FRAG_POS));
	float const linear_depth = LinearizeDepth(depth);
	float2 const screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);
	float3 const nnV = linear_depth * lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screen.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screen.x),
		screen.y
	).xyz;
	float3 const wpos = EyePosWorld + nnV;

	MaterialData materialData;
	InitializeMaterialData(materialData);

	DecodeGBuffer3(tex2DFetch(GBuffer3, int2(FRAG_POS)), materialData);

	const float heat = SampleHeatGrid(wpos, HeatGrid);

	materialData.base_color = GetFrostMaterialBaseColor();
	materialData.base_color.a = Freeze(
		materialData.is_exterior * materialData.special * GetFrostStrength(), heat
	);
	materialData.roughness = GetFrostMaterialRoughness();
	SetMetallic(materialData, GetFrostMaterialMetallic());
	materialData.normal = materialData.geometry_normal;

	EncodeGBuffersBlend(
		materialData, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2)
	);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	CULL = None;

	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;

	WRITE_MASK_RT0 = 3;
	WRITE_MASK_RT1 = 7;
	WRITE_MASK_RT2 = 3;

	SLOTS_LAYOUT = MiscGraphics;
#endif