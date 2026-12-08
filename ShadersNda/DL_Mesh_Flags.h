#ifndef DL_MESH_FLAGS_FH
#define DL_MESH_FLAGS_FH

#include "CppSharedIncludeHeader.h"

struct TPackedNonInstancedParams
{
	int TexCoordIndices : 16;
	int TemperatureVisualizationParams : 8;
	int _padding : 8;
};

struct TPackedInstancedParams
{
	uint RoughnessModifier : 8;
	uint MetallicModifier : 8;
	uint EmissiveModulation : 8;
	uint Heat : 8;
};

struct TPackedInstancedParams2 
{
	uint PreciseSelectionID : 5;
	uint ViewDependentOpacity : 8;
};

GLOBAL_CONST uint dlm_WorldDetSign = 1 << 0;
GLOBAL_CONST uint dlm_DisableTwoSidedNormals = 1 << 1;
GLOBAL_CONST uint dlm_TerrainDistortedBlendNormals = 1 << 2;
GLOBAL_CONST uint dlm_GameSpecific_Snow = 1 << 3;
GLOBAL_CONST uint dlm_ColorizationWith4Components = 1 << 4;
GLOBAL_CONST uint dlm_LegacyColorization = 1 << 5;
GLOBAL_CONST uint dlm_AlphaTestRefFromColorModifier = 1 << 6;
GLOBAL_CONST uint dlm_DoubleSidedDecal = 1 << 7;
GLOBAL_CONST uint dlm_DisableContactShadows = 1 << 8;
GLOBAL_CONST uint dlm_ThreePointLighting = 1 << 9;
GLOBAL_CONST uint dlm_Translucency = 1 << 10;
GLOBAL_CONST uint dlm_SSS = 1 << 11;
#if defined(PROJ_USE_BAKED_TERRAIN_DECALS_EXTERIOR)
	GLOBAL_CONST uint dlm_BakedTerrainDecalExterior = 1 << 12;
#endif
GLOBAL_CONST uint dlm_BlendTypeShift = 13;
GLOBAL_CONST uint dlm_BlendTypeMask = 15u << dlm_BlendTypeShift;
GLOBAL_CONST uint dlm_SecondaryColorization = 1 << 17;
GLOBAL_CONST uint dlm_Triplanar = 1 << 18;
GLOBAL_CONST uint dlm_TwoSidedShading = 1 << 19;
GLOBAL_CONST uint dlm_VNoiseShift = 20;
GLOBAL_CONST uint dlm_VNoiseMask = 7u << dlm_VNoiseShift;
GLOBAL_CONST uint dlm_TerrainDistorted = 1u << 24;
GLOBAL_CONST uint dlm_Deposition = 1u << 25;
GLOBAL_CONST uint dlm_ReceiveShadow = 1u << 26;
#if defined(DUST)
	GLOBAL_CONST uint dlm_Dust = 1u << 27;
#endif

GLOBAL_CONST uint dsf_ContactShadows = 1 << 0;

// Dynamic particle flags
GLOBAL_CONST uint dpf_RenderInterior = 1 << 0;
GLOBAL_CONST uint dpf_RenderExterior = 1 << 1;
GLOBAL_CONST uint dpf_BlendTypeShift = 2;
GLOBAL_CONST uint dpf_BlendTypeMask = 15u << dpf_BlendTypeShift;
GLOBAL_CONST uint dpf_Soft = 1 << 6;
GLOBAL_CONST uint dpf_AlphaTex = 1 << 7;
GLOBAL_CONST uint dpf_Specular = 1 << 8;
GLOBAL_CONST uint dpf_Distortion = 1 << 9;
GLOBAL_CONST uint dpf_ViewDependentOpacity = 1 << 10;
GLOBAL_CONST uint dpf_BilinearSampler = 1 << 11;
GLOBAL_CONST uint dpf_ReceiveShadow = 1u << 12;

#include "CppSharedIncludeFooter.h"

#endif // DL_MESH_FLAGS_FH