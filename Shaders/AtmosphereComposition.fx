#include "Common.fh"
#include "AtmosphereScatteringModel.fh"
#include "SbmSkyClamp.fh"
#include "AtmosphereEpipolar.fh"

DEFINE_VERT_INP
ENDDEF_VERT_INP

#if defined(SKY_ONLY)

DefineTexture2D(PS, SkyViewLUT, 0, FLOAT3_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
	VERT_POS.z = SKY_DEPTH;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
#if defined(MOTION_DATA)
	DECL_FO_RT(float16_c2, motion_vectors, 1);
	DECL_FO_RT(unorm8_c1, reactive_mask, 2);
#endif // defined(MOTION_DATA)
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	const float2 screen = FRAG_POS / ScreenResolution;
	const float3 worldDir = normalize(GetScreenTexCoordWorldDir(screen));
	// Super Big Map: look the sky up (and attenuate the sun disc) for the same clamped camera height
	// the sky-view table was built for (SbmSkyClamp.fh; identity with the flag off).
	const float3 worldPos = SbmSkyEyePos(EyePosPlanet);

	const float3 skyView = GetSkyView(
		TEXTURE_ARG(SkyViewLUT), LinearClampPS, worldPos, worldDir
	);

	FRAG_OUT(main) = gvec4(skyView + GetSunLuminance(worldPos, worldDir, PlanetRadius));

#if defined(MOTION_DATA)
	float3 motionData;
	FillMotionData(float4(mad(worldDir, FrustumFarZ, EyePosWorld), 1.0f), motionData);
	FRAG_OUT(motion_vectors) = float4(GetMotionVector(screen, motionData), 0.0f, 1.0f);
	FRAG_OUT(reactive_mask) = float4(0.0f, 0.0f, 0.0f, 1.0f);
#endif // defined(MOTION_DATA)
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC;

	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;

#if defined(MOTION_DATA)
	WRITE_MASK_RT1 = 3;
	WRITE_MASK_RT2 = 1;
#endif // defined(MOTION_DATA)
#endif

#elif defined(VOLUME_AERIAL_PERSPECTIVE)

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture3D(PS, ScatteringLUT, 1, FLOAT3_FMT);
DefineTexture2D(PS, ExtinctionLUT, 2, FLOAT3_FMT);
DefineTexture2D(PS, TransmittanceLUT, 3, FLOAT3_FMT);

DEFINE_INTERPS
	DECL_INTERP(float2, uv);
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS, INTERP(uv));
	VERT_POS.z = SKY_DEPTH;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, scattering, 0);
	DECL_FO_BLEND(extinction);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float linearDepth = tex2DFetch(DepthMap, int2(FRAG_POS));
#if !defined(LINEAR_DEPTH_MAP)
	linearDepth = LinearizeDepth(linearDepth);
#endif
	linearDepth = linearDepth * PlanetScaleRcp;
	
	const float2 screen = FRAG_POS / ScreenResolution;
	const float3 worldDir = normalize(GetScreenTexCoordWorldDir(screen));

	float3 worldPos = EyePosPlanet;
	float viewHeight = length(worldPos);
	float3 zenithVector = worldPos / viewHeight;
	float viewZenithCosAngle = dot(worldDir, zenithVector);

	float Slice = AerialPerspectiveDepthToSlice(linearDepth);
	float Weight = 1.0;
	if (Slice < 0.5)
	{
		// We multiply by weight to fade to 0 at depth 0. That works for luminance and opacity.
		Weight = saturate(Slice * 2.0);
		Slice = 0.5;
	}
	float w = sqrt(Slice / AP_SLICE_COUNT);	// squared distribution

	float3 scattering = Weight * tex3DLod(ScatteringLUT, float3(screen, w), 0, LinearClampPS);
	float3 extinction = tex2DLod(ExtinctionLUT, float2(linearDepth / (FrustumFarZ * PlanetScaleRcp), (viewZenithCosAngle + 1.0f) * 0.5f), 0, LinearClampPS);

	//float3 worldPos2 = worldPos + linearDepth * worldDir;
	//float viewHeight2 = length(worldPos2);

	//bool flip = viewHeight2 < viewHeight;
	//viewZenithCosAngle = dot(worldDir * (flip ? -1 : 1), zenithVector);
	//float2 uv = LutTransmittanceParamsToUv(viewHeight, viewZenithCosAngle);
	//extinction = tex2DLod(TransmittanceLUT, uv, 0, LinearClampPS);

	//zenithVector = worldPos2 / viewHeight2;
	//viewZenithCosAngle = dot(worldDir * (flip ? -1 : 1), zenithVector);
	//uv = LutTransmittanceParamsToUv(viewHeight2, viewZenithCosAngle);

	//if (!flip)
		//extinction /= tex2DLod(TransmittanceLUT, uv, 0, LinearClampPS);
	//else
		//extinction = tex2DLod(TransmittanceLUT, uv, 0, LinearClampPS) / extinction;

	FRAG_OUT(scattering) = gvec4(scattering);
	FRAG_OUT(extinction) = gvec4(extinction);

#if defined(ENABLE_DEBUG)
	switch (DebugMode)
	{
	case AtmosphereDebugModeScattering:
		FRAG_OUT(scattering) = gvec4(scattering);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	case AtmosphereDebugModeExtinction:
		FRAG_OUT(scattering) = gvec4(extinction);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	}
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC_INV;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = Src1Color;

	STENCIL = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(RAY_MARCH_AERIAL_PERSPECTIVE)

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(PS, TransmittanceLUT, 1, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 2, FLOAT3_FMT);
#endif

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
	VERT_POS.z = SKY_DEPTH;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, scattering, 0);
	DECL_FO_BLEND(extinction);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float linearDepth = tex2DFetch(DepthMap, int2(FRAG_POS));
#if !defined(LINEAR_DEPTH_MAP)
	linearDepth = LinearizeDepth(linearDepth);
#endif

	const float2 screen = CalculateAdjustedTexCoord(FRAG_POS, rcp(ScreenResolution));
	const float3 worldDir = normalize(GetScreenTexCoordWorldDir(screen));

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

	const bool ground = false;
	const float SampleCountIni = 0.0f;
	const bool VariableSampleCount = true;
	const bool MieRayPhase = true;
	const float3 worldPos = EyePosPlanet;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, linearDepth * PlanetScaleRcp, NumSceneLights, GetDirOnAtmosphereLight(1u)
	);

	FRAG_OUT(scattering) = gvec4(scattering.Luminance);
	FRAG_OUT(extinction) = gvec4(scattering.Transmittance);

#if defined(ENABLE_DEBUG)
	switch (DebugMode)
	{
	case AtmosphereDebugModeScattering:
		FRAG_OUT(scattering) = gvec4(scattering.Luminance);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	case AtmosphereDebugModeExtinction:
		FRAG_OUT(scattering) = gvec4(scattering.Transmittance);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	}
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC_INV;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = Src1Color;

	STENCIL = False;
	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(EPIPOLAR_AERIAL_PERSPECTIVE)

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
DefineTexture2D(PS, SliceEndPoints, 1, FLOAT4_FMT);
DefineTexture2D(PS, SampleLinearDepths, 2, FLOAT_FMT);
DefineTexture2D(PS, EpipolarScattering, 3, FLOAT3_FMT);
DefineTexture2D(PS, EpipolarExtinction, 4, FLOAT3_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
	VERT_POS.z = SKY_DEPTH;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, scattering, 0);
	DECL_FO_BLEND(extinction);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float2 screen = CalculateAdjustedTexCoord(FRAG_POS, rcp(ScreenResolution));
	float2 projectedPosition = TexToProjectionCoords(screen);
	float linearDepth = tex2DFetch(DepthMap, uint2(FRAG_POS));
#if !defined(LINEAR_DEPTH_MAP)
	linearDepth = LinearizeDepth(linearDepth);
#endif

	// Compute direction of the ray going from the light through the pixel
	float2 f2RayDir = normalize(projectedPosition - LightScreenPos);

	// Find, which boundary the ray intersects. For this, we will 
	// find which two of four half spaces the f2RayDir belongs to
	// Each of four half spaces is produced by the line connecting one of four
	// screen corners and the current pixel:
	//    ________________        _______'________           ________________           
	//   |'            . '|      |      '         |         |                |          
	//   | '       . '    |      |     '          |      .  |                |          
	//   |  '  . '        |      |    '           |        '|.        hs1    |          
	//   |   *.           |      |   *     hs0    |         |  '*.           |          
	//   |  '   ' .       |      |  '             |         |      ' .       |          
	//   | '        ' .   |      | '              |         |          ' .   |          
	//   |'____________ '_|      |'_______________|         | ____________ '_.          
	//                           '                                             '
	//                           ________________  .        '________________  
	//                           |             . '|         |'               | 
	//                           |   hs2   . '    |         | '              | 
	//                           |     . '        |         |  '             | 
	//                           | . *            |         |   *            | 
	//                         . '                |         |    '           | 
	//                           |                |         | hs3 '          | 
	//                           |________________|         |______'_________| 
	//                                                              '
	// The equations for the half spaces are the following:
	//bool hs0 = (projectedPosition.x - (-1)) * f2RayDir.y < f2RayDir.x * (projectedPosition.y - (-1));
	//bool hs1 = (projectedPosition.x -  (1)) * f2RayDir.y < f2RayDir.x * (projectedPosition.y - (-1));
	//bool hs2 = (projectedPosition.x -  (1)) * f2RayDir.y < f2RayDir.x * (projectedPosition.y -  (1));
	//bool hs3 = (projectedPosition.x - (-1)) * f2RayDir.y < f2RayDir.x * (projectedPosition.y -  (1));
	// Note that in fact the outermost visible screen pixels do not lie exactly on the boundary (+1 or -1), but are biased by
	// 0.5 screen pixel size inwards. Using these adjusted boundaries improves precision and results in
	// smaller number of pixels which require inscattering correction
	float4 f4Boundaries = GetOutermostScreenPixelCoords();//left, bottom, right, top
	float4 f4HalfSpaceEquationTerms = (projectedPosition.xxyy - f4Boundaries.xzyw/*float4(-1,1,-1,1)*/) * f2RayDir.yyxx;
	bool4 b4HalfSpaceFlags = lessThan(f4HalfSpaceEquationTerms.xyyx, f4HalfSpaceEquationTerms.zzww);

	// Now compute mask indicating which of four sectors the f2RayDir belongs to and consiquently
	// which border the ray intersects:
	//    ________________ 
	//   |'            . '|         0 : hs3 && !hs0
	//   | '   3   . '    |         1 : hs0 && !hs1
	//   |  '  . '        |         2 : hs1 && !hs2
	//   |0  *.       2   |         3 : hs2 && !hs3
	//   |  '   ' .       |
	//   | '   1    ' .   |
	//   |'____________ '_|
	//
	bool4 b4SectorFlags = and(b4HalfSpaceFlags.wxyz, !b4HalfSpaceFlags.xyzw);
	// Note that b4SectorFlags now contains true (1) for the exit boundary and false (0) for 3 other

	// Compute distances to boundaries according to following lines:
	//float fDistToLeftBoundary   = abs(f2RayDir.x) > 1e-5f ? (-1.0f - LightScreenPos.x) / f2RayDir.x : -FLT_MAX;
	//float fDistToBottomBoundary = abs(f2RayDir.y) > 1e-5f ? (-1.0f - LightScreenPos.y) / f2RayDir.y : -FLT_MAX;
	//float fDistToRightBoundary  = abs(f2RayDir.x) > 1e-5f ? ( 1.0f - LightScreenPos.x) / f2RayDir.x : -FLT_MAX;
	//float fDistToTopBoundary    = abs(f2RayDir.y) > 1e-5f ? ( 1.0f - LightScreenPos.y) / f2RayDir.y : -FLT_MAX;
	float4 f4DistToBoundaries = (f4Boundaries - LightScreenPos.xyxy) / (f2RayDir.xyxy + float4(lessThan(abs(f2RayDir.xyxy), broadcast4(1e-6f))));
	// Select distance to the exit boundary:
	float fDistToExitBoundary = dot(b4SectorFlags, f4DistToBoundaries);
	// Compute exit point on the boundary:
	float2 f2ExitPoint = LightScreenPos + f2RayDir * fDistToExitBoundary;

	// Compute epipolar slice for each boundary:
	//if( LeftBoundary )
	//	fEpipolarSlice = 0.0  - (LeftBoudaryIntersecPoint.y   -   1 )/2 /4;
	//else if( BottomBoundary )
	//	fEpipolarSlice = 0.25 + (BottomBoudaryIntersecPoint.x - (-1))/2 /4;
	//else if( RightBoundary )
	//	fEpipolarSlice = 0.5  + (RightBoudaryIntersecPoint.y  - (-1))/2 /4;
	//else if( TopBoundary )
	//	fEpipolarSlice = 0.75 - (TopBoudaryIntersecPoint.x      - 1 )/2 /4;
	float4 f4EpipolarSlice = float4(0.0f, 0.25f, 0.5f, 0.75f) + 
		saturate( (f2ExitPoint.yxyx - f4Boundaries.wxyz) * float4(-1.0f, +1.0f, +1.0f, -1.0f) / (f4Boundaries.wzwz - f4Boundaries.yxyx) ) / 4.0;
	// Select the right value:
	float fEpipolarSlice = dot(b4SectorFlags, f4EpipolarSlice);

	// Now find two closest epipolar slices, from which we will interpolate
	// First, find index of the slice which precedes our slice
	// Note that 0 <= fEpipolarSlice <= 1, and both 0 and 1 refer to the first slice
	float fPrecedingSliceInd = min(floor(fEpipolarSlice*NumEpipolarSlices), NumEpipolarSlices - 1.0f);

	// Compute EXACT texture coordinates of preceding and succeeding slices and their weights
	// Note that slice 0 is stored in the first texel which has exact texture coordinate 0.5/NUM_EPIPOLAR_SLICES
	// (search for "fEpipolarSlice = saturate(f2UV.x - 0.5f / (float)NUM_EPIPOLAR_SLICES)"):
	float fSrcSliceV[2];
	// Compute V coordinate to refer exactly the center of the slice row
	fSrcSliceV[0] = (fPrecedingSliceInd + 0.5f) / NumEpipolarSlices;
	// Use frac() to wrap around to the first slice from the next-to-last slice:
	fSrcSliceV[1] = frac(fSrcSliceV[0] + rcp(NumEpipolarSlices));

	// Compute slice weights
	float fSliceWeights[2];
	fSliceWeights[1] = fEpipolarSlice * NumEpipolarSlices - fPrecedingSliceInd;
	fSliceWeights[0] = 1.0f - fSliceWeights[1];

	float3 f3Inscattering = broadcast3(0.0f);
	float3 f3Extinction = broadcast3(0.0f);
	float fTotalWeight = 0;

	UNROLL_LOOP
	for(int i = 0; i < 2; ++i)
	{
		// Load epipolar line endpoints
		float4 f4SliceEndpoints = tex2DLod(SliceEndPoints, float2(fSrcSliceV[i], 0.5f), 0.0f, PointClampPS);

		// Compute line direction on the screen
		float2 f2SliceDir = f4SliceEndpoints.zw - f4SliceEndpoints.xy;
		float fSliceLenSqr = dot(f2SliceDir, f2SliceDir);

		// Project current pixel onto the epipolar line
		float fSamplePosOnLine = dot((projectedPosition - f4SliceEndpoints.xy), f2SliceDir) / max(fSliceLenSqr, 1e-8);
		// Compute index of the slice on the line
		// Note that the first sample on the line (fSamplePosOnLine==0) is exactly the Entry Point, while 
		// the last sample (fSamplePosOnLine==1) is exactly the Exit Point
		// (search for "fSamplePosOnEpipolarLine *= (float)MAX_SAMPLES_IN_SLICE / ((float)MAX_SAMPLES_IN_SLICE-1.f)")
		float fSampleInd = fSamplePosOnLine * (MaxSamplesInSlice - 1.0f);

		// We have to manually perform bilateral filtering of the scattered radiance texture to
		// eliminate artifacts at depth discontinuities

		float fPrecedingSampleInd = floor(fSampleInd);
		// Get bilinear filtering weight
		float fUWeight = fSampleInd - fPrecedingSampleInd;
		// Get texture coordinate of the left source texel. Again, offset by 0.5 is essential
		// to align with the texel center
		float fPrecedingSampleU = (fPrecedingSampleInd + 0.5f) / MaxSamplesInSlice;

		float2 f2SctrColorUV = float2(fPrecedingSampleU, fSrcSliceV[i]);

		// Gather 4 camera space z values
		// Note that we need to bias f2SctrColorUV by 0.5 texel size to refer the location between all four texels and
		// get the required values for sure
		// The values in float4, which Gather() returns are arranged as follows:
		//   _______ _______
		//  |       |       |
		//  |   x   |   y   |
		//  |_______o_______|  o gather location
		//  |       |       |
		//  |   *w  |   z   |  * f2SctrColorUV
		//  |_______|_______|
		//  |<----->|
		//     1/f2ScatteredColorTexDim.x
		
		// x == tex2DLodOffset(SampleLinearDepths, f2SctrColorUV, 0, int2(0,1), PointClampPS)
		// y == tex2DLodOffset(SampleLinearDepths, f2SctrColorUV, 0, int2(1,1), PointClampPS)
		// z == tex2DLodOffset(SampleLinearDepths, f2SctrColorUV, 0, int2(1,0), PointClampPS)
		// w == tex2DLodOffset(SampleLinearDepths, f2SctrColorUV, 0, int2(0,0), PointClampPS)

		const float2 f2ScatteredColorTexDim = float2(MaxSamplesInSlice, NumEpipolarSlices);
		float2 f2SrcLocationsCamSpaceZ = tex2DGatherRed(SampleLinearDepths, f2SctrColorUV + float2(0.5f, 0.5f) / f2ScatteredColorTexDim.xy, LinearClampPS).wz;

		// Compute depth weights in a way that if the difference is less than the threshold, the weight is 1 and
		// the weights fade out to 0 as the difference becomes larger than the threshold:
		float2 f2MaxZ = max(f2SrcLocationsCamSpaceZ, max(linearDepth, 1.0f));
		float2 f2DepthWeights = saturate(RefinementThreshold / max(abs(linearDepth - f2SrcLocationsCamSpaceZ) / f2MaxZ, RefinementThreshold));
		// Note that if the sample is located outside the [-1,1]x[-1,1] area, the sample is invalid and fCurrCamSpaceZ == fInvalidCoordinate
		// Depth weight computed for such sample will be zero
		f2DepthWeights = pow(f2DepthWeights, 4.0f);

		// Multiply bilinear weights with the depth weights:
		float2 f2BilateralUWeights = float2(1.0f - fUWeight, fUWeight) * f2DepthWeights * fSliceWeights[i];
		// If the sample projection is behind [0,1], we have to discard this slice
		// We however must take into account the fact that if at least one sample from the two 
		// bilinear sources is correct, the sample can still be properly computed
		//        
		//            -1       0       1                  N-2     N-1      N              Sample index
		// |   X   |   X   |   X   |   X   |  ......   |   X   |   X   |   X   |   X   |
		//         1-1/(N-1)   0    1/(N-1)                        1   1+1/(N-1)          fSamplePosOnLine   
		//             |                                                   |
		//             |<-------------------Clamp range------------------->|                   
		//
		f2BilateralUWeights *= (abs(fSamplePosOnLine - 0.5) < 0.5f + rcp(MaxSamplesInSlice - 1.0f));
		// We now need to compute the following weighted summ:
		//f3FilteredSliceCol = 
		//	f2BilateralUWeights.x * tex2DLodOffset(EpipolarScattering, f2SctrColorUV, 0, int2(0,0), PointClampPS) +
		//	f2BilateralUWeights.y * tex2DLodOffset(EpipolarScattering, f2SctrColorUV, 0, int2(1,0), PointClampPS);

		// We will use hardware to perform bilinear filtering and get this value using single bilinear fetch:

		// Offset:                  (x=1,y=0)                (x=1,y=0)               (x=0,y=0)
		float fSubpixelUOffset = f2BilateralUWeights.y / max(f2BilateralUWeights.x + f2BilateralUWeights.y, 1e-3f);
		fSubpixelUOffset /= f2ScatteredColorTexDim.x;
		
		float3 f3FilteredSliceInsctr = 
			(f2BilateralUWeights.x + f2BilateralUWeights.y) * 
				tex2DLod(EpipolarScattering, f2SctrColorUV + float2(fSubpixelUOffset, 0.0f), 0.0f, LinearClampPS);
		f3Inscattering += f3FilteredSliceInsctr;

#if EXTINCTION_EVAL_MODE == EXTINCTION_EVAL_MODE_EPIPOLAR
		float3 f3FilteredSliceExtinction = 
			(f2BilateralUWeights.x + f2BilateralUWeights.y) * 
				tex2DLod(EpipolarExtinction, f2SctrColorUV + float2(fSubpixelUOffset, 0.0f), 0.0f, LinearClampPS);
		f3Extinction += f3FilteredSliceExtinction;
#endif // EXTINCTION_EVAL_MODE == EXTINCTION_EVAL_MODE_EPIPOLAR

		// Update total weight
		fTotalWeight += dot(f2BilateralUWeights, 1);
	}

#if defined(ENABLE_FIX_DEPTH_BREAKS)
	if (fTotalWeight < 1e-2f)
		DISCARD;
#endif // defined(ENABLE_FIX_DEPTH_BREAKS)

	f3Inscattering /= fTotalWeight;
	f3Extinction /= fTotalWeight;

#if !defined(SHOW_LIGHTING_ONLY)
	// fFarPlaneZ is pre-multiplied with 0.999999f

#if EXTINCTION_EVAL_MODE == EXTINCTION_EVAL_MODE_PER_PIXEL
	float3 f3ReconstructedPosWS = ProjSpaceXYZToWorldSpace(float3(projectedPosition, linearDepth));
	extinction = GetExtinction(EyePosWorld, f3ReconstructedPosWS);
#endif // EXTINCTION_EVAL_MODE == EXTINCTION_EVAL_MODE_PER_PIXEL

#endif // !defined(SHOW_LIGHTING_ONLY)

	FRAG_OUT(scattering) = gvec4(f3Inscattering);
	FRAG_OUT(extinction) = gvec4(f3Extinction);

#if defined(ENABLE_DEBUG)
	switch (DebugMode)
	{
	case AtmosphereDebugModeScattering:
		FRAG_OUT(scattering) = gvec4(f3Inscattering);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	case AtmosphereDebugModeExtinction:
		FRAG_OUT(scattering) = gvec4(f3Extinction);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	}
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC_INV;

	STENCIL = True;
	STENCIL_REF = 0x01;
	STENCIL_READ_MASK = 0x00;
	STENCIL_WRITE_MASK = 0x01;
	STENCIL_FUNC = Always;
	STENCIL_PASS = Replace;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = Src1Color;

	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(FIX_EPIPOLAR_DEPTH_BREAKS)

DefineTexture2D(PS, DepthMap, 0, FLOAT_FMT);
#if defined(ENABLE_SHADOW_MAP)
	DefineTextureArray(PS, ShadowMap, 1, FLOAT_FMT);
#endif
DefineTexture2D(PS, TransmittanceLUT, 2, FLOAT3_FMT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	DefineTexture2D(PS, MultipleScatteringLUT, 3, FLOAT3_FMT);
#endif

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	FullscreenTriangle(VERTEX_ID, VERT_POS);
	VERT_POS.z = SKY_DEPTH;
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, scattering, 0);
	DECL_FO_BLEND(extinction);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	float linearDepth = tex2DFetch(DepthMap, int2(FRAG_POS));
#if !defined(LINEAR_DEPTH_MAP)
	linearDepth = LinearizeDepth(linearDepth);
#endif

	const float2 screen = CalculateAdjustedTexCoord(FRAG_POS, rcp(ScreenResolution));
	const float3 worldDir = normalize(GetScreenTexCoordWorldDir(screen));

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampPS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);
#if defined(ENABLE_MULTIPLE_SCATTERING)
	resources.MultipleScatteringLUT = TEXTURE_ARG(MultipleScatteringLUT);
#endif

#if defined(ENABLE_SHADOW_MAP)
	resources.ShadowMap = TEXTURE_ARG(ShadowMap);
	TScatteringIntegration scattering = ComputeShadowedInscattering(
		resources, worldDir, linearDepth, 0.0f
	);
#else
	const bool ground = false;
	const float SampleCountIni = 20;
	const bool VariableSampleCount = true;
	const bool MieRayPhase = true;
	const float3 worldPos = EyePosPlanet;
	TScatteringIntegration scattering = InitScatteringIntegration();
	IntegrateScatteredLuminance(
		resources, scattering, worldPos, worldDir,
		-AtmosphereLightDirWorld, ground, SampleCountIni,
		VariableSampleCount, MieRayPhase, linearDepth * PlanetScaleRcp, NumSceneLights, GetDirOnAtmosphereLight(1u)
	);
#endif

	FRAG_OUT(scattering) = gvec4(scattering.Luminance);
	FRAG_OUT(extinction) = gvec4(scattering.Transmittance);

#if defined(ENABLE_DEBUG)
	switch (DebugMode)
	{
	case AtmosphereDebugModeScattering:
		FRAG_OUT(scattering) = gvec4(scattering.Luminance);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	case AtmosphereDebugModeExtinction:
		FRAG_OUT(scattering) = gvec4(scattering.Transmittance);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	case AtmosphereDebugModeVisualizeDepthBreaks:
		FRAG_OUT(scattering) = float4(1.0f, 0.0f, 1.0f, 1.0f);
		FRAG_OUT(extinction) = float4(0.0f, 0.0f, 0.0f, 1.0f);
		break;
	}
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = True;
	DEPTH_WRITE = False;
	DEPTH_FUNC = D_FUNC_INV;

	STENCIL = True;
	STENCIL_REF = 0x00;
	STENCIL_READ_MASK = 0x01;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = Equal;
	STENCIL_PASS = Keep;
	STENCIL_FAIL = Keep;
	STENCIL_DFAIL = Keep;

	BLEND = True;
	BLEND_COLOR_FUNC = Add;
	BLEND_COLOR_SRC = One;
	BLEND_COLOR_DST = Src1Color;

	WRITE_MASK = 15;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#elif defined(VISUALIZE_EPIPOLAR_SAMPLES)

DefineTexture2D(VS, SampleCoords, 0, FLOAT2_FMT);
DefineTexture2D(VS, SampleLinearDepths, 1, FLOAT_FMT);

DEFINE_INTERPS
ENDDEF_INTERPS

BEGIN_VERT_SHADER
	const uint2 samples = tex2DSize(SampleCoords).xy;
	const uint2 sampleAndSlice = uint2(VERTEX_ID % samples.x, VERTEX_ID / samples.x);
	const float sampleLinearDepths = tex2DFetch(SampleLinearDepths, sampleAndSlice);
	if (sampleLinearDepths > 0.0f)
	{
		VERT_POS.xy = tex2DFetch(SampleCoords, sampleAndSlice);
		VERT_POS.zw = float2(0.0f, 1.0f);
	}
	else
	{
		VERT_POS = broadcast4(NaN);
	}
END_VERT_SHADER

DEFINE_FRAG_OUTP
	DECL_FO_RT(PROJ_MAIN_RT_FMT, main, 0);
ENDDEF_FRAG_OUTP

BEGIN_FRAG_SHADER
	FRAG_OUT(main) = float4(1.0f, 0.0f, 0.0f, 1.0f);
END_FRAG_SHADER

#ifdef RENDER_STATE
	DEPTH = False;
	STENCIL = False;
	BLEND = False;
	WRITE_MASK = 15;
	PRIMITIVE_TOPOLOGY = PointList;
	SLOTS_LAYOUT = MiscGraphics;
#endif

#else

#error Unknown pass!

#endif