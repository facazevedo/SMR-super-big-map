#if defined(__cplusplus)
#	define JOIN CONCAT
#	define DUMMY_ARRAY_SIZE 1
#	define float2 HSL::Vec2f
#	define float3 HSL::Vec3f
#	define float4 HSL::Vec4f
#	define float2x2 HSL::Mat2f
#	define float3x3 HSL::Mat3f
#	define float3x4 HSL::Mat3x4f
#	define float4x3 HSL::Mat4x3f
#	define float4x4 HSL::Mat4f
#	define matrix HSL::Mat4f
#	define uint HSL::uint32
#	define uint2 HSL::Vec2u
#	define uint3 HSL::Vec3u
#	define uint4 HSL::Vec4u
#	define DECL_UNIFORM_ARR(type, name, size) type name[size];
#	define DECL_UNIFORM(type, name) type name;
#	define BEGIN_CBUFFER(name, register) struct name {
#	define END_CBUFFER };
#	define GLOBAL_CONST constexpr
#   define METHOD_CONST const
#else // defined(__cplusplus)
#	define INHERIT_EMPTY_BASES
#endif // defined(__cplusplus)