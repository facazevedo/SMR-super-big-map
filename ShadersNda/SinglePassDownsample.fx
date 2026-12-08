#include "Common.fh"

#if defined(PIXEL_FORMAT_COMPONENTS)
#   define INDEX_SAMPLE(value, index) value[index]
#else
#   define INDEX_SAMPLE(value, index) value
#endif

#if PIXEL_FORMAT_COMPONENTS == 4
	#define SAMPLE_FMT AF4
#elif PIXEL_FORMAT_COMPONENTS == 3
	#define SAMPLE_FMT AF3
#elif PIXEL_FORMAT_COMPONENTS == 2
	#define SAMPLE_FMT AF2
#else
    #define PIXEL_FORMAT_COMPONENTS 1
	#define SAMPLE_FMT AF1
#endif

#if defined(PIXEL_FORMAT_FLOAT)
	#if PIXEL_FORMAT_COMPONENTS == 4
		#define PIXEL_FMT FLOAT4_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 3
		#define PIXEL_FMT FLOAT3_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 2
		#define PIXEL_FMT FLOAT2_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 1
		#define PIXEL_FMT FLOAT_FMT
	#endif
#elif defined(PIXEL_FORMAT_UNORM)
	#if PIXEL_FORMAT_COMPONENTS == 4
		#define PIXEL_FMT UNORM4_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 3
		#define PIXEL_FMT UNORM3_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 2
		#define PIXEL_FMT UNORM2_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 1
		#define PIXEL_FMT UNORM_FMT
	#endif
#elif defined(PIXEL_FORMAT_SNORM)
	#if PIXEL_FORMAT_COMPONENTS == 4
		#define PIXEL_FMT SNORM4_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 3
		#define PIXEL_FMT SNORM3_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 2
		#define PIXEL_FMT SNORM2_FMT
	#elif PIXEL_FORMAT_COMPONENTS == 1
		#define PIXEL_FMT SNORM_FMT
	#endif
#endif

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
    DECL_UNIFORM(uint, Mips)
    DECL_UNIFORM(uint, NumWorkGroupsPerSlice)
    DECL_UNIFORM(uint2, WorkGroupOffset)
END_CBUFFER

DefineRWStructBuffer(CS, AtomicCounters, 0, uint, COHERENT);

DefineRWTextureArray(ImgSrc, 1, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);

DefineRWTextureArray(ImgDst0, 2, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst1, 3, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst2, 4, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst3, 5, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst4, 6, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst5, 7, PIXEL_FMT, PIXEL_FORMAT, COHERENT);
DefineRWTextureArray(ImgDst6, 8, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst7, 9, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst8, 10, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst9, 11, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst10, 12, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);
DefineRWTextureArray(ImgDst11, 13, PIXEL_FMT, PIXEL_FORMAT, NON_COHERENT);

#define A_GPU 1
#define SPD_NO_WAVE_OPERATIONS 1

#if defined(GLSL)
#	define A_GLSL 1
#else
#	define A_HLSL 1
#endif


#include "ffx_a.h"

groupshared AU1 spdCounter;

groupshared SAMPLE_FMT spdIntermediate[16][16];

AF4 SpdLoadSourceImage(ASU2 p, AU1 slice)
{
    SAMPLE_FMT result = RW_textureLoad(ImgSrc, uint3(p, slice));
#if defined(SRGB)
    UNROLL_LOOP
    for (int component = 0; component < min(PIXEL_FORMAT_COMPONENTS, 3); ++component)
        INDEX_SAMPLE(result, component) = AFromSrgbF1(INDEX_SAMPLE(result, component));
#endif
    return gvec4(result);
}

AF4 SpdLoad(ASU2 tex, AU1 slice)
{
    SAMPLE_FMT result = RW_textureLoad(ImgDst5, uint3(tex, slice));
#if defined(SRGB)
    UNROLL_LOOP
    for (int component = 0; component < min(PIXEL_FORMAT_COMPONENTS, 3); ++component)
        INDEX_SAMPLE(result, component) = AFromSrgbF1(result[component]);
#endif
    return gvec4(result);
}

void SpdStore(ASU2 pix, AF4 outValue, AU1 index, AU1 slice)
{
    if (index >= Mips)
        return;

    SAMPLE_FMT result;
    int component;

#if defined(SRGB)
    UNROLL_LOOP
    for (component = 0; component < min(PIXEL_FORMAT_COMPONENTS, 3); ++component)
        INDEX_SAMPLE(outValue, component) = AToSrgbF1(outValue[component]);
#endif

    UNROLL_LOOP
    for (component = 0; component < PIXEL_FORMAT_COMPONENTS; ++component)
        INDEX_SAMPLE(result, component) = outValue[component];

    switch (index) {
        case 0: RW_textureStore(ImgDst0, uint3(pix, slice), result); break;
        case 1: RW_textureStore(ImgDst1, uint3(pix, slice), result); break;
        case 2: RW_textureStore(ImgDst2, uint3(pix, slice), result); break;
        case 3: RW_textureStore(ImgDst3, uint3(pix, slice), result); break;
        case 4: RW_textureStore(ImgDst4, uint3(pix, slice), result); break;
        case 5: RW_textureStore(ImgDst5, uint3(pix, slice), result); break;
        case 6: RW_textureStore(ImgDst6, uint3(pix, slice), result); break;
        case 7: RW_textureStore(ImgDst7, uint3(pix, slice), result); break;
        case 8: RW_textureStore(ImgDst8, uint3(pix, slice), result); break;
        case 9: RW_textureStore(ImgDst9, uint3(pix, slice), result); break;
        case 10: RW_textureStore(ImgDst10, uint3(pix, slice), result); break;
        case 11: RW_textureStore(ImgDst11, uint3(pix, slice), result); break;
        default: break;
    }
}

void SpdIncreaseAtomicCounter(AU1 slice)
{
    InterlockedAdd(AtomicCounters[slice], 1, spdCounter);
}

AU1 SpdGetAtomicCounter()
{
    return spdCounter;
}

void SpdResetAtomicCounter(AU1 slice)
{
    AtomicCounters[slice] = 0;
}

AF4 SpdLoadIntermediate(AU1 x, AU1 y)
{
    return gvec4(spdIntermediate[x][y]);
}

void SpdStoreIntermediate(AU1 x, AU1 y, AF4 value)
{
    UNROLL_LOOP
    for (int component = 0; component < PIXEL_FORMAT_COMPONENTS; ++component)
        INDEX_SAMPLE(spdIntermediate[x][y], component) = value[component];
}

AF4 SpdReduce4(AF4 v0, AF4 v1, AF4 v2, AF4 v3)
{
    SAMPLE_FMT result;
    UNROLL_LOOP
    for (int component = 0; component < PIXEL_FORMAT_COMPONENTS; ++component)
    {
#if defined(REDUCE_AVERAGE)
        INDEX_SAMPLE(result, component) = (v0[component] + v1[component] + v2[component] + v3[component]) * 0.25f;
#elif defined(REDUCE_MIN)
        INDEX_SAMPLE(result, component) = min(v0[component], v1[component], v2[component], v3[component]);
#elif defined(REDUCE_MAX)
        INDEX_SAMPLE(result, component) = max(v0[component], v1[component], v2[component], v3[component]);
#else
        #error "Missing REDUCE type define"
#endif
    }
    return gvec4(result);
}

#include "ffx_spd.h"

BEGIN_COMPUTE_SHADER(256, 1, 1)
    SpdDownsample(
        AU2(DISPATCH_GROUP_ID.xy),
        AU1(GROUP_THREAD_INDEX),
        AU1(Mips),
        AU1(NumWorkGroupsPerSlice),
        AU1(DISPATCH_GROUP_ID.z),
        AU2(WorkGroupOffset));
END_COMPUTE_SHADER

#ifdef RENDER_STATE
    SLOTS_LAYOUT = MiscCompute;
#endif