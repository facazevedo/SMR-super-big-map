#define RESOURCE_REGISTERS
#define regTerrainParams 3

#include "Common.fh"
#include "Bindless.fh"
#include "Terrain.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"
#include "TemperatureVisualization.fh"
#include "MeshDebugModes.h"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(float2, Offset)
	DECL_UNIFORM(float, VertDistance)
	#if !defined(PASS_DEPTH_ONLY)
		DECL_UNIFORM(float, TexturesSize)
	#endif
END_CBUFFER

DefineSampler(PS, AnisotropicClamp, 6);

DEFINE_VERT_INP
	DECL_VATTR(float32_c3, pos);
ENDDEF_VERT_INP

#if defined(PASS_DEPTH_ONLY)

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	float4 wpos = float4(VATTR(pos), 1.0f);
	wpos.xy = Offset + wpos.xy * VertDistance;
	
	wpos.z = (wpos.z + tex2DFetch(GetTerrainHeightMap(), int2(wpos.xy)).x) * TerrainHeightScale;
	wpos.xy *= TerrainScale;
	VERT_POS = TRANSFORM(wpos, ViewProjection);
END_VERT_SHADER

DEFINE_FRAG_OUTP
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = True;
	DEPTH_FUNC = D_FUNC;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 0;
	CULL = Front;
	DEPTH_CLIP = False;
	DATA_FORMAT_DS = fmt_unorm16_c1;
	SHADOW_BIAS_CLASS = Terrain;
	SLOTS_LAYOUT = TerrainRender;
	WIREFRAME_CLASS = Terrain;
#endif

#elif defined(PASS_DEFER)

#define NO_REACTIVE_MASK
#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS
	DECL_INTERP(float3, wpos);
	DECL_INTERP(float2, local_pos);
#if defined(MOTION_DATA)
	//DECL_NONPERSPECTIVE_INTERP(float3, proj_motion);
	DECL_INTERP(float3, proj_motion);
#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	float4 wpos = float4(VATTR(pos), 1.0f);
	wpos.xy = Offset + wpos.xy * VertDistance;
	INTERP(wpos).xy = wpos.xy;

	wpos.z = (wpos.z + tex2DFetch(GetTerrainHeightMap(), int2(wpos.xy)).x) * TerrainHeightScale;
	INTERP(wpos).z = wpos.z;

	wpos.xy *= TerrainScale;
	VERT_POS = TRANSFORM(wpos, ViewProjection);

	INTERP(wpos).z = wpos.z;

	INTERP(local_pos) = VATTR(pos).xy * VertDistance;
#if defined(MOTION_DATA)
	FillMotionData(wpos, INTERP(proj_motion));
#endif
END_VERT_SHADER

BEGIN_FRAG_SHADER
	uint chunk = FetchTerrainChunkIndex(int2(INTERP(wpos).xy / TerrainNodeSize));
	float2 uv = REMAP_CLAMP(ChunkInfo[chunk].pos,
							ChunkInfo[chunk].pos + ChunkInfo[chunk].GetSize(),
							INTERP(wpos).xy);

	float inv_chunk_size = 1.0f / (float)ChunkInfo[chunk].GetSize();
	float2 dx = ddx(INTERP(local_pos)) * inv_chunk_size;
	float2 dy = ddy(INTERP(local_pos)) * inv_chunk_size;

	MaterialData material_data;
	InitializeMaterialData(material_data);
	material_data.is_terrain = true;

	float2 normal_tc = INTERP(wpos).xy * TexturesSize;

	TChunkInfo chunkInfo = ChunkInfo[chunk];
	material_data.base_color = MeshDebugOverrideBaseColor(uv, tex2DGrad(GetBindlessTexture(chunkInfo.BaseColorMap), uv, dx, dy, AnisotropicClampPS));
	float3 chunk_normal = MeshDebugOverrideNormal(DecodeNormal2(tex2DGrad(GetBindlessTexture(chunkInfo.NormalMap), uv, dx, dy, AnisotropicClampPS).xy));
	float2 rm = MeshDebugOverrideRM(tex2DGrad(GetBindlessTexture(chunkInfo.RoughnessMap), uv, dx, dy, AnisotropicClampPS)).xy;
	material_data.roughness = rm.x;
	SetMetallic(material_data, rm.y);
	if (chunkInfo.HasSI())
		material_data.emissive = MeshDebugOverrideSI(tex2DGrad(GetBindlessTexture(chunkInfo.EmissiveMap), uv, dx, dy, AnisotropicClampPS));
	float height = tex2DGrad(GetBindlessTexture(chunkInfo.HeightMap), uv, dx, dy, AnisotropicClampPS).x;

	float3 terrain_normal = FetchCompressedNormalmap(GetTerrainNormalMap(), normal_tc, AnisotropicClampPS);
	material_data.normal = MixNormal(terrain_normal, chunk_normal);
	material_data.geometry_normal = terrain_normal;
	
	material_data.special = 1 - height * 0.5f;
	material_data.depth_displacement = height * DepthDisplacementScale;

	BRANCH
	if (IsFrostEnabled())
	{
		const float3 noise_pos = float3(INTERP(wpos).xy * TerrainScale, INTERP(wpos).z);
		material_data.special = 1.0f - saturate(1.0f - distance(noise_pos, EyePosWorld) / 20000) * height;
		material_data.special += CalcFrostNoise(noise_pos, TemperatureVisualizationParams[TemperatureVisualizationParamsTerrain]) * 2.0f - 1.0f;
	}

#if defined(DEBUG_ENABLED)
	if (MeshDebugMode == MeshDebugModeTerrainHeight)
		material_data.base_color.xyz = broadcast3(height);
#endif

#if defined(MOTION_DATA)
	material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(proj_motion));
#endif

	EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));

#if defined(MOTION_DATA)
	FRAG_OUT(motion_vectors) = gvec4(material_data.motion_vector);
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = True;
	DEPTH_FUNC = D_FUNC;
	STENCIL = False;
	CULL = Back;
	SLOTS_LAYOUT = TerrainRender;
	WIREFRAME_CLASS = Terrain;
#endif

#endif