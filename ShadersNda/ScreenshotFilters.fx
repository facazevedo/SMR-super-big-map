#include "Common.fh"

#if defined(FLOAT_TARGET)
	#define TARGET_FMT float32_c4
#else
	#define TARGET_FMT PROJ_BACK_BUFFER_FMT
#endif

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(float2, SrcRectOffset)
	DECL_UNIFORM(float2, SrcRectSize)
	DECL_UNIFORM(float, ColorScale)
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
	DECL_FO_RT(TARGET_FMT, Dst, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float2 srcSize = tex2DSize(Src, 0).xy;
	float2 uvInRect = FRAG_POS * RenderTargetParams;
	
	float2 screen = (SrcRectOffset + uvInRect * SrcRectSize) / srcSize;
	float2 kernelSize = max(SrcRectSize * RenderTargetParams, 1.0f);

	float samplesCount = 0;
	float4 result = broadcast4(0.0f);

	float2 pixelSize = rcp(srcSize);
	for (float x = 0; x < kernelSize.x; x += 2.0f) 
	{
		for (float y = 0; y < kernelSize.y; y += 2.0f)
		{
			float2 uv = screen + float2(x, y) * pixelSize;
			result += tex2DLod(Src, uv, 0, LinearClampPS);
			samplesCount++;
		}
	}

	FRAG_OUT(Dst).rgb = ColorScale * result.xyz / samplesCount;
	FRAG_OUT(Dst).a = 1.0;
END_FRAG_SHADER

#ifdef RENDER_STATE
	CULL = None;
	DEPTH = False;
	STENCIL = False;
	#if defined(ADDITIVE)
		BLEND = True;
		BLEND_SRC = One;
		BLEND_DST = One;
		BLEND_FUNC = Add;
	#else
		BLEND = False;
	#endif
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif // defined(RENDER_STATE)

