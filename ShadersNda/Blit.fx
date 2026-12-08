#include "Common.fh"

#if defined(BACK_BUFFER)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, SrcStart)
	DECL_UNIFORM(float2, SrcScale)
END_CBUFFER

DefineTexture2D(PS, Src, 0, FLOAT4_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, dest, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(dest) = tex2DLod(Src, mad(FRAG_POS.xy, SrcScale, SrcStart), 0, LinearClampPS);
END_FRAG_SHADER

#ifdef RENDER_STATE
	CULL = None;
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(MAIN_RT_COPY)

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(uint4, DstBox)
	DECL_UNIFORM(float2, SrcStart)
	DECL_UNIFORM(float2, SrcScale)
END_CBUFFER

DefineTexture2D(CS, Src, 0, FLOAT3_FMT);
DefineRWTexture2D(Dst, 0, FLOAT3_FMT, float_r11g11b10, NON_COHERENT);

BEGIN_COMPUTE_SHADER(32, 32, 1)
	if (all(lessThan(DISPATCH_THREAD_ID.xy, DstBox.zw)))
		RW_textureStore(Dst, int2(DstBox.xy + DISPATCH_THREAD_ID.xy), tex2DLod(Src, mad(DISPATCH_THREAD_ID.xy, SrcScale, SrcStart), 0, LinearClampCS));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#endif