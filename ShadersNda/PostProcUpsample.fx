#include "Common.fh"
#include "PostProcCommon.fh"

#if defined(PASS_UPSCALE_FMT_UNORM_R24_UINT_G8)
	#define DEPTH_FMT fmt_unorm_r24_uint_g8
#else
	#error "Unsupported depth/stencil format"
#endif

DEFINE_INTERPS
	DECL_INTERP(float2, tc); 
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_DEPTH;
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(depth) = tex2D(tex0, INTERP(tc), LinearClampPS).x;
END_FRAG_SHADER 

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = True;
	DEPTH_FUNC = Always;
	DATA_FORMAT_DS = DEPTH_FMT;

	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 0;
	SLOTS_LAYOUT = PostProcess;
#endif