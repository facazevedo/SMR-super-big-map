// NRD → engine resource binding bridge.

// ---- Permutation: REBLUR specular radiance only ----
#define NRD_INTERNAL
#define NRD_SIGNAL  2   // SPEC = 0x2
#define NRD_MODE    0   // RADIANCE = 0
#define TEMPORAL_STABILIZATION 1

#define NRD_SRV_FMT(dtype)         NRD_SRV_FMT_PASTE(dtype)
#define NRD_SRV_FMT_PASTE(dtype)   NRD_SRV_FMT_##dtype

#define NRD_SRV_FMT_float          FLOAT_FMT
#define NRD_SRV_FMT_float2         FLOAT2_FMT
#define NRD_SRV_FMT_float3         FLOAT3_FMT
#define NRD_SRV_FMT_float4         FLOAT4_FMT
#define NRD_SRV_FMT_uint           UINT_FMT
#define NRD_SRV_FMT_uint2          UINT2_FMT
#define NRD_SRV_FMT_uint3          UINT3_FMT
#define NRD_SRV_FMT_uint4          UINT4_FMT

#define NRD_UAV_FMT(dtype)         NRD_UAV_FMT_PASTE(dtype)
#define NRD_UAV_FMT_PASTE(dtype)   NRD_UAV_FMT_##dtype

#define NRD_UAV_FMT_float          float32_c1
#define NRD_UAV_FMT_float2         float32_c2
#define NRD_UAV_FMT_float3         float32_c3
#define NRD_UAV_FMT_float4         float32_c4
#define NRD_UAV_FMT_uint           uint32_c1
#define NRD_UAV_FMT_uint2          uint32_c2
#define NRD_UAV_FMT_uint3          uint32_c3
#define NRD_UAV_FMT_uint4          uint32_c4

// Constants: wrap in a cbuffer at b0 (all REBLUR shaders use the same layout at b0)
#define NRD_CONSTANTS_START(name)                       BEGIN_CBUFFER(name, 0)
#define NRD_CONSTANT(type, name)                        DECL_UNIFORM(type, name)
#define NRD_CONSTANTS_END                               END_CBUFFER

// Samplers: NRD sampler names aliased to engine static samplers from Common.fh.
// NRD_SAMPLER declarations are no-ops — engine samplers need no explicit register binding.
#define NRD_SAMPLERS_START
#define NRD_SAMPLER(type, name, reg, slot)
#define NRD_SAMPLERS_END

#define gNearestClamp           PointClampCS
#define gLinearClamp            LinearClampCS

#define NRD_INPUTS_START
#define NRD_INPUT(rtype, dtype, name, reg, slot, policy)        DefineTexture2D(CS, name, slot, NRD_SRV_FMT(dtype)); NRD_DECLARE_RESOURCE(name, policy)
#define NRD_INPUTS_END

#define NRD_OUTPUTS_START
#define NRD_OUTPUT(rtype, dtype, name, reg, slot, policy)       DefineRWTexture2D(name, slot, NRD_SRV_FMT(dtype), NRD_UAV_FMT(dtype), NON_COHERENT); NRD_DECLARE_RESOURCE(name, policy)
#define NRD_OUTPUTS_END

#ifdef __PSSL__
// NRD.hlsli's PSSL branch is bypassed because the "custom engine" branch fires first
// (all NRD_* macros are already defined above). Manually replicate the PSSL mappings.
#define EXPAND( x )                             x
#define GET_NTH_MACRO_4_arg( a, b, c, d, NAME, ... ) NAME
#define GET_NTH_MACRO_3_arg( a, b, c, NAME, ... )    NAME
#define SampleLevel3( a, b, c )                 SampleLOD( a, b, ( float )( c ) )
#define SampleLevel4( a, b, c, d )              SampleLOD( a, b, ( float )( c ), d )
#define GatherRed3( a, b, c )                   GatherRed( ( a ), ( b ), int2( c ) )
#define GatherRed2( a, b )                      GatherRed( ( a ), ( b ) )
#define GatherGreen3( a, b, c )                 GatherGreen( ( a ), ( b ), int2( c ) )
#define GatherGreen2( a, b )                    GatherGreen( ( a ), ( b ) )
#define numthreads                              NUM_THREADS
#define groupshared                             thread_group_memory
#define SV_GroupIndex                           S_GROUP_INDEX
#define SV_GroupID                              S_GROUP_ID
#define SV_GroupThreadID                        S_GROUP_THREAD_ID
#define SV_DispatchThreadID                     S_DISPATCH_THREAD_ID
#define SV_GroupId                              S_GROUP_ID
#define SV_GroupThreadId                        S_GROUP_THREAD_ID
#define SV_DispatchThreadId                     S_DISPATCH_THREAD_ID
#define GroupMemoryBarrierWithGroupSync         ThreadGroupMemoryBarrierSync
#define GroupMemoryBarrier                      ThreadGroupMemoryBarrier
#define RWTexture2D                             RW_Texture2D
#define cbuffer                                 ConstantBuffer
#define SampleLevel( ... )                      EXPAND( GET_NTH_MACRO_4_arg( __VA_ARGS__, SampleLevel4, SampleLevel3 )( __VA_ARGS__ ) )
#define GatherRed( ... )                        EXPAND( GET_NTH_MACRO_3_arg( __VA_ARGS__, GatherRed3, GatherRed2 )( __VA_ARGS__ ) )
#define GatherGreen( ... )                      EXPAND( GET_NTH_MACRO_3_arg( __VA_ARGS__, GatherGreen3, GatherGreen2 )( __VA_ARGS__ ) )
#define reversebits                             ReverseBits
#ifndef InterlockedAdd
#define InterlockedAdd( ... )                   AtomicAdd( __VA_ARGS__ )
#endif
#ifndef InterlockedMax
#define InterlockedMax( ... )                   AtomicMax( __VA_ARGS__ )
#endif
#define unorm
#else
#pragma dxc diagnostic push
#pragma dxc diagnostic ignored "-Wmacro-redefined"
#endif
#undef mul // Allow library use of mul
#include "NRD.hlsli"

#ifdef __PSSL__
#undef  NRD_SUPPORTS_QUAD_INTRINSICS
#define NRD_SUPPORTS_QUAD_INTRINSICS 0
#endif

#undef  NRD_CS_MAIN
#define NRD_CS_MAIN   ComputeShaderMain
#undef  NRD_EXPORT
#ifdef __PSSL__
#define NRD_EXPORT  // PSSL entry points need no root signature; BEGIN_COMPUTE_SHADER in PsslLang.fh covers [NUM_THREADS]
#else
#define NRD_EXPORT [RootSignature(COMPILE_TIME_ROOT_SIGNATURE)]
#pragma dxc diagnostic pop
#endif
