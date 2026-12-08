#include "Common.fh"
#include "PrintValue.fh"

#define  MIN_LOG_AVG_LUM (-19.0f) // avg_lum < 0.00000001 -> consider RT cleared
#define  LOG_MIN_LUM (-10.0f)
#define  LOG_RANGE_LUM (12.0f)

float HistoramAdaptation(float binValue, uint binsCount)
{
	const float logLum = (binValue - 1.0f) / binsCount * LOG_RANGE_LUM + LOG_MIN_LUM;
	return pow(2.0, logLum);
}

float CalcHistoramTargetBin(
	const uniform in RESOURCE_TYPE(BUFFER, UINT_FMT) luminanceBins,
	const uniform in uint TotalBinsSamples,
	const uniform in uint DarknessIgnoranceBin,
	const uniform in uint BrightnessIgnoranceBin)
{
	const uint binsCount = bufferSize(luminanceBins);
	uint counter = 0;

	for (uint i = 0; i < DarknessIgnoranceBin; ++i)
		counter += luminanceBins[i];
	for (uint i = BrightnessIgnoranceBin; i < binsCount; ++i)
		counter += luminanceBins[i];

	const uint target = (TotalBinsSamples - counter) / 2u;
	counter = 0u;

	for (uint i = DarknessIgnoranceBin; i < BrightnessIgnoranceBin; ++i)
	{
		const uint luminanceBin = luminanceBins[i];
		counter += luminanceBin;
		if (counter > target)
			return i + float(counter - target) / luminanceBin;
	}

	return binsCount;
}

#if defined(PASS_BUILD_LUMINANCE_HISTOGRAM)

	DefineTexture2D(CS, Input, 0, FLOAT3_FMT);
	DefineRWBuffer(LuminanceBins, 0, UINT_FMT, uint32_c1, COHERENT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(int2, TileSize)
	END_CBUFFER

	uint LumToHistogramBin(float lum, uint binsCount)
	{
		if (lum < 0.005f)
			return 0; // Prevent log2(0.0f)

		float logLuminance = clamp((log2(lum) - LOG_MIN_LUM) / LOG_RANGE_LUM, 0.0f, 1.0f);
		return uint(logLuminance * (binsCount - 1u) + 1.0f); 
	}

	#define MAX_BINS 256
	groupshared uint groupBins[MAX_BINS];

	#define NUM_THREADS_X 8
	#define NUM_THREADS_Y 4
	#define NUM_THREADS (NUM_THREADS_X * NUM_THREADS_Y)

	BEGIN_COMPUTE_SHADER(NUM_THREADS_X, NUM_THREADS_Y, 1)
#ifdef PSSL
		uint binsCount = bufferSize(LuminanceBins);
#else
		#pragma dxc diagnostic push
		#pragma dxc diagnostic ignored "-Wconversion"
		uint binsCount = bufferSize(LuminanceBins);
		#pragma dxc diagnostic pop
#endif
		uint prev;
		for (uint i = GROUP_THREAD_INDEX; i < binsCount; i += NUM_THREADS)
			groupBins[i] = 0;

		GroupMemoryBarrierWithGroupSync();

		int2 inputSize = int2(tex2DSize(Input).xy);

		for (int y = 0; y < TileSize.y; ++y) {
			for (int x = 0; x < TileSize.x; ++x) {
				int2 pixPos = DISPATCH_THREAD_ID.xy * TileSize + int2(x, y);
				if (any(greaterThanEqual(pixPos, inputSize)))
					continue;

				float lum = LumLinear(tex2DFetchLod(Input, pixPos, 0).xyz);
				uint bin = LumToHistogramBin(lum, binsCount);

				InterlockedAdd(groupBins[bin], 1, prev);
			}
		}

		GroupMemoryBarrierWithGroupSync();

		for (uint i = GROUP_THREAD_INDEX; i < binsCount; i += NUM_THREADS)
			if (groupBins[i] > 0)
				InterlockedAdd(LuminanceBins[i], groupBins[i], prev);
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = MiscCompute;
	#endif

#elif defined(PASS_SCENE_EYE_ADAPT)

	DefineRWTexture2D(Exposure, 0, FLOAT_FMT, float32_c1, NON_COHERENT);
	DefineRWTexture2D(PrevLuminance, 1, FLOAT_FMT, float32_c1, NON_COHERENT);
	
	DefineTexture2D(CS, Luminance, 0, FLOAT_FMT);
	DefineBuffer(CS, LuminanceBins, 1, UINT_FMT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(uint, 	Mode)
		DECL_UNIFORM(uint, 	DarknessIgnoranceBin)
		DECL_UNIFORM(uint, 	BrightnessIgnoranceBin)
		DECL_UNIFORM(uint, 	TotalBinsSamples)
		DECL_UNIFORM(float, KeyBias)
		DECL_UNIFORM(float, LumMin)
		DECL_UNIFORM(float, LumMax)
		DECL_UNIFORM(float, FrameDelta)
		DECL_UNIFORM(float, AdaptSpeedBright)
		DECL_UNIFORM(float, AdaptSpeedDark)
	END_CBUFFER

	float CalcExposure(float avgLum)
	{
		float key_value = 0.18f;
		// auto key fit for various scene lum (Krawczyk et al 05)
		key_value = 1.03f - (2.0f / (2.0f + log10(avgLum + 1.0f)));
		key_value = key_value * KeyBias;
		#if 0 // manual key
			key_value = 0.130171 // ~ 0.18% gray for our tonemapping
		#endif
		float exposure = key_value / avgLum;
		exposure = max(exposure, 0.00001f);
		return exposure;
	}

	float ComputeEyeAdaptation(float old_lum, float target_lum)
	{
		float delta_lum = target_lum - old_lum;
		float adaptation_speed = (delta_lum > 0.0f) ? AdaptSpeedBright : AdaptSpeedDark;
		float exp_decay_factor = 1.0f - exp2(-FrameDelta * adaptation_speed);
		float adapted_lum = old_lum + delta_lum * exp_decay_factor;
		adapted_lum = clamp(adapted_lum, LumMin, LumMax);
		return adapted_lum;
	}

	BEGIN_COMPUTE_SHADER(1, 1, 1)
	#if defined(PASS_SCENE_EYE_ADAPT)
		float target_lum;

		BRANCH
		if (Mode == 1)
		{
			const float target_bin = CalcHistoramTargetBin(
				LuminanceBins,
				TotalBinsSamples,
				DarknessIgnoranceBin,
				BrightnessIgnoranceBin
			);
			target_lum = HistoramAdaptation(target_bin, bufferSize(LuminanceBins));
		}
		else
		{
			target_lum = exp(tex2DFetchLod(Luminance, int2(0, 0), 9).x);
		}

		float prev_lum = RW_textureLoad(PrevLuminance, int2(0, 0)).x;
		if (prev_lum < MIN_LOG_AVG_LUM)
			prev_lum = target_lum;

		float adapted_lum = ComputeEyeAdaptation(prev_lum, target_lum);
		float exposure = CalcExposure(adapted_lum);

		RW_textureStore(PrevLuminance, int2(0, 0), adapted_lum);
		RW_textureStore(Exposure, int2(0, 0), exposure);
	#elif defined(PASS_CONST_LUMINANCE)
		RW_textureStore(Exposure, int2(0, 0), ManualExposure);
	#endif
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = MiscCompute;
	#endif

#elif defined(PASS_CONST_LUMINANCE)

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(float, ManualExposure)
	END_CBUFFER

	DefineRWTexture2D(Exposure, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

	BEGIN_COMPUTE_SHADER(1, 1, 1)
		RW_textureStore(Exposure, int2(0, 0), ManualExposure);
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = MiscCompute;
	#endif

#elif defined(PASS_DEBUG)

	DefineBuffer(PS, LuminanceBins, 0, UINT_FMT);
	DefineTexture2D(CS, Exposure, 1, FLOAT_FMT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(float2, RenderTargetParams)
		DECL_UNIFORM(uint, DarknessIgnoranceBin)
		DECL_UNIFORM(uint, BrightnessIgnoranceBin)
		DECL_UNIFORM(uint, TotalBinsSamples)
	END_CBUFFER

	DEFINE_VERT_INP
		FULLSCREEN_QUAD_ATTRIBUTES
	ENDDEF_VERT_INP

	DEFINE_INTERPS
	ENDDEF_INTERPS

	BEGIN_VERT_SHADER
		VERT_POS = float4(VATTR(pos).x * 0.3f + 0.6f, VATTR(pos).y * 0.3f, 0.0f, 1.0f);
	END_VERT_SHADER

	DEFINE_FRAG_OUTP
		DECL_FO_RT(PROJ_BACK_BUFFER_FMT, main, 0);
	ENDDEF_FRAG_OUTP

	// x - darknessIgno
	// y - target
	// z - birghtnessIgno
	uint3 TargetBin(uint3 targets, uint binsCount)
	{
		uint counter = 0;
		int3 bins = broadcast3(int(-1));
		for (uint i = 0; i < binsCount; i ++)
		{
			counter += LuminanceBins[i];
			if (counter > targets.x && bins.x == -1)
				bins.x = i;
			if (counter > targets.y && bins.y == -1)
				bins.y = i;
			if (counter > targets.z && bins.z == -1)
				bins.z = i;
		}
		return bins;
	}

	// Find the bin with highest frequency, return the value of the bin.
	uint MaxBin(uint binsCount)
	{
		uint maxB = 0u;
		for (uint i = 0; i < binsCount; i++)
			if(LuminanceBins[i] > maxB)
				maxB = LuminanceBins[i];
		return maxB;
	}

	float2 ScreenToTextureCoord(float2 screen)
	{
		return float2((screen.x - 0.65f) / 0.3f, (screen.y - 0.35f) / 0.3f);
	}

	bool ShouldDrawLine(float2 screen, float maxFreq, float pixelCount, uint binsCount)
	{
		float2 newCoor = ScreenToTextureCoord(screen);
		float percentile = pixelCount * 0.005f / (binsCount / 256.0f);
		return (1.0f - newCoor.y) * maxFreq % percentile < 220.0f / (binsCount / 256.0f);
	}

	BEGIN_FRAG_SHADER
		float2 screen = CalculateAdjustedTexCoord(FRAG_POS, RenderTargetParams);

		const uint binsCount = bufferSize(LuminanceBins);
		uint binIndex = (uint)(saturate((screen.x - 0.65f) / 0.3f) * binsCount);
		uint binValue = LuminanceBins[binIndex];

		uint currLog2Vaulue = uint(log2(MaxBin(binsCount)));
		if (screen.y > 0.65f - binValue / (pow(2.0f, currLog2Vaulue + 1u) / 0.3f))
			binValue = 1;
		else
			binValue = 0;

		const float targetBin = uint(CalcHistoramTargetBin(
			LuminanceBins,
			TotalBinsSamples,
			DarknessIgnoranceBin,
			BrightnessIgnoranceBin
		));

		const float2 resolution = rcp(RenderTargetParams);
		float2 offset = float2(resolution.x * 0.65f, resolution.y * 0.35f);
		
		if (binIndex == DarknessIgnoranceBin)
			FRAG_OUT(main) = float4(1.0f, 0.0f, 0.0f, 0.7f);
		else if (binIndex == uint(targetBin))
			FRAG_OUT(main) = float4(0.0f, 1.0f, 0.0f, 0.7f);
		else if (binIndex == BrightnessIgnoranceBin)
			FRAG_OUT(main) = float4(0.0f, 0.0f, 1.0f, 0.7f);
		else if (binValue == 1)
			FRAG_OUT(main) = float4(broadcast3(0.0f), 0.7f);
		else if (ShouldDrawLine(screen, pow(2, currLog2Vaulue), TotalBinsSamples, binsCount))
			FRAG_OUT(main) = float4(0.7f, 0.7f, 0.7f, 0.7f);
		else
			FRAG_OUT(main) = float4(broadcast3(1.0f), 0.7f);

		float exposureValue = RW_textureLoad(Exposure, int2(0, 0));

		float firstLineY = (1.0f - TotalBinsSamples * 0.005f / pow(2.0f, currLog2Vaulue) / (binsCount / 256.0f)) * resolution.y * 0.3f;
		float secondLineY = (1.0f - TotalBinsSamples * 0.01f / pow(2.0f, currLog2Vaulue)) * resolution.y * 0.3f;

		TPrintValueParams printValueParams;
		InitPrintValueParams(printValueParams);

		printValueParams.Size = float2(80.0, 20.0);
		printValueParams.FragPos = FRAG_POS;
		printValueParams.ScreenSize = rcp(RenderTargetParams);
		printValueParams.Background = float4(FRAG_OUT(main).rgb, 1.0f);
		printValueParams.AlignH = pvaBegin;

		printValueParams.FontColor = float4(1.0f, 0.0f, 0.0f, 1.0f);
		printValueParams.Position = offset + float2(0.0f, 20.0f);
		float4 print = PrintValueFloat(DarknessIgnoranceBin, uint(ceil(log(binsCount) / log(10.0f))), 0, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);

		printValueParams.FontColor = float4(0.0f, 1.0f, 0.0f, 1.0f);
		printValueParams.Position = offset + float2(0.0f, 40.0f);
		print = PrintValueFloat(targetBin, uint(ceil(log(binsCount) / log(10.0f))), 2, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);

		printValueParams.FontColor = float4(0.0f, 0.0f, 1.0f, 1.0f);
		printValueParams.Position = offset + float2(0.0f, 60.0f);
		print = PrintValueFloat(BrightnessIgnoranceBin, uint(ceil(log(binsCount) / log(10.0f))), 0, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);

		printValueParams.FontColor = float4(0.0f, 0.0f, 0.0f, 1.0f);
		printValueParams.Position = offset + float2(0.0f, 80.0f);
		print = PrintValueFloat(log2(exposureValue) + 3.0f, 3, 6, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);

		printValueParams.FontColor = float4(0.2f, 0.2f, 0.2f, 1.0f);
		printValueParams.Position = offset + float2(17.0f, firstLineY);
		print = PrintValueFloat(TotalBinsSamples * 0.005 / (binsCount / 256.0f), 4, 0, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);

		printValueParams.FontColor = float4(0.2f, 0.2f, 0.2f, 1.0f);
		printValueParams.Position = offset + float2(17.0f, secondLineY);
		print = PrintValueFloat(TotalBinsSamples * 0.01 / (binsCount / 256.0f), 4, 0, printValueParams);
		FRAG_OUT(main).rgb = lerp(FRAG_OUT(main).rgb, print.rgb, print.a);
	END_FRAG_SHADER

	#ifdef RENDER_STATE
		DEPTH = False;
		STENCIL = False;
		BLEND = True;
		BLEND_SRC = SrcAlpha;
		BLEND_DST = InvSrcAlpha;
		// Q?
		WRITE_MASK = 15;
		SLOTS_LAYOUT = MiscGraphics;
	#endif
	
#elif defined(PASS_SCENE_LUMINANCE)

	DefineTexture2D(CS, Input, 0, FLOAT3_FMT);
	DefineRWTexture2D(Luminance, 0, FLOAT_FMT, float32_c1, NON_COHERENT);

	BEGIN_CBUFFER(MainParams, 0)
		DECL_UNIFORM(float4, Viewport)
	END_CBUFFER

	BEGIN_COMPUTE_SHADER(8, 8, 1)
		float2 screen = mad(DISPATCH_THREAD_ID.xy, Viewport.xy, Viewport.zw);
		float  lum = LumLinear(tex2DLod(Input, screen, 0, LinearClampCS).xyz);
		lum = log(clamp(lum, 0.0001f, 1.0f));
		RW_textureStore(Luminance, int2(DISPATCH_THREAD_ID.xy), lum);
	END_COMPUTE_SHADER

	#ifdef RENDER_STATE
		SLOTS_LAYOUT = MiscCompute;
	#endif

#endif