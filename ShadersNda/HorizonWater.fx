#define TERRAIN_HEIGHT_FILTER 0
#define PCF_SIZE 5
#define WATER
#define HORIZON_WATER_SHADER

#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "VertexFormat.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "Terrain.fh"
#include "Wind.fh"

DefineTexture2D(PS, WaterFlowMap_PS, regWaterFlow_PS, UNORM4_FMT);

DefineTexture2D(PS, ExtinctionLUT_PS, regExtinctionLUT_PS, FLOAT3_FMT);
DefineTexture3D(PS, ScatteringLUT_PS, regScatteringLUT_PS, FLOAT3_FMT);

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(NonInstanceDataStruct, NonInstanceData)
	DECL_UNIFORM_ARR(InstanceDataStruct, InstanceData, DUMMY_ARRAY_SIZE)
END_CBUFFER

#include "WaterGameSpecific.fh"

#define PASS_FO_GE_DEPTH
#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS
	#if MAX_TC == 2
		DECL_INTERP(float2, tc);
	#endif

	DECL_FLAT_INTERP(int, instanceId);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
	VERT_POS.z = SKY_DEPTH;

	#if MAX_TC > 1
		INTERP(tc) = VATTR(tc2) / 4000.0f;
	#endif

	if (EyePosWorld.z <= WaterSeaLevel)
		VERT_POS = broadcast4(NaN);
		
	INTERP(instanceId) = INSTANCE_ID;
END_VERT_SHADER

BEGIN_FRAG_SHADER
	float3 plane_point = float3(0.0f, 0.0f, WaterSeaLevel);
	float3 plane_normal = float3(0.0f, 0.0f, 1.0f);

	const float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
	float original_depth = SampleSceneLinearDepth(DepthMap, screen, LinearClampPS);
	if (original_depth <= LinearizeDepth(SKY_DEPTH))
		DISCARD;

	float4 view;
	view.xy = TexToProjectionCoords(screen);
	view.z = 0.0f;
	view.w = 1.0f;
	view = TRANSFORM(view, ViewProjectionInverse);
	view.xyz /= view.w;
	view.xyz = normalize(view.xyz - EyePosWorld);

	float angle = dot(view.xyz, plane_normal);
	float linear_depth = dot(plane_point - EyePosWorld, plane_normal) / angle; 
	if (linear_depth < 0)
		DISCARD;

	float3 nnV = view.xyz * linear_depth;
	const float3 wpos = EyePosWorld + nnV;
	linear_depth *= dot(view.xyz, EyeAt);

	TTexCoordData tex_coord_data;
	#if MAX_TC > 0
		tex_coord_data.TC1 = wpos.xy;
	#endif
	#if MAX_TC > 1
		tex_coord_data.TC2 = INTERP(tc);
	#endif

	InputWaterVSData input_data;
	input_data.nnV = nnV;
	input_data.wpos = wpos.xyz;
	input_data.terrain_height = GetTerrainHeight(wpos.xy, PointClampPS);

	float3 water_flow = tex2DLod(WaterFlowMap_PS, wpos.xy * WaterFlowSize, 0, LinearClampPS).xyz;
	input_data.flow_direction = normalize((water_flow.xy - 0.5f) * 2.0f);
	input_data.distance_to_shore = water_flow.z;

	float2 terrainSize = tex2DSize(GetTerrainHeightMap()).xy * TerrainScale;
	float2 offsetFromTerrain;
	bool ptInside;
	GetClosestPointOnRectEdge(terrainSize, input_data.wpos.xy, offsetFromTerrain, ptInside);
	offsetFromTerrain -= input_data.wpos.xy;

	input_data.distance_to_shore = saturate(input_data.distance_to_shore + length(offsetFromTerrain) / 255.0f);

	uint4 WaterObjParams = LoadWaterParams(PerObjDataBuffer, ID_PS.WaterParamsDataOffset);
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

	float4 vs_custom_interps = output_data.interpolators;
	float3 rain_occlusion_pos = TRANSFORM(float4(wpos.xyz, 1.0f), WorldToRainOcclusionMap).xyz;
	float3 flow_direction = float3(input_data.flow_direction, input_data.distance_to_shore);

	WaterObjectData data;
	UNROLL_LOOP
	for (int i = 0; i < 3; ++i)   
		data.colorization[i] = ColorFromPalette(ID_PS.ColorizationPalette, i);

	UNROLL_LOOP
	for(int u = 0; u < 12; ++u)
		data.instance_params[u / 4][u % 4] = ((WaterObjParams[u / 4] >> ((u % 4) * 8)) & 0xFF) / float(0xFF);
	
	data.hreso_instance_params = float2(
		((WaterObjParams[3] >>  0) & 0xFFFF) / float(0xFFFF),
		((WaterObjParams[3] >> 16)         ) / float(0xFFFF)
	);

	data.aerial_perspective = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_PS), TEXTURE_ARG(ScatteringLUT_PS), LinearClampPS,
		screen, linear_depth, view.xyz
	);

	InitializeFragmentData(data.fragment);
	data.fragment.wpos = output_data.wpos;
	data.fragment.view = normalize(view.xyz);
	data.fragment.depth = linear_depth;
	data.frag_pos = FRAG_POS;
	data.screen_tc = screen;
	data.pixel_depth = linear_depth;
	data.terrain_depth = WaterSeaLevel - input_data.terrain_height;
	data.vertex_shader_interps = vs_custom_interps;
	data.freezed = CalculateFreezed(data);
	data.wave_height = output_data.normal;
	data.direction = flow_direction.xy;
	data.color_modifier = UnpackColorModifier(ID_PS.ColorModifier).xyz;
	data.rm_modifier = UnpackRoughnessMetallicModifier(ID_PS);
	data.rain_occlusion_pos = rain_occlusion_pos;
#if defined(MOTION_DATA)
	FillMotionData(float4(wpos.xyz, 1), data.proj_motion);
#endif

	MaterialData material_data;
	InitializeMaterialData(material_data);
	material_data.is_water = true;
	#if IS_BLENDING(Refraction)
		SetThickness(material_data, 1000.0f);
	#endif
	
	InputWaterTextureCoordinates input_tex_coords;
	const uint texCoordIndices = NonInstanceData.GetTexCoordIndices();
	#ifdef BASECOLOR_MAP
		input_tex_coords.base_color = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapBaseColor);
	#endif
	#ifdef NORMAL_MAP
		input_tex_coords.normal = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapNormal);
	#endif
	#ifdef RM_MAP
		input_tex_coords.rm = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapRM);
	#endif
	#ifdef AO_MAP
		input_tex_coords.ao = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapAO);
	#endif
	#ifdef SI_MAP
		input_tex_coords.si = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapSI);
	#endif
	#ifdef SPECIAL_MAP
		input_tex_coords.special = GetMaterialMapTCByIndex(tex_coord_data, texCoordIndices, mapSpecial);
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

	FRAG_OUT(depth) = DelinearizeDepth(linear_depth); 
END_FRAG_SHADER

#ifdef RENDER_STATE	
	DEPTH = True;
	DEPTH_FUNC = D_FUNC;
	DEPTH_WRITE = True;
	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Object;

	STENCIL = True;
	STENCIL_READ_MASK = 0x1;
	STENCIL_WRITE_MASK = 0x0;
	STENCIL_FUNC = NotEqual;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;
#endif