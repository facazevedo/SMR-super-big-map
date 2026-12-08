#include "Common.fh"

#ifdef COLOR_SHADOWTEX
	#define SHADOW
	#include "Shadow.fh"
#endif

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(matrix, WorldViewProjection)
	DECL_UNIFORM(uint4, Swizzle)
END_CBUFFER

#if !defined(COLOR_SHADOWTEX)
	DefineTexture2D(PS, DiffuseMap, 0, FLOAT4_FMT);
#endif

#ifdef COLOR_OUTLINE
	#define TEX0 1
#endif

DEFINE_VERT_INP
	DECL_VATTR(float32_c3, pos);
	#ifdef DIFFUSE
		DECL_VATTR(unorm8_c4, col);
	#endif
	#ifdef TEX0
		DECL_VATTR(float32_c2, tex);
	#endif
ENDDEF_VERT_INP

DEFINE_INTERPS
    #ifdef DIFFUSE 
		DECL_INTERP(float4, col);
	#endif
	#if TEX0
		DECL_INTERP(float2, tex0);
	#endif
ENDDEF_INTERPS

void ApplyZFightingBias(inout float4 clip_pos)
{
	#if defined(Z_FIGHTING_BIAS)
		clip_pos.z += 0.1 * rcp(DepthLinearization.x * (clip_pos.w + 0.1));
	#endif
}

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	#if !defined(PPSPACE)
		VERT_POS = TRANSFORM(VERT_POS, WorldViewProjection);
		ApplyZFightingBias(VERT_POS);
	#endif

	#ifdef DIFFUSE
		INTERP(col) = VATTR(col);
	#endif
	#if TEX0
		INTERP(tex0) = VATTR(tex);
	#endif
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, final, 0);
	#if defined(MOTION_DATA) && !defined(PP_SPACE)
		DECL_FO_RT(unorm8_c1, reactive_mask, 2);
	#endif
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float4 diff = float4(1,1,1,1);
	float4 tex0 = float4(1,1,1,1);
	float4 color;
	
	#ifdef DIFFUSE
		diff = INTERP(col);
	#endif
	#if TEX0 && !COLOR_OUTLINE && !defined(COLOR_SHADOWTEX)
		tex0 = tex2D(DiffuseMap, INTERP(tex0), PointClampPS);
	#endif
	
	#ifdef SWIZZLE
		float4 tmp = tex0; 
		tex0 = broadcast4(0.0f);
		UNROLL_LOOP
		for (uint c = 0; c < SWIZZLE; ++c)
			tex0[c] = tmp[Swizzle[c]];
	#endif
	
	#if defined(COLOR_TEX) // use texture only
		color.xyz = tex0.xyz;
	#elif defined(COLOR_DIFF) // use diffuse only
		color.xyz = diff.xyz;
	#elif defined(COLOR_OUTLINE)
		float outline = min(INTERP(tex0).x, INTERP(tex0).y, 1.0f - INTERP(tex0).x - INTERP(tex0).y);
		color.xyz = diff.xyz + saturate(1-100*outline);
	#elif defined(COLOR_DEPTHTEX)
		float depth = GetDepth(DiffuseMap, INTERP(tex0), PointClampPS);
		color.xyz = 0.01/(1.01-depth);
	#elif defined(COLOR_DEPTHTEX1)
		float depth = GetDepth(DiffuseMap, INTERP(tex0), PointClampPS);
		color.xyz = depth;
	#elif defined(COLOR_SHADOWTEX)

	// binary search of the shadow exact depth
		float4 tc = float4( INTERP(tex0), 0.5, 1 );
		float step = 0.25;
		for( int i=0; i<12; ++i ) {
			float r = GetShadow( tc, SAMPLER(DiffuseMap) );
			tc.z += -step + r*step*2.0;
			step *= 0.5;
		}
		color.xyz = tc.zzz;

	#elif defined(COLOR_PACKEDMATERIAL) || defined(COLOR_PACKEDGLOSS) || defined(COLOR_ENCODEDNORMAL)

		float3 N;
		int material;
		float4 gloss;
		DecodeGBuffer0( tex0, N, gloss, material );

		#if COLOR_ENCODEDNORMAL
			color.xyz = N*0.5+0.5;
	
		#elif COLOR_PACKEDMATERIAL
			color.xyz = GetMaterialColor( material );
		#else
			color.xyz = gloss.xyz;
		#endif

	#elif defined(COLOR_STENCIL)
		color.xyz = diff.xyz;

	#elif defined(ALPHA_MODULATE)

		color.xyz = diff.xyz * tex0.xyz;
	#endif
	
	#if defined(ALPHA_TEX)
		color.w = tex0.w;
	#elif defined(ALPHA_DIFF)
		color.w = diff.w;
	#elif defined(ALPHA_MODULATE)
		color.w = diff.w * tex0.w;
	#endif
	
	FRAG_OUT(final) = color;

	#if defined(MOTION_DATA) && !defined(PP_SPACE)
		FRAG_OUT(reactive_mask) = gvec4(FRAG_OUT(final).a * UIMotionReactivity);
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
  	#if defined(Z_ENABLE)
		DEPTH_FUNC = D_FUNC;
	#else
		DEPTH_FUNC = Always;
	#endif
  	#if defined(Z_WRITE)
		DEPTH_WRITE = True;
	#else
		DEPTH_WRITE = False;
	#endif
	#if defined(Z_FIGHTING_BIAS)
		DEPTH_BIAS_CLAMP = -0.01;
		DEPTH_BIAS_SLOPE = -3.0;
		DEPTH_BIAS_OFFSET = 0.0;
	#endif
	#if defined(ALPHA_BLEND)
		BLEND = TRUE;
		BLEND_SRC = SrcAlpha;
		BLEND_DST = InvSrcAlpha;
		BLEND_FUNC = Add;
	#else
		BLEND = False;
	#endif
	#if defined(MOTION_DATA) && !defined(PP_SPACE)
		BLEND_RT2 = TRUE;
		BLEND_SRC_RT2 = One;
		BLEND_DST_RT2 = One;
		BLEND_FUNC_RT2 = Add;
		WRITE_MASK_RT2 = 1;
	#endif

	WRITE_MASK = 7;
	CULL = CULL_MODE;
	PRIMITIVE_TOPOLOGY = TOPOLOGY_TYPE;
	FRONT_FACE = CCW;
	SLOTS_LAYOUT = MiscGraphics;
#endif