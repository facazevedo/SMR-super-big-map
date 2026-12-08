#include "Common.fh"
#include "GBufferUtils.fh"
#include "PostProcCommon.fh"

// ---------------------------------------------------------------------------
// DOWNSAMPLE
// ---------------------------------------------------------------------------

#if defined(PASS_DOWN_4X) || defined(PASS_DOWN_4X_MAX)
	DEFINE_INTERPS
		DECL_INTERP(float4, off);
	ENDDEF_INTERPS
	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		float2 screen = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		INTERP(off) = screen.xyxy + float4((-1.0/4.0)*RenderTargetParams.x, (-1.0/4.0)*RenderTargetParams.y, (1.0/4.0)*RenderTargetParams.x, (1.0/4.0)*RenderTargetParams.y);
	END_VERT_SHADER
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	#ifdef PASS_DOWN_4X
		BEGIN_FRAG_SHADER
			float4 offsets = float4(INTERP(off).xy, min(INTERP(off).zw, ViewportData.zw));
			float4 t0 = tex2D(tex0, offsets.xy, LinearClampPS);
			float4 t1 = tex2D(tex0, offsets.zw, LinearClampPS);
			float4 t2 = tex2D(tex0, offsets.zy, LinearClampPS);
			float4 t3 = tex2D(tex0, offsets.xw, LinearClampPS);
			FRAG_OUT(main) = ( 0.25 * ( t0 + t1 + t2 + t3 ));
		END_FRAG_SHADER
	#else
		BEGIN_FRAG_SHADER
			float4 c1 = tex2D(tex0, INTERP(tc).xy, LinearClampPS);
			float4 c2 = tex2D(tex0, INTERP(tc).xw, LinearClampPS);
			float4 c12 = max(c1, c2);
			float4 c3 = tex2D(tex0, INTERP(tc).zy, LinearClampPS);
			float4 c4 = tex2D(tex0, INTERP(tc).zw, LinearClampPS);
			float4 c34 = max(c3, c4);
			FRAG_OUT(main) = max(c12, c34);
		END_FRAG_SHADER
	#endif
#endif



// ---------------------------------------------------------------------------
// GAUSSIAN 9-TAP
// ---------------------------------------------------------------------------

#if defined(PASS_HGAUSS9) || defined(PASS_VGAUSS9)
	DEFINE_INTERPS
		DECL_INTERP(float2, tc); 
		DECL_INTERP(float4, off);
	ENDDEF_INTERPS
	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		#ifdef HGAUSS9
			INTERP(off) = INTERP(tc).xxxx + float4(-1.3752*RenderTargetParams.x, -3.2326*RenderTargetParams.x, 1.3752*RenderTargetParams.x, 3.2326*RenderTargetParams.x);
		#else
			INTERP(off) = INTERP(tc).yyyy + float4(-1.3752*RenderTargetParams.y, -3.2326*RenderTargetParams.y, 1.3752*RenderTargetParams.y, 3.2326*RenderTargetParams.y);
		#endif
	END_VERT_SHADER
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		FRAG_OUT(main) =
		// PLEASE KEEP YOUR FILTHY HANDS OFF THESE COEFFICIENTS!
		// this is a 9-tap gaussian filter and these are it's coefficients; they are not random numbers that can be 'tweaked' or played with.
		// you can NOT improve anything by changing them, you can only degrade the filter quality.
		// if you need a different filter, write it separately.
		// the same goes to the coefficients in the vertex shader which are closely related to these.
		#ifdef HGAUSS9
			0.0662 * tex2D(tex0, float2(INTERP(off).x, INTERP(tc).y), LinearClampPS) +
			0.3166 * tex2D(tex0, float2(INTERP(off).y, INTERP(tc).y), LinearClampPS) +
			0.2344 * tex2D(tex0, INTERP(tc), LinearClampPS) +
			0.3166 * tex2D(tex0, float2(min(INTERP(off).z, ViewportData.z), INTERP(tc).y), LinearClampPS) +
			0.0662 * tex2D(tex0, float2(min(INTERP(off).w, ViewportData.z), INTERP(tc).y), LinearClampPS);
		#else
			0.0662 * tex2D(tex0, float2(INTERP(tc).x, INTERP(off).x), LinearClampPS) +
			0.3166 * tex2D(tex0, float2(INTERP(tc).x, INTERP(off).y), LinearClampPS) +
			0.2344 * tex2D(tex0, INTERP(tc), LinearClampPS) +
			0.3166 * tex2D(tex0, float2(INTERP(tc).x, min(INTERP(off).z, ViewportData.w)), LinearClampPS) +
			0.0662 * tex2D(tex0, float2(INTERP(tc).x, min(INTERP(off).w, ViewportData.w)), LinearClampPS);
		#endif
	END_FRAG_SHADER 
#endif



// ---------------------------------------------------------------------------
// GAUSSIAN 9-TAP - this pass assumes that the source (texture) and the destination (render target) are of the same size
// ---------------------------------------------------------------------------


#if defined(PASS_SQGAUSS9) || defined(PASS_SQGAUSS9_COC)
	SIMPLE_RASTERIZATION
	DEFINE_FRAG_OUTP
	#if defined(PASS_SQGAUSS9_COC)
		DECL_FO_RT(unorm8_c1, main, 0);
	#else
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	#endif
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		const float A = 0.0662;
		const float B = 0.3166;
		const float C = 0.2344;

		float2 offx1 = float2(1.3752*RenderTargetParams.x, 0);
		float2 offx2 = float2(3.2326*RenderTargetParams.x, 0);
		float2 offy1 = float2(0, 1.3752*RenderTargetParams.y);
		float2 offy2 = float2(0, 3.2326*RenderTargetParams.y);

		float rLim = ViewportData.z - RenderTargetParams.x;
		float dLim = ViewportData.w - RenderTargetParams.y;

		float4 ret = float4(0,0,0,0);	
		float2 xy = screen - offy2;
		ret += A * (
				A * tex2D(tex0, xy - offx2, LinearClampPS) +
				B * tex2D(tex0, xy - offx1, LinearClampPS) +
				C * tex2D(tex0, xy        , LinearClampPS) +
				B * tex2D(tex0, float2(min(xy.x + offx1.x, rLim), xy.y), LinearClampPS) +
				A * tex2D(tex0, float2(min(xy.x + offx2.x, rLim), xy.y), LinearClampPS) );
		xy = screen - offy1;
		ret += B * (
				A * tex2D(tex0, xy - offx2, LinearClampPS) +
				B * tex2D(tex0, xy - offx1, LinearClampPS) +
				C * tex2D(tex0, xy        , LinearClampPS) +
				B * tex2D(tex0, float2(min(xy.x + offx1.x, rLim), xy.y), LinearClampPS) +
				A * tex2D(tex0, float2(min(xy.x + offx2.x, rLim), xy.y), LinearClampPS) );
		xy = screen;
		ret += C * (
				A * tex2D(tex0, xy - offx2, LinearClampPS) +
				B * tex2D(tex0, xy - offx1, LinearClampPS) +
				C * tex2D(tex0, xy        , LinearClampPS) +
				B * tex2D(tex0, float2(min(xy.x + offx1.x, rLim), xy.y), LinearClampPS) +
				A * tex2D(tex0, float2(min(xy.x + offx2.x, rLim), xy.y), LinearClampPS) );
		xy.y = min(screen.y + offy1.y, dLim);
		ret += B * (
				A * tex2D(tex0, xy - offx2, LinearClampPS) +
				B * tex2D(tex0, xy - offx1, LinearClampPS) +
				C * tex2D(tex0, xy        , LinearClampPS) +
				B * tex2D(tex0, float2(min(xy.x + offx1.x, rLim), xy.y), LinearClampPS) +
				A * tex2D(tex0, float2(min(xy.x + offx2.x, rLim), xy.y), LinearClampPS) );
		xy.y = min(screen.y + offy2.y, dLim);
		ret += A * (
				A * tex2D(tex0, xy - offx2, LinearClampPS) +
				B * tex2D(tex0, xy - offx1, LinearClampPS) +
				C * tex2D(tex0, xy        , LinearClampPS) +
				B * tex2D(tex0, float2(min(xy.x + offx1.x, rLim), xy.y), LinearClampPS) +
				A * tex2D(tex0, float2(min(xy.x + offx2.x, rLim), xy.y), LinearClampPS) );
		
		FRAG_OUT(main) = ret;
	END_FRAG_SHADER
#endif



// ---------------------------------------------------------------------------
// GAUSSIAN 5-TAP  0.0826 0.2432 0.3484 0.2432 0.0826
// ---------------------------------------------------------------------------

#if defined(PASS_HGAUSS) || defined(PASS_VGAUSS)
	#ifdef PASS_HGAUSS
		#define H_OR_V(x, y) x 
	#else
		#define H_OR_V(x, y) y 
	#endif
	DEFINE_INTERPS
		DECL_INTERP(float4, off);
	ENDDEF_INTERPS
	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(off).xy = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		INTERP(off).zw = H_OR_V(INTERP(off).xx, INTERP(off).yy) + float2(-1.2535, 1.2535)*H_OR_V(RenderTargetParams.x, RenderTargetParams.y);
	END_VERT_SHADER
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float4 offsets = float4(INTERP(off).xyz, min(INTERP(off).w, H_OR_V(ViewportData.z, ViewportData.w)));
		FRAG_OUT(main) =
			0.3258 * tex2D(tex0, H_OR_V(offsets.zy, offsets.xz), LinearClampPS) +
			0.3484 * tex2D(tex0, offsets.xy, LinearClampPS) +
			0.3258 * tex2D(tex0, H_OR_V(offsets.wy, offsets.xw, LinearClampPS));
	END_FRAG_SHADER
#endif



// ---------------------------------------------------------------------------
// Square single pass gauss filter
// ---------------------------------------------------------------------------

#ifdef PASS_SQGAUSS
	SIMPLE_RASTERIZATION
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float A = 0.3258;
		float B = 0.3484;
		float offx = 1.2535*RenderTargetParams.x;
		float offy = 1.2535*RenderTargetParams.y;
		float2 xy = screen - float2(offx, offy);
		
		float4
		ret  = A * tex2D(tex0, xy, LinearClampPS); xy.x += offx;
		ret += B * tex2D(tex0, xy, LinearClampPS); xy.x  = min(xy.x + offx, ViewportData.z - RenderTargetParams.x);
		ret += A * tex2D(tex0, xy, LinearClampPS); xy.y += offy;
		ret += B * tex2D(tex0, xy, LinearClampPS); xy.y  = min(xy.y + offy, ViewportData.w - RenderTargetParams.y);
		ret += A * tex2D(tex0, xy, LinearClampPS); xy.x -= offx;
		ret += B * tex2D(tex0, xy, LinearClampPS); xy.x -= offx;
		ret += A * tex2D(tex0, xy, LinearClampPS); xy.y -= offy;
		ret += B * tex2D(tex0, xy, LinearClampPS); xy.x += offx;
		ret = ret * A;
		ret += B * B * tex2D(tex0, xy, LinearClampPS);
		FRAG_OUT(main) = ret;
	END_FRAG_SHADER
#endif



// ---------------------------------------------------------------------------
// COC + downsample 4x
// ---------------------------------------------------------------------------

#ifdef PASS_COC_DOWN_4X

	DEFINE_INTERPS
		DECL_INTERP(float4, off);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(off).xy = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		INTERP(off) = INTERP(off).xyxy + float4((-1.0/4.0)*RenderTargetParams.x, (-1.0/4.0)*RenderTargetParams.y, (1.0/4.0)*RenderTargetParams.x, (1.0/4.0)*RenderTargetParams.y);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(unorm8_c1, main, 0);
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float4 offsets = float4(INTERP(off).xy, min(INTERP(off).zw, ViewportData.zw));
		float s = saturate( DOFNear.x * GetLinearDepth(tex0, offsets.xy, LinearClampPS) + DOFNear.y );
		s += saturate( DOFNear.x * GetLinearDepth(tex0, offsets.xw, LinearClampPS) + DOFNear.y );
		s += saturate( DOFNear.x * GetLinearDepth(tex0, offsets.zy, LinearClampPS) + DOFNear.y );
		s += saturate( DOFNear.x * GetLinearDepth(tex0, offsets.zw, LinearClampPS) + DOFNear.y );
		FRAG_OUT(main) = gvec4(0.25 * s * DOFNear.z);
	END_FRAG_SHADER

#endif



// ---------------------------------------------------------------------------
// Circle of confussionw
// ---------------------------------------------------------------------------

#ifdef PASS_COC_MAX
	SIMPLE_RASTERIZATION
	DEFINE_FRAG_OUTP
		DECL_FO_RT(unorm8_c1, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float coc = tex2D(tex0, screen, LinearClampPS).x;
		float coc_blurred = tex2D(tex1, screen, LinearClampPS).x;
		FRAG_OUT(main) = gvec4(2 * max(coc, coc_blurred) - coc);
	END_FRAG_SHADER
#endif

// ---------------------------------------------------------------------------
// DOF
// ---------------------------------------------------------------------------

#if defined(PASS_DOF_APPLY)

	SIMPLE_RASTERIZATION
	
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP

	float3 SmallBlur(float2 tc)
	{
		float4 posX = tc.xxxx + RenderTargetParams.xxxx * float4(1.5, 0.5, -1.5, -0.5);
		posX.xy = min(posX.xy, ViewportData.zw);
		float4 posY = tc.yyyy + RenderTargetParams.yyyy * float4(1.5, 0.5, -1.5, -0.5);
		posY.xy = min(posY.xy, ViewportData.zw);

		float3 result = float3(0,0,0);
		result += tex2D( tex0, float2(posX.y, posY.z), LinearClampPS).xyz;
		result += tex2D( tex0, float2(posX.z, posY.w), LinearClampPS).xyz;
		result += tex2D( tex0, float2(posX.w, posY.x), LinearClampPS).xyz;
		result += tex2D( tex0, float2(posX.x, posY.y), LinearClampPS).xyz;
		return result*4/17.0f;
	}

	/*
		todo:
		- predication for near field
		- merge buffers with bloom
		- screen-space kernel widths?
	*/

	// DOF effect courtesy of http://http.developer.nvidia.com/GPUGems3/gpugems3_ch28.html
	float COC( float depth, float4 params )
	{
		return saturate( params.x * depth + params.y ) * params.z;
	}

	float4 DOF_Apply_ps( float2 tc )
	{
		float3 none = tex2D(tex0, tc, LinearClampPS).xyz;
		float3 small = SmallBlur(tc);
		float3 medium = tex2D(tex1, tc, LinearClampPS).xyz;
		float3 heavy = tex2D(tex2, tc, LinearClampPS).xyz;
		float coc_cod = tex2D(tex3, tc, LinearClampPS).x;
		float linear_depth = GetLinearDepth(tex4, tc, LinearClampPS);
	
		float coc = max(coc_cod, COC(linear_depth, DOFFar));
	
		float d0 = 0.5f;
		float d1 = 0.25f;
		float d2 = 0.25f;
	
		float4 weights = saturate(coc * float4( -1/d0, -1/d1, -1/d2, 1/d2 ) + float4( 1, (1-d2)/d1, 1/d2, (d2-1)/d2) );
		weights.yz = min( weights.yz, 1-weights.xy);
	
		float3 color = weights.y * small + weights.z * medium + weights.w * heavy;
		float alpha = dot( weights.yzw, float3(16.0/17, 1, 1) );
	
		return float4(lerp(none + color, color, alpha), 0);
	}

	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		FRAG_OUT(main) = DOF_Apply_ps(screen);
	END_FRAG_SHADER

#endif


// ---------------------------------------------------------------------------
// Editor Grid fx
// ---------------------------------------------------------------------------

#if defined(PASS_SQUARE_GRID) || defined(PASS_GRID45) || defined(PASS_HEXGRID) || defined(PASS_ISOLINES) || defined(PASS_ISOLINES2)

	#define DepthTexture tex0
	
	DEFINE_INTERPS
		DECL_INTERP(float3, view);
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(view) = TransformScreenToWorldView(VERTEX_ID).xyz;
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
		#if defined(MOTION_DATA)
			DECL_FO_RT(unorm8_c1, reactive_mask, 1);
		#endif
	ENDDEF_FRAG_OUTP
	
	BEGIN_FRAG_SHADER
		float depth = tex2DFetch(DepthTexture, int2(FRAG_POS)).x;
		if (IsSkyDepth(depth))
			DISCARD;

		float3 V = INTERP(view);
		float linear_depth = LinearizeDepth(depth);
		float3 wpos = linear_depth * V + EyePosWorld;
		float alpha = 0.0f;
		float multiplier = 1.0f;

#if defined(PASS_SQUARE_GRID)
		float2 terrain_size = GridParams.xy;
		float square_size = GridParams.w;
		float line_thickness = GridParams.z;

		float2 pos_in_grid = wpos.xy - GridBox.xy;

		MaterialData material_data = DecodeGBuffers(
			tex2DFetch(tex2, int2(FRAG_POS)),
			tex2DFetch(tex1, int2(FRAG_POS)),
			broadcast4(0.0f),
			0u
		);
		

		float2 size = min(GridBox.zw, terrain_size.xy - GridBox.xy) - GridBox.xy;
		if ( pos_in_grid.x < 0.0f || pos_in_grid.y < 0.0f || pos_in_grid.x > size.x || pos_in_grid.y > size.y )
		{
			multiplier = 0.0f;
		}

		wpos.xy = pos_in_grid.xy / square_size;
		float2 width = fwidth(wpos.xy);
		float alpha_x = AAStripe(wpos.x, width.x, line_thickness, 1.0f);
		float alpha_y = AAStripe(wpos.y, width.y, line_thickness, 1.0f);

		if (abs(material_data.normal.z) < 0.05f) {
			if(abs(material_data.normal.x) > 0.95f && alpha_x > 0.5f)
				alpha_x = 0.0f;
			if(abs(material_data.normal.y) > 0.95f && alpha_y > 0.5f)
				alpha_y = 0.0f;
		}
		
		alpha = max(alpha_x, alpha_y);
#elif defined(PASS_GRID45)
		float square_size = GridParams.w;
		float line_thickness = GridParams.z;

		wpos.xy -= GridParams.xy * 0.5f;
		wpos.xy -= square_size * 0.5f;
		float2 rot_wpos = float2(wpos.x * cos(PI_4) - wpos.y * sin(PI_4),
		                         wpos.x * sin(PI_4) + wpos.y * cos(PI_4));
		rot_wpos.xy = rot_wpos.xy / square_size - 0.5f;
		alpha = AAStripe(rot_wpos.xy, fwidth(rot_wpos.xy), line_thickness, 1.0f);

#elif defined(PASS_HEXGRID)

		wpos.xy = wpos.xy / GRID_SPACING;

		float taps = 4.0f;
		float2 width = fwidth(wpos.xy) / taps;
		
		UNROLL_LOOP
		for (float tap_x = 0; tap_x < taps; ++tap_x)
		{
			UNROLL_LOOP
			for (float tap_y = 0; tap_y < taps; ++tap_y)
			{
				alpha += HexPattern(wpos.xy + width.xy * float2(tap_x, tap_y), 0.08f);
			}
		}

		alpha /= Square(taps);

#elif defined(PASS_ISOLINES) || defined(PASS_ISOLINES2)
		MaterialData material_data = DecodeGBuffers(
			broadcast4(0.0f),
			tex2DFetch(tex1, int2(FRAG_POS)),
			broadcast4(0.0f),
			0u
		);
		float2 terrain_size = GridParams.xy;
		float2 pos_in_grid = wpos.xy - GridBox.xy;
		float2 size = min(GridBox.zw, terrain_size.xy - GridBox.xy) - GridBox.xy;
		if ( !material_data.is_terrain || pos_in_grid.x < 0.0f || pos_in_grid.y < 0.0f || pos_in_grid.x > size.x || pos_in_grid.y > size.y )
			multiplier = 0.0f;

		wpos.z = wpos.z / GridIsolineDeltaZ;

#	if defined(PASS_ISOLINES2)
		float line_thickness = fwidth(wpos.z);
#	else
		float line_thickness = GridParams.z;
#	endif
		alpha = AAStripe(wpos.z, fwidth(wpos.z), line_thickness, 1.0f);
#endif

		FRAG_OUT(main) = float4( 1, 1, 1, multiplier * alpha);

		#if defined(MOTION_DATA)
			FRAG_OUT(reactive_mask) = gvec4(FRAG_OUT(main).a * UIMotionReactivity);
		#endif
	END_FRAG_SHADER
	
	#ifdef RENDER_STATE
		BLEND = True;
		BLEND_SRC = SrcAlpha;
		BLEND_DST = InvSrcAlpha;
		BLEND_FUNC = Add;
		#if defined(MOTION_DATA)
			BLEND_RT1 = True;
			BLEND_SRC_RT1 = One;
			BLEND_DST_RT1 = One;
			BLEND_FUNC_RT1 = Add;
			WRITE_MASK_RT1 = 1;
		#endif
	#endif
#endif


// ==============================================================================================
// COMBINED Z
// ==============================================================================================

#ifdef PASS_BLUR_DESAT

	DEFINE_INTERPS
		DECL_INTERP(float2, tc);
		DECL_INTERP(float4, bc);
	ENDDEF_INTERPS
	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
		INTERP(bc) = INTERP(tc).xyxy + float4((-0.3)*RenderTargetParams.x, (-0.3)*RenderTargetParams.y, (0.3)*RenderTargetParams.x, (0.3)*RenderTargetParams.y);
	END_VERT_SHADER
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float4 orig = tex2D(tex1, INTERP(tc), LinearClampPS);
		float4 blur = tex2D(tex0, INTERP(tc), LinearClampPS);
		float depth = GetDepth( tex2, INTERP(tc), LinearClampPS);
		float linear_depth = LinearizeDepth( depth );

		float MaxBlur = BlurDesatParams.x;
		float MaxDesat = BlurDesatParams.y;
		float DistBlur = BlurDesatParams.z;
		float DistDesat = BlurDesatParams.w;
		
	//mmm
		float d = linear_depth / DistBlur;
		
		float3 color = orig.xyz;
		if ( d > 1 )
		{
			float lrp = saturate( d - 1 );
			lrp *= 2.0-lrp;
			color = lerp(orig.xyz, blur.xyz, MaxBlur * lrp);
		}
		
		float desat_d = saturate( linear_depth / DistDesat - 1 );
		desat_d *= 2.0 - desat_d;
		
		FRAG_OUT(main) = float4( depth == 1.0 ? orig.xyz : Desaturate( color, saturate(MaxDesat * desat_d)), orig.w );
	END_FRAG_SHADER
#endif


// ---------------------------------------------------------------------------
// Bilinear Scaling
// ---------------------------------------------------------------------------

#ifdef PASS_BILINEAR_SCALING
	DEFINE_INTERPS
		DECL_INTERP(float2, tc);
	ENDDEF_INTERPS
	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
		INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
	END_VERT_SHADER
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, dest, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float4 c = tex2DLod(tex0, INTERP(tc), 0, LinearClampPS);
		FRAG_OUT(dest) = c;
	END_FRAG_SHADER
#endif


// ---------------------------------------------------------------------------
// Radial blur
// ---------------------------------------------------------------------------

#ifdef PASS_RADIAL_BLUR
	SIMPLE_RASTERIZATION
	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
	ENDDEF_FRAG_OUTP
	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		float2 v = screen - ViewportData.zw / 2;
		float len = length(v);
		
		float2 dTc = -v * len * RadialBlurStrength / ViewportData.zw;

		float3 color;
		
		screen += dTc;
		color = tex2D( tex0, screen, LinearClampPS ).xyz * 0.5;
		screen += dTc;
		color += tex2D( tex0, screen, LinearClampPS ).xyz * 0.25;
		screen += dTc;
		color += tex2D( tex0, screen, LinearClampPS ).xyz * 0.15;
		screen += dTc;
		color += tex2D( tex0, screen, LinearClampPS ).xyz * 0.1;

		FRAG_OUT(main) = float4( color, 1 );
	END_FRAG_SHADER
#endif
