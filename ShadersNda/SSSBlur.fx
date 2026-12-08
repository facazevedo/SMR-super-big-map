#include "Common.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, Direction)
	DECL_UNIFORM(float2, FilterWidth)
	DECL_UNIFORM(float2, RenderTargetParams)
END_CBUFFER

BEGIN_CBUFFER(FilterKernel, 3)
	DECL_UNIFORM(int, KernelSamples)
	DECL_UNIFORM_ARR(float4, KernelTaps, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineTexture2D(PS, SSSMap,   0, FLOAT3_FMT);
DefineTexture2D(PS, DepthMap, 1, FLOAT_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, output, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	// Fetch color of current pixel:
	float3 colorCenter = tex2DFetch(SSSMap, int2(FRAG_POS)).rgb;

	// Fetch linear depth of current pixel:
	float depthCenter = LinearizeDepth(tex2DFetch(DepthMap, int2(FRAG_POS)).r);

	// Calculate the FilterWidth scale (1.0 for a unit plane sitting on the
	// projection window):
	float2 scale = FilterWidth / depthCenter;

	// Calculate the final step to fetch the surrounding pixels:
	float2 finalStep = scale * Direction;

	// Accumulate the center sample:
	float3 colorAccumulator = colorCenter;
	colorAccumulator *= KernelTaps[0].rgb;

	// Accumulate the other samples:
	float2 scene = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
	for (int i = 1; i < KernelSamples; i++)
	{
		// Fetch color and depth for current sample:
		float2 offset = scene + KernelTaps[i].a * finalStep;
		float3 colorCurrent = tex2D(SSSMap, offset, LinearClampPS).rgb;
		if (all(equal(colorCurrent, broadcast3(0.0f))))
	 		colorCurrent = colorCenter;

		// If the difference in depth is huge, we lerp color back to "colorCenter":
		float depthCurrent = LinearizeDepth(tex2D(DepthMap, offset, LinearClampPS).r);
		float contribution = saturate(300.0f * (Direction.x != 0.0f ? FilterWidth.x : FilterWidth.y) * abs(depthCenter - depthCurrent));
		colorCurrent = lerp(colorCurrent, colorCenter, contribution);

		// Accumulate:
		colorAccumulator += KernelTaps[i].rgb * colorCurrent;
	}

	FRAG_OUT(output) = float4(colorAccumulator, 1.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	DEPTH_WRITE = False;
	BLEND = False;
	WRITE_MASK = 7;
	CULL = None;
	STENCIL = True;
	STENCIL_REF = 0x01;
	STENCIL_READ_MASK = 0x01;
	STENCIL_WRITE_MASK = 0;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;
	SLOTS_LAYOUT = MiscGraphics;
#endif
