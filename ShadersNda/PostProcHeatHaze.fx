#include "Common.fh"
#include "Terrain.fh"

DefineTexture2D(PS, SceneCopyMap, 0, FLOAT4_FMT);
DefineTexture2D(PS, DepthMap, 1, FLOAT4_FMT);
DefineTexture2D(PS, TerrainHeightMap, 2, UINT_FMT);

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float4, ViewportData)
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID).xyz;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float tex_depth = GetDepth(DepthMap, INTERP(tc), LinearClampPS);		
	float linear_depth = LinearizeDepth(tex_depth);
	float3 V = INTERP(view);
	float3 wpos = linear_depth * V + EyePosWorld;
	float3 nnV = wpos.xyz - EyePosWorld;

	float terrain_height = GetTerrainHeight(wpos.xy, TEXTURE_ARG(TerrainHeightMap), PointClampPS);

	//inputs
	float haze_intensity = HeatHazeIntensity * 0.0001;
	float haze_height = HeatHazeHeightFalloff;
	float haze_size = max(HeatHazeSize * 0.5, 0.001);
	float haze_speed = HeatHazeSpeed * 0.01 / haze_size;
	float  hf = 1.0f - saturate((wpos.z - terrain_height) / haze_height);

	wpos.z = wpos.z - AnimTime * haze_speed * 100 * haze_size;
	float2 tex_haze;
	tex_haze.x = simplex_noise(wpos.xyz * 0.1 * haze_size);
	tex_haze.y = simplex_noise((wpos.xyz+100) * 0.2 * haze_size);
	tex_haze *= 0.005;


	float  haze_density = haze_intensity * max(length(nnV) - HeatHazeStartDistance + 1000, 0.0);
	haze_density *= hf * 0.5;
	if (IsSkyDepth(tex_depth)) haze_density = 0;
	
	float2 tcScene = INTERP(tc) + tex_haze.xy * saturate(haze_density);
	float4 tex_scene = tex2D( SceneCopyMap, tcScene, LinearClampPS );
	tex_scene.xyz *= Linear2Gamma(HeatHazeColorization)*2;

	FRAG_OUT(main) = tex_scene;
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = PostProcess;
#endif