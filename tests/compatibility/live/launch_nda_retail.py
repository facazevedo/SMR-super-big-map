"""Start Steam's installed nda_server retail executable with smr-harness's process launcher."""

import argparse
import subprocess
import sys
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("harness", type=Path, help="path to the smr-harness checkout")
    parser.add_argument("log", type=Path, help="new stdout log for this launch")
    args = parser.parse_args()
    harness = args.harness.resolve()
    if not (harness / "smr.cmd").is_file():
        parser.error("harness must contain smr.cmd")
    sys.path.insert(0, str(harness))
    from cli import spawn_detached
    from steam_install import find_build

    try:
        installed = find_build()
        exe = installed.exe.with_name("Mars.exe")
        if installed.branch != "nda_server" or not exe.is_file():
            parser.error("Steam must have the nda_server retail executable installed")
        with args.log.open("xb"):
            pass
        process, _ = spawn_detached([str(exe), "-nointro", "-stdout"], args.log, cwd=exe.parent)
    except OSError as exc:
        parser.exit(2, f"retail launch failed: {exc}\n")
    print(f"Steam {installed.branch} build {installed.build_id}, retail PID {process.pid}", flush=True)
    try:
        status = process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        print(f"Retail process is running. Engine output is in {args.log.resolve()}")
        return 0
    parser.exit(3, f"Retail process exited during startup with code {status}. See {args.log.resolve()}\n")


if __name__ == "__main__":
    raise SystemExit(main())
