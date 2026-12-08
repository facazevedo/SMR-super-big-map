#include "Common.fh"
#include "SpatialData.fh"

struct RevealSphere {
	float3 center;
	float radius;
};

DefineRawBuffer(PS, SpatialBuffer, 0);
DefineTexture2D(PS, DepthMap, 1, FLOAT_FMT);
DefineStructBuffer(PS, RevealSpheres, 2, RevealSphere);
DefineTexture2D(PS, ClusterSphereIndices, 3, UINT_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float, Strength)
	DECL_UNIFORM(float, ClusterSize)
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES 
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5);
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID).xyz;
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

struct DarknessReveal
{
	float3 wpos;
	float distance_from_edge;
	bool Enum(Box box, Interval intr, uint payloadOffset, uint payloadSize) { return true; }
	bool Enum(Obb obb, Interval intr, uint payloadOffset, uint payloadSize) { return true; }
	bool Enum(Sphere sphere, Interval intr, uint payloadOffset, uint payloadSize)
	{
		float curr_distance = sphere.radius - length(sphere.center - wpos);
		curr_distance = 1 - curr_distance / sphere.radius;
		distance_from_edge = min(distance_from_edge, curr_distance);

		return true;
	}
};

BEGIN_FRAG_SHADER
	float depth = GetDepth(DepthMap, INTERP(tc), LinearClampPS);
	float linear_depth = LinearizeDepth(depth);
	float3 V = INTERP(view);
	float3 wpos = linear_depth * V + EyePosWorld;
	
#if 1
	float distance_from_edge = 1;
	int2 cluster = int2(wpos.xy / ClusterSize);
	uint sphereIndex = ~0;
	if (all(lessThanEqual(0, cluster)) && all(lessThan(cluster, tex2DSize(ClusterSphereIndices).xy)))
		sphereIndex = tex2DFetch(ClusterSphereIndices, cluster).r;
	while (sphereIndex < structBufferSize(RevealSpheres)) {
		RevealSphere revealSphere = RevealSpheres[sphereIndex];
		if (revealSphere.radius < 0)
			break;
		float curr_distance = revealSphere.radius - length(revealSphere.center - wpos);
		curr_distance = 1 - curr_distance / revealSphere.radius;
		distance_from_edge = min(distance_from_edge, curr_distance);

		++sphereIndex;
	}
	FRAG_OUT(main) = float4(0, 0, 0, min(Strength, pow(distance_from_edge, 3)));
#else
	DarknessReveal revealStructure;
	revealStructure.wpos = wpos;
	revealStructure.distance_from_edge = 1;
	SpatialEnum<DarknessReveal> spatialEnum = GetSpatialEnum(SpatialBuffer, revealStructure);

	Sphere position;
	position.center = wpos;
	position.radius = 0;
	spatialEnum.Enum(position);

	FRAG_OUT(main) = float4(0, 0, 0, min(Strength, pow(spatialEnum.spatial.distance_from_edge, 3)));
#endif
END_FRAG_SHADER


#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = True;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = InvSrcAlpha;
	WRITE_MASK = 7;
	SLOTS_LAYOUT = MiscGraphics;
#endif