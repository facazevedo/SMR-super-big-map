#include "Common.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(matrix, WorldViewProjection)
	DECL_UNIFORM(float, BarLimit)
	DECL_UNIFORM(float, BarColor)
END_CBUFFER

DEFINE_VERT_INP
	DECL_VATTR(sint16_c2, pos);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float, coord);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = TRANSFORM(float4(VATTR(pos), 0.0f, 1.0f), WorldViewProjection); 
	INTERP(coord) = BarColor + (1.0 - 2.0*BarColor)*VATTR(pos).x;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, color, 0);
ENDDEF_FRAG_OUTP

#define CPU_COLOR float3(0, 0, 1)
#define GPU_COLOR float3(1, 0, 0)

BEGIN_FRAG_SHADER
	FRAG_OUT(color).xyz = lerp(GPU_COLOR, CPU_COLOR, step(INTERP(coord), BarLimit));
	FRAG_OUT(color).w = 1.0;
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 7;
	PRIMITIVE_TOPOLOGY = TriangleStrip;
	SLOTS_LAYOUT = MiscGraphics;
#endif