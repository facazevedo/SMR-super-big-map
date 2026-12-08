#include "Common.fh"
#define regAtmosphereParams     3
#include "AtmosphereCommon.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, TileArea)
	DECL_UNIFORM(int, TileSize)
	DECL_UNIFORM(uint, InvalidMark)
	DECL_UNIFORM(uint, CurrentMark)
	DECL_UNIFORM(uint4, ColorsBase)
	DECL_UNIFORM(uint4, ColorsAccent)

	DECL_UNIFORM_ARR(int2, TilePositions, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineTexture2D(VS, LandscapeHeight,	0, INT_FMT);
DefineTexture2D(VS, LandscapeMarkVS,	1, UINT_FMT);
DefineTexture2D(VS, ExtinctionLUT_VS,	2, FLOAT3_FMT);
DefineTexture3D(VS, ScatteringLUT_VS,	3, FLOAT3_FMT);

DefineTexture2D(PS, LandscapeMarkPS,	0, UINT_FMT);
DefineTexture2D(PS, DepthMap,			1, FLOAT_FMT);

// ----------------------------------------------------------------------------------------------------------------------------
//   Vertex shader
// ----------------------------------------------------------------------------------------------------------------------------

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(uint, mark);
	DECL_INTERP(float3, normal);
	DECL_INTERP(float3, accent);
	DECL_INTERP(float3, base);
	DECL_INTERP(float2, hpos);
	DECL_INTERP(float3, wpos);
	DECL_INTERP(float4, view);
	DECL_INTERP(TAerialPerspective, aerial_perspective);
ENDDEF_INTERPS

#define NORMAL  0
#define INVALID 1
#define CURRENT 2

BEGIN_VERT_SHADER
	int2 qr = TilePositions[INSTANCE_ID / TileArea].xy + int2(
		(INSTANCE_ID % TileArea) % TileSize,
		(INSTANCE_ID % TileArea) / TileSize
	);

	INTERP(mark) = tex2DFetch(LandscapeMarkVS, qr).x;

	VERT_POS = broadcast4(0.0f);
	if (INTERP(mark) == 0u)
	{
		VERT_POS = broadcast4(NaN);
		VERT_RETURN;
	}

	uint color = NORMAL;
	if ((INTERP(mark) & 0x7Fu) == InvalidMark)
		color = INVALID;
	else if ((INTERP(mark) & 0x7Fu) == CurrentMark)
		color = CURRENT;

	INTERP(accent) = Gamma2Linear(UnpackBGR(ColorsAccent[color]));
	INTERP(base) = Gamma2Linear(UnpackBGR(ColorsBase[color]));

	int2 OffsetNeighbours[6];
	if ((qr.y & 1) == 0)
	{ // Even
		OffsetNeighbours[0] = int2( 0,-1);
		OffsetNeighbours[1] = int2( 1, 0);
		OffsetNeighbours[2] = int2( 0, 1);
		OffsetNeighbours[3] = int2(-1, 1);
		OffsetNeighbours[4] = int2(-1, 0);
		OffsetNeighbours[5] = int2(-1,-1);
	}
	else
	{ // Odd
		OffsetNeighbours[0] = int2( 1,-1);
		OffsetNeighbours[1] = int2( 1, 0);
		OffsetNeighbours[2] = int2( 1, 1);
		OffsetNeighbours[3] = int2( 0, 1);
		OffsetNeighbours[4] = int2(-1, 0);
		OffsetNeighbours[5] = int2( 0,-1);
	}
	
	uint2 OffsetPair = uint2((VERTEX_ID + 5u) % 6u, VERTEX_ID);

	int3 height;
	height[0] = tex2DFetch(LandscapeHeight, qr).x;
	height[1] = tex2DFetch(LandscapeHeight, qr + OffsetNeighbours[OffsetPair.x]).x;
	height[2] = tex2DFetch(LandscapeHeight, qr + OffsetNeighbours[OffsetPair.y]).x;

	if (height[1] == 0)
	{
		INTERP(base) = Gamma2Linear(UnpackBGR(ColorsAccent[color]));
		height[1] = height[0];
	}
	if (height[2] == 0)
	{
		INTERP(base) = Gamma2Linear(UnpackBGR(ColorsAccent[color]));
		height[2] = height[0];
	}

	//    1____2
	//    /    \
	//  0/      \3
	//   \      /
	//    \____/
	//    5    4

	float2 Vertices[6] = {
		float2( 0.0f,-1.0f),
		float2( sqrt(3.0f) * 0.5f,-0.5f),
		float2( sqrt(3.0f) * 0.5f, 0.5f),
		float2( 0.0f, 1.0f),
		float2(-sqrt(3.0f) * 0.5f, 0.5f),
		float2(-sqrt(3.0f) * 0.5f,-0.5f)
	};

	float2 Normals[6] = {
		float2( 0.5f,-sqrt(3.0f) * 0.5f),
		float2( 1.0f, 0.0f),
		float2( 0.5f, sqrt(3.0f) * 0.5f),
		float2(-0.5f, sqrt(3.0f) * 0.5f),
		float2(-1.0f, 0.0f),
		float2(-0.5f,-sqrt(3.0f) * 0.5f)
	};

	INTERP(normal) = normalize(cross(
		float3(Normals[OffsetPair.x], height[1] - height[0]),
		float3(Normals[OffsetPair.y], height[2] - height[0])
	));

	VERT_POS.z = dot(height, broadcast3(GAMEUNITS_DENOMINATOR / 3.0f));
	VERT_POS.w = 1.0f;

	qr = int2(qr.x - (qr.y - (qr.y & 1)) / 2, qr.y);
	VERT_POS.x = qr.x + qr.y * 0.5f;
	VERT_POS.y = qr.y * sqrt(3.0f) * 0.5f;
	
	VERT_POS.xy = (VERT_POS.xy + Vertices[VERTEX_ID] / sqrt(3.0f)) * GRID_SPACING;
	
	INTERP(wpos) = VERT_POS.xyz;
	INTERP(hpos) = Vertices[VERTEX_ID];

	float3 ws_nn_view = VERT_POS.xyz - EyePosWorld;
	INTERP(view) = float4(ws_nn_view, dot(ws_nn_view, EyeAt));

	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);

	INTERP(aerial_perspective) = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS,
		VERT_POS, normalize(ws_nn_view)
	);
END_VERT_SHADER

// ----------------------------------------------------------------------------------------------------------------------------
//   Fragment shader
// ----------------------------------------------------------------------------------------------------------------------------

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

int2 WorldToHexStore(float2 pos)
{
	pos = pos / GRID_SPACING;
	float q = pos.x - pos.y * sqrt(3.0f) / 3.0f;
	float r = pos.y * sqrt(3.0f) * 2.0f / 3.0f;
	float3 abc = float3(q, r, -q - r);
	float3 rabc = round(abc);
	float3 delta = abs(rabc - abc);
	if (delta.x > delta.y && delta.x > delta.z)
		rabc.x = -rabc.y - rabc.z;
	else if (delta.y > delta.z)
		rabc.y = -rabc.x - rabc.z;

	return int2(rabc.x + rabc.y / 2.0f, rabc.y);
}

BEGIN_FRAG_SHADER
	const float depth = tex2DFetch(DepthMap, int2(FRAG_POS)).x;
	const float linear_depth = LinearizeDepth(depth);
	const float3 frag_wpos = linear_depth / INTERP(view).w * INTERP(view).xyz + EyePosWorld;
	float3 base = INTERP(base) * pow(2, ConstructionExposure / 100);
	float3 accent = INTERP(accent) * pow(2, ConstructionExposure / 100);

	uint grid = tex2DFetch(LandscapeMarkPS, WorldToHexStore(frag_wpos.xy)).x;
	if (VERT_POS.z < depth && (grid & 0x7fu) != (INTERP(mark) & 0x7fu)) 
		DISCARD;

	if ((INTERP(mark) & 0x80u) != 0u)
	{
		float2 hpos = abs(INTERP(hpos));
		float2 diff = fwidth(INTERP(hpos));
	
		FRAG_OUT(main).xyz = lerp(base, accent, max(
			AAStripe(hpos.y + hpos.x * 0.5f - 1.0f, diff.y + diff.x * 0.5f, 0.07f, 0.3f),
			AAStripe(hpos.x - 0.9f, diff.x, 0.07f, 0.45f)
		));
	}
	else
	{
		float diff_z = max(fwidth(INTERP(wpos).z), 0.0001f);
		FRAG_OUT(main).xyz = lerp(base, accent, AAStripe(INTERP(wpos).z, diff_z, 0.05f, 0.05f));
	}

	float3 normal = normalize(FRAG_FRONT_FACING ? INTERP(normal) : -INTERP(normal));
	float NoL = saturate(dot(normal, -SceneLights[0].DirWorld.xyz)) * 0.5f + 0.5f;
	
	FRAG_OUT(main).xyz *= NoL;
	FRAG_OUT(main).xyz *= INTERP(aerial_perspective).Extinction;
	FRAG_OUT(main).w = 1.0f;
END_FRAG_SHADER

#ifdef RENDER_STATE
	CULL = None;
	DEPTH = False;
	STENCIL = False;
	BLEND = True;
	BLEND_SRC = One;
	BLEND_DST = One;
	WRITE_MASK = 7;
	SLOTS_LAYOUT = MiscGraphics;
#endif