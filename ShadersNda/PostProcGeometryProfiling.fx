#include "Common.fh"
#include "GBufferUtils.fh"
#include "PostProcDefinitions.h"

#if defined(PASS_GEOMETRY_HEATMAP_GENERATE)

	DefineTexture2D(PS, GeometryVertices, 0, FLOAT4_FMT);
	DefineRWTexture2D(GeometryHeatmap, 0, UINT_FMT, uint32_c1, NON_COHERENT);

	#define NUM_THREADS_X 8
	#define NUM_THREADS_Y 8

	BEGIN_COMPUTE_SHADER(NUM_THREADS_X, NUM_THREADS_Y, 1)
		uint2 verticesSize = tex2DSize(GeometryVertices).xy;
		uint2 heatmapSize = tex2DSize(GeometryHeatmap).xy;
		uint2 sectorSize = (verticesSize + heatmapSize - 1) / heatmapSize;
		uint2 sectorBase = DISPATCH_THREAD_ID.xy * sectorSize;

		uint sectorCount = 0;
		for (uint x = 0; x < sectorSize.x; ++x)
		{
			for (uint y = 0; y < sectorSize.y; ++y)
			{
				float verticesCount = tex2DFetch(GeometryVertices, sectorBase + int2(x, y)).x;
				sectorCount += uint(verticesCount * BIT_MASK(16));
			}
		}

		RW_textureStore(GeometryHeatmap, int2(DISPATCH_THREAD_ID.xy), sectorCount);
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = PostProcessCompute;
	#endif

#elif defined(PASS_GEOMETRY_HEATMAP_VISUALIZE)

	DefineTexture2D(PS, GeometryHeatmap, 0, UINT_FMT);
	DefineTexture2D(PS, SceneCopyMap, 1, FLOAT3_FMT);

	BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
		DECL_UNIFORM(float2, RenderTargetParams)
		DECL_UNIFORM(TGeometryHeatmapParams, GeometryHeatmapParams)
	END_CBUFFER

	DEFINE_VERT_INP
		FULLSCREEN_QUAD_ATTRIBUTES
	ENDDEF_VERT_INP

	DEFINE_INTERPS
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
	ENDDEF_FRAG_OUTP

	BEGIN_FRAG_SHADER
		float3 originalColor = tex2DFetch(SceneCopyMap, uint2(FRAG_POS)).xyz;

		uint2 heatmapSize = tex2DSize(GeometryHeatmap).xy;
		uint2 sectorSize = uint2((rcp(RenderTargetParams) + heatmapSize - 1) / heatmapSize);
		
		float vertexPerPixel = tex2DFetch(GeometryHeatmap, uint2(FRAG_POS) / sectorSize).x / (sectorSize.x * sectorSize.y);
		
		const float4 ColorMax = UnpackBGRA(GeometryHeatmapParams.ColorMax);
		const float4 ColorMin = UnpackBGRA(GeometryHeatmapParams.ColorMin);
		const float VertexPerPixelThreshold = GeometryHeatmapParams.VertexPerPixelThreshold;

		float4 color = float4(Desaturate(originalColor, 1.0f), 1.0f);
		if (vertexPerPixel >= VertexPerPixelThreshold / 2)
			color = float4(lerp(ColorMin, ColorMax, vertexPerPixel / (VertexPerPixelThreshold * 6)));
		
		FRAG_OUT(main) = color;
	END_FRAG_SHADER

	#ifdef RENDER_STATE
		BLEND = True;
		BLEND_SRC = SrcAlpha;
		BLEND_DST = InvSrcAlpha;
		BLEND_FUNC = Add;
		DEPTH = False;
		STENCIL = False;
		WRITE_MASK = 7;
		SLOTS_LAYOUT = PostProcess;
	#endif

#else

	#error Unknown pass!

#endif