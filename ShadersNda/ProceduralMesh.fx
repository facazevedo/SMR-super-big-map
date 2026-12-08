#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"
#include "Terrain.fh"

#if defined(UI)
	#define CUSTOM_PARAMS \
		DECL_UNIFORM(float4, Uniforms0) \
		DECL_UNIFORM(float4, Uniforms1)
#elif defined(SOFT)
	DefineTexture2D( PS, DepthMap, regDepthMap, FLOAT_FMT );
	#define CUSTOM_PARAMS \
		DECL_UNIFORM(float, SoftnessDepth)
#endif

#if defined(PASS_DEFER)
#	define NO_REACTIVE_MASK
#endif
#include "MeshFragmentOutputs.fh"
#include "CodeRenderable.fh"

DEFINE_INTERPS
	DECL_INTERP(float4, col);
	DECL_INTERP(float2, tex0);
	DECL_INTERP(float3, normal);
#ifdef DEBUGM
	DECL_INTERP(float2, debug_tex);
#endif
#if defined(MOTION_DATA)
	DECL_INTERP(float3, motion_data);
#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos), 1.0f);
	VERT_POS = CRVertPosToWorld(VERT_POS);
	VERT_POS = TRANSFORM(VERT_POS, ViewProjection);

	#if defined(MOTION_DATA)
		float4 motionWpos = CRVertPosModify(TRANSFORM(float4(VATTR(pos), 1.0f), WorldMotion));
		FillMotionData(motionWpos, INTERP(motion_data));
	#endif

	float2 tex_coords = VATTR(tc1);
#ifdef UI
	if(WorldViewProjection[1][1] > 0.0f)
		tex_coords = float2(1.0f, 1.0f) - tex_coords;
#endif

	INTERP(tex0) = tex_coords;
	INTERP(col) = Gamma2Linear(VATTR(color));
	INTERP(normal) = VATTR(normal);
	#ifdef DEBUGM
		float2 list[3];
		list[0] = float2(0, 0);
		list[1] = float2(1, 0);
		list[2] = float2(0, 1);
		INTERP(debug_tex) = list[VERTEX_ID % 3];
	#endif
END_VERT_SHADER

BEGIN_FRAG_SHADER
	MaterialData material_data;
	InitializeMaterialData(material_data);

	material_data.roughness = 0.8f;
	SetMetallic(material_data, 0.1f);

	material_data.base_color = INTERP(col);
	material_data.normal = normalize(INTERP(normal));
	#ifdef TEST
		material_data.base_color.xyz *= (ObjTime / 2000.0) % 1.0;
	#endif
	#ifdef UI 
		float4 tx = tex2D(GetBindlessUniformTexture(Texture0), INTERP(tex0), LinearRepeatPS);

		float sdf_mode = Uniforms0.x;
		if (sdf_mode >= 0.25f)
		{
			float distance = tx.w;
			float spread_pixels = 32.0f;
			float2 delta = max(abs(ddx(INTERP(tex0))), abs(ddy(INTERP(tex0))));
			float2 texsize = tex2DSize(GetBindlessUniformTexture(Texture0), 0).xy;
			float pixels = max(delta.x * texsize.x, delta.y * texsize.y);
			float distance_bias = 1.0f / spread_pixels * pixels;

			float mid = 0.5f;
			float alpha = smoothstep(mid - distance_bias, mid + distance_bias / 4.0f, distance);
			#ifdef TEX1_AS_SDF
				distance = tex2D(GetBindlessUniformTexture(Texture1), INTERP(tex0), LinearRepeatPS).w;
				alpha = tx.w;
			#endif

			float glow_size = Uniforms0.z * (1.0f / spread_pixels) / 2.0f;
			float glow_period = Uniforms0.w;
			float3 glow_color = Uniforms1.xyz * 1000 / 255.0f;

			float glow_intensity = abs(cos(ObjTime / 1000.0f * glow_period));
			float2 soft_edge = float2(mid - glow_intensity * glow_size, mid);

			material_data.base_color.xyz = lerp(glow_color, tx.xyz * INTERP(col).xyz, alpha) * ColorModifier.xyz;
			material_data.base_color.w = smoothstep(soft_edge.x - distance_bias, soft_edge.y + distance_bias / 4.0f, distance);
		}
		else
		{
			material_data.base_color = tx * INTERP(col);
		}
	#endif
	#ifdef DEBUGM
		if (min(INTERP(debug_tex).x, INTERP(debug_tex).y) < 0.1f || (INTERP(debug_tex).x + INTERP(debug_tex).y) > 0.9f)
		{
			material_data.base_color.xyz = float3(0, 0, 0);
		}
	#endif
	
	material_data.base_color *= ColorModifier;

	#if defined(SOFT)
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv.xy);
		float sceneDepth = SampleSceneLinearDepth(DepthMap, screen, PointClampPS);
		float linear_depth = LinearizeDepth(VERT_POS.z);
		float depthFadeout = DepthSoftness(sceneDepth, linear_depth, SoftnessDepth);
		material_data.base_color.w *= depthFadeout;
	#endif

	#if defined(MOTION_DATA)
		material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(motion_data));
	#endif

	#if defined(PASS_DEFER)
		#if defined(PRECISE_SELECTION)
			material_data.precise_selection_id = PreciseSelectionID;
		#endif

		material_data.geometry_normal = material_data.normal;
		EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));

		#if defined(MOTION_DATA)
			FRAG_OUT(motion_vectors) = gvec4(material_data.motion_vector);
		#endif
	#elif defined(PASS_POST_LIGHTING) || defined(PASS_SOLID_POST_LIGHTING)
		FRAG_OUT(main) = material_data.base_color;

		#if defined(MOTION_DATA)
			EncodeMotionData(material_data, FRAG_OUT(motion_vectors), FRAG_OUT(reactive_mask));
		#endif
	#endif
END_FRAG_SHADER