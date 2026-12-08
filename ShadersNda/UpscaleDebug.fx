#include "Common.fh"

#if defined(ADJUST_REACTIVITY)
DefineRWTexture2D(Dst, 0, FLOAT_FMT, unorm8_c1, NON_COHERENT);
#else
DefineTexture2D(CS, Src, 0, FLOAT2_FMT);
DefineRWTexture2D(Dst, 0, FLOAT3_FMT, PROJ_MAIN_RT_FMT, NON_COHERENT);
#endif

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(int2, SrcSize)
	DECL_UNIFORM(float2, ValueScale)
	DECL_UNIFORM(float2, ValueAdd)
END_CBUFFER

#if defined(ADJUST_REACTIVITY)

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 dstSize = tex2DSize(Dst);
	if (all(lessThan(int2(DISPATCH_THREAD_ID.xy), dstSize))) {
		int2 pixPos = int2(DISPATCH_THREAD_ID.xy);
		float pix = RW_textureLoad(Dst, pixPos);
		pix = pix * ValueScale.x + ValueAdd.x;
		RW_textureStore(Dst, pixPos, pix);
	}
END_COMPUTE_SHADER

#else

BEGIN_COMPUTE_SHADER(8, 8, 1)
	int2 dstSize = tex2DSize(Dst);
	if (all(lessThan(int2(DISPATCH_THREAD_ID.xy), dstSize))) {
		float2 tcSrc = (DISPATCH_THREAD_ID.xy + 0.5f) / dstSize;
		float2 smp = tex2DLod(Src, tcSrc, 0, PointClampCS);
		smp = smp * ValueScale + ValueAdd;
	#if defined(MOTION_VECTORS)
		float3 src = float3(smp.xy, 0);
	#elif defined(REACTIVITY)
		float3 src = float3(0, smp.x, 0);
	#elif defined(TRANSPARENCY)
		float3 src = float3(smp.xx, 0);
	#endif
		RW_textureStore(Dst, int2(DISPATCH_THREAD_ID.xy), src);
	}
END_COMPUTE_SHADER

#endif

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
