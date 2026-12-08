#include "Common.fh"
#include "Bindless.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

#define CUSTOM_PARAMS \
	DECL_UNIFORM(float, DepthFadeoutDistance) \
	DECL_UNIFORM(float, GlowOpacity) \
	DECL_UNIFORM(float, GlowFalloff) \
	DECL_UNIFORM(float, GlowFeather) \
	DECL_UNIFORM(float, LineThickness) \
	DECL_UNIFORM(float, LineOpacity) \
	DECL_UNIFORM(float, GridSpacing) \
	DECL_UNIFORM(float, GridDivs) \
	DECL_UNIFORM(float, GridOffsetX) \
	DECL_UNIFORM(float, GridOffsetY) \
	DECL_UNIFORM(float, BoundsMinX) \
	DECL_UNIFORM(float, BoundsMinY) \
	DECL_UNIFORM(float, BoundsMaxX) \
	DECL_UNIFORM(float, BoundsMaxY) \
	DECL_UNIFORM(float, BoundsThickness)

#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DefineTexture2D( PS, DepthMap, regDepthMap, FLOAT_FMT );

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

	color *= ColorModifier;

	int antiAliasSteps = 5;
	float squircleNorm = GlowFeather;
	float2 posDiff = fwidth(INTERP(tex0));
	float glow = 0.0f;

	for (int i = -antiAliasSteps / 2; i <= antiAliasSteps / 2; i += 1)
	{
		for (int j = -antiAliasSteps / 2; j <= antiAliasSteps / 2; j += 1)
		{
			float2 centerOffset = abs((INTERP(tex0) + posDiff / (antiAliasSteps - 1) * float2(i, j)) * 2.0f - 1.0f);
			glow += pow(saturate(pow(pow(centerOffset.x, squircleNorm) + pow(centerOffset.y, squircleNorm), rcp(squircleNorm))), GlowFalloff) * GlowOpacity;
		}
	}
	glow /= Square(antiAliasSteps);

	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
	float sceneDepth = SampleSceneLinearDepth(DepthMap, screen, PointClampPS);
	float linear_depth = LinearizeDepth(VERT_POS.z);
	float depthFadeout = DepthSoftness(sceneDepth, linear_depth, DepthFadeoutDistance);

	float2 width = max(fwidth(INTERP(wpos).xy), 0.000005f);
	float solidLine = AAStripe(INTERP(wpos).xy + broadcast2(GridSpacing / GridDivs) + float2(GridOffsetX, GridOffsetY), width, LineThickness * rcp(GridSpacing), rcp(GridSpacing));
	//color.xyz = lerp(color.xyz, float3(1.0f, 1.0f, 1.0f), solidLine);
	glow = lerp(glow, 1.0f, solidLine);

	if (BoundsThickness > 0.0f)
	{
		// x: distance to the bounds edges along x, y: along y
		float2 boundsDist = min(abs(INTERP(wpos).xy - float2(BoundsMinX, BoundsMinY)), abs(INTERP(wpos).xy - float2(BoundsMaxX, BoundsMaxY)));
		float2 boundsLine = saturate((max(BoundsThickness, width) * 0.5f - boundsDist) / width + 0.5f);
		glow = max(boundsLine.x, boundsLine.y);
	}

	// LineOpacity boosts thin lines' coverage; the color's alpha stays the maximum opacity
	FRAG_OUT(main) = float4(color.xyz, depthFadeout * color.a * saturate(LineOpacity * glow));

	#if defined(MOTION_DATA)
		EncodeMotionData(FRAG_POS, FRAG_OUT(main).a, CURRENT_BLEND_TYPE, INTERP(motion_data), FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER