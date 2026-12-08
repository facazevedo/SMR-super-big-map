#include "Common.fh"
#include "AtmosphereScatteringModel.fh"
#include "AtmosphereEpipolar.fh"

DEFINE_VERT_INP
ENDDEF_VERT_INP

#if defined(GENERATE_SLICE_ENDPOINTS)

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float32_c4, slice_endpoints, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	// Note that due to the rasterization rules, UV coordinates are biased by 0.5 texel size.
	//
	//      0.5     1.5     2.5     3.5
	//   |   X   |   X   |   X   |   X   |     ....       
	//   0       1       2       3       4   f2UV * TexDim
	//   X - locations where rasterization happens
	//
	// We need to remove this offset. Also clamp to [0,1] to fix fp32 precision issues
	float fEpipolarSlice = saturate((FRAG_POS.x - 0.5f) / NumEpipolarSlices);

	// fEpipolarSlice now lies in the range [0, 1 - 1/NUM_EPIPOLAR_SLICES]
	// 0 defines location in exacatly left top corner, 1 - 1/NUM_EPIPOLAR_SLICES defines
	// position on the top boundary next to the top left corner
	uint uiBoundary = uint(clamp(floor(fEpipolarSlice * 4.0f), 0.0f, 3.0f));
	float posOnBoundary = frac(fEpipolarSlice * 4.0f);

	uint4 b4BoundaryFlags = equal(broadcast4(uiBoundary), uint4(0u, 1u, 2u, 3u));

	// Note that in fact the outermost visible screen pixels do not lie exactly on the boundary (+1 or -1), but are biased by
	// 0.5 screen pixel size inwards. Using these adjusted boundaries improves precision and results in
	// samller number of pixels which require inscattering correction
	float4 outermostScreenPixelCoords = GetOutermostScreenPixelCoords();// xyzw = (left, bottom, right, top)

	// Check if there can definitely be no correct intersection with the boundary:
	//  
	//  Light.x <= LeftBnd    Light.y <= BottomBnd     Light.x >= RightBnd     Light.y >= TopBnd
	//                                                                                 *
	//          ____                 ____                    ____                   __/_
	//        .|    |               |    |                  |    |  .*             |    |
	//      .' |____|               |____|                  |____|.'               |____|
	//     *                           \
	//                                  *
	//     Left Boundary       Bottom Boundary           Right Boundary          Top Boundary
	//
	uint4 isInvalidBoundary = lessThanEqual(
		(LightScreenPos.xyxy - outermostScreenPixelCoords.xyzw) * float4(1.0f, 1.0f, -1.0f, -1.0f), 0.0f
	);
	if (dot(isInvalidBoundary, b4BoundaryFlags))
	{
		FRAG_OUT(slice_endpoints) = InvalidEpipolarLine;
		FRAG_RETURN;
	}
	// Additinal check above is required to eliminate false epipolar lines which can appear is shown below.
	// The reason is that we have to use some safety delta when performing check in IsValidScreenLocation() 
	// function. If we do not do this, we will miss valid entry points due to precision issues.
	// As a result there could appear false entry points which fall into the safety region, but in fact lie
	// outside the screen boundary:
	//
	//   LeftBnd-Delta LeftBnd
	//                      false epipolar line
	//          |        |  /
	//          |        | /          
	//          |        |/         X - false entry point
	//          |        *
	//          |       /|
	//          |------X-|-----------  BottomBnd
	//          |     /  |
	//          |    /   |
	//          |___/____|___________ BottomBnd-Delta
	//          
	//          


	//             <------
	//   +1   0,1___________0.75
	//          |     3     |
	//        | |           | A
	//        | |0         2| |
	//        V |           | |
	//   -1     |_____1_____|
	//       0.25  ------>  0.5
	//
	//         -1          +1
	//

	//                                             Left         Bottom           Right                   Top   
	float4 f4BoundaryXPos = float4(                0.0f, posOnBoundary,           1.0f, 1.0f - posOnBoundary);
	float4 f4BoundaryYPos = float4(1.0f - posOnBoundary,           0.0f,  posOnBoundary,                1.0f);
	// Select the right coordinates for the boundary
	float2 f2ExitPointPosOnBnd = float2(dot(f4BoundaryXPos, b4BoundaryFlags), dot(f4BoundaryYPos, b4BoundaryFlags));
	float2 f2ExitPoint = lerp(outermostScreenPixelCoords.xy, outermostScreenPixelCoords.zw, f2ExitPointPosOnBnd);
	// GetEpipolarLineEntryPoint() gets exit point on SHRINKED boundary
	float2 entryPoint = GetEpipolarLineEntryPoint(f2ExitPoint);

	// If epipolar slice is not invisible, advance its exit point if necessary
	if (IsValidScreenLocation(entryPoint))
	{
		// Compute length of the epipolar line in screen pixels:
		float fEpipolarSliceScreenLen = length((f2ExitPoint - entryPoint) * ScreenResolution.xy / 2.0f);
		// If epipolar line is too short, update epipolar line exit point to provide 1:1 texel to screen pixel correspondence:
		f2ExitPoint = entryPoint + (f2ExitPoint - entryPoint) * max(MaxSamplesInSlice / fEpipolarSliceScreenLen, 1.0f);
	}

	FRAG_OUT(slice_endpoints) = float4(entryPoint, f2ExitPoint);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(GENERATE_SLICE_UV_DIR_IN_SHADOW_MAP)

DefineTexture2D(PS, SliceEndpoints, 0, FLOAT4_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float32_c4, uv_dir_and_start, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	uint uiSliceInd = uint(FRAG_POS.x);
	// Load epipolar slice endpoints
	float4 f4SliceEndpoints = tex2DFetch(SliceEndpoints, uint2(uiSliceInd, 0));
	// All correct entry points are completely inside the [-1+1/W,1-1/W]x[-1+1/H,1-1/H] area
	if (!IsValidScreenLocation(f4SliceEndpoints.xy))
	{
		FRAG_OUT(uv_dir_and_start) = IncorrectSliceUVDirAndStart;
		FRAG_RETURN;
	}

	uint uiCascadeInd = uint(FRAG_POS.y);
	matrix mWorldToShadowMapUVDepth = WorldToCascades[uiCascadeInd];

	// Reconstruct slice exit point position in world space
	float2 sliceExitPointUV = ProjectionToTexCoords(f4SliceEndpoints.zw);
	float3 view = GetScreenTexCoordWorldDir(sliceExitPointUV);
	float3 f3SliceExitWS = EyePosWorld + view * CascadeZRanges[uiCascadeInd];

	// Transform it to the shadow map UV
	float2 f2SliceExitUV = WorldSpaceToShadowMapUV(f3SliceExitWS, mWorldToShadowMapUVDepth).xy;
	
	// Compute camera position in shadow map UV space
	float2 f2SliceOriginUV = WorldSpaceToShadowMapUV(EyePosWorld, mWorldToShadowMapUVDepth).xy;

	// Compute slice direction in shadow map UV space
	float2 f2SliceDir = f2SliceExitUV - f2SliceOriginUV;
	f2SliceDir /= max(abs(f2SliceDir.x), abs(f2SliceDir.y));

	float4 f4BoundaryMinMaxXYXY = float4(0.0f, 0.0f, 1.0f, 1.0f) + float4(0.5f, 0.5f, -0.5f, -0.5f) * ShadowMapTexelSize.xyxy;
	if(any(lessThan((f2SliceOriginUV.xyxy - f4BoundaryMinMaxXYXY) * float4( 1, 1, -1, -1), 0)))
	{
		// If slice origin in UV coordinates falls beyond [0,1]x[0,1] region, we have
		// to continue the ray and intersect it with this rectangle
		//                  
		//    f2SliceOriginUV
		//       *
		//        \
		//         \  New f2SliceOriginUV
		//    1   __\/___
		//       |       |
		//       |       |
		//    0  |_______|
		//       0       1
		//           

		// First, compute signed distances from the slice origin to all four boundaries
		bool4 b4IsValidIsecFlag = greaterThan(abs(f2SliceDir.xyxy), 1e-6);
		float4 f4DistToBoundaries = (f4BoundaryMinMaxXYXY - f2SliceOriginUV.xyxy) / (f2SliceDir.xyxy + !b4IsValidIsecFlag);

		//We consider only intersections in the direction of the ray
		b4IsValidIsecFlag = and(b4IsValidIsecFlag, greaterThan(f4DistToBoundaries, 0.0f));
		// Compute the second intersection coordinate
		float4 f4IsecYXYX = f2SliceOriginUV.yxyx + f4DistToBoundaries * f2SliceDir.yxyx;
		
		// Select only these coordinates that fall onto the boundary
		b4IsValidIsecFlag = and(
			and(b4IsValidIsecFlag, greaterThanEqual(f4IsecYXYX, f4BoundaryMinMaxXYXY.yxyx)),
			lessThanEqual(f4IsecYXYX, f4BoundaryMinMaxXYXY.wzwz)
		);
		// Replace distances to all incorrect boundaries with the large value
		f4DistToBoundaries = b4IsValidIsecFlag * f4DistToBoundaries + 
		                    !b4IsValidIsecFlag * float4(+FLT_MAX, +FLT_MAX, +FLT_MAX, +FLT_MAX);
		// Select the closest valid intersection
		float2 f2MinDist = min(f4DistToBoundaries.xy, f4DistToBoundaries.zw);
		float fMinDist = min(f2MinDist.x, f2MinDist.y);

		// Update origin
		f2SliceOriginUV = f2SliceOriginUV + fMinDist * f2SliceDir;
	}

	f2SliceDir *= ShadowMapTexelSize;

	FRAG_OUT(uv_dir_and_start) = float4(f2SliceDir, f2SliceOriginUV);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(GENERATE_SAMPLE_COORDS)

DefineTexture2D(PS, SliceEndpoints, 0, FLOAT4_FMT);
DefineTexture2D(PS, DepthMap, 1, FLOAT_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float32_c2, sample_coords, 0);
	DECL_FO_RT(float32_c1, sample_depth, 1);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const float4 sliceEndPoints = tex2DFetch(SliceEndpoints, int2(FRAG_POS.y, 0));

	// If slice entry point is outside [-1,1]x[-1,1] area, the slice is completely invisible
	// and we can skip it from further processing.
	// Note that slice exit point can lie outside the screen, if sample locations are optimized
	if (!IsValidScreenLocation(sliceEndPoints.xy))
	{
		// Discard invalid slices
		// Such slices will not be marked in the stencil and as a result will always be skipped
		DISCARD;
	}

	// Note that due to the rasterization rules, UV coordinates are biased by 0.5 texel size.
	//
	//      0.5     1.5     2.5     3.5
	//   |   X   |   X   |   X   |   X   |     ....       
	//   0       1       2       3       4   f2UV * f2TexDim
	//   X - locations where rasterization happens
	//
	// We need remove this offset:
	float samplePosOnEpipolarLine = (FRAG_POS.x - 0.5f) / MaxSamplesInSlice;
	// samplePosOnEpipolarLine is now in the range [0, 1 - 1 / MaxSamplesInSlice]
	// We need to rescale it to be in [0, 1]
	samplePosOnEpipolarLine *= MaxSamplesInSlice / (MaxSamplesInSlice - 1.0f);
	samplePosOnEpipolarLine = saturate(samplePosOnEpipolarLine);

	// Compute interpolated position between entry and exit points:
	FRAG_OUT(sample_coords) = gvec4(lerp(sliceEndPoints.xy, sliceEndPoints.zw, samplePosOnEpipolarLine));
	if (!IsValidScreenLocation(FRAG_OUT(sample_coords).xy))
	{
		// Discard pixels that fall behind the screen
		// This can happen if slice exit point was optimized
		DISCARD;
	}

	// Compute camera space z for current location
	FRAG_OUT(sample_depth) = gvec4(tex2DLod(DepthMap, ProjectionToTexCoords(FRAG_OUT(sample_coords).xy), 0.0f, LinearClampPS));
#if !defined(LINEAR_DEPTH_MAP)
	FRAG_OUT(sample_depth).x = LinearizeDepth(FRAG_OUT(sample_depth).x);
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_REF = 0x00;
	STENCIL_READ_MASK = 0xFF;
	STENCIL_WRITE_MASK = 0xFF;
	STENCIL_FUNC = Always;
	STENCIL_PASS = Incr;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	DEPTH = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(GENERATE_COARSE_SCATTERING)

DefineTexture2D(PS, SampleCoords, 0, FLOAT2_FMT);
DefineTexture2D(PS, SampleLinearDepths, 1, FLOAT_FMT);
DefineTexture2D(PS, TransmittanceLUT, 2, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 3, FLOAT3_FMT);
#endif
DefineTexture3D(PS, ScatteringLUT, 4, FLOAT3_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float_r11g11b10, scattering, 0);
	DECL_FO_RT(unorm8_c4, extinction, 1);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float sampleLinearZ = tex2DFetch(SampleLinearDepths, uint2(FRAG_POS));
	float2 sampleLocation = tex2DFetch(SampleCoords, uint2(FRAG_POS));
	float2 uv = ProjectionToTexCoords(sampleLocation);
	float3 worldDir = normalize(GetScreenTexCoordWorldDir(uv));

	float3 worldPos = EyePosPlanet;
	float tMaxMax = min(sampleLinearZ * PlanetScaleRcp, AP_SLICE_COUNT * AP_KM_PER_SLICE);

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

	const bool ground = false;
	const float SampleCountIni = 7;
	const bool VariableSampleCount = false;
	const bool MieRayPhase = true;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, tMaxMax, NumSceneLights, GetDirOnAtmosphereLight(1u)
	);

	FRAG_OUT(scattering) = gvec4(AerialPerspectiveShadowRatio(
		scattering.Luminance,
		GetAerialPerspectiveScattering(TEXTURE_ARG(ScatteringLUT), LinearClampPS, uv, sampleLinearZ)
	));
	FRAG_OUT(extinction) = gvec4(scattering.Transmittance);
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_REF = 0x01;
	STENCIL_READ_MASK = 0xFF;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	DEPTH = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(MARK_RAY_MARCHING_SAMPLES)

DefineTexture2D(PS, InterpolationSource, 0, UINT2_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	uint2 ui2InterpolationSources = tex2DFetch(InterpolationSource, uint2(FRAG_POS));
	// Ray marching samples are interpolated from themselves, so it is easy to detect them:
	if (ui2InterpolationSources.x != ui2InterpolationSources.y)
		DISCARD;
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_REF = 0x01;
	STENCIL_READ_MASK = 0xFF;
	STENCIL_WRITE_MASK = 0xFF;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Incr;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	DEPTH = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(BUILD_EPIPOLAR_MIN_MAX_SHADOWMAP)

DefineSampler(PS, PointBorderSampler, 6);
DefineTexture2D(PS, CascadeUVDirAndOrigin, 0, FLOAT4_FMT);
DefineTextureArray(PS, ShadowMap, 1, FLOAT_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm16_c2, min_max, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float fCascadeInd = floor(FRAG_POS.y / NumEpipolarSlices) + FirstCascade;
	uint uiSliceInd = uint(FRAG_POS.y - fCascadeInd * NumEpipolarSlices);

	// Load slice direction in shadow map
	float4 sliceUVDirAndOrigin = tex2DFetch(CascadeUVDirAndOrigin, uint2(uiSliceInd, fCascadeInd));
	// Calculate current sample position on the ray
	float2 f2CurrUV = sliceUVDirAndOrigin.zw + sliceUVDirAndOrigin.xy * floor(FRAG_POS.x) * 2.0f;

	float4 f4MinDepth = broadcast4(1.0f);
	float4 f4MaxDepth = broadcast4(0.0f);
	// Gather 8 depths which will be used for PCF filtering for this sample and its immediate neighbor 
	// along the epipolar slice
	// Note that if the sample is located outside the shadow map, Gather() will return 0 as 
	// specified by the samLinearBorder0. As a result volumes outside the shadow map will always be lit
	for (float i = 0; i <= 1; ++i)
	{
		float4 f4Depths = tex2DGatherRed(ShadowMap, float3(f2CurrUV + i * sliceUVDirAndOrigin.xy, fCascadeInd), PointBorderSamplerPS);
		f4MinDepth = min(f4MinDepth, f4Depths);
		f4MaxDepth = max(f4MaxDepth, f4Depths);
	}

	f4MinDepth.xy = min(f4MinDepth.xy, f4MinDepth.zw);
	f4MinDepth.x = min(f4MinDepth.x, f4MinDepth.y);

	f4MaxDepth.xy = max(f4MaxDepth.xy, f4MaxDepth.zw);
	f4MaxDepth.x = max(f4MaxDepth.x, f4MaxDepth.y);
// TODO: Our shadowmaps are already unorm16. You can setup macros for the 3 combinations of input and output shadowmap format combinations.
// #if !IS_32BIT_MIN_MAX_MAP
// 	const float R16_UNORM_PRECISION = 1.f / (float)(1<<16);
// 	f4MinDepth.x = floor(f4MinDepth.x/R16_UNORM_PRECISION)*R16_UNORM_PRECISION;
// 	f4MaxDepth.x =  ceil(f4MaxDepth.x/R16_UNORM_PRECISION)*R16_UNORM_PRECISION;
// #endif
	FRAG_OUT(min_max) = float4(f4MinDepth.x, f4MaxDepth.x, 0.0f, 1.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(BUILD_MIP_MAP_EPIPOLAR_SHADOWMAP)

DefineTexture2D(PS, MinMaxShadowMap, 0, FLOAT2_FMT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(uint, DstOffsetX)
	DECL_UNIFORM(uint, SrcOffsetX)
END_CBUFFER

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(unorm16_c2, min_max, 0);
ENDDEF_FRAG_OUTP

// 1D min max mip map is arranged as follows:
//
//    SrcOffsetX
//     |
//     |      SrcOffsetX + viewport.GetSizeX() * 2
//     |_______|____ __
//     |       |    |  |
//     |       |    |  |
//     |       |    |  |
//     |       |    |  |
//     |_______|____|__|
//     |<----->|<-->|
//         |     |
//         |    uiMinMaxShadowMapResolution/
//      uiMinMaxShadowMapResolution/2
//
BEGIN_FRAG_SHADER
	const uint2 uiDstSampleInd = uint2(FRAG_POS);
	const uint2 uiSrcSample0Ind = uint2(SrcOffsetX + (uiDstSampleInd.x - DstOffsetX) * 2u, uiDstSampleInd.y);
	const uint2 uiSrcSample1Ind = uiSrcSample0Ind + uint2(1u, 0u);
	const float2 fnMinMaxDepth0 = tex2DFetch(MinMaxShadowMap, uiSrcSample0Ind);
	const float2 fnMinMaxDepth1 = tex2DFetch(MinMaxShadowMap, uiSrcSample1Ind);

	FRAG_OUT(min_max) = float4(
		min(fnMinMaxDepth0.x, fnMinMaxDepth1.x),
		max(fnMinMaxDepth0.y, fnMinMaxDepth1.y),
		0.0f, 1.0f
	);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(RAY_MARCH)

DefineTexture2D(PS, SampleCoords, 0, FLOAT2_FMT);
DefineTexture2D(PS, SampleLinearDepths, 1, FLOAT_FMT);
#if defined(ENABLE_SHADOW_MAP)
	DefineTextureArray(PS, ShadowMap, 2, FLOAT_FMT);
	DefineTexture2D(PS, MinMaxShadowMap, 3, FLOAT2_FMT);
	DefineTexture2D(PS, CascadeUVDirAndOrigin, 4, FLOAT4_FMT);
#endif
DefineTexture2D(PS, TransmittanceLUT, 5, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 6, FLOAT3_FMT);
#endif
DefineTexture3D(PS, ScatteringLUT, 7, FLOAT3_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float_r11g11b10, scattering, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	// Compute unshadowed inscattering from the camera to the ray end point using few steps
	float sampleLinearZ = tex2DFetch(SampleLinearDepths, uint2(FRAG_POS));
	float2 sampleLocation = tex2DFetch(SampleCoords, uint2(FRAG_POS));
	float2 uv = ProjectionToTexCoords(sampleLocation);
	float3 worldDir = normalize(GetScreenTexCoordWorldDir(uv));

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

#if defined(ENABLE_SHADOW_MAP)
	resources.CascadeUVDirAndOrigin = TEXTURE_ARG(CascadeUVDirAndOrigin);
	resources.MinMaxShadowMap = TEXTURE_ARG(MinMaxShadowMap);
	resources.ShadowMap = TEXTURE_ARG(ShadowMap);

	FRAG_OUT(scattering) = gvec4(AerialPerspectiveShadowRatio(
		ComputeShadowedInscattering(
			resources, worldDir, sampleLinearZ, 0.0f, true, uint(FRAG_POS.y)
		).Luminance,
		GetAerialPerspectiveScattering(TEXTURE_ARG(ScatteringLUT), LinearClampPS, uv, sampleLinearZ)
	));
#else
	const bool ground = false;
	const float SampleCountIni = 20;
	const float DepthBufferValue = -1.0;
	const bool VariableSampleCount = true;
	const bool MieRayPhase = true;
	const float3 worldPos = EyePosPlanet;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, min(sampleLinearZ * PlanetScaleRcp, AP_SLICE_COUNT * AP_KM_PER_SLICE), NumSceneLights, GetDirOnAtmosphereLight(1u)
	);

	FRAG_OUT(scattering) = gvec4(AerialPerspectiveShadowRatio(
		scattering.Luminance,
		GetAerialPerspectiveScattering(TEXTURE_ARG(ScatteringLUT), LinearClampPS, uv, sampleLinearZ)
	));
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_REF = 0x02;
	STENCIL_READ_MASK = 0xFF;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	DEPTH = False;
	BLEND = False;
	CULL = None;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(INTERPOLATE_SCATTERING)

DefineTexture2D(PS, InterpolationSource, 0, UINT2_FMT);
DefineTexture2D(PS, InitialScattering, 1, FLOAT3_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(float_r11g11b10, scattering, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
    uint uiSampleInd = uint(FRAG_POS.x);
    uint uiSliceInd = uint(FRAG_POS.y);
    // Get interpolation sources
    uint2 ui2InterpolationSources = tex2DFetch(InterpolationSource, uint2(uiSampleInd, uiSliceInd));
    float fInterpolationPos = float(uiSampleInd - ui2InterpolationSources.x) / float(max(ui2InterpolationSources.y - ui2InterpolationSources.x, 1u));

    float3 f3SrcInsctr0 = tex2DFetch(InitialScattering, uint2(ui2InterpolationSources.x, uiSliceInd));
    float3 f3SrcInsctr1 = tex2DFetch(InitialScattering, uint2(ui2InterpolationSources.y, uiSliceInd));

    // Ray marching samples are interpolated from themselves
    FRAG_OUT(scattering) = gvec4(lerp(f3SrcInsctr0, f3SrcInsctr1, fInterpolationPos));
END_FRAG_SHADER

#ifdef RENDER_STATE
	STENCIL = True;
	STENCIL_REF = 0x00;
	STENCIL_READ_MASK = 0xFF;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = NotEqual;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	DEPTH = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#else

#error Unknown pass!

#endif