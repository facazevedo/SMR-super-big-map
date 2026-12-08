#include "Common.fh"

DefineTexture2D(CS, SrcHeight, 0, UNORM_FMT);
DefineRWTexture2D(DstHeight, 0, UNORM_FMT, unorm16_c1, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int2, BoxMin)
	DECL_UNIFORM(int2, BoxMax)
	DECL_UNIFORM(int,  Scale)
	DECL_UNIFORM(int,  _Pad)
END_CBUFFER

#define KERNEL_RADIUS 2

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 pixelPos = int2(DISPATCH_THREAD_ID.xy) + BoxMin;
	if (any(pixelPos >= BoxMax))
		return;

	const float weights[2 * KERNEL_RADIUS + 1] = { 1.0f, 4.0f, 6.0f, 4.0f, 1.0f };
	float2 srcSize = float2(tex2DSize(SrcHeight).xy);
	float2 centerFull = (float2(pixelPos) + 0.5f) * float(Scale);

	float sum = 0.0f;
	float weightTotal = 0.0f;
	UNROLL_LOOP
	for (int dy = -KERNEL_RADIUS; dy <= KERNEL_RADIUS; ++dy)
	{
		UNROLL_LOOP
		for (int dx = -KERNEL_RADIUS; dx <= KERNEL_RADIUS; ++dx)
		{
			float w = weights[dx + KERNEL_RADIUS] * weights[dy + KERNEL_RADIUS];
			float2 uv = (centerFull + float2(dx, dy) * float(Scale)) / srcSize;
			float h = tex2DLod(SrcHeight, uv, 0, LinearClampPS).x;
			sum += h * w;
			weightTotal += w;
		}
	}

	RW_textureStore(DstHeight, uint2(pixelPos), sum / weightTotal);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
