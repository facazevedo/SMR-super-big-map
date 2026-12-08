#define regAtmosphereParams 3

#include "Common.fh"
#include "AtmosphereScatteringModel.fh"

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, MilkyWayLumScale)
	DECL_UNIFORM(float2, RenderTargetParams)
	DECL_UNIFORM(int, _pad0)
	DECL_UNIFORM(matrix, ViewNoTransProjection)
	DECL_UNIFORM(matrix, WorldNoTrans)
#ifdef MARK_CELESTIAL_POLE
	DECL_UNIFORM(float3, CelestialPole)
#endif
END_CBUFFER
	
#if defined(CELESTIAL_COORDINATES)
	DefineTexture2D(PS, GalaxyMap, 0, FLOAT3_FMT);
#else
	DefineTextureCube(PS, GalaxyMap, 0, FLOAT3_FMT);
#endif

#ifdef CUSTOM_DEPTH
	DefineTextureArray(PS, EnvProbeDepthMap, 1, FLOAT_FMT);
#endif

DEFINE_VERT_INP
	DECL_VATTR(float32_c3, pos);
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float3, world_dir);
	DECL_INTERP(float3, galaxy_dir);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = TRANSFORM(float4(VATTR(pos), 1.0f), ViewNoTransProjection);
	VERT_POS.z = 0;
	INTERP(world_dir) = TRANSFORM3(VATTR(pos), MAT4TO3(WorldNoTrans));
	INTERP(galaxy_dir) = VATTR(pos);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
#ifdef CUSTOM_DEPTH
	const float2 tc = float2(FRAG_POS.xy * RenderTargetParams);
	if (!IsSkyDepth(tex2DLod(EnvProbeDepthMap, float3(tc, 0), 0, PointClampPS).x))
		DISCARD;
#endif
	float3 galaxyDir = normalize(INTERP(galaxy_dir));
	const float3 worldDir = normalize(INTERP(world_dir));

#if defined(CELESTIAL_COORDINATES)
	float2 galaxyMapTC = ViewToEquirectangularTC(
		float3(galaxyDir.x, -galaxyDir.z, galaxyDir.y)
	);
	float3 galaxyLuminance = tex2DLod(GalaxyMap, galaxyMapTC, 0, LinearRepeatPS).xyz;
#else
	galaxyDir = float3(galaxyDir.z, galaxyDir.y, -galaxyDir.x);
	float3 galaxyLuminance = texCubeLod(GalaxyMap, galaxyDir, 0, LinearClampPS).xyz;
#endif
 	galaxyLuminance *= MilkyWayLumScale;

#ifdef MARK_CELESTIAL_POLE
	float pole_dist = dot(worldDir, CelestialPole);
	galaxyLuminance += float3(0.5, 0.0, 0.0) * float(pole_dist > 0.9995) * float(pole_dist < 0.99999);
#endif

	const float3 transmittance = GetTransmittance(
		EyePosPlanet, worldDir, true
	);

	FRAG_OUT(main) = gvec4(galaxyLuminance * transmittance);
END_FRAG_SHADER

#ifdef RENDER_STATE

	#ifdef CUSTOM_DEPTH
	DEPTH = False;
	#else
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC;
	#endif //CUSTOM_DEPTH

	STENCIL = False;
	BLEND = True;
	BLEND_SRC = One; 
	BLEND_DST = One;
	BLEND_FUNC = Add;
	WRITE_MASK = 15;
	CULL = None;
	SLOTS_LAYOUT = MiscGraphics;
#endif