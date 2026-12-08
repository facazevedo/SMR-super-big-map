#define TERRAIN_HEIGHT_FILTER 1

#include "Common.fh"
#include "Terrain.fh"
#include "GBufferUtils.fh"

#if defined(PASS_CAPTURE)

DefineTexture2D(CS, DepthMap, 0, FLOAT4_FMT);
DefineTexture2D(CS, TerrainHeightMap, 1, UNORM_FMT);
DefineRWTexture2D(IsoLinesOutput, 0, UNORM_FMT, unorm8_c1, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, HeightDensity)
	DECL_UNIFORM(float, IsoLineAllowedMagnitude)
	DECL_UNIFORM(float, SmoothedHeightScale)
END_CBUFFER

#define ISOLINES_TILE_SIZE 16
#define ISOLINES_FOOTPRINT (ISOLINES_TILE_SIZE + 2)

#define ISOLINES_FLAG_SKY  1u
#define ISOLINES_FLAG_VIEW 2u

groupshared float quantized_heights[ISOLINES_FOOTPRINT][ISOLINES_FOOTPRINT];
groupshared uint cell_flags[ISOLINES_FOOTPRINT][ISOLINES_FOOTPRINT];

BEGIN_COMPUTE_SHADER(ISOLINES_TILE_SIZE, ISOLINES_TILE_SIZE, 1)
	const float Gx[3][3] = {
		{ -1.0f, 0.0f, 1.0f },
		{ -2.0f, 0.0f, 2.0f }, 
		{ -1.0f, 0.0f, 1.0f }
	};
	
	const float Gy[3][3] = {
		{ -1.0f, -2.0f, -1.0f },
		{  0.0f,  0.0f,  0.0f },
		{  1.0f,  2.0f,  1.0f }
	};

	int2 tileOrigin = int2(DISPATCH_GROUP_ID.xy) * ISOLINES_TILE_SIZE;
	int2 depthSize = int2(tex2DSize(DepthMap).xy);

	const uint kCells = uint(ISOLINES_FOOTPRINT * ISOLINES_FOOTPRINT);
	const uint kThreads = uint(ISOLINES_TILE_SIZE * ISOLINES_TILE_SIZE);
	for (uint idx = GROUP_THREAD_INDEX; idx < kCells; idx += kThreads)
	{
		uint currX = idx % uint(ISOLINES_FOOTPRINT);
		uint currY = idx / uint(ISOLINES_FOOTPRINT);
		int2 pixelPos = tileOrigin + int2(currX, currY) - int2(1, 1);
		int2 clampedPos = clamp(pixelPos, int2(0, 0), depthSize - int2(1, 1));

		float depth = tex2DFetch(DepthMap, clampedPos).x;
		uint flags = IsSkyDepth(depth) ? ISOLINES_FLAG_SKY : 0u;
		float linear_depth = LinearizeDepth(depth);

		float2 pos = (float2(pixelPos) + 0.5f) / float2(depthSize);
		float3 bottomRay = lerp(ScreenToWorld[0], ScreenToWorld[2], pos.x).xyz;
		float3 topRay = lerp(ScreenToWorld[1], ScreenToWorld[3], pos.x).xyz;
		float3 view = lerp(topRay, bottomRay, pos.y);

		float3 wpos = linear_depth * view + EyePosWorld;
		float2 terrainSize = float2(tex2DSize(TerrainHeightMap).xy) * SmoothedHeightScale * TerrainScale;
		float terrain_height = tex2DLod(TerrainHeightMap, wpos.xy / terrainSize, 0, LinearClampPS).x * 0xFFFF / 100;

		if (abs(view.z - terrain_height) < 0.5)
			flags |= ISOLINES_FLAG_VIEW;

		quantized_heights[currY][currX] = floor(terrain_height / HeightDensity) * HeightDensity;
		cell_flags[currY][currX] = flags;
	}

	GroupMemoryBarrierWithGroupSync();

	int2 outPos = tileOrigin + int2(GROUP_THREAD_ID.xy);
	if (any(outPos >= depthSize))
		return;

	int2 base = int2(GROUP_THREAD_ID.xy) + int2(1, 1);

	if ((cell_flags[base.y][base.x] & ISOLINES_FLAG_SKY) != 0u)
	{
		RW_textureStore(IsoLinesOutput, uint2(outPos), 0.0f);
		return;
	}

	uint anyView = 0u;
	UNROLL_LOOP
	for (int dy = -1; dy <= 1; ++dy)
	{
		UNROLL_LOOP
		for (int dx = -1; dx <= 1; ++dx)
		{
			anyView |= cell_flags[base.y + dy][base.x + dx] & ISOLINES_FLAG_VIEW;
		}
	}
	if (anyView != 0u)
	{
		RW_textureStore(IsoLinesOutput, uint2(outPos), 0.0f);
		return;
	}

	float min_height = quantized_heights[base.y][base.x];
	UNROLL_LOOP
	for (int dy = -1; dy <= 1; ++dy)
	{
		UNROLL_LOOP
		for (int dx = -1; dx <= 1; ++dx)
		{
			min_height = min(min_height, quantized_heights[base.y + dy][base.x + dx]);
		}
	}

	float gradient_x = 0.0f, gradient_y = 0.0f;
	UNROLL_LOOP
	for (int y = 0; y < 3; ++y)
	{
		UNROLL_LOOP
		for (int x = 0; x < 3; ++x)
		{
			float height = quantized_heights[base.y + y - 1][base.x + x - 1] - min_height;
			gradient_x += height * Gx[x][y];
			gradient_y += height * Gy[x][y];
		}
	}

	float magnitude = abs(gradient_x) + abs(gradient_y);
	float result = magnitude >= IsoLineAllowedMagnitude ? 1.0f : 0.0f;
	RW_textureStore(IsoLinesOutput, uint2(outPos), result);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_APPLY)

DefineTexture2D(PS, IsoLines, 0, FLOAT_FMT);
DefineTexture2D(PS, GBuffer1, 1, SRV_FMT(PROJ_GB1_RT_FMT));

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, IsoLinesColor)
END_CBUFFER

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5);
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float iso_line = tex2D(IsoLines, INTERP(tc).xy, LinearClampPS).x;
	if (iso_line < 0.001)
		DISCARD;
	
	MaterialData material_data;
	InitializeMaterialData(material_data);
	DecodeGBuffer1(tex2DFetch(GBuffer1, int2(FRAG_POS)), material_data);
	if (material_data.is_water)
		DISCARD;
		
	FRAG_OUT(main) = float4(IsoLinesColor);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	WRITE_MASK = 7;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif