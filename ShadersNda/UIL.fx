#include "Common.fh"
#include "Bindless.fh"


struct FXSideParams {
	uint Color;
	
	float GlowMin;
	float GlowMax;
	float GlowPow;
	float Interlace;

	uint LoopColor;
	float LoopGlow;
	float LoopSpeed;
	float LoopFxLength;
	float LoopPauseLength;

	float LoopStrength1;
	float LoopStrength2;
};

struct SDFMaskParams {
	float FadeIn;
	float FadeOut;
	uint FadeInStartTimeMS;
	uint FadeOutStartTimeMS;

	float MapAlpha;
	float BorderWidth;
	uint BorderColor;
	float BorderOffset;

	FXSideParams Inside;
	FXSideParams Outside;

	float LodBias;
};

struct FXEnabledUniforms {
	float FadeIn;
	float FadeOut;
	uint FadeInStartTimeMS;
	uint FadeOutStartTimeMS;
	
	float InterlacingStrength;
	float AberrationShift;
	float AberrationStrength;

	float GrainStrength;
	float DesaturateFromModifier;

	float GroundLoopStrength;
	float GroundLoopShift;
	float GroundLoopFreq;
	float GroundLoopScale;

	float DVDropoutStrength;
	float DVDropoutTileSize;
	float DVDropoutTimeWindow;

	uint BaseColor;
	float LodBias;
	uint Pad01;
	uint Pad02;

};

struct FXFadeOutsideBox
{
	float FadeIn;
	float FadeOut;
	uint FadeInStartTimeMS;
	uint FadeOutStartTimeMS;

	float2 BoxMin;
	float2 BoxMax;
	float FadeDistance;
	float Pad__;
	float Pad___;
	float Pad____;
};

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, UILGamma)
	DECL_UNIFORM(uint, UserTexture1) // UserTexture0 in in vertices for batching reasons
	DECL_UNIFORM(uint, UserTexture2)
	DECL_UNIFORM(uint, UserTexture3)

#if defined(HGAUSS) || defined(VGAUSS)
	DECL_UNIFORM(int, BlurTaps)
	DECL_UNIFORM(float4, BlurBox)
	DECL_UNIFORM_ARR(float2, BlurOffsetsAndWeights, DUMMY_ARRAY_SIZE)
#else

	#if defined(FX_ENABLED) || defined(COLOR_PICKER) || defined(SDF_MASK_FX) || defined(FX_FADEOUTBOX)
		DECL_UNIFORM_ARR(uint4, UserParams, 2) 
	#endif
#ifdef FX_ENABLED
	DECL_UNIFORM(FXEnabledUniforms, FXParams)
#endif
#ifdef SDF_MASK_FX
	DECL_UNIFORM(SDFMaskParams, Params)
#endif
#ifdef FX_FADEOUTBOX
	DECL_UNIFORM(FXFadeOutsideBox, Params)
#endif
#endif
END_CBUFFER

DEFINE_VERT_INP
	DECL_VATTR(float32_c4, pos);
	DECL_VATTR(float32_c1, desat);
	DECL_VATTR(unorm8_c4, colr);
	DECL_VATTR(unorm16_c2, soft_edge_values);
	DECL_VATTR(uint32_c1, texture_index);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float, desat);
	DECL_INTERP(float4, col);
	DECL_INTERP(float2, soft_edge);
	DECL_FLAT_INTERP(uint, texture_index);
	#if defined(AA_LINE)
		DECL_INTERP(float4, line_params);
	#elif defined(VGAUSS)
		DECL_INTERP(float2, blur_mask);
	#endif
	#if defined(SDF_MASK_FX)
		DECL_INTERP(float2, mask_tc);
	#endif
ENDDEF_INTERPS

float EvalGlobalGroundLoop1(FXSideParams params, float frag_pos_y, float dist_to_border)
{
	float segment_length = params.LoopPauseLength + params.LoopFxLength;
	float x = mod(AnimTime * params.LoopSpeed + frag_pos_y * -0.005f, segment_length);
	x = max(0.0f, x - params.LoopPauseLength) / params.LoopFxLength;
	float y = 125/4.0f * x*x*x + -175/4.0f * x*x + 25/2.0f * x;
	return saturate(y);
}

float EvalGlobalGroundLoop2(FXSideParams sideParams, float gradient, float dist_to_border, float loop_length)
{
	float FxAndPauseLength = sideParams.LoopFxLength + sideParams.LoopPauseLength;
	float segment_length = loop_length / ceil(loop_length / FxAndPauseLength);
	float scale = FxAndPauseLength / segment_length;

	float x = mod(AnimTime * sideParams.LoopSpeed - gradient + dist_to_border * 0.5f, segment_length);
	x *= scale;
	x = max(0.0f, x - sideParams.LoopPauseLength) / sideParams.LoopFxLength;
	float y = 125/4.0f * x*x*x + -175/4.0f * x*x + 25/2.0f * x;
	return saturate(y);
}

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).x, -VATTR(pos).y, 0.0f, 1.0f);
	INTERP(col) = float4(Gamma2Linear(VATTR(colr).xyz), VATTR(colr).w); // Vertex layouts do not support _srgb VAs, so we manually convert
	INTERP(desat) = VATTR(desat);
	INTERP(tc) = VATTR(pos).zw;
	INTERP(soft_edge) = VATTR(soft_edge_values).xy;
	INTERP(texture_index) = VATTR(texture_index);

	#if defined(AA_LINE)
		uint point_vid = (VERTEX_ID % 6u);
		float vert_line = float(point_vid & 1u);
		float horiz_line = float(((point_vid + 1u) & point_vid) == 0u);

		float half_len = VATTR(pos).w;
		float half_thickness = VATTR(pos).z;

		INTERP(line_params) = float4(half_len*(2.0*horiz_line - 1.0), half_thickness*(2.0*vert_line - 1.0), VATTR(pos).zw);
	#endif
	#if defined(VGAUSS)
		INTERP(blur_mask) = (INTERP(tc) + BlurBox.xy) * BlurBox.zw;
	#endif
	#if defined(SDF_MASK_FX)
		int rots = (int)UserParams[1].x;
		float4 MaskedBox = asfloat(UserParams[0]);
		float2 sdf_uv = float2(
			RemapValue(INTERP(tc).x, MaskedBox.x, MaskedBox.z, 0.0f, 1.0f),
			RemapValue(INTERP(tc).y, MaskedBox.y, MaskedBox.w, 0.0f, 1.0f)
		);
		while(rots > 0)
		{
			float2 temp_to_rot =  float2(0.5f, 0.5f) - sdf_uv;
			sdf_uv = float2(0.5f, 0.5f) + float2(-temp_to_rot.y, temp_to_rot.x);
			rots -= 1;
		}
		INTERP(mask_tc) = sdf_uv;
	#endif
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_LINEAR_FMT, color, 0);
ENDDEF_FRAG_OUTP

// ---------------------------------------------------------------------------

float GrainRand(float2 uv, float seed)
{
	float a  = 12.9898f;
	float b  = 78.233f;
	float c  = 43758.5453f;
	float dt = dot(uv.xy, float2(a, b));
	float sn = mod(dt, PI);
	return frac(sin(sn) * c + seed);
}

float3 FilmGrain(float2 uv)
{
	float seed = AnimTime * 4.0f;
	return float3(
		GrainRand(uv, seed),
		GrainRand(uv + 1.0, seed),
		GrainRand(uv + 2.0, seed)
	);
}

#ifdef SDF_MASK_FX

float4 CalculateTxForDistance(float sdf_value, float2 frag_pos, float gradient, float loop_length)
{
	float dist_to_border = abs(0.5f - sdf_value) - Params.BorderWidth;
	if(dist_to_border < 0.0f)
	{
		return Gamma2Linear(UnpackBGRA(Params.BorderColor));
	} 

	FXSideParams sideParams;
	if(sdf_value < 0.5f)
	{
		sideParams = Params.Outside;
	}else{
		sideParams = Params.Inside;
	}

	float4 glow_color = Gamma2Linear(UnpackBGRA(sideParams.Color));
	float glow_size = sideParams.GlowMin + (sideParams.GlowMax - sideParams.GlowMin) * abs(sin(AnimTime));

	float ground_loop1 = EvalGlobalGroundLoop1(sideParams, frag_pos.y, dist_to_border);
	float ground_loop2 = EvalGlobalGroundLoop2(sideParams, gradient, dist_to_border, loop_length);
	float ground_loop = max(ground_loop1 * sideParams.LoopStrength1, ground_loop2 * sideParams.LoopStrength2);

	glow_size = lerp(glow_size, sideParams.LoopGlow, ground_loop);
	glow_color = lerp(glow_color, Gamma2Linear(UnpackBGRA((sideParams.LoopColor))), ground_loop);
	glow_color.w *= pow(lerpstep(glow_size, 0.0f, dist_to_border), sideParams.GlowPow);

	float interlaceModifier = sideParams.Interlace;
	glow_color.w *= (uint(frag_pos.y) / 2) % 2u <= 0u ? (1.0f - interlaceModifier) : 1.0f;
	return glow_color;
}
#endif


BEGIN_FRAG_SHADER
	float4 tx, color;
	float4 vert_color = INTERP(col);
	float desat = INTERP(desat);

	Texture2D<float4> tex0 = GetBindlessTexture(INTERP(texture_index));
	Texture2D<float4> tex1 = GetBindlessUniformTexture(UserTexture1);
	Texture2D<float4> tex2 = GetBindlessUniformTexture(UserTexture2);
	Texture2D<float4> tex3 = GetBindlessUniformTexture(UserTexture3);
	
	#if defined(PLAYER_SWITCH)
		Texture2D<float4> tex_Y = tex1;
		Texture2D<float4> tex_CbCr = tex2;
		float txY = tex2D(tex_Y, INTERP(tc).xy, LinearClampPS).x - 0.062745;
		float2 sam = tex2D(tex_CbCr, INTERP(tc).xy, LinearClampPS).xy;
		float txCb = sam.x - 0.5020;
		float txCr = sam.y - 0.5020;

		// YCbCr -> RGB according to ITU-R BT.709, Y[16..235], Cb/Cr [16..240], R/G/B[0..255]
		float r = clamp((1.164 * txY + 1.793 * txCr), 0, 1);
		float g = clamp((1.164 * txY - 0.213 * txCb - 0.533 * txCr), 0, 1);
		float b = clamp((1.164 * txY + 2.112 * txCb), 0, 1);
		tx = float4(r, g, b, 1);
	#elif defined(PLAYER_NORMAL)
		Texture2D<float4> tex_Y = tex1;
		Texture2D<float4> tex_CbCr = tex2;
		Texture2D<float4> tex_Cb = tex2;
		Texture2D<float4> tex_Cr = tex3;

		float txY = tex2D(tex_Y, INTERP(tc).xy, LinearClampPS).x;
		#ifdef PSSL
			float2 sam = tex2D(tex_CbCr, INTERP(tc).xy, LinearClampPS).xy;
			float txCb = sam.x - 0.5;
			float txCr = sam.y - 0.5;
		#else
			float txCb = tex2D(tex_Cb, INTERP(tc).xy, LinearClampPS).x - 0.5;
			float txCr = tex2D(tex_Cr, INTERP(tc).xy, LinearClampPS).x - 0.5;
		#endif

		// YUV -> RGB
		float r = clamp(txY + 1.402 * txCr, 0, 1);
		float g = clamp(txY - 0.714 * txCr - 0.344 * txCb, 0, 1);
		float b = clamp(txY + 1.772 * txCb, 0, 1);
		tx = float4(r, g, b, 1);
	#elif defined(PLAYER_XBOX)
		Texture2D<float4> tex_RGB = tex1;
		tx = float4(tex2D(tex_RGB, INTERP(tc).xy, LinearClampPS));
	#elif defined(IMAGE_COMP_ALPHA)
		tx = float4(tex2D(tex0, INTERP(tc).xy, LinearClampPS).www, 1);
	#elif defined(COLOR_PICKER)
		float4 curr_color = UserParams[0] / 1000.0f;
		#ifdef ALPHA
			float alpha = INTERP(tc).y;
			tx = float4(curr_color.x, curr_color.y, curr_color.z, alpha);
		#else
			float alpha = 1;
		#endif			
		#if defined(SQUARE)	
			#if defined(RED)
				tx = float4(curr_color.x, INTERP(tc).x, INTERP(tc).y, alpha);
			#elif defined(GREEN)
				tx = float4(INTERP(tc).x, curr_color.y,	INTERP(tc).y, alpha);
			#elif defined(BLUE)
				tx = float4(INTERP(tc).x, INTERP(tc).y, curr_color.z, alpha);
			#elif defined(BRIGHTNESS)
				float3 hsb_color = float3(INTERP(tc).x, INTERP(tc).y, curr_color.z);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#elif defined(SATURATION)
				float3 hsb_color = float3(INTERP(tc).x, curr_color.y, INTERP(tc).y);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#elif defined(HUE)
				float3 hsb_color = float3(curr_color.x, INTERP(tc).x, INTERP(tc).y);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#endif
		#elif defined(STRIP)
			#if defined(RED)
				tx = float4(INTERP(tc).y, curr_color.y, curr_color.z, alpha);
			#elif defined(GREEN)
				tx = float4(curr_color.x, INTERP(tc).y, curr_color.z, alpha);
			#elif defined(BLUE)
				tx = float4(curr_color.x, curr_color.y, INTERP(tc).y, alpha);
			#elif defined(BRIGHTNESS)
				float3 hsb_color = float3(curr_color.x, curr_color.y, INTERP(tc).y);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#elif defined(SATURATION)
				float3 hsb_color = float3(curr_color.x, INTERP(tc).y, curr_color.z);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#elif defined(HUE)
				float3 hsb_color = float3(INTERP(tc).y, curr_color.y, curr_color.z);
				tx = float4(HsvToRgb(hsb_color), alpha);
			#endif
		#endif
		tx.xyz = Gamma2Linear(tx.xyz);
	#elif defined(HGAUSS) || defined(VGAUSS)
		float2 screen = INTERP(tc).xy;
		float2 size = tex2DSize(tex0, 0).xy;
		float ratio = size.x / size.y;
		float3 colour = tex2DLod(tex0, screen, 0, LinearClampPS).xyz * BlurOffsetsAndWeights[0].y;

		float4 src_box = float4(0.0f, 0.0f, size);
		src_box.xy += 0.5f;
		src_box.wz -= 0.5f;
		src_box.xz = src_box.xz / size.x;
		src_box.yw = src_box.yw / size.y;

		for(int i = 1; i <= min(64, BlurTaps); ++i)
		{	
			#if defined(HGAUSS)
				colour += tex2DLod(tex0, float2(min(screen.x + BlurOffsetsAndWeights[i][0], src_box.z), screen.y), 0, LinearClampPS).xyz * BlurOffsetsAndWeights[i][1];
				colour += tex2DLod(tex0, float2(max(screen.x - BlurOffsetsAndWeights[i][0], src_box.x), screen.y), 0, LinearClampPS).xyz * BlurOffsetsAndWeights[i][1];
			#else
				colour += tex2DLod(tex0, float2(screen.x, min(screen.y + BlurOffsetsAndWeights[i][0], src_box.w)), 0 ,LinearClampPS).xyz * BlurOffsetsAndWeights[i][1];
				colour += tex2DLod(tex0, float2(screen.x, max (screen.y - BlurOffsetsAndWeights[i][0], src_box.y)), 0, LinearClampPS).xyz * BlurOffsetsAndWeights[i][1];
			#endif
		}
		tx.xyz = colour;
		tx.w = 1.0f;

		#if defined(VGAUSS)
			tx.w *= tex2DLod(tex1, INTERP(blur_mask), 0, LinearClampPS).w;
		#endif

	#elif defined(FX_ENABLED)
		desat = max(desat, FXParams.DesaturateFromModifier);
		vert_color = vert_color * Gamma2Linear(UnpackBGRA(FXParams.BaseColor));

		float2 defectUV = INTERP(tc);
		float2 defectUVDelta = float2(ddx(defectUV.x), ddy(defectUV.y));

		float time_offset = trunc(AnimTime / FXParams.DVDropoutTimeWindow) * 4.1379f;
		float tile_size = FXParams.DVDropoutTileSize * 80.0f;
		if(GrainRand(trunc(FRAG_POS / tile_size), time_offset) < FXParams.DVDropoutStrength / 4.0f)
		{
			defectUV.x -= defectUVDelta.x * tile_size;
		}

		float groundLoopOffset = sin(AnimTime * FXParams.GroundLoopFreq * 6.0f + FRAG_POS.y * FXParams.GroundLoopScale * 0.15f);
		defectUV.x += defectUVDelta.x * groundLoopOffset * FXParams.GroundLoopShift * 10.0f;

		tx = tex2DBias( tex0, defectUV.xy, FXParams.LodBias, LinearClampPS );
	#elif defined(SDF_MASK_FX)
		float sdf_value = tex2D( tex1, INTERP(mask_tc), LinearClampPS).x;
		float gradient = pow(tex2D( tex2, INTERP(mask_tc), LinearClampPS).x, 1.0f/2.2f) + asfloat(UserParams[1].y);
		float loop_length = asfloat(UserParams[1].z) + 1.0f;

		float2 dxdy = float2(ddx(sdf_value), ddy(sdf_value));
		float half_diff = sqrt(dot(dxdy, dxdy)) * 0.25f;
		sdf_value = saturate(sdf_value + Params.BorderOffset);

		if(Params.MapAlpha > 0.5f)
		{
			float4 map_color = tex2DBias(tex0, INTERP(tc), Params.LodBias, LinearClampPS);
			if(sdf_value > 0.5f)
			{
				tx = map_color;
			}else{
				tx = float4(map_color.xyz, 0);
			}
		}else{
			//float4 tap1 = CalculateTxForDistance(sdf_value - half_diff, FRAG_POS, gradient, loop_length);
			//float4 tap2 = CalculateTxForDistance(sdf_value + half_diff, FRAG_POS, gradient, loop_length);
			float4 tap_c = CalculateTxForDistance(sdf_value, FRAG_POS, gradient, loop_length);

			//tx = lerp(tap1, tap2, 0.5f);
			tx = tap_c;
		}
	#else
		tx = tex2DBias( tex0, INTERP(tc).xy, -0.50f, LinearClampPS );
	#endif

	#ifndef SDF_MASK_FX
	float2 soft_edge = INTERP(soft_edge);
	if (soft_edge.x < soft_edge.y)
	{
		float mid = 0.5f; float range = 0.03f;
		tx.xyz = lerp(float3(1,1,1), tx.xyz, smoothstep(mid - range, mid, tx.w));
		tx.w = smoothstep(soft_edge.x, soft_edge.y, tx.w);
	}
	#endif

	color = tx;
#ifdef FX_ENABLED
	if (FXParams.AberrationStrength >= 0.001f)
	{
		float shift =  FXParams.AberrationShift * defectUVDelta.x * 20.0f;
		float4 left = tex2D(tex0, float2(defectUV.x - shift, defectUV.y), LinearClampPS);
		float4 right = tex2D(tex0, float2(defectUV.x + shift, defectUV.y), LinearClampPS);
		color = lerp(color, float4(
			left.x * left.w,
			color.y * color.w,
			right.z * right.w,
			max(left.w, max(right.w, color.w))
		), FXParams.AberrationStrength);
	}

	color.xyz = lerp(color.xyz, color.xyz * FilmGrain(FRAG_POS / 47.0f), FXParams.GrainStrength);

	color.xyz = lerp(color.xyz, saturate(groundLoopOffset * color.xyz), FXParams.GroundLoopStrength);
	float interlaced =
		(uint(FRAG_POS.y) / 2) % 2u <= 0u ? FXParams.InterlacingStrength : 0.0f;
	color.xyz = lerp(color.xyz, color.xyz / 4.0f, interlaced);
	
	
	float fadeinout = 1.0f;
	if (FXParams.FadeInStartTimeMS != 0 && FXParams.FadeIn > 0.0f)
		fadeinout = min(fadeinout, saturate(((AnimTimeMS[0] - FXParams.FadeInStartTimeMS) / 1000.0f) / FXParams.FadeIn));
	if (FXParams.FadeOutStartTimeMS != 0 && FXParams.FadeOut > 0.0f)
		fadeinout = min(fadeinout, 1.0f - saturate(((AnimTimeMS[0] - FXParams.FadeOutStartTimeMS) / 1000.0f) / FXParams.FadeOut));
	color.xyz = lerp(tx.xyz, color.xyz, fadeinout);
#endif


	#if defined(AA_LINE)
		color = vert_color;

		float half_thickness = INTERP(line_params).z;
		float half_len = INTERP(line_params).w;
		float2 aa_line = INTERP(line_params).xy;

		float line_pos = max(0.0, abs(aa_line.x) - (half_len - half_thickness));

		float2 tip_pos = float2(line_pos, aa_line.y);
		float alpha = saturate((half_thickness - 2 - length(tip_pos))*0.5);

		color = float4(color.xyz, color.w * alpha);
	#else
		float lum = LumLinear(color.rgb);
		#ifdef IGNORE_ALPHA
			float alpha_color = 1.0f;
		#else
			float alpha_color = color.w;
		#endif
		color = float4(lerp(color.rgb, float3(lum, lum, lum), desat), alpha_color);
		color = color * vert_color;
	#endif

#ifdef FX_FADEOUTBOX
	float2 pos = (float2)FRAG_POS.xy;
	float2 to_pos = max(float2(0, 0), max(Params.BoxMin - pos, pos - Params.BoxMax));
	if (Params.FadeDistance > 0.01f)
	{
		color.w *= 1.0f - saturate(length(to_pos) / Params.FadeDistance);
	}else{
		color = float4(0.4f, 0.4f, 0.4f, 0.8f);
	}
#endif

	FRAG_OUT(color) = float4(pow(color.xyz, UILGamma), color.w);
	// WARNING. BackBuffer bound as UNORM, but is actually sRGB!!
	// We must output sRGB(gamma 2.2) values so we can emulate photoshop/browser blending.
	FRAG_OUT(color).xyz = LinearTosRGB(FRAG_OUT(color).xyz);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;

	#if IS_BLENDING(Normal)
		BLEND = True;
		BLEND_SRC = SrcAlpha;
		BLEND_DST = InvSrcAlpha;
	#elif IS_BLENDING(Additive)
		BLEND = True;
		BLEND_SRC = One;
		BLEND_DST = One;
	#else
		BLEND = False;
	#endif
	BLEND_FUNC = Add;

	WRITE_MASK = 15;
	CULL = None;
	#if defined(UI) || defined(AA_LINE) || defined(VGAUSS) || defined(HGAUSS)
		PRIMITIVE_TOPOLOGY = TriangleList;
	#elif defined(LINE)
		PRIMITIVE_TOPOLOGY = LineList;
	#else
		PRIMITIVE_TOPOLOGY = TriangleStrip;
	#endif
	SLOTS_LAYOUT = ForwardObject;
#endif