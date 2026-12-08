#include "Common.fh"

#if defined(PASS_LINEARIZE_DEPTH)

	DefineTexture2D(CS,  DepthMap, 0, FLOAT_FMT );

	DefineRWTexture2D(LinearDepthMap, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(int2, Viewport)
	END_CBUFFER

	BEGIN_COMPUTE_SHADER(16, 16, 1)
		int2 pixPos = int2(DISPATCH_THREAD_ID.xy);
		float depth = LinearizeDepth(tex2DFetchLod(DepthMap, pixPos, 0).x);
		RW_textureStore(LinearDepthMap, pixPos, depth);
	END_COMPUTE_SHADER

#endif // PASS_LINEARIZE_DEPTH

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
