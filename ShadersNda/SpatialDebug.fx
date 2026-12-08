#include "Common.fh"
#include "SpatialData.fh"

DefineRawBuffer(PS, SpatialBuffer, 0);
DefineTexture2D(PS, DepthMap, 1, FLOAT_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(float4, ViewportData)
END_CBUFFER

DEFINE_VERT_INP
	FULLSCREEN_QUAD_ATTRIBUTES
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
	DECL_INTERP(float3, view);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
	INTERP(view) = TransformScreenToWorldView(VERTEX_ID).xyz;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

struct SpatialDebug {
	int hitsBox, hitsSphere, hitsObb;
	float hitsBoxSize, hitsSphereSize, hitsObbSize;

	bool Enum(Box box, Interval intr, uint payloadOffset, uint payloadSize)
	{
		++hitsBox;
		hitsBoxSize += intr.max - intr.min;
		return true;
	}

	bool Enum(Sphere sphere, Interval intr, uint payloadOffset, uint payloadSize)
	{
		++hitsSphere;
		hitsSphereSize += intr.max - intr.min;
		return true;
	}

	bool Enum(Obb obb, Interval intr, uint payloadOffset, uint payloadSize)
	{
		++hitsObb;
		hitsObbSize += intr.max - intr.min;
		return true;
	}
};

BEGIN_FRAG_SHADER
	float tex_depth = GetDepth(DepthMap, INTERP(tc), LinearClampPS);		
	float linear_depth = LinearizeDepth(tex_depth);
	float3 V = INTERP(view);
	float3 wpos = linear_depth * V + EyePosWorld;
	float3 nnV = wpos.xyz - EyePosWorld;

	LineSegment l;
	l.origin = EyePosWorld;
	l.direction = nnV;

	Sphere s = GetSphere(wpos.xyz, 0.1);
	Box b = GetBox(wpos.xyz - 0.1, wpos.xyz + 0.1);

	SpatialEnum<SpatialDebug> spatialEnum = GetSpatialEnum(SpatialBuffer, (SpatialDebug)0);
	spatialEnum.Enum(l);

	float3 hits = float3(spatialEnum.spatial.hitsBox + spatialEnum.spatial.hitsSphere + spatialEnum.spatial.hitsObb, spatialEnum.maxDepth, spatialEnum.numNodes);
	float hitSize = spatialEnum.spatial.hitsBoxSize + spatialEnum.spatial.hitsSphereSize + spatialEnum.spatial.hitsObbSize;
	float4 color = float4(hits * float3(0.2, 0.1, 0.1), 1);
	color.xyz = float3(1, 0, 1) * hitSize;
	//color.xyz += float3(1, 0, 1) * 0.2;

	FRAG_OUT(main) = color;
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;

	BLEND = True;
	BLEND_FUNC = Add;
	BLEND_SRC = SrcAlpha;
	BLEND_DST = One;

	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif