#include "Common.fh"
#include "Bindless.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

#define CUSTOM_PARAMS \
	DECL_UNIFORM(float, DepthFadeoutDistance) \
	DECL_UNIFORM(float, LineThickness) \
	DECL_UNIFORM(float, LineOpacity) \
	DECL_UNIFORM(float, GridSpacing) \
	DECL_UNIFORM(float2, MousePos) \
	DECL_UNIFORM(float2, GridOrig) \
	DECL_UNIFORM(float, GridAngle) \

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DefineTexture2D( PS, DepthMap, regDepthMap, FLOAT_FMT );

float2 Rotate2D(float2 pt, float rotation)
{
    return float2(
    	cos(rotation) * (pt.x) + sin(rotation) * (pt.y),
    	cos(rotation) * (pt.y) - sin(rotation) * (pt.x));
}

DEFINE_INTERPS
	DECL_INTERP(float4, col);
	DECL_INTERP(float2, tex0);
	DECL_INTERP(float3, wpos);
	#if defined(MOTION_DATA)
		DECL_INTERP(float3, motion_data);
	#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	VERT_POS = CRVertPosToWorld(VERT_POS);

	INTERP(wpos) = VERT_POS.xyz;
	
	float terrain_dist = 0.0f;
	float max_dist = 50;
	float dist = min(abs(EyePosWorld.z - VERT_POS.z), max_dist);
	terrain_dist = 0.1f;
	if (dist <= max_dist)
	{
		terrain_dist = 0.05 + 0.5f * dist / max_dist;
	}
	VERT_POS.z = GetTerrainHeight(VERT_POS.xy, PointRepeatVS ) + terrain_dist;
	
	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);

	#if defined(MOTION_DATA)
		float4 motionWpos = CRVertPosModify(TRANSFORM(float4(VATTR(pos), 1.0f), WorldMotion));
		FillMotionData(motionWpos, INTERP(motion_data));
	#endif

	INTERP(tex0) = VATTR(tc1);
	INTERP(col) = VATTR(color);
END_VERT_SHADER

BEGIN_FRAG_SHADER
	float4 color = INTERP(col);
	color = float4(1,1,1, color.a);
	color *= ColorModifier;
	float baseAlpha = color.a;
	
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
	float sceneDepth = SampleSceneLinearDepth(DepthMap, screen, PointClampPS);
	float linear_depth = LinearizeDepth(VERT_POS.z);
	float depthFadeout = DepthSoftness(sceneDepth, linear_depth, DepthFadeoutDistance);

	// controls the grid lines' rotation
	float2 gridPos = INTERP(wpos).xy;
	gridPos -= GridOrig;
	gridPos = Rotate2D(gridPos, GridAngle);
	
	float2 width = max(fwidth(gridPos), 0.000005f);
	float solidLine = AAStripe(gridPos + broadcast2(GridSpacing), width, LineThickness * rcp(GridSpacing), rcp(GridSpacing));
	
	// GridSpacing / 2 gives distance of half tile
	// debug
	// if(distance(INTERP(wpos).xy, MousePos) < GridSpacing / 2) color.xyz = float3(0,0,1);
	// if(distance(INTERP(wpos).xy, GridOrig) < GridSpacing / 2) color.xyz = float3(0,1,1);
	
	float mouseDist = distance(INTERP(wpos).xy, MousePos);
	float mouseRange = 10 * GridSpacing / 2;
	float mouseFadeRange = 30 * GridSpacing / 2;
	if(mouseDist > mouseRange)
	{
		baseAlpha *= 1 - ((mouseDist - mouseRange) / mouseFadeRange);
		baseAlpha = max(baseAlpha, 0);
	}
	FRAG_OUT(main) = float4(color.xyz, depthFadeout * baseAlpha * solidLine);

	#if defined(MOTION_DATA)
		EncodeMotionData(FRAG_POS, FRAG_OUT(main).a, CURRENT_BLEND_TYPE, INTERP(motion_data), FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER