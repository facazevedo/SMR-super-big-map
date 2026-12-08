// Common_Denoiser_ValidationBlend.fx
// Blends the validation debug overlay onto the reflection texture.
#include "Common.fh"

DefineTexture2D(PS, Validation, 0, FLOAT4_FMT);   // t0

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	INTERP(tc) = VATTR(pos).xy * float2(0.5, -0.5) + 0.5;
	VERT_POS    = float4(VATTR(pos).xy, 0.0, 1.0);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float4 v = tex2DLod(Validation, INTERP(tc), 0, LinearClampPS);
	FRAG_OUT(main) = float4(v.xyz,v.w);
END_FRAG_SHADER

#ifdef RENDER_STATE
	CULL      = None;
	DEPTH     = False;
	STENCIL   = False;
	BLEND      = True;
	BLEND_SRC  = SrcAlpha;
	BLEND_DST  = InvSrcAlpha;
	BLEND_FUNC = Add;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif
