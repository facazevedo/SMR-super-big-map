#include "Common.fh"
#include "Bindless.fh"
#include "GBufferUtils.fh"
#include "DL_Mesh.fh"
#include "Shading.fh"
#include "Lights.fh"
#include "AtmosphereCommon.fh"
#include "VolumetricLightingCommon.fh"
#include "DynShaders.fh"
#include "TemperatureVisualization.fh"

#define NO_MOTION_VECTORS
#undef PRECISE_SELECTION
#include "MeshFragmentOutputs.fh"

#if defined(SPECULAR) && !defined(NORMAL_MAP)
	#error "Specular requires a normal map"
#endif

// -----------------------------------------------------------------------------
//                 Shader variables
// -----------------------------------------------------------------------------

BEGIN_CBUFFER(ObjectParams, 0)
	DECL_UNIFORM_ARR(float4, World, 3)
	DECL_UNIFORM(float4, ColorModifier)
	DECL_UNIFORM(float3, PackToLocalScale)
	DECL_UNIFORM(float, MaterialSI)
	DECL_UNIFORM(float3, PackToLocalOffset)
	DECL_UNIFORM(float, AlphaTest)
	DECL_UNIFORM(float, AlphaTestSoftness)

	DECL_UNIFORM(uint, BaseColorMap)
	#if defined(NORMAL_MAP)
		DECL_UNIFORM(uint, NormalMap);
		DECL_UNIFORM(float, MaterialRoughness)
		DECL_UNIFORM(float, MaterialMetallic)
		DECL_UNIFORM(float, MaterialIce)
		DECL_UNIFORM(float, LightSoftness)
	#endif
	#if defined(DISTORTION_MAP)
		DECL_UNIFORM(uint, DistortionMap);
	#endif
	#if defined(FLOW_MAP)
		DECL_UNIFORM(uint, FlowMap);	
		DECL_UNIFORM(float, FlowPhase)
		DECL_UNIFORM(float, FlowScale)
	#endif

	DECL_UNIFORM(float, MaxParticleSize)
	DECL_UNIFORM(float, DepthOffset)

	#if defined(SOFT)
		DECL_UNIFORM(float4, FarSoftnessCurve)
		DECL_UNIFORM(float4, NearSoftnessCurve)
		DECL_UNIFORM(float4, NoVSoftnessCurve)
		DECL_UNIFORM(float, FarSoftnessDistance)
		DECL_UNIFORM(float, NearSoftnessDistance)
	#endif

		DECL_UNIFORM(uint, ParticleFlags)

	#if defined(VIEW_DEPENDENT_OPACITY)
		DECL_UNIFORM(float, ViewDependence)
	#endif

	#if defined(DISTORTION) || defined(DISTORTION_MAP)
		DECL_UNIFORM(float, DistortionScale)
	#endif

	#if defined(DECAL)
		DECL_UNIFORM(float, InvDecalDepth)
	#endif

END_CBUFFER

DefineTexture2D(VS, ExtinctionLUT_VS, regExtinctionLUT_VS, FLOAT3_FMT);
DefineTexture3D(VS, ScatteringLUT_VS, regScatteringLUT_VS, FLOAT3_FMT);

DefineTexture2D(PS,  DepthMap, regDepthMap, FLOAT_FMT);

#ifdef DISTORTION
	DefineTexture2D(PS,  SceneCopyMap, regSceneCopyMap, FLOAT3_FMT);
#endif

#if defined(DECAL)
	DefineTexture2D(PS, GBuffer3, regGBuffer3, SRV_FMT(PROJ_GB3_RT_FMT));
#endif

#if defined(NORMAL_MAP)
#define PARTICLE_LIGHTING 1
#else
#undef PARTICLE_LIGHTING
#endif

// -----------------------------------------------------------------------------
//                         Vertex format
// -----------------------------------------------------------------------------

DEFINE_VERT_INP
	DECL_VATTR(sint16_c4, pos);           // pos.xyz - position, pos.w - unused
	DECL_VATTR(snorm8_c4, normal);        // xyz - normal, w - alpha test
	DECL_VATTR(unorm8_c4, color);         // color
	#if defined(DECAL)
    	DECL_VATTR(sint16_c2, texcoord);  // tex uv
    #else
    	DECL_VATTR(snorm16_c2, texcoord); // tex uv
    #endif
	DECL_VATTR(snorm8_c4, tangent);       // tangent, w - emissive
    
	#if defined(DECAL)
		DECL_VATTR(snorm16_c2, dims);     // Decal box dimensions
		DECL_VATTR(sint16_c4, center);    // Decal box center
	#endif
ENDDEF_VERT_INP

DEFINE_INTERPS
	DECL_INTERP(float4, col);
	#if defined(DECAL)
		DECL_INTERP(float4, tex);
	#else
		DECL_INTERP(float2, tex);
	#endif
	DECL_INTERP(TAerialPerspective, aerial_perspective);
	DECL_INTERP(float, alpha_test);
	DECL_INTERP(float, emissive);
	
	#ifdef PARTICLE_LIGHTING
		DECL_INTERP(float4, PLocalToWorld1);
		DECL_INTERP(float3, PLocalToWorld3);
	#endif
	
	#if defined(SOFT) || defined(PARTICLE_LIGHTING) || defined(VOLUME_VISIBLITY) || defined(DISTORTION)
		DECL_INTERP(float, depth);
	#endif

	#if defined(SOFT)
		DECL_INTERP(float, NoV);
	#endif

	#if defined(DECAL)
		DECL_INTERP(float4, ws_view);
		DECL_INTERP(float2, dims);
		DECL_INTERP(float4, tcol1);
		DECL_INTERP(float4, tcol2);
		DECL_INTERP(float4, tcol3);
	#endif

	#if defined(SHADOW) || defined(PARTICLE_LIGHTING) || defined(VOLUME_VISIBLITY)
		DECL_INTERP(float3, wpos);
	#endif

ENDDEF_INTERPS

// -----------------------------------------------------------------------------
//                        Vertex shader
// -----------------------------------------------------------------------------

uint GetParticleBlendType()
{
	return (ParticleFlags & dpf_BlendTypeMask) >> dpf_BlendTypeShift;
}

float3 InverseRotate(float3 direction, float4 world[3])
{
	return float3(
		dot(direction, MatrixRow(world, 0)),
		dot(direction, MatrixRow(world, 1)),
		dot(direction, MatrixRow(world, 2))
	);
}

void Transpose(inout float3 columns[3])
{
	float3 temp[3];
	temp[0] = MatrixRow(columns, 0);
	temp[1] = MatrixRow(columns, 1);
	temp[2] = MatrixRow(columns, 2);

	columns[0] = temp[0];
	columns[1] = temp[1];
	columns[2] = temp[2];
}

#define SafeSample2DHelper(UseLinear, MaterialTexture, tc)  ((UseLinear) ? tex2D(MaterialTexture, tc, LinearClampPS) : tex2D(MaterialTexture, tc, PointClampPS))
#define SafeSample2D(MaterialTexture, tc)  SafeSample2DHelper(DYNAMIC_CONDITION(USE_BILINEAR_SAMPLER, ParticleFlags & dpf_BilinearSampler), MaterialTexture, tc)

#define SafeSample2DLodHelper(UseLinear, MaterialTexture, lod, tc)  ((UseLinear) ? tex2DLod(MaterialTexture, tc, lod, LinearClampPS) : tex2DLod(MaterialTexture, tc, lod, PointClampPS))
#define SafeSample2DLod(MaterialTexture, lod, tc) SafeSample2DLodHelper(DYNAMIC_CONDITION(USE_BILINEAR_SAMPLER, ParticleFlags & dpf_BilinearSampler), MaterialTexture, lod, tc)

float4 UVFlowMap(RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) Texture, float3 flowMap, float flowPhase, float flowScale, float2 tc)
{
	float phase0 = frac(flowPhase * 0.001);
	float phase1 = frac(flowPhase * 0.001 + 0.5f);
	float2 flow = flowMap.xy;
	flow.x = RemapValue(flow.x, -1.0f, 1.0f, -0.50f, 0.50f);
	flow.y = RemapValue(flow.y, -1.0f, 1.0f, -0.50f, 0.50f);
	flow *= flowScale;
	float flowLerp = abs((0.5f - phase0) / 0.5f);
	float2 test_tc1 = tc + flow * phase0;
	float2 test_tc2 = tc + flow * phase1;
	float4 tex1 = SafeSample2D(Texture, test_tc1);
	float4 tex2 = SafeSample2D(Texture, test_tc2);
	float4 tex = lerp(tex1,tex2,flowLerp);
	return tex;
}

BEGIN_VERT_SHADER
	float4 pos = float4(VATTR(pos).xyz, 1.0f);
	pos.xyz = pos.xyz * PackToLocalScale.xyz + PackToLocalOffset.xyz;
	float3 wpos = Transform( pos.xyzw, World ).xyz;
	VERT_POS = TRANSFORM( float4(wpos, 1), ViewProjection );

	float3 normal = VATTR(normal).xyz;
	float3 ws_normal = normalize( Transform(  normal, World ) );
	
	float3 ws_nn_view = wpos - EyePosWorld;
	float3 ws_view = normalize(ws_nn_view);

	INTERP(aerial_perspective) = GetAerialPerspective(
		TEXTURE_ARG(ExtinctionLUT_VS), TEXTURE_ARG(ScatteringLUT_VS), LinearClampVS, VERT_POS, ws_view
	);

	#if defined(DECAL)
		float3 world_to_plocal[3];
		world_to_plocal[0] = normalize(Transform( VATTR(tangent).xyz, World ));
		world_to_plocal[2] = normalize(Transform( normal, World ));
		world_to_plocal[1] = normalize(cross(world_to_plocal[0], world_to_plocal[2]));
		Transpose(world_to_plocal); // Inverse
		INTERP(tcol1).xyz = world_to_plocal[0];
		INTERP(tcol2).xyz = world_to_plocal[1];
		INTERP(tcol3).xyz = world_to_plocal[2];
		

		INTERP(dims).xy = 1.0 / (VATTR(dims) * MaxParticleSize);
		INTERP(ws_view) = float4(ws_nn_view, dot(ws_nn_view.xyz, EyeAt));

		float3 center_pos = VATTR(center).xyz * PackToLocalScale.xyz + PackToLocalOffset.xyz;
		float3 center = Transform(float4(center_pos.xyz, 1), World).xyz;
		INTERP(tcol1).w = center.x;
		INTERP(tcol2).w = center.y;
		INTERP(tcol3).w = center.z;
	#endif
	#if defined(PARTICLE_LIGHTING)
		float3 PLocalToWorld1 = VATTR(tangent).xyz;
		float3 PLocalToWorld3 = VATTR(normal).xyz;

		PLocalToWorld1 = Transform(PLocalToWorld1, World);
		PLocalToWorld3 = Transform(PLocalToWorld3, World);
		float fSign = 1.0f;

		float facing = -sign(dot(ws_nn_view, ws_normal));
		if(facing < 0.0f)
		{
			PLocalToWorld3 = -PLocalToWorld3;
			fSign *= -1.0f;
		}

		INTERP(PLocalToWorld1) = float4(PLocalToWorld1, fSign);
		INTERP(PLocalToWorld3) = float3(PLocalToWorld3);
	#endif

	//#endif
	
	#if defined(SOFT) || defined(PARTICLE_LIGHTING) || defined(VOLUME_VISIBLITY) || defined(DISTORTION)
		INTERP(depth) = VERT_POS.w - VERT_POS.z + FrustumNearZ;
	#endif

	#if defined(SOFT)
		INTERP(NoV) = dot(ws_view, ws_normal);
	#endif

	// uses world space meters offset
	// original expression, but use depth lin coefs instead to save some ALU;
	// VERT_POS.z += FrustumFarZ*FrustumNearZ*DepthOffset / (FrustumFarZ - FrustumNearZ) / (VERT_POS.w + DepthOffset);
	VERT_POS.z -= DepthOffset*rcp(DepthLinearization.x * (VERT_POS.w + DepthOffset));

	INTERP(col) = Gamma2Linear(VATTR(color).zyxw) * ColorModifier;
	
	float exp = 1.6f; float max_boost = 19.0f;
	float coeff = 1.0f + pow(EmissiveBoost - 1.0f, exp) / pow(99.0f, exp) * max_boost;
	INTERP(emissive) = (MaterialSI + pow(VATTR(tangent).w + 1.0f, 8)) * coeff;

	#if defined(DECAL)
		float2 tc_unpack = VATTR(texcoord);
		float4 remap_anim = float4(mod(tc_unpack.x, 256), mod(tc_unpack.y, 256), tc_unpack.x / 256, tc_unpack.y / 256);
		remap_anim.zw -= frac(remap_anim.zw);
		remap_anim.zw = 1.0 / remap_anim.zw;
		remap_anim.xy *= remap_anim.zw;
		INTERP(tex) = remap_anim;
	#else
		INTERP(tex) = VATTR(texcoord);
	#endif

	#if defined(VIEW_DEPENDENT_OPACITY)
		if (DYNAMIC_CONDITION(VIEW_DEPENDENT_OPACITY, ParticleFlags & dpf_ViewDependentOpacity)) {
			float3 ws_view_to_center = normalize(MatrixRow(World, 3) - EyePosWorld);
			float  vd = saturate(abs(dot(ws_normal, ws_view_to_center)) * ViewDependence - (ViewDependence - 1));
			INTERP(col).w *= vd;
		}
	#endif

	#if defined(SHADOW) || defined(PARTICLE_LIGHTING) || defined(VOLUME_VISIBLITY)
		INTERP(wpos) = wpos;
	#endif

	INTERP(alpha_test) = AlphaTest + (VATTR(normal).w + 1.0f) * 0.5f;
END_VERT_SHADER

float SampleCurve(float4 curveY, float x)
{
	x = saturate(x);
	x *= 3.0f;
	int idx = min(2, (int)floor(x));
	float s = x - (float)idx;
	return lerp(curveY[idx], curveY[idx + 1], s);
}

// -----------------------------------------------------------------------------
//                        Fragment shader
// -----------------------------------------------------------------------------

BEGIN_FRAG_SHADER
	float2 screen_tc = CalculateAdjustedTexCoord(FRAG_POS, ViewportSizeInv);

	float linear_depth = FetchSceneLinearDepth(DepthMap, int2(FRAG_POS));

	#if defined(PARTICLE_LIGHTING) || defined(VOLUME_VISIBLITY)
		int3 cluster = GetClusterPos(INTERP(depth), FRAG_POS * ClusterViewport, ClusterParams, ClusterSlices);
		float is_exterior = ComputeIsExterior(INTERP(wpos), cluster);
	#endif

	#if defined(VOLUME_VISIBLITY)
		uint volume_visiblity_mask = is_exterior > 0.5f ? dpf_RenderExterior : dpf_RenderInterior;
		if ((ParticleFlags & volume_visiblity_mask) == 0)
			DISCARD;
	#endif

	float alpha = 1.0;

	#if defined(DECAL)
		float3 wpos = linear_depth / INTERP(ws_view).w * INTERP(ws_view).xyz + EyePosWorld;
		float3 to_vector = wpos - float3(INTERP(tcol1).w, INTERP(tcol2).w, INTERP(tcol3).w);

		// Handles depth discontinuity due to fragment discards
		float2 max_depth_difference = linear_depth * tan(PI_2 * 0.99f) * ScreenTexelSizeInMeters;
		float2 depth_difference = abs(float2(ddx(linear_depth), ddy(linear_depth)));
		bool sample_mip0 = any(greaterThan(depth_difference, max_depth_difference));

		// Pass a texture variable to this macro, no function calls, array indexing or any code.
		// PS5's PSSL compiler produces helper lane execution mask related instuctions when getting tex2D's (tex2DLod works ok) texture argument.
		// As a result uninitialized vector registers are read due to previously skipped  helper lanes. The compiler is aware that not all helper lane instructions need to be executed and skips them using execution masks.
		#define SafeSample(MaterialTexture, tc) (sample_mip0 ? SafeSample2DLod(MaterialTexture, 0, tc) : SafeSample2D(MaterialTexture, tc))

		float3 tc3 = to_vector.x * INTERP(tcol1).xyz + to_vector.y * INTERP(tcol2).xyz + to_vector.z * INTERP(tcol3).xyz;
		tc3 *= float3(INTERP(dims).xy, InvDecalDepth);
		float3 clip_val = 0.25 - tc3*tc3;
		if (clip_val.x < 0 || clip_val.y < 0 || clip_val.z < 0) DISCARD;

		MaterialData fragment_material_data = DecodeGBuffers(
			broadcast4(0.0f),
			broadcast4(0.0f),
			broadcast4(0.0f),
			tex2DFetch(GBuffer3, int2(FRAG_POS))
		);
		float dotSlope = saturate( saturate( dot( fragment_material_data.geometry_normal, INTERP(tcol3).xyz ) - 0.5 ) * 1000 );
		alpha *= dotSlope - 0.2;

		float2 orig_tc = float2(0.5, 0.5) + float2(tc3.x, -tc3.y);
		float2 tc = RemapTexCoords(orig_tc, INTERP(tex));
	#else
		#define SafeSample(MaterialTexture, tc) SafeSample2D(MaterialTexture, tc)

		float2 tc = INTERP(tex);
	#endif

	float3 nm = float3(0, 0, 1);
	if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NormalMap))) {
		#if defined(NORMAL_MAP)
			RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) normalTexture = GetBindlessUniformTexture(NormalMap);
			nm = DecodeCompressedNormal(SafeSample(normalTexture, tc).wy);
		#endif
	}

	float3 dm = nm;
	if (DYNAMIC_CONDITION(DISTORTION_MAP, !IsEmptyBindlessHandle(DistortionMap))) {
		#if defined(DISTORTION_MAP)
			RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) distortionTexture = GetBindlessUniformTexture(DistortionMap);
			dm = DecodeCompressedNormal(SafeSample(distortionTexture, tc).wy);
		#endif
	}

	RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) baseColorTexture = GetBindlessUniformTexture(BaseColorMap);

	float4 tex = SafeSample(baseColorTexture, tc);
	if (DYNAMIC_CONDITION(FLOW_MAP, !IsEmptyBindlessHandle(FlowMap))) {
		#if defined(FLOW_MAP)
			RESOURCE_TYPE(TEXTURE_2D, FLOAT4_FMT) flowTexture = GetBindlessUniformTexture(FlowMap);
			float2 flowSample = SafeSample(flowTexture, tc).wy;
			float3 fm = DecodeCompressedNormal(flowSample);
			tex = UVFlowMap(baseColorTexture, fm, FlowPhase, FlowScale, tc);
		#endif
	}

	#if defined(ALPHA_TEX)
		if (DYNAMIC_CONDITION(ALPHA_TEX, ParticleFlags & dpf_AlphaTex))
			tex = float4(1.0, 1.0, 1.0, tex.x);
	#endif

	float4 color = tex * INTERP(col);
	#ifdef __USE_DIFFUSE_DESAT
		color.xyz = LightModelDesatBaseColor(color.xyz);
	#endif
	
	#if defined(DISTORTION)
		if (DYNAMIC_CONDITION(DISTORTION, ParticleFlags & dpf_Distortion) && DYNAMIC_CONDITION(DISTORTION_MAP, !IsEmptyBindlessHandle(DistortionMap))) {
			float2 distortion_tc = screen_tc + dm.xy * DistortionScale;
			float dist_linear_depth =  SampleSceneLinearDepth(DepthMap, distortion_tc, PointClampPS);
			if(INTERP(depth) > dist_linear_depth)
			{
				distortion_tc = screen_tc;
			}
			color.xyz = tex2D( SceneCopyMap, distortion_tc, LinearRepeatPS ).xyz;
		}
	#endif

	if (DYNAMIC_CONDITION(NORMAL_MAP, !IsEmptyBindlessHandle(NormalMap))) {
		#if defined(PARTICLE_LIGHTING)
			#if defined(DECAL)
				float3x3 PLocalToWorld = float3x3(
					INTERP(tcol1).xyz,
					INTERP(tcol2).xyz,
					INTERP(tcol3).xyz
				);
			
				float3 local_geometry_normal = TRANSFORM3(fragment_material_data.geometry_normal, Transpose(PLocalToWorld));
				nm = CorrectNormalOnSurface(local_geometry_normal, nm);
			#else
				float3 PLocalToWorld1 = INTERP(PLocalToWorld1).xyz;
				float3 PLocalToWorld3 = INTERP(PLocalToWorld3).xyz;
				float3x3 PLocalToWorld = Transpose(float3x3(
					PLocalToWorld1,
					normalize(cross(PLocalToWorld3, PLocalToWorld1)) * INTERP(PLocalToWorld1).w, // should be TxN, but v axis is -y
					PLocalToWorld3
				));
			#endif

			MaterialData material_data;
			InitializeMaterialData(material_data);
			material_data.normal = normalize(TRANSFORM3(nm, PLocalToWorld));
			material_data.geometry_normal = material_data.normal;
			material_data.is_exterior = is_exterior;
			material_data.base_color.xyz = lerp(color.xyz, UnpackBGRA(FrostColor).xyz, MaterialIce);
			// ----------------- TODO: Move to CPU -----------------
			material_data.roughness = lerp(MaterialRoughness, GetFrostMaterialRoughness(), MaterialIce);
			SetMetallic(material_data, lerp(MaterialMetallic, GetFrostMaterialMetallic(), MaterialIce));
			DEBUG(material_data, material_data);
			// -----------------------------------------------------
			material_data.diffuse_color.xyz = getDiffuseColor(material_data.base_color.xyz, GetMetallic(material_data));
			material_data.diffuse_wrap = LightSoftness;
			material_data.specular_color.xyz = getSpecularColor(material_data.base_color.xyz, GetMetallic(material_data));

			const float3 ws_nn_view = INTERP(wpos) - EyePosWorld;

			FragmentData fragment_data;
			InitializeFragmentData(fragment_data);
			fragment_data.wpos = INTERP(wpos);
			fragment_data.view = normalize(ws_nn_view);

			float sun_shadow = 1.0f;
			if (DYNAMIC_CONDITION(SHADOW, ParticleFlags & dpf_ReceiveShadow))
				sun_shadow = GetShadow(INTERP(wpos), length(ws_nn_view), material_data.depth_displacement);
			
			const ShadingData shading = GetShadingData(fragment_data, material_data.normal);
			ComputeEnvLight(fragment_data.diffuse, fragment_data.specular, material_data, shading.NoV, shading.R, is_exterior);
			ComputeDiskLights(fragment_data, material_data, shading, sun_shadow);
			const bool light_shadows_enabled = DYNAMIC_CONDITION(SHADOW, ParticleFlags & dpf_ReceiveShadow) && (EnabledFeatures & LIGHT_SHADOWS_ENABLED) != 0;
			fragment_data.lights = ComputeLights(INTERP(wpos), -fragment_data.view, shading.R, cluster, material_data, light_shadows_enabled);
			DEBUG(fragment_data, fragment_data);
			color.xyz = fragment_data.diffuse + fragment_data.lights;
			if (DYNAMIC_CONDITION(SPECULAR, ParticleFlags & dpf_Specular))
				color.xyz += fragment_data.specular;
			color.xyz += INTERP(emissive) * material_data.base_color.xyz;
		#endif
	} else {
		color.xyz += INTERP(emissive) * color.xyz;
	}

	const TVolumetricFog volumetric_fog = GetVolumetricFog(FRAG_POS, LinearizeDepth(VERT_POS.z));

	if (!DYNAMIC_IS_BLENDING(Additive, GetParticleBlendType()) && !DYNAMIC_IS_BLENDING(AdditiveLight, GetParticleBlendType())) {
		color.xyz = ApplyFogAtmosphere(color.xyz, volumetric_fog, INTERP(aerial_perspective).Scattering, INTERP(aerial_perspective).Extinction);
	}

	#if defined(SOFT)
		if (DYNAMIC_CONDITION(SOFT, ParticleFlags & dpf_Soft)) {
			float smooth_alpha = SampleCurve(FarSoftnessCurve, saturate((linear_depth - INTERP(depth)) * FarSoftnessDistance )) ;
			smooth_alpha *= SampleCurve(NearSoftnessCurve, saturate(INTERP(depth) * NearSoftnessDistance )) ;
			smooth_alpha *= SampleCurve(NoVSoftnessCurve, abs(INTERP(NoV)));

			if (DYNAMIC_IS_BLENDING(Additive, GetParticleBlendType()) || DYNAMIC_IS_BLENDING(AdditiveLight, GetParticleBlendType()))
				color.xyz *= smooth_alpha;
			else
				color.w *= smooth_alpha;
		}
	#endif

	alpha *= color.w;

	if (AlphaTestSoftness > 0.0f) {
		float dissolve = smoothstep(INTERP(alpha_test), INTERP(alpha_test) + AlphaTestSoftness, alpha);
		color.w *= dissolve;
		if (dissolve <= 0.0f)
			DISCARD;
	} else if (alpha < INTERP(alpha_test))
		DISCARD;

	if (DYNAMIC_IS_BLENDING(Additive, GetParticleBlendType()) || DYNAMIC_IS_BLENDING(AdditiveLight, GetParticleBlendType()) || DYNAMIC_IS_BLENDING(Premultiplied, GetParticleBlendType())) {
		color.xyz *= color.w;
		if (DYNAMIC_IS_BLENDING(Additive, GetParticleBlendType()) || DYNAMIC_IS_BLENDING(AdditiveLight, GetParticleBlendType())) {
			color.xyz *= INTERP(aerial_perspective).Extinction;
			color.xyz *= volumetric_fog.Transmittance;
			color.xyz *= LMParticleExposure;
		}
	}

	if (DYNAMIC_IS_BLENDING(Exposed, GetParticleBlendType())) {
		color.xyz *= pow(2, ParticleBlendExposure / 1000);
		// color.xyz = FOG_APPLY( color.xyz, INTERP(fog) );
	}

	FRAG_OUT(main) = color;
	MeshDebugOverrideMainSceneColor(FRAG_OUT(main));

#if defined(MOTION_DATA)
	FRAG_OUT(reactive_mask) = gvec4(color.a);
#endif
END_FRAG_SHADER

#ifdef RENDER_STATE
#if defined(DECAL)
	FRONT_FACE = CW;
	CULL = Front;

	DEPTH = True;
	DEPTH_FUNC = D_FUNC_INV;

	STENCIL = True;
	STENCIL_READ_MASK = 0x0E;
	STENCIL_WRITE_MASK = 0x00;
	STENCIL_FUNC = GreaterOrEqual;
	STENCIL_PASS = Keep;
	STENCIL_DFAIL = Keep;
#else
	STENCIL = False;
#endif

	DEPTH_WRITE = False;

	WRITE_MASK_RT0 = 7;

#if defined(MOTION_DATA)
	JOIN(BLEND_RT, REACTIVE_MASK_SLOT) = True;
	JOIN(BLEND_SRC_RT, REACTIVE_MASK_SLOT) = One;
	JOIN(BLEND_DST_RT, REACTIVE_MASK_SLOT) = One;
	JOIN(BLEND_FUNC_RT, REACTIVE_MASK_SLOT) = Add;
#endif

	SLOTS_LAYOUT = ForwardObject;
	WIREFRAME_CLASS = Particle;
#endif