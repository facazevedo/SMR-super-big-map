"""The shipped globe shader matches the installed game (run after every game update):
1. GlobeShaders/PlanetObject.fx is exactly what tests/tools/make_sbm_planet.py makes from the game's
   PlanetObject.fx (Packs/Shaders.fpk); a changed original fails the generator's asserted edits or
   this comparison.
2. GlobeShaderCache/ (and Code/sbm_globe_shader.lua CACHE_ENTRIES) name exactly the game's precompiled
   PlanetObject.fx programs in Packs/ShaderCached3d12.fpk -- the entries whose blob holds its uniform
   name PlanetVegetation. A missed entry would let the game's program draw the globe.

  python -I tests/compatibility/globe_shader_source_test.py [<game folder>]
"""
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GAME = sys.argv[1] if len(sys.argv) > 1 else r"C:\Games\Surviving Mars Relaunched"
SHADERS = os.path.join(GAME, "Packs", "Shaders.fpk")
CACHE = os.path.join(GAME, "Packs", "ShaderCached3d12.fpk")
sys.path.insert(0, os.path.join(ROOT, "tests", "tools"))
import fpk_pack  # noqa: E402


def main():
    if not os.path.exists(SHADERS) or not os.path.exists(CACHE):
        print("globe shader source: SKIPPED (no game at %s)" % GAME)
        return 0
    checks = 0
    norm = lambda b: b.replace(b"\r\n", b"\n")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tests", "tools", "make_sbm_planet.py"),
                        "--from-pack", SHADERS, tmp], check=True, capture_output=True)
        made = open(os.path.join(tmp, "PlanetObject.fx"), "rb").read()
    shipped = open(os.path.join(ROOT, "GlobeShaders", "PlanetObject.fx"), "rb").read()
    assert norm(made) == norm(shipped), "GlobeShaders/PlanetObject.fx differs from the generator's output"
    checks += 1
    assert sorted(os.listdir(os.path.join(ROOT, "GlobeShaders"))) == ["PlanetObject.fx"], "only PlanetObject.fx is shipped"
    checks += 1

    data = open(CACHE, "rb").read()
    found = set()
    for name, offset, _ in fpk_pack.entries(data):
        try:
            blob = fpk_pack.read(data, offset)
        except ValueError:
            continue
        if b"PlanetVegetation" in blob:
            found.add(name)
    folder = set(os.listdir(os.path.join(ROOT, "GlobeShaderCache")))
    src = open(os.path.join(ROOT, "Code", "sbm_globe_shader.lua"), encoding="utf-8").read()
    listed = set(re.findall(r'"(\d{6,})"', src[src.index("GlobeShader.CACHE_ENTRIES"):]))
    assert found and found == folder, "GlobeShaderCache %s != the game's PlanetObject.fx programs %s" % (sorted(folder), sorted(found))
    checks += 1
    assert listed == found, "CACHE_ENTRIES %s != the game's %s" % (sorted(listed), sorted(found))
    checks += 1
    for name in folder:
        assert os.path.getsize(os.path.join(ROOT, "GlobeShaderCache", name)) == 0, name + " is not empty"
    checks += 1
    print("globe shader source: %d checks passed (%d PlanetObject.fx programs in the game's cache)" % (checks, len(found)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
