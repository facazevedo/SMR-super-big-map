#include "Common.fh"
#include "PostProcCommon.fh"

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float3 base = tex2D(tex0, INTERP(tc).xy, LinearClampPS).xyz;
	float3 hsv = RgbToHsv(base);
	
	float3 out_frag = float3(1.0f, 0.0f, 1.0f);
	#ifdef PASS_DEBUG_HUE
		hsv.y = 0.6f;
		hsv.z = 0.5f;
		out_frag = HsvToRgb(hsv);
	#endif
	#ifdef PASS_DEBUG_SATURATION
		out_frag = broadcast3(hsv.y);
	#endif
	#ifdef PASS_DEBUG_LIGHTNESS
		out_frag = broadcast3(LumLinear(base));
	#endif
	FRAG_OUT(main) = float4(out_frag, 1.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 7;
	SLOTS_LAYOUT = PostProcess;
#endif