#include "Common.fh"

#define ILLUMINANCE_IS_ONE

#include "AtmosphereScatteringModel.fh"

DefineTexture2D(CS, TransmittanceLUT, 0, FLOAT3_FMT);
DefineRWTexture2D(MultipleScatteringLUT, 0, FLOAT3_FMT, float16_c4, NON_COHERENT);

groupshared float3 MultiScatAs1SharedMem[64];
groupshared float3 LSharedMem[64];

BEGIN_COMPUTE_SHADER(1, 1, 64)
	float2 multipleScatteringLUTRes = tex2DSize(MultipleScatteringLUT).xy;
	float2 pixPos = float2(DISPATCH_THREAD_ID.xy) + 0.5f;
	float2 uv = pixPos / multipleScatteringLUTRes;

	TAtmosphereResources resources;
	resources.LinearClampSampler = LinearClampCS;
	resources.TransmittanceLUT = TEXTURE_ARG(TransmittanceLUT);

	uv = fromSubUvsToUnit(uv, multipleScatteringLUTRes);

	float cosSunZenithAngle = uv.x * 2.0 - 1.0;
	float3 sunDir = float3(0.0, sqrt(saturate(1.0 - cosSunZenithAngle * cosSunZenithAngle)), cosSunZenithAngle);
	// We adjust again viewHeight according to PlanetRadiusOffset to be in a valid range.
	float viewHeight = PlanetRadius + saturate(uv.y + PlanetRadiusOffset) * (AtmosphereRadius - PlanetRadius - PlanetRadiusOffset);

	float3 worldPos = float3(0.0f, 0.0f, viewHeight);
	float3 worldDir = float3(0.0f, 0.0f, 1.0f);

	const bool ground = true;
	const float SampleCountIni = 20;// a minimum set of step is required for accuracy unfortunately
	const bool VariableSampleCount = false;
	const bool MieRayPhase = false;

	const float SphereSolidAngle = 4.0 * PI;
	const float IsotropicPhase = 1.0 / SphereSolidAngle;

	// Reference. Since there are many sample, it requires MULTI_SCATTERING_POWER_SERIE to be true for accuracy and to avoid divergences (see declaration for explanations)
#define SQRTSAMPLECOUNT 8
	const float sqrtSample = float(SQRTSAMPLECOUNT);
	float i = 0.5f + float(DISPATCH_THREAD_ID.z / SQRTSAMPLECOUNT);
	float j = 0.5f + float(DISPATCH_THREAD_ID.z - float((DISPATCH_THREAD_ID.z / SQRTSAMPLECOUNT)*SQRTSAMPLECOUNT));
	{
		float randA = i / sqrtSample;
		float randB = j / sqrtSample;
		float theta = 2.0f * PI * randA;
		float phi = acos(1.0f - 2.0f * randB);	// uniform distribution https://mathworld.wolfram.com/SpherePointPicking.html
		//phi = PI * randB;						// bad non uniform
		float cosPhi = cos(phi);
		float sinPhi = sin(phi);
		float cosTheta = cos(theta);
		float sinTheta = sin(theta);
		worldDir.x = cosTheta * sinPhi;
		worldDir.y = sinTheta * sinPhi;
		worldDir.z = cosPhi;
		TScatteringIntegration scattering = InitScatteringIntegration();
		IntegrateScatteredLuminance(
			resources, scattering, worldPos, worldDir,
			sunDir, ground, SampleCountIni,
			VariableSampleCount, MieRayPhase
		);

		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] = scattering.MultiScatAs1 * SphereSolidAngle / (sqrtSample * sqrtSample);
		LSharedMem[DISPATCH_THREAD_ID.z] = scattering.Luminance * SphereSolidAngle / (sqrtSample * sqrtSample);
	}
#undef SQRTSAMPLECOUNT

	GroupMemoryBarrierWithGroupSync();

	// 64 to 32
	if (DISPATCH_THREAD_ID.z < 32)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 32];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 32];
	}
	GroupMemoryBarrierWithGroupSync();

	// 32 to 16
	if (DISPATCH_THREAD_ID.z < 16)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 16];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 16];
	}
	GroupMemoryBarrierWithGroupSync();

	// 16 to 8 (16 is thread group min hardware size with intel, no sync required from there)
	if (DISPATCH_THREAD_ID.z < 8)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 8];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 8];
	}
	GroupMemoryBarrierWithGroupSync();
	if (DISPATCH_THREAD_ID.z < 4)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 4];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 4];
	}
	GroupMemoryBarrierWithGroupSync();
	if (DISPATCH_THREAD_ID.z < 2)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 2];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 2];
	}
	GroupMemoryBarrierWithGroupSync();
	if (DISPATCH_THREAD_ID.z < 1)
	{
		MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z] += MultiScatAs1SharedMem[DISPATCH_THREAD_ID.z + 1];
		LSharedMem[DISPATCH_THREAD_ID.z] += LSharedMem[DISPATCH_THREAD_ID.z + 1];
	}
	GroupMemoryBarrierWithGroupSync();
	if (DISPATCH_THREAD_ID.z > 0)
		COMPUTE_RETURN;

	float3 MultiScatAs1			= MultiScatAs1SharedMem[0] * IsotropicPhase;	// Equation 7 f_ms
	float3 InScatteredLuminance	= LSharedMem[0] * IsotropicPhase;				// Equation 5 L_2ndOrder

	// MultiScatAs1 represents the amount of luminance scattered as if the integral of scattered luminance over the sphere would be 1.
	//  - 1st order of scattering: one can ray-march a straight path as usual over the sphere. That is InScatteredLuminance.
	//  - 2nd order of scattering: the inscattered luminance is InScatteredLuminance at each of samples of fist order integration. Assuming a uniform phase function that is represented by MultiScatAs1,
	//  - 3nd order of scattering: the inscattered luminance is (InScatteredLuminance * MultiScatAs1 * MultiScatAs1)
	//  - etc.
#if	MULTI_SCATTERING_POWER_SERIE==0
	float3 MultiScatAs1SQR = MultiScatAs1 * MultiScatAs1;
	float3 L = InScatteredLuminance * (1.0 + MultiScatAs1 + MultiScatAs1SQR + MultiScatAs1 * MultiScatAs1SQR + MultiScatAs1SQR * MultiScatAs1SQR);
#else
	// For a serie, sum_{n=0}^{n=+inf} = 1 + r + r^2 + r^3 + ... + r^n = 1 / (1.0 - r), see https://en.wikipedia.org/wiki/Geometric_series 
	const float3 r = MultiScatAs1;
	const float3 SumOfAllMultiScatteringEventsContribution = 1.0f / (1.0 - r);
	float3 L = InScatteredLuminance * SumOfAllMultiScatteringEventsContribution;// Equation 10 Psi_ms
#endif

    RW_textureStore(MultipleScatteringLUT, int2(DISPATCH_THREAD_ID.xy), MultipleScatteringFactor * L);
END_COMPUTE_SHADER

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif