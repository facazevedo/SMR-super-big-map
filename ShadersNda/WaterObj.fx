#define TERRAIN_HEIGHT_FILTER 0
#define PCF_SIZE 5
#define WATER
#define RAIN

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "Terrain.fh"
#include "Wind.fh"

DefineTexture2D(VS, ExtinctionLUT_VS, regExtinctionLUT_VS, FLOAT3_FMT);
DefineTexture3D(VS, ScatteringLUT_VS, regScatteringLUT_VS, FLOAT3_FMT);

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

#include "WaterGameSpecific.fh"
#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS
	#if MAX_TC > 0 || defined(DEBUG_ENABLED)
		DECL_INTERP(TTexCoordData,tex_coord_data);
	#endif

	#if defined(MOTION_DATA)
		DECL_INTERP(float3, proj_motion);
	#endif

	DECL_INTERP(float3, nnv);
	DECL_FLAT_INTERP(int, instanceId);
	DECL_INTERP(float4, vs_custom_interps);
	DECL_INTERP(float3, nW);
	DECL_INTERP(float, clip_value);
	DECL_INTERP(float3, rain_occlusion_pos);
	DECL_INTERP(float3, flow_direction);
	DECL_INTERP(float, terrain_height);
	DECL_INTERP(TAerialPerspective, aerial_perspective);
ENDDEF_INTERPS

float calculate_distancefield_direction(float2 pos, float2 deltas)
{
	float max_distance = 0xFFFF / 16.0f;
	return tex2DLod(GetWaterDistanceField(), pos.xy, 0, LinearClampPS).x * max_distance - 16.0f; // we support up to 16 meters of negative values (256 in the texture)
}

BEGIN_VERT_SHADER
	PROCESS_VERTEX
	float4 pos;
	pos.xyz = IN.pos.xyz;
	pos.w = 1.0f;
	float3 N = broadcast3(0.0);
	float4 wpos = Transform(pos, ID_VS.World);
 
	InputWaterVSData input_data;
	input_data.wpos = wpos.xyz;
	float max_distance = 0xFFFF / 16.0f;
	input_data.terrain_height = GetTerrainHeight(wpos.xy, PointClampVS);
	input_data.nnV = wpos.xyz - EyePosWorld;

	float3 water_flow = tex2DLod(WaterFlowMap, wpos.xy * WaterFlowSize, 0, LinearClampVS).xyz;
	input_data.flow_direction = normalize((water_flow.xy - 0.5f) * 2.0f);
	input_data.distance_to_shore = water_flow.z;
	// input_data.flow_direction = CircularFlow(wpos.xy, float2(1024,2048)); //direction debug

	uint4 WaterObjParams = LoadWaterParams(PerObjDataBufferVS, ID_VS.WaterParamsDataOffset);

	UNROLL_LOOP
	for(int u = 0; u < 12; ++u)
	{
		input_data.instance_params[u / 4][u % 4] = ((WaterObjParams[u / 4] >> ((u % 4) * 8)) & 0xFF) / float(0xFF);
	}
	input_data.hreso_instance_params = float2(
		((WaterObjParams[3] >>  0) & 0xFFFF) / float(0xFFFF),
		((WaterObjParams[3] >> 16)         ) / float(0xFFFF)
	);

	OutputWaterVSData output_data;
	output_data.wpos.xyz = float3(0,0,0);
	output_data.interpolators = float4(0,0,0,0);
	output_data.normal = float3(0,0,0);

	WGS_GetVertexWorldPos( input_data, output_data );

	float2 terrainSize = tex2DSize(GetTerrainHeightMap()).xy * TerrainScale;
	float2 offsetFromTerrain;
	bool ptInside;
	GetClosestPointOnRectEdge(terrainSize, input_data.wpos.xy, offsetFromTerrain, ptInside);
	offsetFromTerrain -= input_data.wpos.xy;
	float distance_to_edge = ptInside ? min(abs(offsetFromTerrain.x), abs(offsetFromTerrain.y)) : 0;
	wpos.xyz = lerp(wpos.xyz, output_data.wpos, saturate(distance_to_edge < 100 ? 0 : (distance_to_edge - 100) / 100));
	N = output_data.normal;

	VERT_POS = TRANSFORM(float4(wpos.xyz, 1), ViewProjection);

	#if defined(MOTION_DATA)
		FillMotionData(float4(wpos.xyz, 1), INTERP(proj_motion));
	#endif

	INTERP(nnv) = input_data.nnV;

	INTERP(vs_custom_interps) = output_data.interpolators;
	INTERP(nW) = N;
	INTERP(clip_value) = input_data.distance_to_shore + 1.05f;
	#ifdef DONT_CLIP_WATER
		INTERP(clip_value) = 100.0f;
	#endif
	INTERP(rain_occlusion_pos) = TRANSFORM(float4(wpos.xyz, 1.0f), WorldToRainOcclusionMap).xyz;
	INTERP(terrain_height) = input_data.terrain_height;
	INTERP(flow_direction).xy = input_data.flow_direction;
	INTERP(flow_direction).z = input_data.distance_to_shore;

	//INTERP(flow_direction).z = saturate(distance_to_edge < 100 ? 0 : (distance_to_edge - 100) / 100);

	INTERP(aerial_perspective) = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS,
		VERT_POS, normalize(INTERP(nnv))
	);

	#if MAX_TC > 0
		INTERP(tex_coord_data).TC1 = wpos.xy;
	#endif
	#if MAX_TC > 1
		INTERP(tex_coord_data).TC2 = IN.tc2;
	#endif
		
	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER

BEGIN_FRAG_SHADER
	if (INTERP(clip_value) < 0.0f)
		DISCARD;

	float linear_depth = LinearizeDepth(VERT_POS.z);
	float3 view = INTERP(nnv) / dot(INTERP(nnv), EyeAt);
	float3 wpos = view * linear_depth + EyePosWorld;

	WaterObjectData data;
	UNROLL_LOOP
	for (int i = 0; i < 3; ++i)
	{
		data.colorization[i] = ColorFromPalette(ID_PS.ColorizationPalette, i);
	}
	uint4 WaterObjParams = LoadWaterParams(PerObjDataBuffer, ID_PS.WaterParamsDataOffset);
	UNROLL_LOOP
	for(int u = 0; u < 12; ++u)
	{
		data.instance_params[u / 4][u % 4] = ((WaterObjParams[u / 4] >> ((u % 4) * 8)) & 0xFF) / float(0xFF);
	}
	data.hreso_instance_params = float2(
		((WaterObjParams[3] >>  0) & 0xFFFF) / float(0xFFFF),
		((WaterObjParams[3] >> 16)         ) / float(0xFFFF)
	);
	InitializeFragmentData(data.fragment);
	data.fragment.wpos = wpos;
	data.fragment.view = normalize(view);
	data.fragment.depth = linear_depth;
	data.frag_pos = FRAG_POS;
	data.screen_tc = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);
	data.pixel_depth = SampleSceneLinearDepth(DepthMap, data.screen_tc, LinearClampPS);
	data.terrain_depth = data.pixel_depth - data.fragment.depth;
	data.vertex_shader_interps = INTERP(vs_custom_interps);
	data.freezed = CalculateFreezed(data);
	data.wave_height = INTERP(nW);
	data.direction = INTERP(flow_direction).xy;
	data.color_modifier = UnpackColorModifier(ID_PS.ColorModifier).xyz;
	data.rm_modifier = UnpackRoughnessMetallicModifier(ID_PS);
	data.aerial_perspective = INTERP(aerial_perspective);
	data.rain_occlusion_pos = INTERP(rain_occlusion_pos);
	#if defined(MOTION_DATA)
		data.proj_motion = INTERP(proj_motion);
	#endif

	MaterialData material_data;
	InitializeMaterialData(material_data);
	material_data.is_water = true;
	#if IS_BLENDING(Refraction)
		SetThickness(material_data, 1000.0f);
	#endif

	#if defined(PRECISE_SELECTION)
		material_data.precise_selection_id = ID_PS.GetPreciseSelectionID();
	#endif

	InputWaterTextureCoordinates input_tex_coords;
	const uint texCoordIndices = NonInstanceData.GetTexCoordIndices();
	#ifdef BASECOLOR_MAP
		input_tex_coords.base_color = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapBaseColor);
	#endif
	#ifdef NORMAL_MAP
		input_tex_coords.normal = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapNormal);
	#endif
	#ifdef RM_MAP
		input_tex_coords.rm = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapRM);
	#endif
	#ifdef AO_MAP
		input_tex_coords.ao = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapAO);
	#endif
	#ifdef SI_MAP
		input_tex_coords.si = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapSI);
	#endif
	#ifdef SPECIAL_MAP
		input_tex_coords.special = GetMaterialMapTCByIndex(INTERP(tex_coord_data), texCoordIndices, mapSpecial);
	#endif
	WaterTexturesCoordinates tex_coords;
	WaterTextures textures;
	WGS_CalculateWaveMovement(data, data.wave_flow, data.wave_pos);
	WGS_GetTextureCoordinates(data, input_tex_coords, tex_coords, textures);
	WGS_CalculateGBuffers(data, textures, material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));
	WGS_CalculateFinalColor(data, material_data, FRAG_OUT(main));
	#if defined(MOTION_DATA)
		WGS_CalculateMotionVectors(data, FRAG_OUT(main).a, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
	#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_FUNC = D_FUNC;
	CULL = None;
	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Object;
	DEPTH_WRITE = True;
	
	STENCIL = True;
	STENCIL_READ_MASK = 0;
	STENCIL_WRITE_MASK = 0x1;
	STENCIL_FUNC = Always;
	STENCIL_PASS = Replace;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;
#endif