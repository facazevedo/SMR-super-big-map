#ifndef __VERTEX_NOISE_H
#define __VERTEX_NOISE_H

#include "CppSharedIncludeHeader.h"

#define VNOISE_None          0
#define VNOISE_Warp          1
#define VNOISE_Grass         2
#define VNOISE_Tree          3
#define VNOISE_Dynamic       7

#ifndef JOIN
#define JOIN CONCAT
#endif

#define VNOISE_VALUE(name) JOIN(VNOISE_, name)

#define DEF_VNOISE(name) JOIN(noise, name) = VNOISE_VALUE(name)
enum EVertexNoise : int
{
	DEF_VNOISE(None),
	DEF_VNOISE(Warp),
	DEF_VNOISE(Grass),
	DEF_VNOISE(Tree),
};
GLOBAL_CONST int noiseDynamic = VNOISE_VALUE(Dynamic);
#undef DEF_VNOISE

#if defined(HLSL) || defined(PSSL)
	#define IS_VNOISE(var, name) (VNOISE_VALUE(var) == VNOISE_VALUE(name) || VNOISE_VALUE(var) == VNOISE_VALUE(Dynamic))
	#define IS_VERTEX_NOISE(name) IS_VNOISE(VERTEX_NOISE, name)

	#if defined(VERTEX_NOISE)
		#if VNOISE_VALUE(VERTEX_NOISE) == VNOISE_VALUE(Dynamic)
			#define DYNAMIC_IS_VERTEX_NOISE(name, cond) (cond == VNOISE_VALUE(name))
		#else
			#define	DYNAMIC_IS_VERTEX_NOISE(name, cond) IS_VERTEX_NOISE(name)
		#endif
	#else
		#define DYNAMIC_IS_VERTEX_NOISE(name, cond) false
	#endif
#endif // defined(HLSL) || defined(PSSL)

#include "CppSharedIncludeFooter.h"

#endif //  __VERTEX_NOISE_H