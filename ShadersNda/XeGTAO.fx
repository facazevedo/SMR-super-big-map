#include "Common.fh"
#include "GBufferUtils.fh"

#define XE_GTAO_USE_HALF_FLOAT_PRECISION 0

#undef PI
#define VA_SATURATE saturate

#include "XeGTAO.hlsli"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(GTAOConstants, GTAOConsts)
END_CBUFFER

#if defined(PASS_PREFILTER_DEPTHS)

DefineTexture2D(CS, RawDepth, 0, FLOAT_FMT);

// TODO: use lpfloat
DefineRWTexture2D(WorkingDepthMIP0, 0, FLOAT_FMT, float32_c1, NON_COHERENT);
DefineRWTexture2D(WorkingDepthMIP1, 1, FLOAT_FMT, float32_c1, NON_COHERENT);
DefineRWTexture2D(WorkingDepthMIP2, 2, FLOAT_FMT, float32_c1, NON_COHERENT);
DefineRWTexture2D(WorkingDepthMIP3, 3, FLOAT_FMT, float32_c1, NON_COHERENT);
DefineRWTexture2D(WorkingDepthMIP4, 4, FLOAT_FMT, float32_c1, NON_COHERENT);

BEGIN_COMPUTE_SHADER(8, 8, 1)
	XeGTAO_PrefilterDepths16x16(
		DISPATCH_THREAD_ID.xy,
		GROUP_THREAD_ID.xy,
		GTAOConsts,
		TEXTURE_ARG(RawDepth),
		PointClampCS,
		TEXTURE_ARG(WorkingDepthMIP0),
		TEXTURE_ARG(WorkingDepthMIP1),
		TEXTURE_ARG(WorkingDepthMIP2),
		TEXTURE_ARG(WorkingDepthMIP3),
		TEXTURE_ARG(WorkingDepthMIP4)
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_GENERATE_NORMALS)

DefineTexture2D(CS, RawDepth, 0, FLOAT_FMT);
DefineRWTexture2D(GeneratedNormals, 0, UINT_FMT, uint32_c1, NON_COHERENT);// output viewspace normals if generating from depth

BEGIN_COMPUTE_SHADER(XE_GTAO_NUMTHREADS_X, XE_GTAO_NUMTHREADS_Y, 1)
	float3 viewspaceNormal = XeGTAO_ComputeViewspaceNormal(
		DISPATCH_THREAD_ID.xy,
		GTAOConsts,
		TEXTURE_ARG(RawDepth),
		PointClampCS
	);

	RW_textureStore(
		GeneratedNormals, DISPATCH_THREAD_ID.xy,
		XeGTAO_FLOAT3_to_R11G11B10_UNORM(saturate(viewspaceNormal * 0.5f + 0.5f))
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_MAIN)

DefineTexture2D(CS, WorkingDepth, 0, FLOAT_FMT); // viewspace depth with MIPs, output by XeGTAO_PrefilterDepths16x16 and consumed by XeGTAO_MainPass
#if defined(NORMALS_GENERATED)
	DefineTexture2D(CS, GeneratedNormals, 1, UINT_FMT);
#else
	DefineTexture2D(CS, GBuffer0, 1, SRV_FMT(PROJ_GB0_RT_FMT));
	DefineTexture2D(CS, GBuffer3, 2, SRV_FMT(PROJ_GB3_RT_FMT));
#endif
#if defined(NOISE_HILBERT_LUT)
	DefineTexture2D(CS, HilbertLUT, 3, UINT_FMT);
#endif

DefineRWTexture2D(WorkingAOTerm, 0, UINT_FMT, uint32_c1, NON_COHERENT); // output AO term (includes bent normals if enabled - packed as R11G11B10 scaled by AO)
DefineRWTexture2D(WorkingEdges, 1, UNORM_FMT, unorm8_c1, NON_COHERENT); // output depth-based edges used by the denoiser

#if defined(GTAO_LOW)
#	define SLICE_COUNT 1
#	define STEPS_PER_SLICE 2
#elif defined(GTAO_MEDIUM)
#	define SLICE_COUNT 2
#	define STEPS_PER_SLICE 2
#elif defined(GTAO_HIGH)
#	define SLICE_COUNT 3
#	define STEPS_PER_SLICE 3
#elif defined(GTAO_ULTRA)
#	define SLICE_COUNT 9
#	define STEPS_PER_SLICE 3
#endif

// Engine-specific normal map loader
lpfloat3 LoadNormal(int2 pos)
{
#if defined(NORMALS_GENERATED)
	// special decoding for external normals stored in 11_11_10 unorm - modify appropriately to support your own encoding 
	uint packedInput = tex2DFetch(GeneratedNormals, pos).x;
	float3 unpackedOutput = XeGTAO_R11G11B10_UNORM_to_FLOAT3(packedInput);
	float3 normal = normalize(unpackedOutput * 2.0f - 1.0f);
#else
	MaterialData materialData = DecodeGBuffers(
		tex2DFetch(GBuffer0, pos),
		broadcast4(0.0f),
		broadcast4(0.0f),
		tex2DFetch(GBuffer3, pos),
		DECODE_VIEWSPACE_NORMAL
	);
	#if defined(GEOMETRY_NORMALS)
		float3 normal = materialData.geometry_normal;
		normal = TRANSFORM3(normal, MAT4TO3(View));
	#else
		float3 normal = materialData.normal;
	#endif
#endif

	return (lpfloat3)normal;
}

// Engine-specific screen & temporal noise loader
lpfloat2 SpatioTemporalNoise(uint2 pixCoord, uint temporalIndex) // without TAA, temporalIndex is always 0
{
	// Hilbert curve driving R2 (see https://www.shadertoy.com/view/3tB3z3)
	#if defined(NOISE_HILBERT_LUT) // load from lookup texture...
		uint index = tex2DFetch(HilbertLUT, pixCoord % 64);
	#else // ...or generate in-place?
		uint index = HilbertIndex(pixCoord.x, pixCoord.y);
	#endif
	index += 288 * (temporalIndex % 64); // why 288? tried out a few and that's the best so far (with XE_HILBERT_LEVEL 6U) - but there's probably better :)
	// R2 sequence - see http://extremelearning.com.au/unreasonable-effectiveness-of-quasirandom-sequences/
	return lpfloat2(frac(0.5 + index * float2(0.75487766624669276005, 0.5698402909980532659114)));
}

BEGIN_COMPUTE_SHADER(XE_GTAO_NUMTHREADS_X, XE_GTAO_NUMTHREADS_Y, 1)
	XeGTAO_MainPass(
		DISPATCH_THREAD_ID.xy,
		SLICE_COUNT,
		STEPS_PER_SLICE,
		SpatioTemporalNoise(DISPATCH_THREAD_ID.xy, GTAOConsts.NoiseIndex),
		LoadNormal(DISPATCH_THREAD_ID.xy),
		GTAOConsts,
		TEXTURE_ARG(WorkingDepth),
		PointClampCS,
		TEXTURE_ARG(WorkingAOTerm),
		TEXTURE_ARG(WorkingEdges)
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_DENOISE_STEP) || defined(PASS_DENOISE_LAST)

DefineTexture2D(CS, WorkingAOTerm, 0, UINT_FMT); // coming from previous pass
DefineTexture2D(CS, WorkingEdges, 1, FLOAT_FMT); // coming from previous pass

DefineRWTexture2D(FinalAOTerm, 0, UINT_FMT, uint8_c1, NON_COHERENT); // final AO term - just 'visibility' or 'visibility + bent normals'

BEGIN_COMPUTE_SHADER(XE_GTAO_NUMTHREADS_X, XE_GTAO_NUMTHREADS_Y, 1)
	const uint2 pixCoordBase = DISPATCH_THREAD_ID.xy * uint2(2, 1); // we're computing 2 horizontal pixels at a time (performance optimization)
	// PointClampCS is a sampler with D3D12_FILTER_MIN_MAG_MIP_POINT filter and D3D12_TEXTURE_ADDRESS_MODE_CLAMP addressing mode
	XeGTAO_Denoise(
		pixCoordBase,
		GTAOConsts,
		TEXTURE_ARG(WorkingAOTerm),
		TEXTURE_ARG(WorkingEdges),
		PointClampCS,
		TEXTURE_ARG(FinalAOTerm),
	#if defined(PASS_DENOISE_STEP)
		false
	#elif defined(PASS_DENOISE_LAST)
		true
	#endif
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif

#elif defined(PASS_DEBUG_OUTPUT)

#include "GBufferUtils.fh"

DefineTexture2D(PS, GeneratedNormals, 0, UINT_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, DebugMode)
END_CBUFFER

DEFINE_VERT_INP
ENDDEF_VERT_INP

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_GB1_RT_FMT, gbuffer1, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.base_color.xyz = XeGTAO_R11G11B10_UNORM_to_FLOAT3(
		tex2DFetch(GeneratedNormals, int2(FRAG_POS))
	);
	
	EncodeGBuffer1(material_data, FRAG_OUT(gbuffer1));
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 7;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#else

#	error Unknown Pass!

#endif