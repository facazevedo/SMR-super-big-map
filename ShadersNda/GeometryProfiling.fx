#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

#define DONT_USE_TANGENTS
#define USE_DITHER
#include "MeshCommon.fh"

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	PROCESS_VERTEX
	TMeshInterpolators mesh_interpolators;
	VertexData v = GetVertexData(IN, ID_VS, mesh_interpolators);
	VERT_POS = v.vert_pos;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm16_c1, geometry_density, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(geometry_density) = broadcast4(rcp(float(BIT_MASK(16))));
END_FRAG_SHADER

#if defined(RENDER_STATE)
	DEPTH = False;

	BLEND = True;
	BLEND_SRC = One;
	BLEND_DST = One;
	BLEND_FUNC = Add;

	#if defined(TWO_SIDED_SHADING)
		CULL = None;
	#else
		CULL = Back;
	#endif
	FRONT_FACE = CW; // Overwritten by C based on Mirrored!

	PRIMITIVE_TOPOLOGY = PointList;

	WRITE_MASK = 1;
	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Object;
#endif