#define CONSTRUCTION_SHADER 1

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

DefineTexture2D(PS, DepthMap, regDepthMap, FLOAT_FMT);

#if defined(DEPOSITION)
	#undef DEPOSITION
#endif

#include "MeshCommon.fh"

#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS 
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(TMeshInterpolators, mesh_interpolators);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	PROCESS_VERTEX

	VertexData v = GetVertexData(IN, ID_VS, INTERP(mesh_interpolators));

	VERT_POS = v.vert_pos;

	INTERP(instanceId) = INSTANCE_ID;

	#if defined(DEBUG_ENABLED)
		if (MeshDebugMode != MeshDebugModeBaseColor &&
			MeshDebugMode != MeshDebugModeSelfIllumination &&
			MeshDebugMode != MeshDebugModeDepth)
			VERT_POS = broadcast4(NaN);
	#endif
END_VERT_SHADER

BEGIN_FRAG_SHADER
	FragmentData fragmentData;
	InitializeFragmentData(fragmentData);
	fragmentData.depth = LinearizeDepth(VERT_POS.z);

	InterpData id = (InterpData)0;
	
	float2 screenPos = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);
	float3 nnv = lerp(
		lerp(ScreenToWorld[1], ScreenToWorld[3], screenPos.x),
		lerp(ScreenToWorld[0], ScreenToWorld[2], screenPos.x),
		screenPos.y
	).xyz;

	id.wpos = EyePosWorld + nnv * fragmentData.depth;
	id.frag_pos = FRAG_POS;
	id.frag_front_facing = FRAG_FRONT_FACING;

	MaterialData materialData = GetMaterialData(id, INTERP(mesh_interpolators), ID_PS, PointClampPS);
	materialData.emissive = 1.0f;

	float3 os_pos = INTERP(mesh_interpolators).obj_pos;
	const float3 width = max(fwidth(os_pos), 0.000005f);
	const float stripsFadeIn = saturate((fragmentData.depth - ConstructionStripesFadeoutStart) / ConstructionStripesFadeoutRange);

	BRANCH
	if (stripsFadeIn != 1.0f)
	{
		materialData.emissive = max(materialData.emissive, AAStripe(os_pos, width, ConstructionStripe1Thickness, ConstructionStripe1Scale) * ConstructionStripe1Weight + 0.1f);
		materialData.emissive = max(materialData.emissive, AAStripe(os_pos, width, ConstructionStripe2Thickness, ConstructionStripe2Scale) * ConstructionStripe2Weight + 0.1f);
		materialData.emissive = lerp(materialData.emissive, 2.0f, stripsFadeIn);
	}
	else
	{
		materialData.emissive = 2.0f;
	}

	float4 colorModifier = UnpackColorModifier(ID_PS.ColorModifier);
	// colorModifier.xyz *= 100.0f / 255.0f;
	colorModifier.xyz = Gamma2Linear(colorModifier.xyz);
	const float3 colorDelta = ConstructionColorDelta;
	materialData.base_color.xyz = lerp(saturate(colorModifier.xyz - colorDelta), saturate(colorModifier.xyz + colorDelta), (sin(AnimTime * ConstructionColorDeltaSpeed) + 1)/2);

	const float pulse = (pow(sin(os_pos.z * 0.2f - (AnimTime * ConstructionPulseSpeed1)), 0.2f));
	const float pulse2 = (pow(sin((os_pos.z - 1.0f) * 1.2f - (AnimTime * ConstructionPulseSpeed2)), 2.4f));
	materialData.base_color.w = max(saturate(ConstructionPulseStrength2 * pulse2),0.15f) * colorModifier.w;
	materialData.emissive += max(saturate(pulse),0.01f)*ConstructionPulseStrength1;

	const float linear_depth_fragment = FetchSceneLinearDepth(DepthMap, int2(FRAG_POS));
	materialData.base_color.w *= DepthSoftness(linear_depth_fragment, fragmentData.depth, -0.05f);

	#if defined(PRECISE_SELECTION)
		materialData.precise_selection_id = ID_PS.GetPreciseSelectionID();
		EncodeGBuffer1(materialData, FRAG_OUT(gbuffer1));
	#endif
	DEBUG(material_data, materialData);

	fragmentData.color = materialData.base_color.xyz * materialData.emissive * pow(2, ConstructionExposure / 100);
	TAerialPerspective aerialPerspective = INTERP(mesh_interpolators).aerial_perspective;
	const TVolumetricFog volumetricFog = GetVolumetricFog(FRAG_POS, fragmentData.depth);
	fragmentData.color = ApplyFogAtmosphere(fragmentData.color, volumetricFog, aerialPerspective.Scattering, aerialPerspective.Extinction);
	
	DEBUG(fragment_data, fragmentData);
	FRAG_OUT(main) = float4(fragmentData.color, materialData.base_color.w);
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

	#if defined(MOTION_DATA)
		EncodeMotionData(materialData.motion_vector, FRAG_OUT(main).a, materialData.blend_type, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER

#if defined(RENDER_STATE)
	CULL = None;

	DEPTH = False;
	DEPTH_WRITE = False;
	DEPTH_FUNC = Always;

	WIREFRAME_CLASS = Object;
#endif