#include "Common.fh"
#include "TerrainCompressBC1.fh"
#include "TerrainCompressBC4.fh"
#include "TerrainCompressBC5.fh"
#include "Terrain.fh"

#pragma warning(disable : 4714)

DefineTexture2D(CS, splat_gb0, 0, FLOAT4_FMT);
DefineTexture2D(CS, splat_gb1, 1, FLOAT4_FMT);
DefineTexture2D(CS, splat_gb2, 2, FLOAT4_FMT);

DefineRWTexture2D(CompressedTextureNormal,        0, UINT4_FMT, uint32_c4, NON_COHERENT);
DefineRWTexture2D(CompressedTextureRGB,           1, UINT2_FMT, uint32_c2, NON_COHERENT);
DefineRWTexture2D(CompressedTextureRM,            2, UINT4_FMT, uint32_c4, NON_COHERENT);
DefineRWTexture2D(CompressedTextureSI,            3, UINT2_FMT, uint32_c2, NON_COHERENT);
DefineRWTexture2D(CompressedTextureHeight,        4, UINT2_FMT, uint32_c2, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int4, Rect)
	DECL_UNIFORM(int, Lod)
END_CBUFFER

MaterialData LoadMaterialData(int2 pos, int2 offset)
{
	return DecodeSplatGBuffers(
		tex2DFetchLodOffset(splat_gb0, pos, Lod, offset),
		tex2DFetchLodOffset(splat_gb1, pos, Lod, offset),
		tex2DFetchLodOffset(splat_gb2, pos, Lod, offset),
		false
	);
}

BEGIN_COMPUTE_SHADER(16, 16, 1)
	int2 thread_pos = int2(DISPATCH_THREAD_ID.xy + uint2(Rect.xy) / 4u);
	int2 pixel_pos = thread_pos * 4;
	if (any(greaterThanEqual(pixel_pos, Rect.zw))) return;

	#if BC == 1

		//Compress the RGB components of the basecolor to BC1
		float3 block_color[16];
		
		uint2 dest_color;
		
		UNROLL_LOOP
		for (int yc = 0; yc < 4; ++yc)
		{
			UNROLL_LOOP
			for (int xc = 0; xc < 4; ++xc)
			{
				MaterialData materialData = LoadMaterialData(pixel_pos, int2(xc, yc));
				block_color[yc * 4 + xc] = materialData.base_color.xyz;
			}
		}
		CompressBC1(dest_color, block_color);
		RW_textureStore(CompressedTextureRGB, thread_pos, dest_color);

	#elif BC == 4

		//Compress the roughness and metallic to BC5 and the height to BC4
		float block_si[16];
		float block_height[16];

		uint2 dest_height;
		uint2 dest_si;

		UNROLL_LOOP
		for (int yr = 0; yr < 4; ++yr)
		{
			UNROLL_LOOP
			for (int xr = 0; xr < 4; ++xr)
			{
				MaterialData materialData = LoadMaterialData(pixel_pos, int2(xr, yr));
				block_si[yr * 4 + xr] = materialData.emissive;
				block_height[yr * 4 + xr] = materialData.depth_displacement;
			}
		}
		CompressBC4(dest_height, block_height);
		RW_textureStore(CompressedTextureHeight, thread_pos, dest_height);
		CompressBC4(dest_si, block_si);
		RW_textureStore(CompressedTextureSI, thread_pos, dest_si);

	#elif BC == 5

		//Compress the UV components of the normals to BC5
		float block_normal_u[16];
		float block_normal_v[16];
		float block_roughness[16];
		float block_metallic[16];
		
		uint4 dest_normal;
		uint4 dest_rm;
		
		UNROLL_LOOP
		for (int yn = 0; yn < 4; ++yn)
		{
			UNROLL_LOOP
			for (int xn = 0; xn < 4; ++xn)
			{
				MaterialData materialData = LoadMaterialData(pixel_pos, int2(xn, yn));
				block_normal_u[yn * 4 + xn] = materialData.normal.x;
				block_normal_v[yn * 4 + xn] = materialData.normal.y;
				block_roughness[yn * 4 + xn] = materialData.roughness;
				block_metallic[yn * 4 + xn] = GetMetallic(materialData);
			}
		}
		CompressBC5(dest_normal, block_normal_u, block_normal_v);
		RW_textureStore(CompressedTextureNormal, thread_pos, dest_normal);
		CompressBC5(dest_rm, block_roughness, block_metallic);
		RW_textureStore(CompressedTextureRM, thread_pos, dest_rm);

	#endif

END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = TerrainCompute;
#endif
