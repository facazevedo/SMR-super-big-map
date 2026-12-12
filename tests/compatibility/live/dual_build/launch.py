"""Start one owned harness game with exactly the given mod folders.

usage: launch.py HARNESS nda|local INSTANCE SPEC [SPEC...]

SPEC is PATH (an unpacked project with metadata.lua) or ID=PATH (a workshop folder holding
ModContent.fpk, whose id cannot be read from a metadata.lua on disk).

nda   -> Steam app 3215050 (nda_server) MarsDebug.exe through the harness's --mod-project queue
         (its Mars.exe with SBM_DUAL_BUILD_RETAIL=1).
local -> C:/Games/Surviving Mars Relaunched/MarsDebug.exe (405907). Its mod manager has no
         project queue, so a GatherModDefFolders hook replaces the mod folders for this process
         only. The shared AppData Mods folder is never touched.

Every game starts with no DLC: the per-process boot hook (lua/no_dlc.lua) has the engine remove
each DLC before it loads. The game installation and the account's DLC are not changed.

Runs as its own process because it adjusts the harness's Python modules in memory (no harness
file is modified).
"""
import contextlib
import io
import json
import os
import sys
import tempfile
from pathlib import Path

LOCAL_EXE = "C:/Games/Surviving Mars Relaunched/MarsDebug.exe"


def parse_specs(specs, read_mod_id):
    ids, folders = [], []
    for spec in specs:
        mod_id, sep, path = spec.partition("=")
        if not sep:
            path = spec
            mod_id = read_mod_id(Path(path).resolve() / "metadata.lua")
        ids.append(mod_id)
        folders.append(Path(path).resolve())
    return ids, folders


def gather_hook(folders):
    """Lua for the 405907 GatherModDefFolders hook: exactly these folders, in order."""
    lines = ["OnMsg.GatherModDefFolders = function(folders)",
             "for i=#folders,1,-1 do folders[i]=nil end"]
    lines += [f'folders[{i}]={{source="additional",path={json.dumps(f.as_posix())}}}'
              for i, f in enumerate(folders, 1)]
    return "\n".join(lines + ["end", ""])


NO_DLC = Path(__file__).resolve().parent / "lua" / "no_dlc.lua"


def boot_hook(gather=None, chain=None):
    """The game's user-config.lua project hook: no DLC (lua/no_dlc.lua), then the 405907 mod
    folders (gather) or the harness's own project loader (chain)."""
    parts = [NO_DLC.read_text(encoding="utf-8")]
    if gather:
        parts.append(gather_hook(gather))
    if chain:
        parts.append(f"do local fn, err = loadfile({json.dumps(Path(chain).as_posix())})\n"
                     "if fn then fn() else print(\"dual build boot hook: \" .. tostring(err)) end end\n")
    return "\n".join(parts)


# A packed workshop mod loads from the ModContent.fpk inside its queued folder.
PACKED_CHECK = ('if mod.path ~= "SMRBootProjects/" .. mod.id .. "/"'
                ' and mod.path ~= "SMRBootProjects/" .. mod.id .. "/ModContent.fpk" then')


def accept_packed(expr):
    old = 'if mod.path ~= "SMRBootProjects/" .. mod.id .. "/" then'
    if old not in expr:
        raise RuntimeError("the harness boot-project check changed; update launch.py")
    return expr.replace(old, PACKED_CHECK)


def main(argv):
    harness, build, instance, *specs = argv
    sys.path.insert(0, harness)
    import cli  # noqa: E402
    import instances  # noqa: E402
    import project as project_mod  # noqa: E402

    ids, folders = parse_specs(specs, project_mod.read_mod_id)
    if build not in ("nda", "local") or not folders:
        raise SystemExit("usage: launch.py HARNESS nda|local INSTANCE SPEC [SPEC...]")
    by_path = {str(f): (i, f) for i, f in zip(ids, folders)}
    # The game reads the hook from its own working folder: always give it an absolute path.
    work = Path(os.environ.get("SBM_DUAL_BUILD_WORK") or tempfile.gettempdir()).resolve()
    work.mkdir(parents=True, exist_ok=True)
    hook = work / f"boot_hook_{instance}.lua"
    base = instances.boot_env
    if build == "nda":
        cli.resolve_boot_projects = lambda paths: [by_path[str(Path(p).resolve())] for p in paths]
        cli.BOOT_PROJECTS_EXPR = accept_packed(cli.BOOT_PROJECTS_EXPR)

        def boot_env(*a, **kw):
            # The harness's own project loader still runs, after the no-DLC hook.
            hook.write_text(boot_hook(chain=kw.get("project_hook")), encoding="utf-8")
            kw["project_hook"] = hook
            return base(*a, **kw)

        args = ["daemon", "start", "--json", "--instance", instance, "--steam", "--headless",
                "--timeout", "240"]
        # SBM_DUAL_BUILD_RETAIL=1: Steam's retail Mars.exe beside its MarsDebug.exe.
        if os.environ.get("SBM_DUAL_BUILD_RETAIL") == "1":
            args.append("--retail")
        for f in folders:
            args += ["--mod-project", str(f)]
    else:
        hook.write_text(boot_hook(gather=folders), encoding="utf-8")
        projects = list(zip(ids, folders))

        def boot_env(*a, **kw):
            kw.update(projects=projects, project_hook=hook)
            return base(*a, **kw)

        args = ["daemon", "start", "--json", "--instance", instance, "--exe", LOCAL_EXE,
                "--headless", "--timeout", "240", "--mods", *ids]
    instances.boot_env = boot_env
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        status = cli.main(args)
    text = out.getvalue()
    # The debugger channel truncates a long combined mod marker; the caller checks the list itself.
    if status == 2:
        try:
            err = json.loads(text).get("data", {}).get("error", "")
        except ValueError:
            err = ""
        if err.startswith("SMR_MODS loaded=") and err.endswith("..."):
            status = 0
    print(text, end="", flush=True)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
