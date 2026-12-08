#include "Common.fh"

#define A_GPU 1

#if defined(GLSL)
#	define A_GLSL 1
#else
#	define A_HLSL 1
#endif

#if defined(PASS_FSR_UPSCALE_FP32)
#	define FSR_UPSCALE
#	define UAV_FORMAT PROJ_BACK_BUFFER_LINEAR_FMT
#   define CMP_FORMAT FLOAT4_FMT
#elif defined(PASS_FSR_RCAS_FP32)
#	define FSR_RCAS
#	define UAV_FORMAT PROJ_BACK_BUFFER_LINEAR_FMT
#	define CMP_FORMAT UNORM4_FMT
#endif

#include "ffx_a.h"

DefineTexture2D(CS, Src, 0, CMP_FORMAT);
DefineRWTexture2D(Dst, 0, CMP_FORMAT, UAV_FORMAT, NON_COHERENT);

AF3 CorrectOutput(AF3 c)
{
	return c;
}

#if defined(FSR_UPSCALE)
	#define FSR_EASU_F 1

	AF4 FsrEasuRF(AF2 p) { return tex2DGatherRed(Src, p, LinearClampCS); }
	AF4 FsrEasuGF(AF2 p) { return tex2DGatherGreen(Src, p, LinearClampCS); }
	AF4 FsrEasuBF(AF2 p) { return tex2DGatherBlue(Src, p, LinearClampCS); }
#else
	#define FSR_RCAS_F 1

	AF4 FsrRcasLoadF(ASU2 p) { return tex2DFetch(Src, p); }
	void FsrRcasInputF(inout AF1 r, inout AF1 g, inout AF1 b) {}
#endif // FSR_UPSCALE


#include "ffx_fsr1.h"

struct FsrData {
	uint4 Const0;
	uint4 Const1;
	uint4 Const2;
	uint4 Const3;
};


BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
#if defined(FSR_UPSCALE)
	DECL_UNIFORM(FsrData, FsrUpscaleData)
#else
	DECL_UNIFORM(FsrData, FsrRcasData)
#endif
END_CBUFFER

void FsrFilter(int2 pos)
{
#if defined(FSR_UPSCALE)
	AF3 c;
	FsrEasuF(c, pos, FsrUpscaleData.Const0, FsrUpscaleData.Const1, FsrUpscaleData.Const2, FsrUpscaleData.Const3);
	c = CorrectOutput(c);
	RW_textureStore(Dst, pos, AF4(c, 1));
#else // !FSR_UPSCALE
	AF3 c;
	FsrRcasF(c.r, c.g, c.b, pos, FsrRcasData.Const0);
	c = CorrectOutput(c);
	RW_textureStore(Dst, pos, AF4(c, 1));
#endif // FSR_UPSCALE
}

BEGIN_COMPUTE_SHADER(64, 1, 1)
	// Do remapping of local xy in workgroup for a more PS-like swizzle pattern.
	AU2 gxy = ARmp8x8(DISPATCH_THREAD_ID.x) + AU2(DISPATCH_GROUP_ID.x << 4u, DISPATCH_GROUP_ID.y << 4u);
	FsrFilter(gxy);
	gxy.x += 8u;
	FsrFilter(gxy);
	gxy.y += 8u;
	FsrFilter(gxy);
	gxy.x -= 8u;
	FsrFilter(gxy);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = PostProcessCompute;
#endif