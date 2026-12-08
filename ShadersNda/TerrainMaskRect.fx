#include "Common.fh"

DefineTextureArray(CS, SplatMaps, 0, FLOAT_FMT);

DefineRWStructBuffer(CS, TypeRects, 0, int4, COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM_ARR(int4, TextureIds, 256 / 4)
	DECL_UNIFORM(int2, UsedSize)
	DECL_UNIFORM(int, TilePixels)
END_CBUFFER


BEGIN_COMPUTE_SHADER(8, 8, 1)
	uint tex = TextureIds[DISPATCH_THREAD_ID.z / 4u][DISPATCH_THREAD_ID.z % 4u];

	int2 pixTile = int2(DISPATCH_THREAD_ID.xy * TilePixels);

	const int BIG = 100000;
	int4 rect = int4(BIG, BIG, -BIG, -BIG);

	for (int y = 0;y < TilePixels; ++y) {
		for (int x = 0; x < TilePixels; ++x) {
			int2 pixCoord = pixTile + int2(x, y);
			if (any(greaterThanEqual(pixCoord, UsedSize)))
				continue;

			float strength = tex2DFetch(SplatMaps, int3(pixCoord, tex));
			if (strength > 0) {
				rect.xy = min(rect.xy, pixCoord);
				rect.zw = max(rect.zw, pixCoord);
			}
		}		
	}

	if (all(lessThanEqual(rect.xy, rect.zw))) {
		int dummy;
		InterlockedMin(TypeRects[tex].x, rect.x, dummy);
		InterlockedMin(TypeRects[tex].y, rect.y, dummy);
		InterlockedMax(TypeRects[tex].z, rect.z, dummy);
		InterlockedMax(TypeRects[tex].w, rect.w, dummy);
	}
END_COMPUTE_SHADER


#ifdef RENDER_STATE
	SLOTS_LAYOUT = TerrainCompute;
#endif