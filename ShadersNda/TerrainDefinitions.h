#ifndef __TERRAIN_DEFINITIONS_H
#define __TERRAIN_DEFINITIONS_H

#include "CppSharedIncludeHeader.h"

#define TERRAIN_CHUNK_SIZE_MASK 0x00FFFFFFu
#define TERRAIN_CHUNK_FLAG_HAS_SI (1u << 24)
#define TERRAIN_CHUNK_MAP_COUNT 5
#define TERRAIN_TYPE_COUNT 256
#define TERRAIN_MAX_CHUNKS 256

struct TTypeParams
{
#if defined(__cplusplus)
	uint palette[4];
#else
	uint4 palette;
#endif
	float2 offset;
	uint size : 31;
	uint inside : 1;
	float sin;
	float cos;
	float blur_radii;
	float base_height;
	float height_scale;
#if defined(__cplusplus)
	HR::MaterialTexSet material_maps;
#else
	MaterialTexSet material_maps;
#endif

	float GetSize() METHOD_CONST {
		return float(size) * 0.01f;
	}
	bool IsInside() METHOD_CONST {
		return inside != 0;
	}
};

struct TChunkInfo
{
	uint2 pos;
	uint size_flags;
#if defined(__cplusplus)
	uint maps[TERRAIN_CHUNK_MAP_COUNT];
#else
	uint BaseColorMap;
	uint NormalMap;
	uint RoughnessMap;
	uint EmissiveMap;
	uint HeightMap;
#endif

	uint GetSize() METHOD_CONST {
		return size_flags & TERRAIN_CHUNK_SIZE_MASK;
	}
	bool HasSI() METHOD_CONST {
		return (size_flags & TERRAIN_CHUNK_FLAG_HAS_SI) != 0;
	}
};

#if defined(regTerrainParams) || defined(__cplusplus)
BEGIN_CBUFFER(TerrainParams, regTerrainParams)
	DECL_UNIFORM_ARR(TTypeParams, TerrainTypeInfo, TERRAIN_TYPE_COUNT)
	DECL_UNIFORM(uint, TerrainHeightMapHandle)
	DECL_UNIFORM(uint, TerrainNormalMapHandle)
	DECL_UNIFORM(uint, WaterDistanceFieldHandle)
	DECL_UNIFORM(uint, TerrainChunkIndexMapHandle)
	DECL_UNIFORM_ARR(TChunkInfo, ChunkInfo, TERRAIN_MAX_CHUNKS)
END_CBUFFER
#endif

#include "CppSharedIncludeFooter.h"

#endif // #ifndef __TERRAIN_DEFINITIONS_H
