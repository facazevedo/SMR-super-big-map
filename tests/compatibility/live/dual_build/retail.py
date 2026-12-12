"""Run Super Big Map in the Steam nda_server release executable (Mars.exe).

The release game has no debugger. It is started like a harness game: the harness boot hook
(%USERPROFILE%/user-config.lua) loads this suite's driver from SMR_BOOT_MOD_PROJECTS_LUA, which
loads the mod projects (no playset or profile change), runs the suite scripts at the main menu,
writes a JSON result and quits. Lua errors are read from the game's stdout log afterwards.
"""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from game import LUA, ROOT, TCL, lua_literal, render
from launch import NO_DLC


def launch_env(harness, projects, driver):
    sys.path.insert(0, str(harness))
    import cli  # noqa: E402
    import instances  # noqa: E402
    import steam_install  # noqa: E402
    import test_audio  # noqa: E402
    installed = steam_install.find_build()
    exe = installed.exe.with_name("Mars.exe")
    # The public 1.2 release since 2026-12-09; nda_server preceded it.
    if installed.branch not in ("public", "nda_server") or not exe.is_file():
        raise RuntimeError(f"Steam must have the 1.2 release executable installed (branch {installed.branch!r})")
    hook = instances.ensure_boot_hook()
    test_audio.ensure_master_volume_zero()  # owner rule: every game test runs muted
    env = instances.boot_env(os.environ, guard_path=cli.MODS_GUARD_LUA, projects=projects, project_hook=driver)
    env.update(SteamAppId=steam_install.APP_ID, SteamGameId=steam_install.APP_ID)
    return cli, exe, installed, hook, env


def run_release(harness, work, params, timeout=2400, log=print):
    """Start Mars.exe with the driver, wait for it to quit; returns (result, stdout text, info)."""
    harness, work = Path(harness), Path(work)
    work.mkdir(parents=True, exist_ok=True)
    result_path = work / "retail_result.json"
    result_path.unlink(missing_ok=True)
    scripts = {}
    for key, (name, script_params) in params["scripts"].items():
        path = work / f"retail.{key}.{name}"
        path.write_text(render(name, script_params), encoding="utf-8")
        scripts[key] = path.as_posix()
    shots = {name: (work / f"retail_{name}.png").as_posix() for name in ("complete", "vanilla", "restored")}
    for shot in shots.values():
        Path(shot).unlink(missing_ok=True)
    driver = work / "retail_driver.lua"
    # No DLC, as in every suite game (lua/no_dlc.lua), before the driver itself.
    driver.write_text(NO_DLC.read_text(encoding="utf-8") + "\n" + render("retail_driver.lua", {
        "loader": (harness / "lua" / "boot_mod_projects.lua").as_posix(), "result": result_path.as_posix(),
        "scripts": scripts, "shots": shots}), encoding="utf-8")
    cli, exe, installed, hook, env = launch_env(harness, [("SuperBigMap", ROOT), ("TCLoff7", TCL)], driver)
    stdout = work / f"retail-{time.strftime('%Y%m%d-%H%M%S')}.log"
    process, _ = cli.spawn_detached([str(exe), "-nointro", "-stdout", "-hidden"], stdout, cwd=exe.parent, env=env)
    info = {"exe": str(exe), "build_id": installed.build_id, "branch": installed.branch, "pid": process.pid,
            "stdout": str(stdout), "boot_hook": str(hook)}
    log(f"retail: Mars.exe pid {process.pid} (Steam {installed.branch} build {installed.build_id})")
    try:
        process.wait(timeout=timeout)
        info["exit_code"] = process.returncode
    except subprocess.TimeoutExpired:
        info["timed_out"] = True
        process.kill()
        process.wait(timeout=60)
    result = json.loads(result_path.read_text(encoding="utf-8")) if result_path.exists() else None
    info["shots"] = {k: v for k, v in shots.items() if Path(v).exists()}
    return result, stdout.read_text(encoding="utf-8", errors="replace") if stdout.exists() else "", info


__all__ = ["run_release", "lua_literal", "LUA"]
