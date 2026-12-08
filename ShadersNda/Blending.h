#ifndef __BLENDING_H
#define __BLENDING_H

#define BLEND_None          0
#define BLEND_Normal        1
#define BLEND_Additive      2
#define BLEND_AdditiveLight 3
#define BLEND_Premultiplied 4
#define BLEND_Glass         5
#define BLEND_Overlay       6
#define BLEND_Exposed       7
#define BLEND_Refraction    8
#define BLEND_Dynamic       15

#ifndef JOIN
#define JOIN CONCAT
#endif

#define BLEND_VALUE(name) JOIN(BLEND_, name)

#define DEF_BLEND(name) JOIN(blend, name) = BLEND_VALUE(name)
enum EBlendType
{ // must match BlendTypeToName table
	DEF_BLEND(None),
	DEF_BLEND(Normal),
	DEF_BLEND(Additive),
	DEF_BLEND(AdditiveLight),
	DEF_BLEND(Premultiplied),
	DEF_BLEND(Glass),
	DEF_BLEND(Overlay),
	DEF_BLEND(Exposed),
	DEF_BLEND(Refraction),
};
#undef DEF_BLEND

#if defined(HLSL) || defined(PSSL)
	#define CURRENT_BLEND_TYPE (EBlendType)(BLEND_VALUE(BLENDING))

	#define IS_BLEND(var, name) (BLEND_VALUE(var) == BLEND_VALUE(name) || BLEND_VALUE(var) == BLEND_VALUE(Dynamic))
	#define IS_BLENDING(name) IS_BLEND(BLENDING, name)

	#if defined(BLENDING) && BLEND_VALUE(BLENDING) != BLEND_VALUE(Refraction)
		#define ALPHA_BLENDING
	#endif

	#if defined(BLENDING)
		#if BLEND_VALUE(BLENDING) == BLEND_VALUE(Dynamic)
			#define DYNAMIC_IS_BLENDING(name, cond) (cond == BLEND_VALUE(name))
		#else
			#define	DYNAMIC_IS_BLENDING(name, cond) IS_BLENDING(name)
		#endif
	#else
		#define DYNAMIC_IS_BLENDING(name, cond) false
	#endif
#endif // defined(HLSL) || defined(PSSL)

#endif // __BLENDING_H