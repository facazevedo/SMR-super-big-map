#include "Common.fh"

#if defined(TARGET_FORMAT_FLOAT)
	#if TARGET_FORMAT_COMPONENTS == 4
		#define TARGET_FMT FLOAT4_FMT
	#elif TARGET_FORMAT_COMPONENTS == 3
		#define TARGET_FMT FLOAT3_FMT
	#elif TARGET_FORMAT_COMPONENTS == 2
		#define TARGET_FMT FLOAT2_FMT
	#else
		#define TARGET_FMT FLOAT_FMT
	#endif
#elif defined(TARGET_FORMAT_UNORM)
	#if TARGET_FORMAT_COMPONENTS == 4
		#define TARGET_FMT UNORM4_FMT
	#elif TARGET_FORMAT_COMPONENTS == 3
		#define TARGET_FMT UNORM3_FMT
	#elif TARGET_FORMAT_COMPONENTS == 2
		#define TARGET_FMT UNORM2_FMT
	#else
		#define TARGET_FMT UNORM_FMT
	#endif
#elif defined(TARGET_FORMAT_SNORM)
	#if TARGET_FORMAT_COMPONENTS == 4
		#define TARGET_FMT SNORM4_FMT
	#elif TARGET_FORMAT_COMPONENTS == 3
		#define TARGET_FMT SNORM3_FMT
	#elif TARGET_FORMAT_COMPONENTS == 2
		#define TARGET_FMT SNORM2_FMT
	#else
		#define TARGET_FMT SNORM_FMT
	#endif
#endif

#define REDUCTION_FMT JOIN(float, CMP_OF(TARGET_FMT))

#if defined(TARGET_BINDING_UAV)

	DefineRWTexture2D(SrcTexture, 0, TARGET_FMT, TARGET_FORMAT, NON_COHERENT);
	DefineRWTexture2D(DstTexture, 1, TARGET_FMT, TARGET_FORMAT, NON_COHERENT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(uint2, Offset)
		DECL_UNIFORM(uint2, Size)
	END_CBUFFER

	BEGIN_COMPUTE_SHADER(8, 8, 1)
		if (any(greaterThanEqual(DISPATCH_THREAD_ID.xy, Size)))
			return;

		REDUCTION_FMT sample0 = REDUCTION_FMT(RW_textureLoad(SrcTexture, int2(Offset + DISPATCH_THREAD_ID.xy) * 2 + int2(0, 0)));
		REDUCTION_FMT sample1 = REDUCTION_FMT(RW_textureLoad(SrcTexture, int2(Offset + DISPATCH_THREAD_ID.xy) * 2 + int2(0, 1)));
		REDUCTION_FMT sample2 = REDUCTION_FMT(RW_textureLoad(SrcTexture, int2(Offset + DISPATCH_THREAD_ID.xy) * 2 + int2(1, 0)));
		REDUCTION_FMT sample3 = REDUCTION_FMT(RW_textureLoad(SrcTexture, int2(Offset + DISPATCH_THREAD_ID.xy) * 2 + int2(1, 1)));

#if defined(REDUCE_OP_AVERAGE)
		REDUCTION_FMT result = (sample0 + sample1 + sample2 + sample3) / 4.0f;
#elif defined(REDUCE_OP_MIN)
		REDUCTION_FMT result = min(sample0, sample1, sample2, sample3);
#elif defined(REDUCE_OP_MAX)
		REDUCTION_FMT result = max(sample0, sample1, sample2, sample3);
#else
		#error "Undefined reduce op!"
#endif

		RW_textureStore(DstTexture, int2(Offset + DISPATCH_THREAD_ID.xy), result);
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = MiscCompute;
	#endif

#elif defined(TARGET_BINDING_SRV)

	DefineTexture2D(PS, SrcTexture, 0, FLOAT4_FMT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(int2, Offset)
		DECL_UNIFORM(float2, Size)
	END_CBUFFER

	DEFINE_VERT_INP
	ENDDEF_VERT_INP

	DEFINE_INTERPS
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(-1.0f, 1.0f, 0.0f, 1.0f);
		if ((VERTEX_ID & 1u) != 0) VERT_POS.x = Size.x;
		if (VERTEX_ID >= 2u) VERT_POS.y = Size.y;
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(TARGET_FORMAT, DstTexture, 0);
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float4 sample0 = tex2DFetchOffset(SrcTexture, int2(FRAG_POS) * 2 + Offset, int2(0, 0));
		float4 sample1 = tex2DFetchOffset(SrcTexture, int2(FRAG_POS) * 2 + Offset, int2(0, 1));
		float4 sample2 = tex2DFetchOffset(SrcTexture, int2(FRAG_POS) * 2 + Offset, int2(1, 0));
		float4 sample3 = tex2DFetchOffset(SrcTexture, int2(FRAG_POS) * 2 + Offset, int2(1, 1));

#if defined(REDUCE_OP_AVERAGE)
		float4 result = (sample0 + sample1 + sample2 + sample3) / 4.0f;
#elif defined(REDUCE_OP_MIN)
		float4 result = min(sample0, sample1, sample2, sample3);
#elif defined(REDUCE_OP_MAX)
		float4 result = max(sample0, sample1, sample2, sample3);
#else
		#error "Undefined reduce op!"
#endif

		FRAG_OUT(DstTexture) = result;
	END_FRAG_SHADER

	#ifdef RENDER_STATE
		DEPTH = False;
		STENCIL = False;
		BLEND = False;
		WRITE_MASK = 15;
		CULL = None;
		PRIMITIVE_TOPOLOGY = TriangleStrip;
		SLOTS_LAYOUT = MiscGraphics;
	#endif

#endif