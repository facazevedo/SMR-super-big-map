"""The shipped globe shaders match the installed games (run after every game update):
1. GlobeShaders/PlanetObject.fx (1.1.1) is exactly what tests/tools/make_sbm_planet.py makes from the
   1.1.1 game's PlanetObject.fx (Packs/Shaders.fpk), and ShadersNda/PlanetObject.fx is what it makes
   from Steam 1.2's (a different, bindless source); a changed original fails the generator's asserted
   edits or this comparison.
2. Each build's cache misses name exactly that game's precompiled PlanetObject.fx programs in
   Packs/ShaderCached3d12.fpk -- the entries whose blob holds its uniform name PlanetVegetation:
   GlobeShaderCache/ and CACHE_ENTRIES for 1.1.1, the zero-byte entries of ShaderCacheNda/ and
   CACHE_ENTRIES_NDA for Steam 1.2 (Code/sbm_globe_shader.lua). A missed entry would let the game's
   program draw the globe.
A game that is not installed is skipped.

  python -I tests/compatibility/globe_shader_source_test.py [<1.1.1 game folder> [<Steam 1.2 game folder>]]
"""
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GAME_111 = sys.argv[1] if len(sys.argv) > 1 else r"C:\Games\Surviving Mars Relaunched"
GAME_12 = sys.argv[2] if len(sys.argv) > 2 else r"C:\Program Files (x86)\Steam\steamapps\common\Project Spark"
sys.path.insert(0, os.path.join(ROOT, "tests", "tools"))
import fpk_pack  # noqa: E402


def listed_entries(src, name):
    body = re.search(r"GlobeShader\.%s = \{(.*?)\}" % re.escape(name), src, re.S)
    assert body, name + " missing from sbm_globe_shader.lua"
    return set(re.findall(r'"(\d{6,})"', body.group(1)))


def planet_programs(cache_pack):
    data = open(cache_pack, "rb").read()
    found = set()
    for name, offset, _ in fpk_pack.entries(data):
        try:
            blob = fpk_pack.read(data, offset)
        except ValueError:
            continue
        if b"PlanetVegetation" in blob:
            found.add(name)
    return found


def check_build(game, label, shipped_shader, cache_folder, list_name, complete_cache):
    shaders = os.path.join(game, "Packs", "Shaders.fpk")
    cache = os.path.join(game, "Packs", "ShaderCached3d12.fpk")
    if not os.path.exists(shaders) or not os.path.exists(cache):
        print("globe shader source %s: SKIPPED (no game at %s)" % (label, game))
        return 0
    checks = 0
    norm = lambda b: b.replace(b"\r\n", b"\n")
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tests", "tools", "make_sbm_planet.py"),
                        "--from-pack", shaders, tmp], check=True, capture_output=True)
        made = open(os.path.join(tmp, "PlanetObject.fx"), "rb").read()
    shipped = open(os.path.join(ROOT, shipped_shader), "rb").read()
    assert norm(made) == norm(shipped), "%s differs from the generator's output for %s" % (shipped_shader, label)
    checks += 1
    found = planet_programs(cache)
    src = open(os.path.join(ROOT, "Code", "sbm_globe_shader.lua"), encoding="utf-8").read()
    listed = listed_entries(src, list_name)
    folder = os.path.join(ROOT, cache_folder)
    if complete_cache:
        # The complete payload: every program is present, and exactly the globe's and the reflection
        # chain's are zero-byte misses.
        misses = {n for n in os.listdir(folder) if n.isdigit() and os.path.getsize(os.path.join(folder, n)) == 0}
        assert found and found <= misses, "%s: the game's PlanetObject.fx programs %s are not all misses" % (label, sorted(found - misses))
    else:
        misses = set(os.listdir(folder))
        assert found and found == misses, "%s %s != the game's PlanetObject.fx programs %s" % (cache_folder, sorted(misses), sorted(found))
        for name in misses:
            assert os.path.getsize(os.path.join(folder, name)) == 0, name + " is not empty"
    checks += 1
    assert listed == found, "%s %s != the game's %s" % (list_name, sorted(listed), sorted(found))
    checks += 1
    print("globe shader source %s: %d checks passed (%d PlanetObject.fx programs in the game's cache)" % (label, checks, len(found)))
    return checks


def main():
    assert sorted(os.listdir(os.path.join(ROOT, "GlobeShaders"))) == ["PlanetObject.fx"], "only PlanetObject.fx is shipped"
    check_build(GAME_111, "1.1.1", os.path.join("GlobeShaders", "PlanetObject.fx"), "GlobeShaderCache", "CACHE_ENTRIES", False)
    check_build(GAME_12, "Steam 1.2", os.path.join("ShadersNda", "PlanetObject.fx"), "ShaderCacheNda", "CACHE_ENTRIES_NDA", True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
