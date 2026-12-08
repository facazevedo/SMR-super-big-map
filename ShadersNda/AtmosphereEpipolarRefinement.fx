#include "Common.fh"
#include "AtmosphereScatteringModel.fh"
#include "AtmosphereEpipolar.fh"

DefineTexture2D(CS, SampleCoords, 0, FLOAT2_FMT);
#if defined(DEPTH_BASED_REFINEMENT)
	DefineTexture2D(CS, SampleLinearDepths, 1, FLOAT_FMT);
#else
	DefineTexture2D(CS, ScatteredColor, 1, FLOAT3_FMT);
#endif
DefineRWTexture2D(InterpolationSource, 0, UINT2_FMT, uint16_c2, NON_COHERENT);

#ifndef THREAD_GROUP_SIZE
#	define THREAD_GROUP_SIZE 128
#endif

// In my first implementation I used group shared memory to store camera space z
// values. This was a very low-performing method
// After that I tried using arrays of bool flags instead, but this did not help very much
// since memory bandwidth was almost the same (on GPU each bool consumes 4 bytes)
// Finally, I came up with packing 32 flags into single uint value.
// This not only enables using 32x times less memory, but also enables very efficient
// test if depth break is present in the section
GLOBAL_CONST uint g_uiNumPackedFlags = THREAD_GROUP_SIZE / 32;
groupshared uint g_uiPackedCamSpaceDiffFlags[ g_uiNumPackedFlags ];
#if !defined(DEPTH_BASED_REFINEMENT)
	groupshared float3 g_f3Inscattering[THREAD_GROUP_SIZE + 1];
#endif

BEGIN_COMPUTE_SHADER(THREAD_GROUP_SIZE, 1, 1)
	// Each thread group processes one slice
	uint uiSliceInd = DISPATCH_GROUP_ID.y;
	// Compute global index of the first sample in the thread group
	// Each group processes THREAD_GROUP_SIZE samples in the slice
	uint uiGroupStartGlobalInd = DISPATCH_GROUP_ID.x * THREAD_GROUP_SIZE;
	uint uiSampleInd = GROUP_THREAD_ID.x; // Sample index in the group
	// Compute global index of this sample which is required to fetch the sample's coordinates
	uint uiGlobalSampleInd = uiGroupStartGlobalInd + uiSampleInd;
	// Load location of the current sample using global sample index
	float2 f2SampleLocationPS = tex2DFetch(SampleCoords, uint2(uiGlobalSampleInd, uiSliceInd));

	bool bIsValidThread = all( abs(f2SampleLocationPS) < 1+1e-4 );

	// Initialize flags with zeroes
	if (GROUP_THREAD_ID.x < g_uiNumPackedFlags)
		g_uiPackedCamSpaceDiffFlags[GROUP_THREAD_ID.x] = 0;

	GroupMemoryBarrierWithGroupSync();

	// Let each thread in the group compute its own flag
	// Note that if the sample is located behind the screen, its flag will be set to zero
	// Besides, since g_tex2DEpipolarCamSpaceZ is cleared with invalid coordinates, the difference
	// flag between valid and invalid locations will also be zero. Thus the sample next to invalid will always
	// be marked as ray marching sample
	BRANCH
	if (bIsValidThread)
	{
#if defined(DEPTH_BASED_REFINEMENT)
 		// Load camera space Z for this sample and for its right neighbour (remeber to use global sample index)
 		float fCamSpaceZ =            tex2DFetch(SampleLinearDepths, uint2(uiGlobalSampleInd    , uiSliceInd));
 		float fRightNeighbCamSpaceZ = tex2DFetch(SampleLinearDepths, uint2(uiGlobalSampleInd + 1, uiSliceInd));
 		float fMaxZ = max(fCamSpaceZ, fRightNeighbCamSpaceZ);
 		fMaxZ = max(fMaxZ, 1.0f);
 		// Compare the difference with the threshold
 		bool bFlag = abs(fCamSpaceZ - fRightNeighbCamSpaceZ) / fMaxZ < 0.2f * RefinementThreshold;
#else
		// Load inscattering for this sample and for its right neighbour
		float3 f3Insctr0 = tex2DFetch(ScatteredColor, uint2(uiGlobalSampleInd    , uiSliceInd));
		float3 f3Insctr1 = tex2DFetch(ScatteredColor, uint2(uiGlobalSampleInd + 1, uiSliceInd));
		float3 f3MaxInsctr = max(f3Insctr0, f3Insctr1);
		
		// Compute minimum inscattering threshold based on the average scene luminance
		float fAverageLum = GetAverageSceneLuminance();
		// Inscattering threshold should be proportional to the average scene luminance and
		// inversely proportional to the middle gray level (the higher middle gray, the briter the scene,
		// thus the less the theshold)
		// It should also account for the fact that rgb channels contribute differently
		// to the percieved brightness. For r channel the threshold should be smallest, 
		// for b channel - the largest
		float3 f3MinInsctrThreshold = (0.02f * broadcast3(fAverageLum) / LumLinear(broadcast3(1.0f))) / MiddleGray;

		f3MaxInsctr = max(f3MaxInsctr, f3MinInsctrThreshold);
		// Compare the difference with the threshold. If the neighbour sample is invalid, its inscattering
		// is large negative value and the difference is guaranteed to be larger than the threshold
		bool bFlag = all(lessThan(abs(f3Insctr0 - f3Insctr1) / f3MaxInsctr, RefinementThreshold));
#endif
		// Set appropriate flag using INTERLOCKED Or:
		InterlockedOr(g_uiPackedCamSpaceDiffFlags[uiSampleInd / 32], bFlag << (uiSampleInd % 32));
	}

	// Synchronize threads in the group
	GroupMemoryBarrierWithGroupSync();
	
	// Skip invalid threads. This can be done only after the synchronization
	if (!bIsValidThread)
		return;

	//                                 uiInitialSampleStep
	//       uiSampleInd             |<--------->|
	//          |                    |           |
	//       X  *  *  *  X  *  *  *  X  *  *  *  X           X - locations of initial samples
	//       |           |
	//       |           uiInitialSample1Ind
	//      uiInitialSample0Ind
	//
	// Find two closest initial ray marching samples
	uint uiInitialSampleStep = InitialSampleStep;
	uint uiInitialSample0Ind = (uiSampleInd / uiInitialSampleStep) * uiInitialSampleStep;
	// Use denser sampling near the epipole to account for high variation
	// Note that sampling near the epipole is very cheap since only a few steps
	// are required to perform ray marching
	uint uiInitialSample0GlobalInd = uiInitialSample0Ind + uiGroupStartGlobalInd;
	float2 f2InitialSample0Coords = tex2DFetch(SampleCoords, uint2(uiInitialSample0GlobalInd, uiSliceInd));
	if (uiInitialSample0GlobalInd / MaxSamplesInSlice < 0.05f && 
		length(f2InitialSample0Coords - LightScreenPos) < 0.1f)
	{
		uiInitialSampleStep = max(InitialSampleStepInSlice / EpipoleSamplingDensityFactor, 1u);
		uiInitialSample0Ind = (uiSampleInd / uiInitialSampleStep) * uiInitialSampleStep;
	}
	uint uiInitialSample1Ind = uiInitialSample0Ind + uiInitialSampleStep;

	// Remeber that the last sample in each epipolar slice must be ray marching one
	uint uiInterpolationTexWidth = tex2DSize(InterpolationSource).x;
	if (DISPATCH_GROUP_ID.x == uiInterpolationTexWidth / THREAD_GROUP_SIZE - 1u)
		uiInitialSample1Ind = min(uiInitialSample1Ind, THREAD_GROUP_SIZE - 1u);

	uint uiLeftSrcSampleInd  = uiSampleInd;
	uint uiRightSrcSampleInd = uiSampleInd;

	// Do nothing if sample is one of initial samples. In this case the sample will be 
	// interpolated from itself
	if (uiSampleInd > uiInitialSample0Ind && uiSampleInd < uiInitialSample1Ind)
	{
		// Load group shared memory to the thread local memory
		uint uiPackedCamSpaceDiffFlags[g_uiNumPackedFlags];
		for (uint i = 0; i < g_uiNumPackedFlags; ++i)
			uiPackedCamSpaceDiffFlags[i] = g_uiPackedCamSpaceDiffFlags[i];
	
		// Check if there are no depth breaks in the whole section
		// In such case all the flags are set
		bool bNoDepthBreaks = true;
		if (InitialSampleStepInSlice < 32) // TODO: Implement using a shader combination
		{
			// Check if all uiInitialSampleStep flags starting from
			// position uiInitialSample0Ind are set:
			int iFlagPackOrder = uiInitialSample0Ind / 32;
			int iFlagOrderInPack = uiInitialSample0Ind % 32;
			uint uiFlagPack = uiPackedCamSpaceDiffFlags[iFlagPackOrder];
			uint uiAllFlagsMask = ((1u << uiInitialSampleStep) - 1u);
			if( ((uiFlagPack >> iFlagOrderInPack) & uiAllFlagsMask) != uiAllFlagsMask )
				bNoDepthBreaks = false;
		}
		else
		{
			for(uint i=0; i < g_uiNumPackedFlags; ++i)
				if( uiPackedCamSpaceDiffFlags[i] != 0xFFFFFFFFU )
					// If at least one flag is not set, there is a depth break on this section
					bNoDepthBreaks = false;
		}

		if (bNoDepthBreaks)
		{
			// If there are no depth breaks, we can skip all calculations
			// and use initial sample locations as interpolation sources:
			uiLeftSrcSampleInd = uiInitialSample0Ind;
			uiRightSrcSampleInd = uiInitialSample1Ind;
		}
		else
		{
			// Find left interpolation source
			{
				// Note that i-th flag reflects the difference between i-th and (i+1)-th samples:
				// Flag[i] = abs(fCamSpaceZ[i] - fCamSpaceZ[i+1]) < RefinementThreshold;
				// We need to find first depth break starting from iFirstDepthBreakToTheLeftInd sample
				// and going to the left up to uiInitialSample0Ind
				int iFirstDepthBreakToTheLeftInd = uiSampleInd-1;
				//                                                              iFirstDepthBreakToTheLeftInd
				//                                                                     |
				//                                                                     V
				//      0  1  2  3                       30 31   32 33     ....   i-1  i  i+1 ....  63   64
				//   |                                         |                           1  1  1  1  |
				//          uiPackedCamSpaceDiffFlags[0]             uiPackedCamSpaceDiffFlags[1]
				//
				//   iFlagOrderInPack == i % 32

				int iFlagPackOrder = uint(iFirstDepthBreakToTheLeftInd) / 32u;
				int iFlagOrderInPack = uint(iFirstDepthBreakToTheLeftInd) % 32u;
				uint uiFlagPack = uiPackedCamSpaceDiffFlags[iFlagPackOrder];
				// To test if there is a depth break in the current flag pack,
				// we must check all flags starting from the iFlagOrderInPack
				// downward to 0 position. We must skip all flags from iFlagOrderInPack+1 to 31
				if( iFlagOrderInPack < 31 )
				{
					// Set all higher flags to 1, so that they will be skipped
					// Note that if iFlagOrderInPack == 31, there are no flags to skip
					// Note also that (U << 32) != 0 as it can be expected. (U << 32) == U instead
					uiFlagPack |= (uint(0x0FFFFFFFFu) << uint(iFlagOrderInPack + 1));
				}
				// Find first zero flag starting from iFlagOrderInPack position. Since all
				// higher bits are set, they will be effectivelly skipped
				int iFirstUnsetFlagPos = firstbithigh( uint(~uiFlagPack) );
				// firstbithigh(0) == +INT_MAX
				if( !(0 <= iFirstUnsetFlagPos && iFirstUnsetFlagPos < 32) )
					// There are no set flags => proceed to the next uint flag pack
					iFirstUnsetFlagPos = -1;
				iFirstDepthBreakToTheLeftInd -= iFlagOrderInPack - iFirstUnsetFlagPos;

				if (InitialSampleStepInSlice > 32) // TODO: Implement using a shader combination
				{ // Check the remaining full flag packs
					iFlagPackOrder--;
					while( iFlagPackOrder >= 0 && iFirstUnsetFlagPos == -1 )
					{
						uiFlagPack = uiPackedCamSpaceDiffFlags[iFlagPackOrder];
						iFirstUnsetFlagPos = firstbithigh( uint(~uiFlagPack) );
						if( !(0 <= iFirstUnsetFlagPos && iFirstUnsetFlagPos < 32) )
							iFirstUnsetFlagPos = -1;
						iFirstDepthBreakToTheLeftInd -= 31 - iFirstUnsetFlagPos;
						iFlagPackOrder--;
					}
				}
				// Ray marching sample is located next to the identified depth break:
				uiLeftSrcSampleInd = max( uint(iFirstDepthBreakToTheLeftInd + 1), uiInitialSample0Ind );
			}

			// Find right interpolation source using symmetric method
			{
				// We need to find first depth break starting from iRightSrcSampleInd and
				// going to the right up to the uiInitialSample1Ind
				uiRightSrcSampleInd = uiSampleInd;
				int iFlagPackOrder = uiRightSrcSampleInd / 32;
				uint iFlagOrderInPack = uiRightSrcSampleInd % 32;
				uint uiFlagPack = uiPackedCamSpaceDiffFlags[iFlagPackOrder];
				// We need to find first unset flag in the current flag pack
				// starting from iFlagOrderInPack position and up to the 31st bit
				// Set all lower order bits to 1 so that they are skipped during
				// the test:
				if (iFlagOrderInPack > 0)
					uiFlagPack |= ((1u << uint(iFlagOrderInPack)) - 1u);
				// Find first zero flag:
				int iFirstUnsetFlagPos = firstbitlow( uint(~uiFlagPack) );
				if( !(0 <= iFirstUnsetFlagPos && iFirstUnsetFlagPos < 32) )
					iFirstUnsetFlagPos = 32;
				uiRightSrcSampleInd += iFirstUnsetFlagPos - iFlagOrderInPack;

				if (InitialSampleStepInSlice > 32) // TODO: Implement using a shader combination
				{ // Check the remaining full flag packs
					iFlagPackOrder++;
					while( iFlagPackOrder < int(g_uiNumPackedFlags) && iFirstUnsetFlagPos == 32 )
					{
						uiFlagPack = uiPackedCamSpaceDiffFlags[iFlagPackOrder];
						iFirstUnsetFlagPos = firstbitlow( uint(~uiFlagPack) );
						if( !(0 <= iFirstUnsetFlagPos && iFirstUnsetFlagPos < 32) )
							iFirstUnsetFlagPos = 32;
						uiRightSrcSampleInd += iFirstUnsetFlagPos;
						iFlagPackOrder++;
					}
				}
				uiRightSrcSampleInd = min(uiRightSrcSampleInd, uiInitialSample1Ind);
			}
		}

		// If at least one interpolation source is the same as the sample itself, the
		// sample is ray marching sample and is interpolated from itself:
		if(uiLeftSrcSampleInd == uiSampleInd || uiRightSrcSampleInd == uiSampleInd )
			uiLeftSrcSampleInd = uiRightSrcSampleInd = uiSampleInd;
	}

	RW_textureStore(
		InterpolationSource, uint2(uiGlobalSampleInd, uiSliceInd),
		uint2(
			uiGroupStartGlobalInd + uiLeftSrcSampleInd,
			uiGroupStartGlobalInd + uiRightSrcSampleInd
		)
	);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif