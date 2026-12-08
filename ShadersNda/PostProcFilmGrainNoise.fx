// Lag-2 autoregressive (AR model) grain inspired by AV-1 codec that uses the same technique.

// Each cell's AR value depends on a causal "L-shape" of already-computed neighbors:
// the two rows above (cols [x-2..x+2]) plus the two cells to its left on the same row.
// The inner region is filled by a staggered wavefront — thread t owns row t+LAG and
// writes col = step - 3*t + LAG, one column per step. The 3-step row stagger keeps
// every upper-row neighbor one iteration in the past (<= step-1), behind the per-step
// barrier; a 2-step gap would race the same-iteration write to (row-1, col+2).

#include "Common.fh"

DefineRWTexture2D(NoiseDst, 0, FLOAT_FMT, unorm8_c1, NON_COHERENT);

uint Hash11(uint x)
{
	x ^= x >> 16;
	x *= 0x85ebca6bu;
	x ^= x >> 13;
	x *= 0xc2b2ae35u;
	x ^= x >> 16;
	return x;
}

uint Hash21(uint2 v)
{
	return Hash11(v.x ^ Hash11(v.y));
}

BEGIN_CBUFFER(HG_GLOBALS_CB__, 0)
	DECL_UNIFORM(float4, NoiseSeed) // .x = film-frame counter (advances at hr.FilmGrainFPS); .yzw unused
	DECL_UNIFORM(float4, FilmGrainARCoeffsA)
	DECL_UNIFORM(float4, FilmGrainARCoeffsB)
	DECL_UNIFORM(float4, FilmGrainARCoeffsC)
	DECL_UNIFORM(float4, FilmGrainARMisc) // .x = sigma; .yzw unused
END_CBUFFER

#define TILE_OUT  32
#define LAG       2
#define TILE_TPL  (TILE_OUT + 2 * LAG) // 36 incl. lag border on all sides
groupshared float gTpl[TILE_TPL][TILE_TPL];

float UHashToUnit(uint h) { return float(h) * (1.0 / 4294967296.0); }

// Approximate N(0,1) via central limit theorem: sum of 12 uniforms minus 6.
float Gauss(inout uint state)
{
	float s = 0.0;
	[unroll] for (int i = 0; i < 12; ++i)
	{
		state = Hash11(state);
		s += UHashToUnit(state);
	}
	return s - 6.0;
}

// Single uniform sample on [-sqrt(3), +sqrt(3)) — same variance (=1) as Gauss but flat-topped marginals.
// ~12x cheaper than Gauss; CLT smooths the histogram back toward Gaussian after the AR filter.
float Uniform(inout uint state)
{
	state = Hash11(state);
	return (UHashToUnit(state) - 0.5) * sqrt(12.0f);
}

// sum of coefficients must stay < 1 for AR stability (enforced from Lua):
float ARSum(uint y, uint x)
{
	float s = 0.0;
	s += FilmGrainARCoeffsA.x * gTpl[y - 2][x - 2];
	s += FilmGrainARCoeffsA.y * gTpl[y - 2][x - 1];
	s += FilmGrainARCoeffsA.z * gTpl[y - 2][x    ];
	s += FilmGrainARCoeffsA.w * gTpl[y - 2][x + 1];
	s += FilmGrainARCoeffsB.x * gTpl[y - 2][x + 2];
	s += FilmGrainARCoeffsB.y * gTpl[y - 1][x - 2];
	s += FilmGrainARCoeffsB.z * gTpl[y - 1][x - 1];
	s += FilmGrainARCoeffsB.w * gTpl[y - 1][x    ];
	s += FilmGrainARCoeffsC.x * gTpl[y - 1][x + 1];
	s += FilmGrainARCoeffsC.y * gTpl[y - 1][x + 2];
	s += FilmGrainARCoeffsC.z * gTpl[y    ][x - 2];
	s += FilmGrainARCoeffsC.w * gTpl[y    ][x - 1];
	return s;
}

BEGIN_COMPUTE_SHADER(32, 1, 1)
	uint2 tile = DISPATCH_GROUP_ID.xy;
	uint  seed = asuint(NoiseSeed.x) ^ Hash21(tile);

	// White noise component of AR model
	int total_elements = TILE_TPL * TILE_TPL;
	int begin = total_elements * GROUP_THREAD_INDEX / 32;
	int end = total_elements * (GROUP_THREAD_INDEX + 1) / 32;
	for (int idx = begin; idx < end; ++idx)
	{
		uint local_seed = seed ^ Hash11(idx);
		float g = FilmGrainARMisc.x * Uniform(local_seed);
		gTpl[idx / TILE_TPL][idx % TILE_TPL] = g;
	}

	GroupMemoryBarrierWithGroupSync();

	if(FilmGrainARMisc.x > 0.0001f) // This shader can be used a simple gaussian/uniform white noise gen
	{
		const uint AR_N     = TILE_TPL - 2u * LAG;
		const uint AR_STEPS = 4u * AR_N - 3u;

		uint t      = GROUP_THREAD_INDEX;
		uint row    = t + LAG;
		bool active = (t < AR_N);

		for (uint step = 0u; step < AR_STEPS; ++step)
		{
			if (active)
			{
				int col = int(step) - 3 * int(t) + LAG;
				if (col >= LAG && col < int(TILE_TPL - LAG))
				{
					float g = gTpl[row][col] + ARSum(row, (uint)col);
					gTpl[row][col] = g;
				}
			}
			GroupMemoryBarrierWithGroupSync();
		}
	}
	GroupMemoryBarrierWithGroupSync();

	for (int dy = 0; dy < TILE_OUT; ++dy)
	{
		uint2 local = uint2(GROUP_THREAD_ID.x, dy);
		uint2 outXY = tile * TILE_OUT + local;
		float n = gTpl[local.y + LAG][local.x + LAG];
		RW_textureStore(NoiseDst, int2(outXY), n * 0.5 + 0.5);
	}
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = PostProcessCompute;
#endif
