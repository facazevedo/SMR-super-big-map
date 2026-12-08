#ifndef __VERTEX_ATTR_H
#define __VERTEX_ATTR_H

enum EVertexColorUsage
{
	vcuNone,
	vcuAO,
	vcuNightEmissive,
	vcuWarpWeightX,
	vcuWarpWeightY,
	vcuDeposition,
	vcuTransparency,
	vcuWindBranchID,
	vcuWindBranchDistance,
};

#endif // defined(__VERTEX_ATTR_H)