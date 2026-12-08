// Debug overlay: tiles the FFX input (reflection) texture in a 4x4 grid onto the scene colour.
// Layout mirrors the NRD validation viewport grid:
//
//   0  1  2  3
//   4  5  6  7
//   8  9 10 11
//  12 13 14 15
//

#include "Common.fh"
DefineTexture2D(CS, PrefilteredRadiance,	0, FLOAT4_FMT);
DefineTexture2D(CS, DepthBuffer,			1, FLOAT_FMT);
DefineTexture2D(CS, GBuffer0Map,			2, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, GBuffer2Map,			3, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3Map,			4, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(CS, SampleCountCurrent,		5, FLOAT_FMT);
DefineTexture2D(CS, ReprojectedRadiance,	6, FLOAT3_FMT);
DefineTexture2D(CS, VarianceCurrent,		7, FLOAT_FMT);

//w used for blending with 
DefineRWTexture2D(OutputTex, 0, FLOAT4_FMT, float16_c4, NON_COHERENT);

BEGIN_CBUFFER(ValidationParams, 0)
	DECL_UNIFORM(uint2, OutputSize)
END_CBUFFER

BEGIN_COMPUTE_SHADER(8, 8, 1)
	uint2 px = DISPATCH_THREAD_ID.xy;
	if (any(greaterThanEqual(px, OutputSize)))
		return;

	uint2 tileSize = max(OutputSize / uint2(4, 4), uint2(1, 1));
	uint2 pxInTile = px % tileSize;
	float2 uv = (float2(pxInTile) + 0.5) / float2(tileSize);
#ifdef PSSL
#pragma warning(push)
#pragma warning(disable: 6921) // implicit conversion float → uint (floor returns float)
#endif
  uint tileIndex = floor(px.x / tileSize.x) + floor(px.y / tileSize.y)*4;
#ifdef PSSL
#pragma warning(pop)
#endif

float4 debugResult = float4(0,0,0,0);

const float maxSamples = 128.0f;

if(tileIndex == 3) 
{
	debugResult.xyz =  (tex2DLod(SampleCountCurrent, uv, 0, LinearClampCS).x/maxSamples);
	debugResult.w = 1;
}
else if(tileIndex == 2) 
{
	debugResult.xyz = tex2DLod(ReprojectedRadiance, uv, 0, LinearClampCS);
	debugResult.w = 1;
}
else if(tileIndex == 1) 
{

	debugResult.xyz = 1 - (tex2DLod(VarianceCurrent, uv, 0, LinearClampCS).x).x;
	debugResult.w = 1;
}
else if(tileIndex == 0) 
{

	debugResult.xyz = tex2DLod(PrefilteredRadiance, uv, 0, LinearClampCS).xyz;
	debugResult.w = 1;
}
	RW_textureStore(OutputTex, px, debugResult);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
