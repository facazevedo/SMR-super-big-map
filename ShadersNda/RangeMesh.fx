#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

#define CUSTOM_PARAMS \
	DECL_UNIFORM(float, DepthFadeoutDistance) \
	DECL_UNIFORM(float, GlowOpacity) \
	DECL_UNIFORM(float, LineThickness) \
	DECL_UNIFORM(float, LineOpacity) \
	DECL_UNIFORM(float, TerrainDistortion) \
	DECL_UNIFORM(float3, _padding)

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DefineTexture2D( PS, DepthMap, regDepthMap, FLOAT_FMT );

DEFINE_INTERPS
	DECL_INTERP(float4, col);
	DECL_INTERP(float2, tex0);
	#if defined(MOTION_DATA)
		DECL_INTERP(float3, motion_data);
	#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	VERT_POS = CRVertPosToWorld(VERT_POS);

	float terrain_height = VATTR(pos).z + GetTerrainHeight( VERT_POS.xy, PointRepeatVS );
	if (TerrainDistortion || VERT_POS.z <= terrain_height)
		VERT_POS.z = terrain_height;
	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);

	#if defined(MOTION_DATA)
		float4 motionWpos = CRVertPosModify(TRANSFORM(float4(VATTR(pos), 1.0f), WorldMotion));
		if (TerrainDistortion || motionWpos.z <= terrain_height)
			motionWpos.z = terrain_height;
		FillMotionData(motionWpos, INTERP(motion_data));
	#endif

	float2 tex_coords = VATTR(tc1);

	INTERP(tex0) = tex_coords;
	INTERP(col) = VATTR(color);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	float4 color = INTERP(col);
	color *= ColorModifier;

	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
	float sceneDepth = SampleSceneLinearDepth(DepthMap, screen, PointClampPS);
	float linear_depth = LinearizeDepth(VERT_POS.z);
	float depthFadeout = DepthSoftness(sceneDepth, linear_depth, DepthFadeoutDistance);

	float alpha = color.a;
	alpha *= GlowOpacity * pow(INTERP(tex0).x / (1 - LineThickness), 3.0f);
	
	float width = max(fwidth(INTERP(tex0).x), 0.000005f);
	float solidLine = AAStripe(1.0f - INTERP(tex0).x, width, LineThickness, 0.5f);
	alpha = lerp(alpha, LineOpacity, solidLine);
	color.xyz = lerp(color.xyz, float3(1.0f, 1.0f, 1.0f), solidLine * 0.5);

	FRAG_OUT(main) = float4(color.xyz, alpha * depthFadeout);

	#if defined(MOTION_DATA)
		EncodeMotionData(FRAG_POS, FRAG_OUT(main).a, CURRENT_BLEND_TYPE, INTERP(motion_data), FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER