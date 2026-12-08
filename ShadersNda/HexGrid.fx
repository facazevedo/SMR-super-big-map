#include "Common.fh"
#include "DL_Mesh.fh"
#include "AtmosphereCommon.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(matrix, World)
	DECL_UNIFORM(float4, GlowColor)
	DECL_UNIFORM(float4, SolidColor)
	DECL_UNIFORM(float, Radius)
END_CBUFFER

DefineTexture2D(PS, DepthMap, regDepthMap, FLOAT_FMT);
DefineTexture2D(PS, GBuffer3, regGBuffer3, SRV_FMT(PROJ_GB3_RT_FMT));

DefineTexture2D(VS, ExtinctionLUT_VS, regExtinctionLUT_VS, FLOAT3_FMT);
DefineTexture3D(VS, ScatteringLUT_VS, regScatteringLUT_VS, FLOAT3_FMT);

DEFINE_VERT_INP
	DECL_VATTR(float32_c3, pos);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, view);
	DECL_INTERP(TAerialPerspective, aerial_perspective);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	float4 wpos = TRANSFORM(VERT_POS, World);
	INTERP(view) = wpos.xyz - EyePosWorld;
	INTERP(aerial_perspective) = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS, VERT_POS, normalize(INTERP(view))
	);
	VERT_POS = TRANSFORM(wpos, ViewProjection);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

#define BUILD_GRID_HEIGHT 3.0f
#define BUILD_GRID_TAPS 3

float pattern(float2 pos, float2 width)
{
	pos = pos / GRID_SPACING + float2(0.435, 0.5);
	width /= (GRID_SPACING * (BUILD_GRID_TAPS - 1));
	pos.x   *= 0.57735 * 2.0;
	width.x *= 0.57735 * 2.0;
	
	float alpha = 0.0;
	UNROLL_LOOP
	for (int step_x = 0; step_x < BUILD_GRID_TAPS; ++step_x, pos.x += width.x)
	{
		float2 tap = float2(pos.x, pos.y + mod(floor(pos.x), 2.0) * 0.5);
		UNROLL_LOOP
		for (int step_y = 0; step_y < BUILD_GRID_TAPS; ++step_y, tap.y += width.y)
		{
			float2 xy = tap;
			xy = abs(frac(xy) - 0.5);
			alpha += abs(max(xy.x * 1.5 + xy.y, xy.y * 2.0) - 1.0);
		}
	}
	return alpha / Square(BUILD_GRID_TAPS);
}

BEGIN_FRAG_SHADER
	float linear_depth = FetchSceneLinearDepth(DepthMap, int2(FRAG_POS));

	float3 V = -normalize(INTERP(view));
	float3 nnV = V / dot(V, EyeAt) * linear_depth;
	float3 wpos = EyePosWorld + nnV;
	float3 vector_from_cursor = wpos - TRANSFORM(float4(0, 0, 0, 1), World).xyz;
	float distance_from_cursor = length(vector_from_cursor.xy);
	vector_from_cursor.z = abs(vector_from_cursor.z);

	FRAG_OUT(main) = broadcast4(0.0);
	if (length(distance_from_cursor) < Radius && vector_from_cursor.z <= BUILD_GRID_HEIGHT) {
		float2 width = min(fwidth(wpos.xy), float2(GRID_SPACING, GRID_SPACING));
		float alpha = pattern(wpos.yx, width.yx);

		float glow = max(0.45 - alpha, 0.0) / 0.8 + 0.4;
		glow = smoothstep(1, 0, distance_from_cursor / Radius) * Square(glow);

		float gridAlpha = max(step(alpha, clamp(linear_depth / 7000, 0.03f, 0.2f)) * SolidColor.w * (1.0 - linear_depth / 1200), 0.0f);
		float3 grid = lerp(GlowColor.xyz, SolidColor.xyz, gridAlpha);
		
		float alphaMod = max(1.0f - (2 * distance_from_cursor) / Radius - vector_from_cursor.z / BUILD_GRID_HEIGHT, 0.0f);

		FRAG_OUT(main).xyz = grid * INTERP(aerial_perspective).Extinction + INTERP(aerial_perspective).Scattering;
		FRAG_OUT(main).a = glow * GlowColor.w * alphaMod;
	}
END_FRAG_SHADER

#ifdef RENDER_STATE
	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	BLEND_FUNC = Add;
	WRITE_MASK = 15;

	STENCIL = True;
	STENCIL_READ_MASK = 0x0E;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = GreaterOrEqual;
	STENCIL_REF = 2; // Terrain decal group
	STENCIL_PASS = Keep;
	STENCIL_DFAIL = Keep;

	CULL = CULL_MODE;
	PRIMITIVE_TOPOLOGY = TOPOLOGY_TYPE;

	DEPTH = True;
	DEPTH_FUNC = D_FUNC_INV;
	DEPTH_WRITE = False;

	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Object;
#endif
