#include "Common.fh"

#if defined(PSSL)
#	define WaveGetLaneCount wave::GetLaneCount
#	define WaveActiveSum CrossLaneAdd
#	define WaveIsFirstLane wave::IsFirstActiveLane
#	define WaveReadLaneAt CrossLaneRead
#endif

DefineTexture2D(CS, SrcFace0, 0, FLOAT3_FMT);
DefineTexture2D(CS, SrcFace1, 1, FLOAT3_FMT);
DefineRWBuffer(GlobalPartialSHCoefficients, 0, FLOAT4_FMT, float32_c4, COHERENT);
DefineRWBuffer(GlobalThreadBlockCount, 1, UINT_FMT, uint32_c1, COHERENT);
DefineRWBuffer(FaceSHCoefficients, 2, FLOAT4_FMT, float32_c4, COHERENT);
DefineRWBuffer(FrameParamsRW, 3, FLOAT4_FMT, float32_c4, COHERENT);

BEGIN_CBUFFER(MainParams, 0)
	DECL_UNIFORM(int, SampleEdge)
	DECL_UNIFORM(int, Dispatches)
	DECL_UNIFORM(int, SiteBase)
	DECL_UNIFORM(int, FaceIndex)
	DECL_UNIFORM_ARR(float4, Tint, 2)
END_CBUFFER

#define SH_DIM_X 8
#define SH_DIM_Y 8
#define SH_DIM_Z 4
#define SH_NUM_THREADS (SH_DIM_X * SH_DIM_Y * SH_DIM_Z)
#define SH_TEXELS_N 4

// One z slice is one wave on 64-lane hardware, and it owns a contiguous (8*N)x(8*N) tile which it
// walks one 8x8 block at a time - see the sample loop.
#define SH_TILE_W (SH_DIM_X * SH_TEXELS_N)
#define SH_TILE_H (SH_DIM_Y * SH_TEXELS_N)

#define SH_BASIS_K (1.0 / (2.0 * sqrt(PI)))

#define SH_MAX_WAVES (SH_NUM_THREADS / 32) // assumees the narrowest lane is wave lane = 32

groupshared float3 lsd_sh_wave_partials[SH_MAX_WAVES][9];

// http://www.rorydriscoll.com/2012/01/15/cubemap-texel-solid-angle/
float AreaElement(float x, float y)
{
	return atan2(x * y, sqrt(x * x + y * y + 1.0));
}

void GetCubeFaceFrame(int face, out float3 fu, out float3 fv, out float3 fw)
{
	fu = float3(0.0,  0.0, -1.0);
	fv = float3(0.0, -1.0,  0.0);
	fw = float3(1.0,  0.0,  0.0);

	if (face == 1) { fu = float3( 0.0, 0.0,  1.0); fv = float3(0.0, -1.0,  0.0); fw = float3(-1.0,  0.0,  0.0); }
	if (face == 2) { fu = float3( 1.0, 0.0,  0.0); fv = float3(0.0,  0.0,  1.0); fw = float3( 0.0,  1.0,  0.0); }
	if (face == 3) { fu = float3( 1.0, 0.0,  0.0); fv = float3(0.0,  0.0, -1.0); fw = float3( 0.0, -1.0,  0.0); }
	if (face == 4) { fu = float3( 1.0, 0.0,  0.0); fv = float3(0.0, -1.0,  0.0); fw = float3( 0.0,  0.0,  1.0); }
	if (face == 5) { fu = float3(-1.0, 0.0,  0.0); fv = float3(0.0, -1.0,  0.0); fw = float3( 0.0,  0.0, -1.0); }
}

// http://www.ppsloan.org/publications/StupidSH36.pdf - page 28
void CalculateSHBasis(float3 dir, out float basis[9])
{
	basis[0] =  1.0;
	basis[1] = -sqrt(3.0) * dir.y;
	basis[2] =  sqrt(3.0) * dir.z;
	basis[3] = -sqrt(3.0) * dir.x;
	basis[4] =  sqrt(15.0) * dir.x * dir.y;
	basis[5] = -sqrt(15.0) * dir.y * dir.z;
	basis[6] =  sqrt(5.0) * 0.5 * (3.0 * dir.z * dir.z - 1.0);
	basis[7] = -sqrt(15.0) * dir.x * dir.z;
	basis[8] =  sqrt(15.0) * 0.5 * (dir.x * dir.x - dir.y * dir.y);
}

BEGIN_COMPUTE_SHADER(SH_DIM_X, SH_DIM_Y, SH_DIM_Z)
	int tid  = int(GROUP_THREAD_INDEX);
	int site = SiteBase + int(DISPATCH_GROUP_ID.x);

	// Only the first quadrant is walked. (E-1-x, y), (x, E-1-y) and (E-1-x, E-1-y) mirror each texel,
	// and U(E-1-x) == -U(x) exactly, so the four share one solid angle and one basis evaluation.
	// Assumes an even SampleEdge, which every cubemap edge above 1x1 is.
	int halfEdge = max(SampleEdge / 2, 1);

	// The dispatch is linear in z: each group takes SH_DIM_Z tiles, one tile per z slice.
	int tilesX = (halfEdge + SH_TILE_W - 1) / SH_TILE_W;
	int tile   = int(DISPATCH_GROUP_ID.z) * SH_DIM_Z + int(GROUP_THREAD_ID.z);

	int x0 = (tile % tilesX) * SH_TILE_W + int(GROUP_THREAD_ID.x);
	int y0 = (tile / tilesX) * SH_TILE_H + int(GROUP_THREAD_ID.y);

	float3 acc[9];
	UNROLL_LOOP
	for (int c = 0; c < 9; ++c)
		acc[c] = float3(0.0, 0.0, 0.0);

	float invRes = 1.0 / float(SampleEdge);

	float3 faceU, faceV, faceW;
	GetCubeFaceFrame(FaceIndex, faceU, faceV, faceW);

	// One flat pass over the tile's SH_TEXELS_N x SH_TEXELS_N blocks, row-major: the slice still steps
	// over neighbouring SH_DIM_X x SH_DIM_Y rectangles, in the same texel order as the nested form.
	for (int b = 0; b < SH_TEXELS_N * SH_TEXELS_N; ++b)
	{
		int x = x0 + (b % SH_TEXELS_N) * SH_DIM_X;
		int y = y0 + (b / SH_TEXELS_N) * SH_DIM_Y;

		// continue, not return: every thread still has to reach the barriers below.
		if (x >= halfEdge || y >= halfEdge)
			continue;

		int xm = SampleEdge - 1 - x;
		int ym = SampleEdge - 1 - y;

		float U = (2.0 * (float(x) + 0.5) * invRes) - 1.0;
		float V = (2.0 * (float(y) + 0.5) * invRes) - 1.0;

		float xLo = U - invRes;
		float xHi = U + invRes;
		float yLo = V - invRes;
		float yHi = V + invRes;

		// Exact texel solid angle. All four mirrored texels share it: AreaElement is odd in each
		// argument, so negating a coordinate range swaps the corner terms back into the same sum.
		float solidAngle = AreaElement(xLo, yLo) - AreaElement(xLo, yHi)
		                 - AreaElement(xHi, yLo) + AreaElement(xHi, yHi);

		float weight = solidAngle * SH_BASIS_K;

		// The face vector's length is sqrt(U*U + V*V + 1) whatever the face, so this normalises it
		// without a dot product of its own.
		float3 dir = (faceW + faceU * U + faceV * V) * rsqrt(U * U + V * V + 1.0);

		float3 r00, r10, r01, r11;

		if (site == 0)
		{
			r00 = tex2DFetchLod(SrcFace0, int2(x,  y ), 0).xyz;
			r10 = tex2DFetchLod(SrcFace0, int2(xm, y ), 0).xyz;
			r01 = tex2DFetchLod(SrcFace0, int2(x,  ym), 0).xyz;
			r11 = tex2DFetchLod(SrcFace0, int2(xm, ym), 0).xyz;
		}
		else
		{
			r00 = tex2DFetchLod(SrcFace1, int2(x,  y ), 0).xyz;
			r10 = tex2DFetchLod(SrcFace1, int2(xm, y ), 0).xyz;
			r01 = tex2DFetchLod(SrcFace1, int2(x,  ym), 0).xyz;
			r11 = tex2DFetchLod(SrcFace1, int2(xm, ym), 0).xyz;
		}

		// Every basis function is even or odd under each mirror, so the four radiances only ever enter
		// in these four signed combinations. Naming is (U parity)(V parity): oe is odd under the U
		// mirror, even under the V mirror.
		float3 sum0 = r00 + r10, sum1 = r01 + r11;
		float3 dif0 = r00 - r10, dif1 = r01 - r11;

		float3 ee = (sum0 + sum1) * weight;
		float3 eo = (sum0 - sum1) * weight;
		float3 oe = (dif0 + dif1) * weight;
		float3 oo = (dif0 - dif1) * weight;

		float basis[9];
		CalculateSHBasis(dir, basis);

		// Mirroring U negates one world axis and mirroring V another; which axes they are decides each
		// coefficient's parity pair. FaceIndex is uniform, so this branch stays scalar.
		if (FaceIndex < 2)
		{
			// +-X: U mirrors z, V mirrors y.
			acc[0] += ee * basis[0];
			acc[1] += eo * basis[1];
			acc[2] += oe * basis[2];
			acc[3] += ee * basis[3];
			acc[4] += eo * basis[4];
			acc[5] += oo * basis[5];
			acc[6] += ee * basis[6];
			acc[7] += oe * basis[7];
			acc[8] += ee * basis[8];
		}
		else if (FaceIndex < 4)
		{
			// +-Y: U mirrors x, V mirrors z.
			acc[0] += ee * basis[0];
			acc[1] += ee * basis[1];
			acc[2] += eo * basis[2];
			acc[3] += oe * basis[3];
			acc[4] += oe * basis[4];
			acc[5] += eo * basis[5];
			acc[6] += ee * basis[6];
			acc[7] += oo * basis[7];
			acc[8] += ee * basis[8];
		}
		else
		{
			// +-Z: U mirrors x, V mirrors y.
			acc[0] += ee * basis[0];
			acc[1] += eo * basis[1];
			acc[2] += ee * basis[2];
			acc[3] += oe * basis[3];
			acc[4] += oo * basis[4];
			acc[5] += eo * basis[5];
			acc[6] += ee * basis[6];
			acc[7] += oe * basis[7];
			acc[8] += ee * basis[8];
		}
	}

	const uint laneCount = WaveGetLaneCount();

	UNROLL_LOOP
	for (int c = 0; c < 9; ++c)
		acc[c] = WaveActiveSum(acc[c]);

	if (WaveIsFirstLane())
	{
		UNROLL_LOOP
		for (int c = 0; c < 9; ++c)
			lsd_sh_wave_partials[uint(tid) / laneCount][c] = acc[c];
	}

	GroupMemoryBarrierWithGroupSync();

	if (uint(tid) >= laneCount)
		COMPUTE_RETURN;

	const uint numWaves = uint(SH_NUM_THREADS) / laneCount;

	float3 groupTotal[9];
	UNROLL_LOOP
	for (int c = 0; c < 9; ++c)
	{
		float3 partial = (uint(tid) < numWaves)
			? lsd_sh_wave_partials[tid][c]
			: float3(0.0, 0.0, 0.0);

		groupTotal[c] = WaveActiveSum(partial);
	}

	int groupsPerFace = Dispatches;
	int groupIndex    = int(DISPATCH_GROUP_ID.z);

	int partialBase = site * groupsPerFace * 9;

	float3 L[9];

	if (groupsPerFace == 1)
	{
		UNROLL_LOOP
		for (int c = 0; c < 9; ++c)
			L[c] = groupTotal[c];
	}
	else
	{
		// groupTotal is the same in every lane, so one lane publishes it.
		if (tid == 0)
		{
			UNROLL_LOOP
			for (int c = 0; c < 9; ++c)
				RW_bufferStore(GlobalPartialSHCoefficients, partialBase + groupIndex * 9 + c,
					float4(groupTotal[c], 0.0));
		}

		// Publish the partials before announcing arrival.
		AllMemoryBarrier();

		uint oldThreadCount = 0;
		if (tid == 0)
			InterlockedAdd(GlobalThreadBlockCount[site], 1u, oldThreadCount);

		// The whole wave folds the partials, so the whole wave needs the verdict.
		oldThreadCount = WaveReadLaneAt(oldThreadCount, 0);

		if (oldThreadCount % uint(groupsPerFace) != uint(groupsPerFace - 1))
			COMPUTE_RETURN;

		// Arrival is settled, so the other groups' partials are visible from here on.
		AllMemoryBarrier();

		// One group per lane instead of all of them on lane 0, strided in case there are more groups
		// than lanes, then the usual cross-lane fold.
		UNROLL_LOOP
		for (int c = 0; c < 9; ++c)
			L[c] = float3(0.0, 0.0, 0.0);

		for (int g = int(tid); g < groupsPerFace; g += int(laneCount))
		{
			UNROLL_LOOP
			for (int c = 0; c < 9; ++c)
				L[c] += RW_bufferLoad(GlobalPartialSHCoefficients, partialBase + g * 9 + c).xyz;
		}

		UNROLL_LOOP
		for (int c = 0; c < 9; ++c)
			L[c] = WaveActiveSum(L[c]);
	}

	if (tid != 0)
		COMPUTE_RETURN;

	UNROLL_LOOP
	for (int c = 0; c < 9; ++c)
		L[c] *= Tint[site].xyz;

	const float band0 = 1.0;
	const float band1 = 2.0 / 3.0;
	const float band2 = 1.0 / 4.0;
	L[0] *= band0;
	L[1] *= band1; L[2] *= band1; L[3] *= band1;
	L[4] *= band2; L[5] *= band2; L[6] *= band2; L[7] *= band2; L[8] *= band2;

	float c1 = sqrt(15.0) / (4.0 * sqrt(PI));
	float c2 = sqrt(3.0)  / (2.0 * sqrt(PI));
	float c3 = (sqrt(5.0) * 3.0) / (4.0 * sqrt(PI));
	float c4 = 1.0 / (2.0 * sqrt(PI));
	float c5 = sqrt(5.0) / (4.0 * sqrt(PI));

	int siteBase = site * 6 * 9;
	int faceBase = siteBase + FaceIndex * 9;

	RW_bufferStore(FaceSHCoefficients, faceBase + 0, float4( c1 * L[8], 0.0));              // SHc1L22
	RW_bufferStore(FaceSHCoefficients, faceBase + 1, float4( c3 * L[6], 0.0));              // SHc3L20
	RW_bufferStore(FaceSHCoefficients, faceBase + 2, float4( c4 * L[0] - c5 * L[6], 0.0));  // SHc4L00_c5L20
	RW_bufferStore(FaceSHCoefficients, faceBase + 3, float4( 2.0 * c1 * L[4], 0.0));        // SH2c1L2_2
	RW_bufferStore(FaceSHCoefficients, faceBase + 4, float4(-2.0 * c1 * L[7], 0.0));        // SH_2c1L21
	RW_bufferStore(FaceSHCoefficients, faceBase + 5, float4(-2.0 * c1 * L[5], 0.0));        // SH_2c1L2_1
	RW_bufferStore(FaceSHCoefficients, faceBase + 6, float4(-c2 * L[3], 0.0));              // SH_c2L11
	RW_bufferStore(FaceSHCoefficients, faceBase + 7, float4(-c2 * L[1], 0.0));              // SH_c2L1_1
	RW_bufferStore(FaceSHCoefficients, faceBase + 8, float4( c2 * L[2], 0.0));              // SHc2L10

	UNROLL_LOOP
	for (int c = 0; c < 9; ++c)
	{
		float3 total = float3(0.0, 0.0, 0.0);
		for (int f = 0; f < 6; ++f)
			total += RW_bufferLoad(FaceSHCoefficients, siteBase + f * 9 + c).xyz;

		// The UAV is already offset to EnvDiffuseSH; this indexes within it.
		RW_bufferStore(FrameParamsRW, site * 9 + c, float4(total, 0.0));
	}
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
