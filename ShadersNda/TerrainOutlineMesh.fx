#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

#if defined(SOFT)
	DefineTexture2D( PS, DepthMap, regDepthMap, FLOAT_FMT );
	#define CUSTOM_PARAMS \
		DECL_UNIFORM(float, SoftnessDepth) \
		DECL_UNIFORM(int, TotalLength) \
		DECL_UNIFORM(int, DashSegmentLength)
#else
	#define CUSTOM_PARAMS \
		DECL_UNIFORM(int, TotalLength) \
		DECL_UNIFORM(int, DashSegmentLength)
#endif

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DEFINE_INTERPS
	DECL_INTERP(float4, col);
	DECL_INTERP(float2, tex0);
	DECL_INTERP(float3, normal);
	#if defined(MOTION_DATA)
		DECL_INTERP(float3, motion_data);
	#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	VERT_POS = CRVertPosToWorld(VERT_POS);
	
	
	float terrain_dist = 0.0f;
	#if defined(SOFT)
		float max_dist = 50;
		float dist = min(abs(EyePosWorld.z - VERT_POS.z), max_dist);
		terrain_dist = 0.1f;
		if (dist <= max_dist)
		{
			terrain_dist = 0.05 + 0.5f * dist / max_dist;
		}
	#endif
	
	VERT_POS.z = GetTerrainHeight(VERT_POS.xy, PointRepeatVS ) + terrain_dist;
	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);

	#if defined(MOTION_DATA)
		float4 motionWpos = CRVertPosModify(TRANSFORM(float4(VATTR(pos), 1.0f), WorldMotion));
		FillMotionData(motionWpos, INTERP(motion_data));
	#endif

	float2 tex_coords = VATTR(tc1);

	INTERP(tex0) = tex_coords;
	INTERP(col) = Gamma2Linear(VATTR(color));
	INTERP(normal) = VATTR(normal);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.roughness = 0.8f;
	SetMetallic(material_data, 0.1f);

	material_data.base_color = INTERP(col);
	material_data.normal = normalize(INTERP(normal));
	
	material_data.base_color *= ColorModifier;
	
	#if defined(SOFT)
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
		float sceneDepth = SampleSceneLinearDepth(DepthMap, screen, PointClampPS);
		float linear_depth = LinearizeDepth(VERT_POS.z);
		float depthFadeout = DepthSoftness(sceneDepth, linear_depth, SoftnessDepth);
		material_data.base_color.w *= depthFadeout;
	#endif
	
	if(DashSegmentLength != 0)
	{
		float lineDistance = TotalLength * INTERP(tex0).x / 65535.0;
		if(lineDistance % (2 * DashSegmentLength) < DashSegmentLength) material_data.base_color.w = 0;
	}
	
	#if defined(MOTION_DATA)
		material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(motion_data));
	#endif

	#if defined(PASS_DEFER)
		#if defined(PRECISE_SELECTION)
			material_data.precise_selection_id = precise_selection_id;
		#endif

		material_data.geometry_normal = material_data.normal;
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));

		#if defined(MOTION_DATA)
			FRAG_OUT(motion_vectors) = gvec4(material_data.motion_vector);
		#endif
	#elif defined(PASS_POST_LIGHTING)
		FRAG_OUT(main) = material_data.base_color;

		#if defined(MOTION_DATA)
			EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
		#endif
	#endif
END_FRAG_SHADER