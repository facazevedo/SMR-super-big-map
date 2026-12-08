#include "Common.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, Position)
END_CBUFFER

DefineTexture2D(PS, Cursor, 0, FLOAT4_FMT);

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	float2 screen_coord = float2((VERTEX_ID >> 1) & 1, VERTEX_ID & 1);
	INTERP(tc) = screen_coord;
	float2 cursor_pos = Position.xy + Position.zw*float2(2.0, -2.0)*screen_coord;
	VERT_POS = float4(cursor_pos, 1.0, 1);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, display, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(display) = tex2DLod(Cursor, INTERP(tc), 0, PointClampPS);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;
	WRITE_MASK = 15;
	CULL = None;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = MiscGraphics;
#endif
