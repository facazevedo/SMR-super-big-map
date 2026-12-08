#define CAPTURE_COLORIZATION

#include "Common.fh"
#include "GBufferUtils.fh"

DefineRWTexture2D(BaseColor            , 0, FLOAT4_FMT, unorm8_c4 , NON_COHERENT);
DefineRWTexture2D(Normals              , 1, FLOAT2_FMT, unorm8_c2 , NON_COHERENT);
DefineRWTexture2D(RoughnessTransparency, 2, FLOAT2_FMT, unorm8_c2 , NON_COHERENT);
DefineRWTexture2D(AmbientObscurance    , 3, FLOAT_FMT , unorm8_c1 , NON_COHERENT);
DefineRWTexture2D(LinearDepth          , 4, FLOAT_FMT , float32_c1, NON_COHERENT);

#if defined(PROJ_BILLBOARDS_COLORIZATION)
	DefineRWTexture2D(Colorization, 5, FLOAT4_FMT, unorm8_c4, NON_COHERENT);
#endif

#if defined(PROJ_BILLBOARDS_EMISSIVE)
	DefineRWTexture2D(Emissive , 6, FLOAT_FMT, unorm8_c1, NON_COHERENT);
#endif

DefineTexture2D(CS, GBuffer0, 0, SRV_FMT(PROJ_GB0_RT_FMT));
DefineTexture2D(CS, GBuffer1, 1, SRV_FMT(PROJ_GB1_RT_FMT));
DefineTexture2D(CS, GBuffer2, 2, SRV_FMT(PROJ_GB2_RT_FMT));
DefineTexture2D(CS, GBuffer3, 3, SRV_FMT(PROJ_GB3_RT_FMT));
DefineTexture2D(CS, DepthMap, 4, FLOAT_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(uint2, Offset)
END_CBUFFER

BEGIN_COMPUTE_SHADER(8, 8, 1)
	const int2 frag_pos = DISPATCH_THREAD_ID.xy;
	if (any(greaterThanEqual(frag_pos, tex2DSize(GBuffer0).xy)))
		COMPUTE_RETURN;

	MaterialData materialData = DecodeGBuffers(
		tex2DFetch(GBuffer0, frag_pos),
		tex2DFetch(GBuffer1, frag_pos),
		tex2DFetch(GBuffer2, frag_pos),
		tex2DFetch(GBuffer3, frag_pos)
	);

	RW_textureStore(Normals, Offset + frag_pos, EncodeNormal2(materialData.normal));
	RW_textureStore(AmbientObscurance, Offset + frag_pos, materialData.self_ao);

#if defined(PROJ_BILLBOARDS_COLORIZATION)
	RW_textureStore(Colorization, Offset + frag_pos, float4(materialData.geometry_normal.xy, materialData.special, 1.0f));
#endif

#if defined(PROJ_BILLBOARDS_EMISSIVE)
	RW_textureStore(Emissive, Offset + frag_pos, materialData.emissive);
#endif

	float translucency = GetTranslucency(materialData);
	RW_textureStore(RoughnessTransparency, Offset + frag_pos, float2(materialData.roughness, translucency));

	float depth = tex2DFetch(DepthMap, frag_pos);
	depth = IsSkyDepth(depth) ? -1.0f : (1.0f - depth) * (100 - 0.25);
	RW_textureStore(LinearDepth, Offset + frag_pos, depth);

	RW_textureStore(BaseColor, Offset + frag_pos, float4(materialData.base_color.xyz, depth >= 0.0f));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

