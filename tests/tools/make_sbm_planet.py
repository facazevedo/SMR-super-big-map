"""Build GlobeShaders/SbmPlanet.fx from the game's PlanetObject.fx (Packs/Shaders.fpk) by exact edits.

  python -I tests/tools/make_sbm_planet.py <PlanetObject.fx> GlobeShaders/SbmPlanet.fx
  python -I tests/tools/make_sbm_planet.py --from-pack "<game>/Packs/Shaders.fpk" GlobeShaders/SbmPlanet.fx

Every edit asserts its exact match, so a game update that changes the shader fails loudly.
"""
import sys

if sys.argv[1] == '--from-pack':
    import os
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import fpk_pack
    data = open(sys.argv[2], 'rb').read()
    src = next(fpk_pack.read(data, off) for name, off, _ in fpk_pack.entries(data) if name == 'PlanetObject.fx').decode('utf-8')
    sys.argv = [sys.argv[0], None, sys.argv[3]]
else:
    src = open(sys.argv[1], 'rb').read().decode('utf-8')
crlf = '\r\n' in src
s = src.replace('\r\n', '\n')

def rep(a, b, count=1):
    global s
    n = s.count(a)
    assert n == count, (a[:80], n)
    s = s.replace(a, b)

header = '''// Super Big Map -- the overview's Mars globe. A copy of the game's PlanetObject.fx (Packs/Shaders.fpk)
// with its own sun: the globe is lit from SbmSun (xyz: the direction the light travels, w: intensity
// scale of the scene's key light) instead of the scene's light, so the map keeps the game's light
// while the globe shows the sun the mod places (Background: Rotating Mars / Static Mars). The
// atmosphere glow follows the globe's own centre and radius (SbmGlobe, metres) instead of the colony
// screen's fixed planet at (0, 0, 300); SbmLook.x scales that glow and SbmLook.y the scene's ambient
// light, SbmLook.z the output alpha (the cloud layer's opacity). The scene lightmodel's base-colour desaturation is not applied (the colony screen's lightmodel
// has none). Everything else, the terraforming inputs included, is the game's shader unchanged.
'''
s = header + s

rep('''	DECL_UNIFORM(float, PlanetAtmosphere) \\
''', '''	DECL_UNIFORM(float, PlanetAtmosphere) \\
	DECL_UNIFORM(float4, SbmSun) \\
	DECL_UNIFORM(float4, SbmGlobe) \\
	DECL_UNIFORM(float4, SbmLook) \\
''')

rep('''	ComputeEnvLight(fragmentData.diffuse, fragmentData.specular, material_data, shading.NoV, shading.R);
	ComputeDiskLight(fragmentData.diffuse, fragmentData.specular, SceneLights[0], material_data, -fragmentData.view, shading.R, broadcast3(SceneLights[0].Intensity), 1.0f);''',
'''	DiskLightParams sbm_sun = SceneLights[0];
	sbm_sun.DirWorld.xyz = normalize(SbmSun.xyz);

	// The scene's ambient (environment) light, scaled by SbmLook.y, so the globe's night side is dark.
	float3 sbm_env_diffuse = 0, sbm_env_specular = 0;
	ComputeEnvLight(sbm_env_diffuse, sbm_env_specular, material_data, shading.NoV, shading.R);
	fragmentData.diffuse += sbm_env_diffuse * SbmLook.y;
	fragmentData.specular += sbm_env_specular * SbmLook.y;
	ComputeDiskLight(fragmentData.diffuse, fragmentData.specular, sbm_sun, material_data, -fragmentData.view, shading.R, broadcast3(SceneLights[0].Intensity * SbmSun.w), 1.0f);''')

rep('''	float dotNL = max(0, pow(3, dot(material_data.normal, SceneLights[0].DirWorld.xyz)) - 1);''',
    '''	float dotNL = max(0, pow(3, dot(material_data.normal, sbm_sun.DirWorld.xyz)) - 1);''')

rep('''	const float3 skyV = ComputePlanetV(float3(0.0f, 0.0f, 300.0f), fragmentData.view);
	fragmentData.color += PlanetSurfaceSunlight(skyV, material_data.normal);''',
'''	const float3 skyV = SbmComputePlanetV(SbmGlobe.xyz, SbmGlobe.w, fragmentData.view);
	fragmentData.color += SbmPlanetSurfaceSunlight(skyV, material_data.normal, sbm_sun.DirWorld.xyz) * SbmSun.w * SbmLook.x;''')

# The glow helpers, generalised from PlanetAtmosphere.fh (the game's are fixed to a 10 m planet
# and to the scene's atmosphere light).
rep('''#include "PlanetAtmosphere.fh"
''', '''#include "PlanetAtmosphere.fh"

float3 SbmComputePlanetV(float3 planet_pos, float planet_radius, float3 V)
{
	float3 planet_offset = EyePosWorld.xyz - planet_pos + V * dot(planet_pos - EyePosWorld.xyz, V);
	float3 Oz = normalize(EyePosWorld.xyz - planet_pos);
	float3 Oy = normalize(cross(Oz, float3(1.0f, 0.0f, 0.0f)));
	float3 Ox = cross(Oy, Oz);
	float2 phi = normalize(float2(dot(planet_offset, Ox), dot(planet_offset, Oy)));

	float theta = clamp((length(planet_offset) + planet_radius) / (2.0f * planet_radius) - 1.0f, -1.0f, 1.0f) * PI_2;
	return float3(
		cos(theta) * phi.x,
		cos(theta) * phi.y,
		sin(theta)
	);
}

float3 SbmPlanetSurfaceSunlight(float3 skyV, float3 normal, float3 light_dir)
{
	float bfactor = max(0, skyV.z + 0.5);
	float3 sky = sky_light(skyV, -light_dir);
	bfactor *= max(0, dot(normal, -light_dir));
	return sky * bfactor;
}
''')

# The scene's lightmodel desaturates base colours (TheMartian lightmodels: BaseColorDesat 200), which
# turned the globe pale pink; the colony screen's own lightmodel does not. The globe keeps its colours.
rep('''	material_data.base_color.xyz = LightModelDesatBaseColor(material_data.base_color.xyz);
''', '''	// Super Big Map: no LightModelDesatBaseColor -- the globe keeps the colony screen's colours.
''')

# The cloud layer (the PlanetClouds entity, blended) fades with the colony's atmosphere: SbmLook.z
# scales the output alpha (1 for the planet itself, which is opaque).
rep('''	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w);''',
    '''	FRAG_OUT(main) = float4(fragmentData.color, material_data.base_color.w * SbmLook.z);''')

assert 'SceneLights[0].DirWorld' not in s
out = s.replace('\n', '\r\n') if crlf else s
open(sys.argv[2], 'wb').write(out.encode('utf-8'))
print('wrote', sys.argv[2], len(out))
