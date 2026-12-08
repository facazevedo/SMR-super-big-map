#include "Common.fh"

#if defined(DST_BINDING_DSV) || defined(DST_BINDING_RTV)

#if defined(TARGET_DEPTH)
	#include "Counter.fh"
	DefineTexture2D(PS, SrcDepth, __COUNTER, FLOAT_FMT);
#endif // defined(TARGET_DEPTH)

#if defined(TARGET_STENCIL)
	#include "Counter.fh"
	#if defined(SRC_STENCIL_ONLY)
		DefineTexture2D(PS, SrcStencil, __COUNTER, UINT_FMT);
	#else
		DefineTexture2D(PS, SrcStencil, __COUNTER, UINT2_FMT);
	#endif
#endif // defined(TARGET_STENCIL)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int2, SrcOffset)
END_CBUFFER

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

#ifdef RENDER_STATE
	CULL = None;
	BLEND = False;
	PRIMITIVE_TOPOLOGY = TriangleList;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#endif // defined(DST_BINDING_DSV) || defined(DST_BINDING_RTV)

#if defined(DST_BINDING_DSV)

DEFINE_FRAG_OUTP
#if defined(TARGET_DEPTH)
	DECL_FO_DEPTH;
#endif
#if defined(TARGET_STENCIL)
	DECL_FO_STENCIL;
#endif
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#if defined(TARGET_DEPTH)
	FRAG_OUT(depth) = tex2DFetch(SrcDepth, uint2(FRAG_POS) + SrcOffset);
#endif // defined(TARGET_DEPTH)
#if defined(TARGET_STENCIL)
	#if defined(SRC_STENCIL_ONLY)
		FRAG_OUT(stencil) = tex2DFetch(SrcStencil, uint2(FRAG_POS) + SrcOffset).x;
	#else
		FRAG_OUT(stencil) = tex2DFetch(SrcStencil, uint2(FRAG_POS) + SrcOffset).y;
	#endif
#endif // defined(TARGET_STENCIL)
END_FRAG_SHADER

#ifdef RENDER_STATE
	WRITE_MASK = 0;

	#if defined(TARGET_DEPTH)
		DEPTH = True;
		DEPTH_WRITE = True;
		DEPTH_FUNC = Always;
		DATA_FORMAT_DS = JOIN(fmt_, TARGET_DEPTH_FMT);
	#else
		DEPTH = False;
	#endif
	
	#if defined(TARGET_STENCIL)
		STENCIL = True;
		STENCIL_REF = 0;
		STENCIL_READ_MASK = 0;
		STENCIL_WRITE_MASK = 0xFF;
		STENCIL_FUNC = Always;
		STENCIL_PASS = Replace;
		STENCIL_FAIL = Replace;
		STENCIL_DFAIL = Replace;
	#else
		STENCIL = False;
	#endif
#endif

#elif defined(DST_BINDING_RTV)

#if defined(TARGET_DEPTH) && defined(TARGET_STENCIL)
	#error Resources with both DSV and RTV usages are not implemented!
#endif // defined(TARGET_DEPTH) && defined(TARGET_STENCIL)

DEFINE_FRAG_OUTP
#if defined(TARGET_DEPTH)
	DECL_FO_RT(TARGET_DEPTH_FMT, depth, 0);
#endif
#if defined(TARGET_STENCIL)
	DECL_FO_RT(uint8_c1, stencil, 0);
#endif
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#if defined(TARGET_DEPTH)
	FRAG_OUT(depth) = tex2DFetch(SrcDepth, uint2(FRAG_POS) + SrcOffset);
#endif // defined(TARGET_DEPTH)
#if defined(TARGET_STENCIL)
	#if defined(SRC_STENCIL_ONLY)
		FRAG_OUT(stencil) = tex2DFetch(SrcStencil, uint2(FRAG_POS) + SrcOffset).x;
	#else
		FRAG_OUT(stencil) = tex2DFetch(SrcStencil, uint2(FRAG_POS) + SrcOffset).y;
	#endif
#endif // defined(TARGET_STENCIL)
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	WRITE_MASK_RT0 = 1;
#endif

#elif defined(DST_BINDING_UAV)

#if defined(TARGET_DEPTH) && defined(TARGET_STENCIL)
	#error Resources with both DSV and UAV usages are not implemented!
#endif // defined(TARGET_DEPTH) && defined(TARGET_STENCIL)

#if defined(TARGET_DEPTH)
	#include "Counter.fh"
	DefineRWTexture2D(DstDepth, __COUNTER, FLOAT_FMT, TARGET_DEPTH_FMT, NON_COHERENT);
#endif // defined(TARGET_DEPTH)

#if defined(TARGET_STENCIL)
	#include "Counter.fh"
	DefineRWTexture2D(DstStencil, __COUNTER, UINT_FMT, uint8_c1, NON_COHERENT);
#endif // defined(TARGET_STENCIL)

#undef __COUNTER
#if defined(TARGET_DEPTH)
	#include "Counter.fh"
	DefineTexture2D(CS, SrcDepth, __COUNTER, FLOAT_FMT);
#endif // defined(TARGET_DEPTH)

#if defined(TARGET_STENCIL)
	#include "Counter.fh"
	#if defined(SRC_STENCIL_ONLY)
		DefineTexture2D(CS, SrcStencil, __COUNTER, UINT_FMT);
	#else
		DefineTexture2D(CS, SrcStencil, __COUNTER, UINT2_FMT);
	#endif
#endif // defined(TARGET_STENCIL)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(uint2, DstOffset)
	DECL_UNIFORM(uint2, SrcOffset)
	DECL_UNIFORM(uint2, Size)
END_CBUFFER

BEGIN_COMPUTE_SHADER(8, 8, 1)
	if (any(greaterThanEqual(DISPATCH_THREAD_ID.xy, Size)))
		return;

#if defined(TARGET_DEPTH)
	RW_textureStore(DstDepth, DISPATCH_THREAD_ID.xy + DstOffset, tex2DFetch(SrcDepth, DISPATCH_THREAD_ID.xy + SrcOffset).x);
#endif // defined(TARGET_DEPTH)

#if defined(TARGET_STENCIL)
	#if defined(SRC_STENCIL_ONLY)
		RW_textureStore(DstStencil, DISPATCH_THREAD_ID.xy + DstOffset, tex2DFetch(SrcStencil, DISPATCH_THREAD_ID.xy + SrcOffset).x);
	#else
		RW_textureStore(DstStencil, DISPATCH_THREAD_ID.xy + DstOffset, tex2DFetch(SrcStencil, DISPATCH_THREAD_ID.xy + SrcOffset).y);
	#endif
#endif // defined(TARGET_STENCIL)
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#endif // defined(DST_BINDING_UAV)