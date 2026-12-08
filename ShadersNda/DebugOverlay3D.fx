#include "Common.fh"
#include "GBufferUtils.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float3, MapScale)
	DECL_UNIFORM(float, ColorAlpha)
	DECL_UNIFORM(float3, Offset)
	DECL_UNIFORM(float, TileSize)
	DECL_UNIFORM(int3, Size)
END_CBUFFER

DefineTexture3D(PS, TextureIndex  , 0, FLOAT_FMT);
DefineTexture2D(PS, TexturePalette, 1, FLOAT4_FMT);
DefineTexture2D(PS, DepthMap , 2, FLOAT_FMT);
DefineTexture2D(PS, GBuffer1 , 3, SRV_FMT(PROJ_GB1_RT_FMT));
DefineTexture2D(PS, GBuffer3 , 4, SRV_FMT(PROJ_GB3_RT_FMT));

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float linear_depth = LinearizeDepth(tex2DFetch(DepthMap, int2(FRAG_POS)).x);
	float3 V = INTERP(view);
	float3 wpos = linear_depth * V + EyePosWorld;
	wpos.z += 0.01;

	MaterialData materialData = DecodeGBuffers(
		broadcast4(0.0f),
		tex2DFetch(GBuffer1, int2(FRAG_POS)),
		broadcast4(0.0f),
		tex2DFetch(GBuffer3, int2(FRAG_POS))
	);
	if (materialData.is_terrain || materialData.geometry_normal.z < 0.9f)
		DISCARD;

	float3 map_offset = wpos.xyz - Offset.xyz;
	float tile_border = linear_depth < 30 ? 0.020f : 0.0f;
	if ( TileSize > 0 && (map_offset.x % TileSize < tile_border || map_offset.y % TileSize < tile_border) )
		DISCARD;

	float3 tc = map_offset * MapScale;
	if (any(lessThan(tc, float3(0.0f, 0.0f, 0.0f))) || any(greaterThan(tc, float3(1.0f, 1.0f, 1.0f))))
		DISCARD;

	float index = tex3D(TextureIndex, tc, PointClampPS).x;
	float2 uv = float2(floor(index * 256) / 256 + 0.5 / 256, 0.5);
	float4 color = tex2D(TexturePalette, uv, PointClampPS).xyzw;
	color.w *= ColorAlpha;

	FRAG_OUT(main) = color;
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
	SLOTS_LAYOUT = MiscGraphics;
#endif




