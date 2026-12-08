#include "Common.fh"

// --------------------------------------------------------------------------------------
// Depth reduction courtesy of https://mynameismjp.wordpress.com/2013/09/10/shadow-maps/
// and https://software.intel.com/en-us/articles/sample-distribution-shadow-maps
// --------------------------------------------------------------------------------------

#if defined(PIXEL)

    BEGIN_CBUFFER(MainParams, 0)
        DECL_UNIFORM(float2, RenderTargetParams)
    END_CBUFFER

    #if defined(STEP_INITIAL)
        DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
    #elif defined(STEP_REDUCE)
        DefineTexture2D(PS, ReductionMap, 0, FLOAT2_FMT);
    #endif

    float Min4(in float4 values)
    {
        #if defined(STEP_INITIAL)
            #define VALIDATE(val) (val >     1e-5 ? val : 1.0f)
        #else
            #define VALIDATE(val) (val)
        #endif
        return min(VALIDATE(values.x), VALIDATE(values.y), VALIDATE(values.z), VALIDATE(values.w));
        #undef VALIDATE
    }

    float Max4(in float4 values)
    {
        #if defined(STEP_INITIAL)
            #define VALIDATE(val) (val >     1e-5 ? val : 0.0f)
        #else
            #define VALIDATE(val) (val)
        #endif
        return max(VALIDATE(values.x), VALIDATE(values.y), VALIDATE(values.z), VALIDATE(values.w));
        #undef VALIDATE
    }

    DEFINE_FRAG_OUTP
        DECL_FO_RT(float16_c2, depth, 0);
    ENDDEF_FRAG_OUTP

    DEFINE_VERT_INP
        FULLSCREEN_QUAD_ATTRIBUTES
    ENDDEF_VERT_INP

    DEFINE_INTERPS
    ENDDEF_INTERPS

    BEGIN_VERT_SHADER
        VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
    END_VERT_SHADER

    BEGIN_FRAG_SHADER
        float2 samplePos = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
        float minDepth = 0.0; 
        float maxDepth = 1.0;

    #if defined(STEP_INITIAL)

        float4 depthSamples0 = tex2DGatherRedOffset(DepthMap, samplePos, int2( 1,  1), PointClampPS);
        float4 depthSamples1 = tex2DGatherRedOffset(DepthMap, samplePos, int2( 1, -1), PointClampPS);
        float4 depthSamples2 = tex2DGatherRedOffset(DepthMap, samplePos, int2(-1,  1), PointClampPS);
        float4 depthSamples3 = tex2DGatherRedOffset(DepthMap, samplePos, int2(-1, -1), PointClampPS);

        minDepth = Min4(float4(Min4(depthSamples0), Min4(depthSamples1), Min4(depthSamples2), Min4(depthSamples3)));
        maxDepth = Max4(float4(Max4(depthSamples0), Max4(depthSamples1), Max4(depthSamples2), Max4(depthSamples3)));

    #elif defined(STEP_REDUCE)

        float4 minSamples0 = tex2DGatherRedOffset(ReductionMap, samplePos, int2( 1,  1), PointClampPS);
        float4 minSamples1 = tex2DGatherRedOffset(ReductionMap, samplePos, int2( 1, -1), PointClampPS);
        float4 minSamples2 = tex2DGatherRedOffset(ReductionMap, samplePos, int2(-1,  1), PointClampPS);
        float4 minSamples3 = tex2DGatherRedOffset(ReductionMap, samplePos, int2(-1, -1), PointClampPS);

        float4 maxSamples0 = tex2DGatherGreenOffset(ReductionMap, samplePos, int2( 1,  1), PointClampPS);
        float4 maxSamples1 = tex2DGatherGreenOffset(ReductionMap, samplePos, int2( 1, -1), PointClampPS);
        float4 maxSamples2 = tex2DGatherGreenOffset(ReductionMap, samplePos, int2(-1,  1), PointClampPS);
        float4 maxSamples3 = tex2DGatherGreenOffset(ReductionMap, samplePos, int2(-1, -1), PointClampPS);

		minDepth = Min4(float4(Min4(minSamples0), Min4(minSamples1), Min4(minSamples2), Min4(minSamples3)));
		maxDepth = Max4(float4(Max4(maxSamples0), Max4(maxSamples1), Max4(maxSamples2), Max4(maxSamples3)));

    #endif

        FRAG_OUT(depth) = float4(minDepth, maxDepth, 0.0f, 0.0f);
    END_FRAG_SHADER

    #ifdef RENDER_STATE
        DEPTH = False;
        STENCIL = False;
        BLEND = False;
        WRITE_MASK = 3;
        CULL = None;
        SLOTS_LAYOUT = MiscGraphics;
    #endif

#else

    BEGIN_CBUFFER(MainParams, 0)
        DECL_UNIFORM(int2, InputMapSize)
    END_CBUFFER

    #define ReductionTGSize 32
    #define NumThreads (ReductionTGSize)

    #if defined(STEP_INITIAL)
        DefineTexture2D(CS, DepthMap, 0, FLOAT_FMT);
    #elif defined(STEP_REDUCE)
        DefineTexture2D(CS, ReductionMap, 0, FLOAT2_FMT);
    #endif

    DefineRWTexture2D(OutputMap, 0, FLOAT2_FMT, float16_c2, NON_COHERENT);

    groupshared float2 rowSamples[NumThreads];

    BEGIN_COMPUTE_SHADER(ReductionTGSize, 1, 1)
        float2 rowMinMax = float2(1.0, 0.0);

    // First step of the depth reduction
    #if defined(STEP_INITIAL)
        for (int x = 0; x < NumThreads; ++x) {
            int2 samplePos = int2(DISPATCH_GROUP_ID.xy) * NumThreads + int2(x, GROUP_THREAD_INDEX);
            samplePos = min(samplePos, int2(InputMapSize.xy));
            float depthSample = tex2DFetch(DepthMap, samplePos).x;

            if (depthSample > 1e-5)
            {
                rowMinMax = float2(min(rowMinMax.x, depthSample), max(rowMinMax.y, depthSample));
            }
        }

        rowSamples[GROUP_THREAD_INDEX] = rowMinMax;

        // Store in shared memory
        GroupMemoryBarrierWithGroupSync();

        if (GROUP_THREAD_INDEX != 0)
            return;

        float2 colMinMax = rowSamples[0];
        // Reduce
        UNROLL_LOOP // Without this the compiler refuses to unroll the loop
        for (int y = 1; y < NumThreads; ++y) {
            colMinMax = float2(min(colMinMax.x, rowSamples[y].x), max(colMinMax.y, rowSamples[y].y));
        }

        RW_textureStore(OutputMap, int2(DISPATCH_GROUP_ID.xy), colMinMax);

    #elif defined(STEP_REDUCE)

        for (int x = 0; x < NumThreads; ++x) {
            int2 samplePos = int2(DISPATCH_GROUP_ID.xy)*NumThreads + int2(x, GROUP_THREAD_INDEX);
            samplePos = min(samplePos, int2(InputMapSize.xy));
            float2 sampleMinMax = tex2DFetch(ReductionMap, samplePos).xy;
            rowMinMax = float2(min(rowMinMax.x, sampleMinMax.x), max(rowMinMax.y, sampleMinMax.y));
        }

        rowSamples[GROUP_THREAD_INDEX] = rowMinMax;

        // Store in shared memory
        GroupMemoryBarrierWithGroupSync();

        if (GROUP_THREAD_INDEX != 0)
            return;

        float2 colMinMax = rowSamples[0];
        // Reduce
        UNROLL_LOOP // Without this the compiler refuses to unroll the loop
        for (int y = 1; y < NumThreads; ++y) {
            colMinMax = float2(min(colMinMax.x, rowSamples[y].x), max(colMinMax.y, rowSamples[y].y));
        }

        RW_textureStore(OutputMap, int2(DISPATCH_GROUP_ID.xy), colMinMax);
    #endif
    END_COMPUTE_SHADER

    #ifdef RENDER_STATE
        SLOTS_LAYOUT = MiscCompute;
    #endif

#endif
