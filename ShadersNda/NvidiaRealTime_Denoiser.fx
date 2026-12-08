#include "Common.fh"
#include "NvidiaRealTime_Denoiser_EngineBindings.hlsli"

#if defined(PSSL)
  #pragma warning(disable: 4200)
  #pragma warning(disable: 6921)
#endif

#if defined(PASS_CLEAR)
	#include "Clear.cs.hlsl"
#elif defined(PASS_REBLUR_BLUR)
	#include "REBLUR_Blur.cs.hlsl"
#elif defined(PASS_REBLUR_CLASSIFY_TILES)
	#include "REBLUR_ClassifyTiles.cs.hlsl"
#elif defined(PASS_REBLUR_HISTORY_FIX)
	#include "REBLUR_HistoryFix.cs.hlsl"
#elif defined(PASS_REBLUR_HIT_DIST_RECONSTRUCTION)
	#include "REBLUR_HitDistReconstruction.cs.hlsl"
#elif defined(PASS_REBLUR_POST_BLUR)
	#include "REBLUR_PostBlur.cs.hlsl"
#elif defined(PASS_REBLUR_PRE_PASS)
	#include "REBLUR_PrePass.cs.hlsl"
#elif defined(PASS_REBLUR_SPLIT_SCREEN)
	#include "REBLUR_SplitScreen.cs.hlsl"
#elif defined(PASS_REBLUR_TEMPORAL_ACCUMULATION)
	#include "REBLUR_TemporalAccumulation.cs.hlsl"
#elif defined(PASS_REBLUR_TEMPORAL_STABILIZATION)
	#include "REBLUR_TemporalStabilization.cs.hlsl"
#elif defined(PASS_REBLUR_VALIDATION)
	#include "REBLUR_Validation.cs.hlsl"
#endif

#ifdef RENDER_STATE
	SLOTS_LAYOUT = MiscCompute;
#endif
