#include "Common.fh"
#include "GBufferUtils.fh"

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(PS, GBuffer0, 1, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(PS, GBuffer3, 2, SRV_FMT(PROJ_GB3_RT_FMT));

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float2, CursorPosition)
	DECL_UNIFORM(float2, CursorScale)
END_CBUFFER

#define NORMAL_SIZE 0.5

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, color);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(2*CursorPosition.xy - 1, 0, 1);
	
	float2 tex_size = tex2DSize(GBuffer0, 0).xy;
	int2 frag_pos = int2(float2(CursorPosition.x, 1.0 - CursorPosition.y) * tex_size);
	float depth = tex2DFetch(DepthMap, frag_pos).x;
	float lin_depth = LinearizeDepth(depth);

	float3 norm3 = DecodeGBuffers(
		tex2DFetch(GBuffer0, frag_pos),
		broadcast4(0.0f),
		broadcast4(0.0f),
		tex2DFetch(GBuffer3, frag_pos)
	).normal;
	INTERP(color) = float3(0, 0, 1);

	float3 tangent = float3(1, 0, 0);
	tangent = normalize(tangent - norm3 * dot(norm3, tangent));
	float3 binormal = cross(norm3, tangent);
	if(VERTEX_ID <= 1)
	{
		INTERP(color) = float3(1, 0, 0);
		norm3 = tangent;
	}
	else if(VERTEX_ID <= 3)
	{
		INTERP(color) = float3(0, 1, 0);
		norm3 = binormal;
	}

	float2 tc = float2(CursorPosition.x, 1-CursorPosition.y);
	float4 V = float4(tc.x * 2 - 1, -tc.y * 2 + 1, depth, 1);
	float4 wpos = TRANSFORM(V, ViewProjectionInverse);
	wpos.xyz = wpos.xyz / wpos.w;
	wpos.w = 1.0f;

	if ((VERTEX_ID & 1u) == 1u)
	{
		float4 new_wpos = wpos + float4(norm3, 0) * NORMAL_SIZE;
		float4 projected = TRANSFORM(new_wpos, ViewProjection);
		VERT_POS = projected;
	}
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, display, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(display) = float4(INTERP(color), 1.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 7;
	PRIMITIVE_TOPOLOGY = LineList;
	SLOTS_LAYOUT = MiscGraphics;
#endif