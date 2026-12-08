#include "Common.fh"

#if !defined(VERTICAL)
#	define HORIZONTAL
#endif

DefineRWTextureArray(SplatMaps, 0, UNORM_FMT, unorm8_c1, NON_COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int2, PixelsPerThread)
	DECL_UNIFORM(int2, LastActivePixel)
	DECL_UNIFORM(int, SkirtSize)
	DECL_UNIFORM_ARR(int4, TextureIds, 64)
	DECL_UNIFORM_ARR(int4, KernelOffsets, 64)
	DECL_UNIFORM_ARR(int4, KernelSizes, 64)
	DECL_UNIFORM_ARR(float4, Kernels, DUMMY_ARRAY_SIZE)
END_CBUFFER

DefineStructBuffer(CS, TypeRects, 0, int4);

#define NUM_THREADS 16u

groupshared int strengths[NUM_THREADS * 128];

#if defined(HORIZONTAL)
BEGIN_COMPUTE_SHADER(64, NUM_THREADS, 1)
	int2 pixel_pos = int2(DISPATCH_THREAD_ID.x * PixelsPerThread.x,
						  DISPATCH_THREAD_ID.y);
	int texture_idx = TextureIds[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int4 texture_rect = TypeRects[texture_idx];

	int kernel_size = KernelSizes[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int kernel_offset =  KernelOffsets[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int offset = (pixel_pos.y % NUM_THREADS) * 128 + pixel_pos.x / 4u;

	bool valid_pixel = !(any(lessThan(pixel_pos + kernel_size + PixelsPerThread, texture_rect.xy)) || any(lessThan(texture_rect.zw, pixel_pos - kernel_size)));
	//valid_pixel = true;
	if (valid_pixel) {
		for (int x = 0; x < PixelsPerThread.x / 4; ++x)
			strengths[offset + x] = 0;
	
		for (int x = 0; x < PixelsPerThread.x; ++x)
		{
			uint strength = (uint)(RW_textureLoad(SplatMaps, uint3(pixel_pos + int2(x, 0), texture_idx)).x * 255.0f);
			int shift = x % 4u; 
			strengths[offset + x / 4u] |= strength << (shift * 8);
		}
	}

	GroupMemoryBarrierWithGroupSync();

	if (valid_pixel) {
		for (int x = 0; x < PixelsPerThread.x; ++x)
		{
			int2 write_pos = pixel_pos + int2(x, 0);

			if ((write_pos.x < SkirtSize) || (write_pos.x > LastActivePixel.x))
				continue;

			float strength = 0.0f;
			for (int k = -kernel_size; k <= kernel_size; ++k)
			{
				int shift = (x + k) % 4;
				int modifier = k < 0 ? -3 : 0;
				float curr_strength = ((strengths[offset + (x + k + modifier) / 4] >> (shift * 8)) & 0xFF) / 255.0f;
				int kernel_id = kernel_offset + kernel_size + k;

				strength += curr_strength * Kernels[kernel_id / 4u][kernel_id % 4u];
			}
			RW_textureStore(SplatMaps, uint3(write_pos, texture_idx), strength);
		}
	}
#elif defined(VERTICAL)
BEGIN_COMPUTE_SHADER(NUM_THREADS, 64, 1)
	int2 pixel_pos = int2(DISPATCH_THREAD_ID.x,
						  DISPATCH_THREAD_ID.y * PixelsPerThread.y);
	int texture_idx = TextureIds[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int4 texture_rect = TypeRects[texture_idx];

	int kernel_size = KernelSizes[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int kernel_offset =  KernelOffsets[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];
	int offset = (pixel_pos.x % NUM_THREADS) * 128 + pixel_pos.y / 4u;

	bool valid_pixel = !(any(lessThan(pixel_pos + kernel_size + PixelsPerThread, texture_rect.xy)) || any(lessThan(texture_rect.zw, pixel_pos - kernel_size)));
	//valid_pixel = true;
	if (valid_pixel) {
		for (int y = 0; y < PixelsPerThread.y / 4; ++y)
			strengths[offset + y] = 0;

		for (int y = 0; y < PixelsPerThread.y; ++y)
		{
			uint strength = (uint)(RW_textureLoad(SplatMaps, uint3(pixel_pos + int2(0, y), texture_idx)).x * 255.0f);
			int shift = y % 4u; 
			strengths[offset + y / 4u] |= strength << (shift * 8);
		}
	}

	GroupMemoryBarrierWithGroupSync();

	if (valid_pixel) {
		for (int y = 0; y < PixelsPerThread.y; ++y)
		{
			int2 write_pos = pixel_pos + int2(0, y);

			if ((write_pos.x < SkirtSize) || (write_pos.x > LastActivePixel.x))
				continue;
			if ((write_pos.y < SkirtSize) || (write_pos.y > LastActivePixel.y))
				continue;

			float strength = 0.0f;
			for (int k = -kernel_size; k <= kernel_size; ++k)
			{	
				int shift = (y + k) % 4;
				int modifier = k < 0 ? -3 : 0;
				float curr_strength = ((strengths[offset + (y + k + modifier) / 4] >> (shift * 8)) & 0xFF) / 255.0f;
				int kernel_id = kernel_offset + kernel_size + k;

				strength += curr_strength * Kernels[kernel_id / 4u][kernel_id % 4u];
			}
			RW_textureStore(SplatMaps, uint3(write_pos, texture_idx), strength);
		}
	}
#endif

END_COMPUTE_SHADER


#ifdef RENDER_STATE
	SLOTS_LAYOUT = TerrainCompute;
#endif