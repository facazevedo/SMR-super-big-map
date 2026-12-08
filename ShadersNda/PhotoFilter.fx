#include "Common.fh"
#include "GBufferUtils.fh"
#include "PostProcCommon.fh"

// Define the textures (no need to bind sampler, we are fetching)
// Sampler name options: [Point|Linear|Trilinear|Anisotropic] + [Clamp|Repeat]
DefineTexture2D(PS, tex5, 5, FLOAT4_FMT/*, SamplerName_0*/);
DefineTexture2D(PS, tex6, 6, FLOAT4_FMT/*, SamplerName_1*/);
DefineTexture2D(PS, tex7_stencil, 7, UINT2_FMT);

DEFINE_INTERPS
	DECL_INTERP(float2, tc);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	VERT_POS = float4(VATTR(pos).xy, 0.0f, 1.0f);
	INTERP(tc) = (VATTR(pos).xy * float2(0.5, -0.5) + 0.5) * ViewportData.zw;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
ENDDEF_FRAG_OUTP

#ifdef PASS_COVER_ART
	float GetLuminance(float3 c) {
		float3 weights = float3(0.2125f, 0.7154f, 0.0721f);
		return dot(c, weights);
	}

	BEGIN_FRAG_SHADER
		//The color palette we will use
		#define NUM_MISC_COLORS 7
		#define NUM_TERRAIN_COLORS 4
		float3 palette[NUM_MISC_COLORS];
		float3 terrain_palette[NUM_TERRAIN_COLORS];

		#define SKY_COLOR palette[0]
		#define OUTLINE_COLOR palette[NUM_MISC_COLORS - 1]
		float palette_size = NUM_MISC_COLORS - 2;
		
		for (int x1 = 0; x1 < NUM_MISC_COLORS; ++x1)
			palette[x1] = tex2DFetch(tex5, int2(x1, 0)).xyz;
		for (int x2 = 0; x2 < NUM_TERRAIN_COLORS; ++x2)
			terrain_palette[x2] = tex2DFetch(tex6, int2(x2, 0)).xyz;

		float3 out_color = broadcast3(0.0f);

		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);
		uint stencil = tex2DFetch(tex7_stencil, uint2(screen * tex2DSize(tex7_stencil).xy)).y;
		uint decalgroup = (stencil >> 1) & 0x7;


		//The depth buffer, always use GetDepth
		float depth = GetLinearDepth(tex1, INTERP(tc).xy, LinearClampPS);
		//Sample the screen texture, it contains the image just before the filter
		float3 shaded = tex2D(tex0, INTERP(tc).xy, LinearClampPS).xyz;
		//Get the GBuffer information
		MaterialData material_data = DecodeGBuffers(
			broadcast4(0.0),
			tex2D(tex3, INTERP(tc).xy, LinearClampPS),
			tex2D(tex4, INTERP(tc).xy, LinearClampPS),
			0u
		);
			
		float depth_index_f = log(depth*.008f+1.0f); // .008f determined empirically
		bool is_rock = decalgroup == 1;

		if(material_data.is_terrain || is_rock) {
			//float L = material_data.normal.z;
			int depth_index = int(floor(depth_index_f));
			depth_index = min(depth_index, NUM_TERRAIN_COLORS - 1);
			out_color = terrain_palette[depth_index];
			if(is_rock)
				out_color *= float3(0.8, 0.8, 0.8); // make rocks slightly darker than terrain
		} else {
			//Find the closest color from the palette
			float min_distance = 1000;
			for (int i = 1; i < palette_size + 1; ++i)
			{
				float color_distance = length(palette[i] - (material_data.base_color.xyz + shaded.xyz));
				if (color_distance < min_distance)
				{
					min_distance = color_distance;
					out_color = palette[i];
				}
			}
			if (depth >= FrustumFarZ)
			{
				out_color = SKY_COLOR;
			}
		}
		//Create outlines around the object by comparing the depth
		float max_diff = 0.0f;
		float r = 0.7f / (0.3f + pow(depth_index_f, 2.0f)); // radius. constants determined empirically
		for (int y = -1; y <= 1; y += 2)
		{
			for (int x = -1; x <= 1; x += 2)
			{
				// nb=neighbor
				float2 tc_nb = INTERP(tc).xy + RenderTargetParams.xy * float2(x, y) * r;
				float curr_depth = GetLinearDepth(tex1, tc_nb, LinearClampPS);
				MaterialData nb_material_data = DecodeGBuffers(
					broadcast4(0.0),
					tex2D(tex3, tc_nb, LinearClampPS),
					tex2D(tex4, tc_nb, LinearClampPS),
					0u
				);
				max_diff = max(max_diff, abs(depth - curr_depth));
				max_diff = max(max_diff, (material_data.is_terrain != nb_material_data.is_terrain ? 80.0f : 0.0f));
			}
		}
		max_diff /= depth; // thicker outlines when the pixel is nearby
		// the constant here must be not too small (because that would make us detect continuous slopes as edges) and not too big (because that would make us miss some genuine edges)
		if(max_diff > 0.02f) {
			out_color = lerp(OUTLINE_COLOR, terrain_palette[0]*2/3, depth/2000); // slight fadeout of outlines in the distance
		}
		//Write the pixel
		FRAG_OUT(main) = gvec4(out_color);
	END_FRAG_SHADER

#endif
