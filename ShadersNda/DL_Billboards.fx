#define RESOURCE_REGISTERS

#include "Common.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"

#define TEXTURE_STRIDE PROJ_BILLBOARDS_TEXTURE_STRIDE
#define TEXTURE_STRIDE_MINUS_ONE (TEXTURE_STRIDE - 1.0f)
#define TEXTURE_HALF_STRIDE ((TEXTURE_STRIDE - 1.0f) / 2.0f)
#define BILLBOARD_MAX_SHADOW_RANGE 500

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM(float3, ChunkCoord)
	DECL_UNIFORM(float, DirectionsDisabledDistance)
	DECL_UNIFORM(float3,  PositionUnpackModifier)
	DECL_UNIFORM(float, Log2FrameTexels)
END_CBUFFER

DefineTexture2D(PS, DitherMap,		0, FLOAT4_FMT);
DefineResourceDescriptorHeap(BillboardMaps, 254);

GLOBAL_CONST uint BCMap = 0;
GLOBAL_CONST uint RTMap = 1;
GLOBAL_CONST uint NormalMap = 2;
GLOBAL_CONST uint AOMap = 3;

GLOBAL_CONST uint BorderMaps = 4;

GLOBAL_CONST uint DepthMap = 5;
GLOBAL_CONST uint DepthRangeMap = 6;
GLOBAL_CONST uint ColorizationMap = 7;

GLOBAL_CONST uint EmisssiveMap = 8;

GLOBAL_CONST uint MapStride = 9;

#define GetBillboardTexture(offsetConst, tex_id) Texture2D<float4>(IndexResourceDescriptorHeapNonUniform(BillboardMaps, uint(tex_id) * MapStride + offsetConst))

DEFINE_VERT_INP
	DECL_VATTR_EXTRA(float32_c2, position	  , STREAM = 0);
	DECL_VATTR_EXTRA(float32_c2, uv			  , STREAM = 0);

	DECL_VATTR_EXTRA(unorm16_c2, chunk_xy	  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm16_c1, chunk_z	  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(uint16_c1 , radius		  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(uint16_c1 , range_min	  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(uint16_c1 , tex_id		  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(uint8_c1  , range		  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm8_c1 , angle		  , STREAM = 1; STEP_RATE = 1);
	DECL_VATTR_EXTRA(unorm8_c2 , axis		  , STREAM = 1; STEP_RATE = 1);

#if defined(PASS_DEFER)
	DECL_VATTR_EXTRA(uint32_c1 , color_mod	  , STREAM = 2; STEP_RATE = 1);
	DECL_VATTR_EXTRA(uint32_c3 , colorization , STREAM = 2; STEP_RATE = 1);
#endif
ENDDEF_VERT_INP

float2 VectorToOctahedon(float3 vec)
{
	vec.xy /= dot(float3(1.0f, 1.0f, 1.0f), abs(vec));
	return float2(vec.x + vec.y, vec.x - vec.y);
}

float4 TriangleInterpolate(float2 uv)
{
	return float4(min(1.0f - uv.x, 1.0f - uv.y),
				  abs(dot(uv, float2(1.0f, -1.0f))),
				  min(uv.x, uv.y),
				  saturate(ceil(uv.x - uv.y)));
}

float3 FrameXYToRay(float2 frame)
{
	//Convert to -1, 1 range
	float2 vec = frame.xy / TEXTURE_STRIDE_MINUS_ONE;
	vec = (vec - 0.5f) * 2.0f;

	//Convert octahedron vector to three dimentional one
	float2 octahedron_vector = float2(vec.x + vec.y, vec.x - vec.y) * 0.5f;
	float3 direction = normalize(float3(octahedron_vector.x,
										octahedron_vector.y,
										1.0f - dot(float2(1.0f, 1.0f), abs(octahedron_vector.xy))));
	return direction;
}

float2 VirtualPlaneUV(float3 planex, float3 planey, float3 planez, float2 radius, float3 origin, float3 direction)
{
	//Calculate the textures coordinates projected on the plane that will be rendered to
	float zdotdir = dot(planez, direction);
	float plane_distance = dot(planez, origin) * -1.0f;

	float intersect = plane_distance / zdotdir;
	float3 intersection = ((direction * intersect) + origin);

	float dx = dot(planex, intersection);
	float dy = dot(planey, intersection);

	float2 uv = float2(dx, dy) / radius;
	uv += float2(0.5f, 0.5f);
	return float2(1.0f - uv.x, uv.y);
}


float2 GetHullVertex(uint tex_id, float2 frame, int slot)
{
	int block = slot >> 1;
	float4 t = tex2DFetch(GetBillboardTexture(BorderMaps, tex_id), int2(frame) + int2(block * (int)TEXTURE_STRIDE, 0));
	return (slot & 1) ? t.zw : t.xy;
}

float2 GetHullVertexBlended(uint tex_id, float2 frame0, float2 frame1, float2 frame2, int slot)
{
	float xmax = 0.0f, xmin = 1.0f, ymax = 0.0f, ymin = 1.0f;
	float smax = 0.0f, smin = 2.0f, dmax = -1.0f, dmin = 1.0f;
	for (int k = 0; k < 3; ++k)
	{
		float2 frame = (k == 0) ? frame0 : ((k == 1) ? frame1 : frame2);
		float2 v0 = GetHullVertex(tex_id, frame, 0);
		float2 v1 = GetHullVertex(tex_id, frame, 1);
		float2 v2 = GetHullVertex(tex_id, frame, 2);
		float2 v3 = GetHullVertex(tex_id, frame, 3);
		float2 v4 = GetHullVertex(tex_id, frame, 4);
		float2 v5 = GetHullVertex(tex_id, frame, 5);
		float2 v6 = GetHullVertex(tex_id, frame, 6);
		xmax = max(xmax, v0.x); xmin = min(xmin, v3.x);
		ymax = max(ymax, v1.y); ymin = min(ymin, v5.y);
		smax = max(smax, v0.x + v0.y); smin = min(smin, v4.x + v4.y);
		dmax = max(dmax, v6.x - v6.y); dmin = min(dmin, v2.x - v2.y);
	}
	float vx[8] = { xmax, smax - ymax, ymax + dmin, xmin, xmin, smin - ymin, ymin + dmax, xmax };
	float vy[8] = { smax - xmax, ymax, ymax, xmin - dmin, smin - xmin, ymin, ymin, xmax - dmax };
	return float2(vx[slot], vy[slot]);
}

float3 SpriteProjection(float3 camera_pos, float2 size, float2 coord)
{
	float3 x = normalize(cross(camera_pos, float3(0.0f, 0.0f, 1.0f)));
	float3 y = normalize(cross(x, camera_pos));

	float2 uv = (coord - 0.5f) * 2.0f;
	return (x * uv.x * size.x) + (y * uv.y * size.y);
}

float3 ExpandColorization(unsigned int packed_color)
{
	float3 unpacked_color;
	unpacked_color.x = ((packed_color >> 16) & 0xFF) / PROJ_COLORIZATION_WHITEPOINT;
	unpacked_color.y = ((packed_color >> 8)  & 0xFF) / PROJ_COLORIZATION_WHITEPOINT;
	unpacked_color.z = (packed_color         & 0xFF) / PROJ_COLORIZATION_WHITEPOINT;
	return pow(unpacked_color, broadcast3(PROJ_COLORIZATION_GAMMA));
}

float3 ApplyColorization(float4 bc, float3 mask, float3 colors[3])
{
	float mask_sum = mask.x + mask.y + mask.z;
	if(mask_sum > 1.0f)
			mask /= mask_sum;
	return bc.xyz *
		(mask.xxx * (colors[0] - float3(1, 1, 1)) +
		 mask.yyy * (colors[1] - float3(1, 1, 1)) +
		 mask.zzz * (colors[2] - float3(1, 1, 1)) +
		 float3(1, 1, 1));
}

// Rotate v around axis by angle (sin/cos) via Rodrigues' rotation; pass negated sin for the inverse rotation.
float3 RotateAxisAngle(float3 v, float3 axis, float rot_sin, float rot_cos)
{
	return v * rot_cos + cross(axis, v) * rot_sin + axis * dot(axis, v) * (1.0f - rot_cos);
}

#ifdef PASS_DEFER

#if !defined(NO_CUSTOM_DEPTH)
#	define PASS_FO_LE_DEPTH
#endif
#define NO_REACTIVE_MASK
#include "MeshFragmentOutputs.fh"

DEFINE_INTERPS
	DECL_FLAT_INTERP(float4, uv_grid);
	DECL_FLAT_INTERP(float2, ditherstr_texid);
	DECL_FLAT_INTERP(float4, axis_angle);
	DECL_FLAT_INTERP(float3, color_modifier);
	DECL_FLAT_INTERP(float, billboard_lod);
#if defined(COLORIZATION)
	DECL_FLAT_INTERP(uint3, colorization);
#endif
	DECL_INTERP(float2, uv0);
#ifdef BLEND_DIRECTIONS
	DECL_INTERP(float2, uv1);
	DECL_INTERP(float2, uv2);
#endif
#if defined(MOTION_DATA)
	DECL_INTERP(float3, proj_motion);
#endif
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	// Unpack object data from vertex instance stream
	float3 object_wpos           = float3(VATTR(chunk_xy), VATTR(chunk_z)) * PositionUnpackModifier + ChunkCoord;
	float  object_radius         = VATTR(radius) / 100.0f;
	float  object_fade_range_min = VATTR(range_min);
	float  object_fade_range_max = VATTR(range) + VATTR(range_min);
	uint   object_tex_id         = VATTR(tex_id);
	float  object_angle          = 2.0f * PI * VATTR(angle);
	float3 object_axis			 = oct_to_float32x3(VATTR(axis) * 2.0f - 1.0f);

	INTERP(color_modifier) = float3(
		((VATTR(color_mod) >> 16) & 0xFF) / 100.0f,
		((VATTR(color_mod) >>  8) & 0xFF) / 100.0f,
		((VATTR(color_mod) >>  0) & 0xFF) / 100.0f
	);

#if defined(COLORIZATION)
	INTERP(colorization) = VATTR(colorization);
#endif

#ifdef DEBUG_BILLBOARDS
	object_wpos.x += 5;
#endif
	
	float3 camera_objspace = EyePosWorld - object_wpos;
	float dist = length(camera_objspace);

	INTERP(ditherstr_texid).x = 0;
#ifdef DEBUG_BILLBOARDS
	dist = 1000000000;
#endif
	if (dist < object_fade_range_min)
	{
		VERT_POS = broadcast4(NaN);  
		INTERP(axis_angle) = broadcast4(0.0f);
		INTERP(uv_grid) = broadcast4(0.0f);
		INTERP(ditherstr_texid) = broadcast2(0.0f);
		INTERP(uv0) = broadcast2(0.0f);
#ifdef BLEND_DIRECTIONS
		INTERP(uv1) = broadcast2(0.0f);
		INTERP(uv2) = broadcast2(0.0f);
#endif
#if defined(MOTION_DATA)
		INTERP(proj_motion) = broadcast3(0.0f);
#endif
		INTERP(billboard_lod) = 0.0f;
		VERT_RETURN;
	}
	else if (dist <= object_fade_range_max)
		INTERP(ditherstr_texid).x = (object_fade_range_max - dist) / max(1.0f, object_fade_range_max - object_fade_range_min);

	float rotation_sin, rotation_cos;
	sincos(object_angle, rotation_sin, rotation_cos);
	camera_objspace = RotateAxisAngle(camera_objspace, object_axis, -rotation_sin, rotation_cos);
	camera_objspace.z = max(camera_objspace.z, 0.01f);
	float3 camera_dir = normalize(camera_objspace);

	float2 octahedron_pos = VectorToOctahedon(camera_dir);
	octahedron_pos = saturate((octahedron_pos + 1.0f) * 0.5f);
	octahedron_pos *= TEXTURE_STRIDE_MINUS_ONE;

	float2 nearest_frame = round(octahedron_pos);
	float4 weights = TriangleInterpolate(frac(octahedron_pos));

	float direction_modifier = pow(saturate(dist / DirectionsDisabledDistance) - 0.5f, 2);
	octahedron_pos = lerp(octahedron_pos, nearest_frame, direction_modifier);

#ifdef BLEND_DIRECTIONS
	float2 frame0 = floor(octahedron_pos);
	float2 frame1 = frame0 + lerp(float2(0.0f, 1.0f), float2(1.0f, 0.0f), weights.w);
	float2 frame2 = frame0 + float2(1.0f, 1.0f);
#else
	float2 frame0 = nearest_frame;
#endif

	int slot = (int)(VATTR(uv).x + 0.5f);
#ifdef BLEND_DIRECTIONS
	float2 hull_uv = (slot >= 8) ? float2(0.5f, 0.5f) : GetHullVertexBlended(object_tex_id, frame0, frame1, frame2, slot);
#else
	float2 hull_uv = (slot >= 8) ? float2(0.5f, 0.5f) : GetHullVertex(object_tex_id, frame0, slot);
#endif

	float3 projected = SpriteProjection(camera_dir, broadcast2(object_radius), hull_uv);
	float3 camera_to_vertex = projected - camera_objspace;

	float3 plane0z = FrameXYToRay(frame0);
	float3 plane0x = normalize(float3(-plane0z.y, plane0z.x, 0.0f));
	float3 plane0y = normalize(cross(plane0x, plane0z));
	float2 uv0 = VirtualPlaneUV(plane0x, plane0y, plane0z, broadcast2(object_radius * 2.0f), camera_objspace, camera_to_vertex);

#ifdef BLEND_DIRECTIONS
	float3 plane1z = FrameXYToRay(frame1);
	float3 plane1x = normalize(float3(-plane1z.y, plane1z.x, 0.0f));
	float3 plane1y = normalize(cross(plane1x, plane1z));
	float2 uv1 = VirtualPlaneUV(plane1x, plane1y, plane1z, broadcast2(object_radius * 2.0f), camera_objspace, camera_to_vertex);

	float3 plane2z = FrameXYToRay(frame2);
	float3 plane2x = normalize(float3(-plane2z.y, plane2z.x, 0.0f));
	float3 plane2y = normalize(cross(plane2x, plane2z));
	float2 uv2 = VirtualPlaneUV(plane2x, plane2y, plane2z, broadcast2(object_radius * 2.0f), camera_objspace, camera_to_vertex);
#endif
	
	float4 wpos = float4(RotateAxisAngle(projected, object_axis, rotation_sin, rotation_cos) + object_wpos, 1);

	VERT_POS = TRANSFORM(wpos, ViewProjection);
#if defined(MOTION_DATA)
	FillMotionData(wpos, INTERP(proj_motion));
#endif

#if !defined(NO_CUSTOM_DEPTH)
	VERT_POS.z += object_radius * rcp(DepthLinearization.x * (VERT_POS.w - object_radius));
#endif

	float card_pixels = object_radius * MAT_INDEX(Projection, 1, 1) * RTSize.y / max(VERT_POS.w, 1e-4f);
	INTERP(billboard_lod) = max(0.0f, Log2FrameTexels - log2(max(card_pixels, 1.0f)));

	INTERP(axis_angle) = float4(VATTR(axis), rotation_sin, rotation_cos);
	INTERP(uv_grid).xy = hull_uv / TEXTURE_STRIDE;
	INTERP(uv_grid).zw = octahedron_pos;
	INTERP(ditherstr_texid).y = object_tex_id;
	INTERP(uv0) = uv0;
#ifdef BLEND_DIRECTIONS
	INTERP(uv1) = uv1;
	INTERP(uv2) = uv2;
#endif
END_VERT_SHADER

ENABLE_RE_DEPTH_STENCIL
BEGIN_FRAG_SHADER
	float2 ditherPos = FRAG_POS * 0.25f;
#if defined(MOTION_DATA)
	ditherPos -= JitterOffset / tex2DSize(DitherMap).xy;
#endif
	float dither = tex2DLod(DitherMap, ditherPos, 0.0f, PointRepeatPS).w;
	clip(dither - INTERP(ditherstr_texid).x);

#ifdef BLEND_DIRECTIONS
	float4 weights = TriangleInterpolate(frac(INTERP(uv_grid).zw));
#endif

#ifdef BLEND_DIRECTIONS
	float2 frame0 = floor(INTERP(uv_grid).zw);
	float2 frame1 = frame0 + (lerp(float2(0, 1), float2(1, 0), weights.w));
	float2 frame2 = frame0 + (float2(1, 1));
#else
	float2 frame0 = round(INTERP(uv_grid).zw);
#endif

	float2 vp0uv = (saturate(INTERP(uv0)) + frame0) / TEXTURE_STRIDE;
#ifdef BLEND_DIRECTIONS
	float2 vp1uv = (saturate(INTERP(uv1)) + frame1) / TEXTURE_STRIDE;
	float2 vp2uv = (saturate(INTERP(uv2)) + frame2) / TEXTURE_STRIDE;
#endif
	float tex_id = INTERP(ditherstr_texid).y;
	float billboard_lod = INTERP(billboard_lod);

	MaterialData material_data;
	InitializeMaterialData(material_data);

#if defined(COLORIZATION)
	float3 colorization[3];
	for (int i = 0; i < 3; ++i)
		colorization[i] = ExpandColorization(INTERP(colorization)[i]);
#endif

#ifdef BLEND_DIRECTIONS
	float4 bc = tex2DLod(GetBillboardTexture(BCMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS);
	#if defined(COLORIZATION)
		bc.xyz = ApplyColorization(bc, tex2DLod(GetBillboardTexture(ColorizationMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).xyz, colorization);
	#endif
	material_data.base_color = bc * weights.x;

	bc = tex2DLod(GetBillboardTexture(BCMap, tex_id), vp1uv, billboard_lod, TrilinearClampPS);
	#if defined(COLORIZATION)
		bc.xyz = ApplyColorization(bc, tex2DLod(GetBillboardTexture(ColorizationMap, tex_id), vp1uv, billboard_lod, TrilinearClampPS).xyz, colorization);
	#endif
	material_data.base_color += bc * weights.y;

	bc = tex2DLod(GetBillboardTexture(BCMap, tex_id), vp2uv, billboard_lod, TrilinearClampPS);
	#if defined(COLORIZATION)
		bc.xyz = ApplyColorization(bc, tex2DLod(GetBillboardTexture(ColorizationMap, tex_id), vp2uv, billboard_lod, TrilinearClampPS).xyz, colorization);
	#endif
	material_data.base_color += bc * weights.z;
#else
	float4 bc0 = tex2DLod(GetBillboardTexture(BCMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS);
	#if defined(COLORIZATION)
		material_data.base_color.xyz = ApplyColorization(bc0, tex2DLod(GetBillboardTexture(ColorizationMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).xyz, colorization);
		material_data.base_color.w = bc0.w;
	#else
		material_data.base_color = bc0;
	#endif
#endif

	material_data.base_color.xyz *= INTERP(color_modifier);

	clip(material_data.base_color.w - 0.5f);
	clip(dither + material_data.base_color.w);

#ifdef BLEND_DIRECTIONS
	float3 nrm  = DecodeNormal2(tex2DLod(GetBillboardTexture(NormalMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).xy) * weights.x;
	nrm += DecodeNormal2(tex2DLod(GetBillboardTexture(NormalMap, tex_id), vp1uv, billboard_lod, TrilinearClampPS).xy) * weights.y;
	nrm += DecodeNormal2(tex2DLod(GetBillboardTexture(NormalMap, tex_id), vp2uv, billboard_lod, TrilinearClampPS).xy) * weights.z;
	material_data.normal = normalize(nrm);
#else
	material_data.normal = DecodeNormal2(tex2DLod(GetBillboardTexture(NormalMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).xy);
#endif

	float3 object_axis = oct_to_float32x3(INTERP(axis_angle).xy * 2.0f - 1.0f);
	material_data.normal = RotateAxisAngle(material_data.normal, object_axis, INTERP(axis_angle).z, INTERP(axis_angle).w);

	float2 rt = tex2DLod(GetBillboardTexture(RTMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).xy;
	float ao = tex2DLod(GetBillboardTexture(AOMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).x;
	float emissive = 0.0f;
#if defined(EMISSIVE)
	emissive = tex2DLod(GetBillboardTexture(EmissiveMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).x;
#endif

	material_data.roughness = rt.x;
	material_data.is_translucent = rt.y > 0.0f;
	SetTranslucency(material_data, rt.y * ao);
	material_data.emissive = emissive;
	material_data.self_ao = ao;
	material_data.geometry_normal = material_data.normal;

#ifdef SNOW
	material_data.base_color.xyz += GetSnow(material_data.normal, 0.0f);
#endif

#if defined(MOTION_DATA)
	material_data.motion_vector = GetMotionVector(FRAG_POS, RTSize, INTERP(proj_motion));
#endif

	EncodeGBuffers(material_data, FRAG_OUT(gbuffer0), FRAG_OUT(gbuffer1), FRAG_OUT(gbuffer2), FRAG_OUT(gbuffer3));

#if defined(MOTION_DATA)
	FRAG_OUT(motion_vectors) = gvec4(material_data.motion_vector);
#endif

#if !defined(NO_CUSTOM_DEPTH)
	float2 drange0 = tex2DFetch(GetBillboardTexture(DepthRangeMap, tex_id), int2(frame0)).xy;
	float dep0 = drange0.x + tex2DLod(GetBillboardTexture(DepthMap, tex_id), vp0uv, billboard_lod, TrilinearClampPS).x * drange0.y;
#ifdef BLEND_DIRECTIONS
	float2 drange1 = tex2DFetch(GetBillboardTexture(DepthRangeMap, tex_id), int2(frame1)).xy;
	float dep1 = drange1.x + tex2DLod(GetBillboardTexture(DepthMap, tex_id), vp1uv, billboard_lod, TrilinearClampPS).x * drange1.y;
	float2 drange2 = tex2DFetch(GetBillboardTexture(DepthRangeMap, tex_id), int2(frame2)).xy;
	float dep2 = drange2.x + tex2DLod(GetBillboardTexture(DepthMap, tex_id), vp2uv, billboard_lod, TrilinearClampPS).x * drange2.y;
	float depth_offset = dep0 * weights.x + dep1 * weights.y + dep2 * weights.z;
#else
	float depth_offset = dep0;
#endif

	FRAG_OUT(depth) = DelinearizeDepth(LinearizeDepth(VERT_POS.z) + depth_offset);
#endif
END_FRAG_SHADER

#elif PASS_SHADOW

DEFINE_INTERPS
	DECL_INTERP(float4, uv_grid);
	DECL_INTERP(float2, uv);
	DECL_FLAT_INTERP(float2, texid_ditherstr);
	DECL_FLAT_INTERP(float, billboard_lod);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	// Unpack the object data from the constant buffer
	// Unpack object data from vertex instance stream
	float3 object_wpos			 = float3(VATTR(chunk_xy), VATTR(chunk_z)) * PositionUnpackModifier + ChunkCoord;
	float  object_radius		 = VATTR(radius) / 100.0f;
	float  object_fade_range_min = VATTR(range_min);
	float  object_fade_range_max = VATTR(range) + VATTR(range_min);
	uint   object_tex_id		 = VATTR(tex_id);
	float  object_angle			 = 2.0f * PI * VATTR(angle);
	float3 object_axis			 = oct_to_float32x3(VATTR(axis) * 2.0f - 1.0f);
	
#ifdef DEBUG_BILLBOARDS
	object_wpos.x += 5;
#endif

	INTERP(texid_ditherstr).y = 0;
	float dist = length(MainCameraWorldPos - object_wpos);
#ifdef DEBUG_BILLBOARDS
	dist = 1000000000;
#endif
	if (dist < object_fade_range_min)
	{
		VERT_POS = broadcast4(NaN);
		INTERP(uv_grid) = broadcast4(0.0f);
		INTERP(texid_ditherstr) = broadcast2(0.0f);
		INTERP(uv) = broadcast2(0.0f);
		INTERP(billboard_lod) = 0.0f;
		VERT_RETURN;
	}
	else if (dist <= object_fade_range_max)
		INTERP(texid_ditherstr).y = (object_fade_range_max - dist) / max(1.0f, object_fade_range_max - object_fade_range_min);

	float rotation_sin, rotation_cos;
	sincos(object_angle, rotation_sin, rotation_cos);
	float3 camera_objspace = -EyeAt * 100;
	camera_objspace = RotateAxisAngle(camera_objspace, object_axis, -rotation_sin, rotation_cos);
	camera_objspace.z = max(camera_objspace.z, 0.01f);
	float3 camera_dir = normalize(camera_objspace);

	float2 octahedron_pos = VectorToOctahedon(camera_dir);
	octahedron_pos = saturate((octahedron_pos + 1.0f) * 0.5f);
	octahedron_pos *= TEXTURE_STRIDE_MINUS_ONE;

	float2 frame = round(octahedron_pos);

	int slot = (int)(VATTR(uv).x + 0.5f);
	float2 hull_uv = (slot >= 8) ? float2(0.5f, 0.5f) : GetHullVertex(object_tex_id, frame, slot);
	float3 projected = SpriteProjection(camera_dir, broadcast2(object_radius), hull_uv);

	float3 camera_to_vertex = projected - camera_objspace;

	float3 planez = FrameXYToRay(frame);
	float3 planex = normalize(float3(-planez.y, planez.x, 0.0f));
	float3 planey = normalize(cross(planex, planez));
	
	float2 uv = VirtualPlaneUV(planex, planey, planez, broadcast2(object_radius * 2.0f), camera_objspace, camera_to_vertex);
	uv /= TEXTURE_STRIDE;

	float4 wpos = float4(RotateAxisAngle(projected, object_axis, rotation_sin, rotation_cos) + object_wpos, 1);

	VERT_POS = TRANSFORM(wpos, ViewProjection);
#if !defined(NO_CUSTOM_DEPTH)
	VERT_POS.z -= object_radius * MAT_INDEX(Projection, 2, 2);
#endif

	// Analytic mip LOD (ortho clip w is 1, so card_pixels is the card's shadowmap-texel size).
	float card_pixels = object_radius * MAT_INDEX(Projection, 1, 1) * RTSize.y / max(VERT_POS.w, 1e-4f);
	INTERP(billboard_lod) = max(0.0f, Log2FrameTexels - log2(max(card_pixels, 1.0f)));

	INTERP(uv_grid).xy = hull_uv / TEXTURE_STRIDE;
	INTERP(uv_grid).zw = octahedron_pos;
	INTERP(texid_ditherstr).x = object_tex_id;
	INTERP(uv) = float2(uv.xy) * TEXTURE_STRIDE;
END_VERT_SHADER

DEFINE_FRAG_OUTP
#if !defined(NO_CUSTOM_DEPTH)
	DECL_FO_LE_DEPTH;
#endif
ENDDEF_FRAG_OUTP

ENABLE_RE_DEPTH_STENCIL
BEGIN_FRAG_SHADER
	float2 octahedron_snap = round(INTERP(uv_grid).zw);
	float tex_id = INTERP(texid_ditherstr).x;
	float2 vpuv = (saturate(INTERP(uv)) + octahedron_snap) / TEXTURE_STRIDE;
	float billboard_lod = INTERP(billboard_lod);

	float dither = tex2DLod(DitherMap, FRAG_POS * 0.25f, 0.0f, PointRepeatPS).w;
	clip(dither - INTERP(texid_ditherstr).y);

	float alpha = tex2DLod(GetBillboardTexture(BCMap, tex_id), vpuv, billboard_lod, TrilinearClampPS).w;

	clip(alpha - 0.5f);
	clip(dither + alpha);

#if !defined(NO_CUSTOM_DEPTH)
	float2 drange = tex2DFetch(GetBillboardTexture(DepthRangeMap, tex_id), int2(octahedron_snap)).xy;
	float depth_offset = drange.x + tex2DLod(GetBillboardTexture(DepthMap, tex_id), vpuv, billboard_lod, TrilinearClampPS).x * drange.y;

	float projected_offset = depth_offset * MAT_INDEX(Projection, 2, 2); // Convert to shadowmap ortographic range
	FRAG_OUT(depth) = VERT_POS.z + projected_offset;
#endif
END_FRAG_SHADER

#endif

#ifdef RENDER_STATE
	#if PASS_SHADOW
		STENCIL = False;
		WRITE_MASK = 0;
		DEPTH_CLIP = False;
		DATA_FORMAT_DS = fmt_unorm16_c1;
		SHADOW_BIAS_CLASS = Billboard;
	#endif
	DEPTH = True;
	DEPTH_WRITE = True;
	DEPTH_FUNC = D_FUNC;
	CULL = None;
	PRIMITIVE_TOPOLOGY = TriangleList;
	SLOTS_LAYOUT = BillboardObject;
	WIREFRAME_CLASS = Billboard;
#endif

