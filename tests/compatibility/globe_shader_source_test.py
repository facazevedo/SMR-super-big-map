"""The shipped GlobeShaders/SbmPlanet.fx is exactly what tests/tools/make_sbm_planet.py makes from the
installed game's PlanetObject.fx (Packs/Shaders.fpk). A game update that changes the original makes
the generator's asserted edits fail, or this comparison differ: regenerate, re-check live, ship.

  python -I tests/compatibility/globe_shader_source_test.py [<game folder>]
"""
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GAME = sys.argv[1] if len(sys.argv) > 1 else r"C:\Games\Surviving Mars Relaunched"
PACK = os.path.join(GAME, "Packs", "Shaders.fpk")


def main():
    if not os.path.exists(PACK):
        print("globe shader source: SKIPPED (no game at %s)" % GAME)
        return 0
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "SbmPlanet.fx")
        subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tests", "tools", "make_sbm_planet.py"),
                        "--from-pack", PACK, out], check=True, capture_output=True)
        made = open(out, "rb").read()
    shipped = open(os.path.join(ROOT, "GlobeShaders", "SbmPlanet.fx"), "rb").read()
    norm = lambda b: b.replace(b"\r\n", b"\n")
    assert norm(made) == norm(shipped), "GlobeShaders/SbmPlanet.fx differs from the generator's output"
    print("globe shader source: 1 check passed (%d bytes, generated from %s)" % (len(made), PACK))
    return 0


if __name__ == "__main__":
    sys.exit(main())
