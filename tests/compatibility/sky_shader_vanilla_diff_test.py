"""Surface sky clamp vs the installed game (Python 3.14+, stdlib only).

1. The shipped Shaders/AtmosphereSimulation.fx and AtmosphereComposition.fx differ from the game's
   own sources (Packs/Shaders.fpk) only by Super Big Map lines: every added line names Sbm/sbm or is a
   "Super Big Map" comment, and the removed lines are exactly the ones the clamp replaces.
2. The compiled cache (Packs/ShaderCached3d12.fpk) still maps those passes to exactly the four
   zero-byte bypass entries the mod ships. A game update that changes either fails here.

Skips (exit 0 with a note) when the game install is not present.
  python tests/compatibility/sky_shader_vanilla_diff_test.py [game_dir]
"""
import difflib
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tests", "tools"))
import fpk_pack  # noqa: E402

GAME = sys.argv[1] if len(sys.argv) > 1 else r"C:\Games\Surviving Mars Relaunched"
REMOVED = {
    "AtmosphereSimulation.fx": {
        "void UvToSkyViewLutParams(out float viewZenithCosAngle, out float lightViewAzimuth, in float2 uv)",
        "\tconst float Beta = PI - ZenithHorizonAngle;",
        "\t\tviewZenithCosAngle = cos(ZenithHorizonAngle * coord);",
        "\t\tviewZenithCosAngle = cos(ZenithHorizonAngle + Beta * coord);",
        "\tUvToSkyViewLutParams(viewZenithCosAngle, lightViewAzimuth, INTERP(uv));",
        "\tfloat3 worldPos = float3(0.0f, 0.0f, ViewHeight);",
    },
    "AtmosphereComposition.fx": {"\tconst float3 worldPos = EyePosPlanet;"},
}
BYPASS = {
    "ZenithHorizonAngle": {"7003116654577829687", "7716526984114252879"},
    "SkyViewLUT texture": {"17836508755300661608", "355326932090614594"},
}
checks = 0


def check(ok, message):
    global checks
    if not ok:
        raise AssertionError(message)
    checks += 1


def main():
    shaders_pack = os.path.join(GAME, "Packs", "Shaders.fpk")
    cache_pack = os.path.join(GAME, "Packs", "ShaderCached3d12.fpk")
    if not (os.path.exists(shaders_pack) and os.path.exists(cache_pack)):
        print("sky shader vanilla diff: SKIPPED (no game install at %s)" % GAME)
        return
    data = open(shaders_pack, "rb").read()
    vanilla = {name: off for name, off, _ in fpk_pack.entries(data)}
    for name, allowed in REMOVED.items():
        check(name in vanilla, "game has no Shaders/" + name)
        old = fpk_pack.read(data, vanilla[name]).decode("utf-8").replace("\r\n", "\n").split("\n")
        new = open(os.path.join(ROOT, "Shaders", name), encoding="utf-8", newline="").read().split("\n")
        removed, added = set(), []
        for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
            if tag == "equal":
                continue
            removed.update(old[i1:i2])
            added.extend(new[j1:j2])
        check(removed == allowed, "%s: unexpected vanilla lines changed: %s" % (name, sorted(removed ^ allowed)))
        for line in added:
            check(re.search(r"[Ss]bm|Super Big Map", line) or line.strip().startswith("//"),
                  "%s: added line is not Super Big Map's: %r" % (name, line))
        # The vanilla horizon formula the helper copies is still the game's lookup formula.
    common = fpk_pack.read(data, vanilla["AtmosphereCommon.fh"]).decode("utf-8")
    check("const float Vhorizon = sqrt(viewHeight * viewHeight - PlanetRadius * PlanetRadius);" in common
          and "const float zenithHorizonAngle = PI - beta;" in common, "lookup horizon formula changed")
    cache = open(cache_pack, "rb").read()
    found = {k: set() for k in BYPASS}
    for name, off, _ in fpk_pack.entries(cache):
        blob = fpk_pack.read(cache, off)
        if b"ZenithHorizonAngle" in blob:
            found["ZenithHorizonAngle"].add(name)
        if re.search(rb"SkyViewLUT(?!Handle)", blob):
            found["SkyViewLUT texture"].add(name)
    for k, want in BYPASS.items():
        check(found[k] == want, "%s cache entries changed: %s" % (k, sorted(found[k])))
        for key in want:
            path = os.path.join(ROOT, "ShaderCache", key)
            check(os.path.exists(path) and os.path.getsize(path) == 0, "bypass entry missing or not empty: " + key)
    print("sky shader vanilla diff: %d checks passed" % checks)


if __name__ == "__main__":
    main()
