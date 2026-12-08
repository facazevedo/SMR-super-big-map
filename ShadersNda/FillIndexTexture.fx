#include "Common.fh"
#define regTerrainParams 3
#include "Terrain.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, TextureSize)
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
	DECL_VATTR_EXTRA(uint8_c1, chunk, STREAM = 1; STEP_RATE = 1);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_FLAT_INTERP(uint, chunk);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	TChunkInfo info = ChunkInfo[VATTR(chunk)];
	float2 uv = (float2(info.pos) + ProjectionToTexCoords(VATTR(pos).xy) * info.GetSize()) / TextureSize;
	VERT_POS = float4(TexToProjectionCoords(uv), 1, 1);

	INTERP(chunk) = VATTR(chunk);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(uint8_c1, output, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(output) = INTERP(chunk);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	CULL = None;
	SLOTS_LAYOUT = TerrainProcess;
#endif
