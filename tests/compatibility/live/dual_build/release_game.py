"""A suite game on a release executable, driven through lua/bridge.lua instead of the debugger.

ReleaseGame has the interface run.py uses on Game (start, run, run_file, state, wait, screenshot,
stop, log_text, process), so every job runs unchanged on:
    nda   -> the Steam nda_server release Mars.exe (app 3215050), as players run it
    local -> C:/Games/Surviving Mars Relaunched/Mars.exe (1.1.1.405907), as players run it
The game starts with no DLC (lua/no_dlc.lua) and exactly the given mod folders, from the same
per-process user-config.lua project hook the harness uses; nothing in the installation, the
account's DLC or the shared mod list changes. The release build is release-equivalent by itself,
so the debugging build's release hooks are not installed.
"""
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from game import BOOT, LUA, Game, GameError, lua_literal, render

HERE = Path(__file__).resolve().parent
LOCAL_RELEASE_EXE = Path("C:/Games/Surviving Mars Relaunched/Mars.exe")
# The release executable has no debugger: the boot probe reads the real globals directly.
RELEASE_BOOT = BOOT.replace("local G = debug.getregistry()[2]", "local G = _G")
assert RELEASE_BOOT != BOOT


def hook_text(dir_path, loader=None, gather=None):
    """The project hook: no DLC, then the 405907 mod folders (gather) and the bridge."""
    import launch
    parts = [launch.NO_DLC.read_text(encoding="utf-8")]
    if gather:
        parts.append(launch.gather_hook(gather))
    params = {"dir": Path(dir_path).as_posix(), "loader": Path(loader).as_posix() if loader else False}
    parts.append(f"do\nlocal P = {lua_literal(params)}\n" + (LUA / "bridge.lua").read_text(encoding="utf-8") + "\nend\n")
    return "\n".join(parts)


class ReleaseGame(Game):
    release = True

    def __init__(self, harness, build, instance, specs, work, log=print):
        super().__init__(harness, build, instance, specs, work, log)
        self.dir = (self.work / f"{instance}.bridge").resolve()
        self.n = 0
        self.proc = None
        self.info = None

    # Launch -----------------------------------------------------------------------------------

    def _environment(self):
        sys.path.insert(0, str(self.harness))
        import cli  # noqa: E402
        import instances  # noqa: E402
        import launch  # noqa: E402
        import project as project_mod  # noqa: E402
        import test_audio  # noqa: E402
        ids, folders = launch.parse_specs(self.specs, project_mod.read_mod_id)
        instances.ensure_boot_hook()
        test_audio.ensure_master_volume_zero()  # owner rule: every game test runs muted
        projects = list(zip(ids, folders))
        hook = (self.work / f"{self.instance}.release_hook.lua").resolve()
        if self.build == "nda":
            import steam_install  # noqa: E402
            installed = steam_install.find_build()
            exe = installed.exe.with_name("Mars.exe")
            # The current game shipped on Steam's public branch (2026-12-09); nda_server preceded it.
            # Steam's "1.1.1" branch (Lua 406343) is the legacy game some players still run.
            if installed.branch not in ("public", "nda_server", "1.1.1") or not exe.is_file():
                raise GameError("Steam must have the current game's release executable installed "
                                f"(branch {installed.branch!r})")
            hook.write_text(hook_text(self.dir, loader=self.harness / "lua" / "boot_mod_projects.lua"),
                            encoding="utf-8")
            env = instances.boot_env(os.environ, guard_path=cli.MODS_GUARD_LUA, projects=projects,
                                     project_hook=hook)
            env.update(SteamAppId=steam_install.APP_ID, SteamGameId=steam_install.APP_ID)
            build_id = f"Steam {installed.branch} build {installed.build_id}"
        else:
            exe = LOCAL_RELEASE_EXE
            if not exe.is_file():
                raise GameError(f"{exe} is missing")
            hook.write_text(hook_text(self.dir, gather=folders), encoding="utf-8")
            env = instances.boot_env(os.environ, mods=ids, guard_path=cli.MODS_GUARD_LUA, projects=projects,
                                     project_hook=hook)
            # The profile may carry a "Run as administrator" compatibility flag for this Mars.exe
            # (its manifest asks for normal rights). Start this one process without it; the
            # player's setting is not changed.
            env["__COMPAT_LAYER"] = "RunAsInvoker"
            build_id = "1.1.1.405907"
        return cli, exe, env, build_id

    def start(self):
        self.work.mkdir(parents=True, exist_ok=True)
        if self.dir.exists():
            for f in self.dir.iterdir():
                f.unlink()
        self.dir.mkdir(parents=True, exist_ok=True)
        cli, exe, env, build_id = self._environment()
        self.started_log = str((self.work / f"{self.instance}.stdout.log").resolve())
        self.proc, _ = cli.spawn_detached([str(exe), "-nointro", "-stdout", "-hidden"], self.started_log,
                                          cwd=exe.parent, env=env)
        self.info = {"exe": str(exe), "build": build_id, "pid": self.proc.pid, "log": self.started_log}
        self.log(f"{self.instance}: release {exe.name} pid {self.proc.pid} ({build_id})")
        ready = self.dir / "ready.json"
        deadline = time.monotonic() + 300
        while not ready.exists():
            if self.proc.poll() is not None:
                raise GameError(f"Mars.exe exited during boot ({self.proc.returncode}); see {self.started_log}")
            if time.monotonic() > deadline:
                raise GameError(f"the release game did not reach the main menu; see {self.started_log}")
            time.sleep(1)
        self.info["ready"] = self._read(ready)
        return self.boot()

    def boot(self):
        return self.state(RELEASE_BOOT, timeout=25)

    # Commands ---------------------------------------------------------------------------------

    @staticmethod
    def _read(path):
        for _ in range(20):
            try:
                return json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                time.sleep(0.1)
        raise GameError(f"unreadable bridge result {path}")

    def _command(self, kind, source, timeout):
        if self.proc is None or self.proc.poll() is not None:
            raise GameError("the release game is not running")
        self.n += 1
        n = self.n
        tmp = self.dir / f"{kind}_{n}.part"
        tmp.write_text(source, encoding="utf-8")
        os.replace(tmp, self.dir / f"{kind}_{n}.lua")
        result = self.dir / f"res_{n}.json"
        deadline = time.monotonic() + timeout
        while not result.exists():
            if self.proc.poll() is not None:
                raise GameError(f"the release game exited ({self.proc.returncode})")
            if time.monotonic() > deadline:
                # The bridge runs commands in order: a stuck command blocks the ones after it.
                raise GameError(f"command {n} timed out after {timeout}s")
            time.sleep(0.1)
        value = self._read(result)
        if not value.get("ok"):
            raise GameError(f"lua error: {value.get('error')}")
        return value.get("value")

    def state(self, expr, timeout=15):
        return self._command("eval", f"return ({expr})\n", timeout)

    def run_file(self, path):
        self._command("cmd", f"return dofile({json.dumps(Path(path).resolve().as_posix())})\n", 95)
        return ""

    def run(self, name, params=None):
        self.scripts += 1
        path = self.work / f"{self.instance}.{self.scripts:02d}.{name}"
        path.write_text(render(name, params), encoding="utf-8")
        return self.run_file(path)

    def screenshot(self, path):
        path = Path(path).resolve()
        path.unlink(missing_ok=True)
        err = self._command("cmd", f"return WaitCaptureScreenshot({json.dumps(path.as_posix())}, {{}}) or false\n", 75)
        if err:
            raise GameError(f"screenshot failed: {err}")
        deadline = time.monotonic() + 30
        while not path.exists() and time.monotonic() < deadline:
            time.sleep(0.2)
        return path

    def stop(self):
        if self.proc is None or self.proc.poll() is not None:
            return
        self.n += 1
        tmp = self.dir / f"cmd_{self.n}.part"
        tmp.write_text("quit()\n", encoding="utf-8")
        os.replace(tmp, self.dir / f"cmd_{self.n}.lua")
        try:
            self.proc.wait(90)
        except subprocess.TimeoutExpired:
            subprocess.run(["taskkill", "/PID", str(self.proc.pid), "/T", "/F"], capture_output=True)
            self.proc.wait(30)
        self.info["exit_code"] = self.proc.returncode

    def process(self):
        return self.info
