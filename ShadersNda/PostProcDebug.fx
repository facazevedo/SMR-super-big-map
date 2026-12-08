#include "Common.fh"
#include "PostProcCommon.fh"
#include "PrintValue.fh"

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

#ifdef PASS_DEBUG_COLOR_PICK
	SIMPLE_RASTERIZATION
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float4 color = tex2D(tex0, screen, LinearClampPS);
		float4 color_picked = tex2D(tex0, MouseData.xy * RenderTargetParams.xy, LinearClampPS);
		
		float2 info_pos = float2(0.0, 130.0);

		// black background
		if (FRAG_POS.y > info_pos.y && FRAG_POS.y < info_pos.y + 100 && FRAG_POS.x > info_pos.x && FRAG_POS.x < info_pos.x + 110)
			color = float4(0, 0, 0, 1.0);
		// picked color
		if (FRAG_POS.y > info_pos.y && FRAG_POS.y < info_pos.y + 50 && FRAG_POS.x > info_pos.x + 110 && FRAG_POS.x < info_pos.x + 160)
			color = float4(color_picked.xyz, 1.0);
		// picked color alpha
		if (FRAG_POS.y > info_pos.y + 45 && FRAG_POS.y < info_pos.y + 100 && FRAG_POS.x > info_pos.x + 110 && FRAG_POS.x < info_pos.x + 160)
			color = float4(color_picked.www, 1.0);

		TPrintValueParams printValueParams;
		InitPrintValueParams(printValueParams);

		printValueParams.Position = info_pos;
		printValueParams.Size = float2(110.0, 25.0);
		printValueParams.FragPos = FRAG_POS;
		printValueParams.ScreenSize = rcp(RenderTargetParams);

		// color values
		printValueParams.FontColor = float4(1.0, 0.0, 0.0, 1.0);
		color += PrintValueFloat(color_picked.r, 1.0, 6.0, printValueParams);

		printValueParams.Position.y += printValueParams.Size.y;
		printValueParams.FontColor = float4(0.0, 1.0, 0.0, 1.0);
		color += PrintValueFloat(color_picked.g, 1.0, 6.0, printValueParams);

		printValueParams.Position.y += printValueParams.Size.y;
		printValueParams.FontColor = float4(0.0, 0.0, 1.0, 1.0);
		color += PrintValueFloat(color_picked.b, 1.0, 6.0, printValueParams);

		printValueParams.Position.y += printValueParams.Size.y;
		printValueParams.FontColor = float4(1.0, 1.0, 1.0, 1.0);
		color += PrintValueFloat(color_picked.a, 1.0, 6.0, printValueParams);

		FRAG_OUT(main) = color;
	END_FRAG_SHADER
#endif

#ifdef PASS_DEBUG_CHROMA_KEY
	SIMPLE_RASTERIZATION
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float4 scr_color = tex2D(tex0, screen, LinearClampPS);
		float  depth = tex2D(tex1, screen, LinearClampPS).x;
		float4 dst_color = scr_color;
		if (depth < 0.00001f)
		{
			dst_color = float4(0.0, 1.0, 0.0, 1.0);
		}
		FRAG_OUT(main) = dst_color;
	END_FRAG_SHADER
#endif

