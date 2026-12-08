#include "Common.fh"
#include "PrintValue.fh"

DefineTexture2D(PS, Stencil, 0, UINT2_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, MouseData)
	DECL_UNIFORM(float2, RenderTargetParams)
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, display, 0);
ENDDEF_FRAG_OUTP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
	uint value = tex2DFetch(Stencil, uint2(screen * tex2DSize(Stencil).xy)).y;

	FRAG_OUT(display) = gvec4(broadcast3(value / 255.0f));

	TPrintValueParams printValueParams;
	InitPrintValueParams(printValueParams);

	printValueParams.Position = float2(0.0, 130.0);
	printValueParams.Size = float2(110.0, 30.0);
	printValueParams.FragPos = FRAG_POS;
	printValueParams.ScreenSize = rcp(RenderTargetParams);

	uint mouseValue = tex2DFetch(Stencil, uint2(MouseData.xy)).y;
	float4 printColor = PrintValueBinary(mouseValue, uint(log2(256)), printValueParams);
	FRAG_OUT(display).rgb = lerp(FRAG_OUT(display).rgb, printColor.rgb, printColor.a);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	BLEND = False;
	WRITE_MASK = 7;
	CULL = None;
	SLOTS_LAYOUT = PostProcess;
#endif
