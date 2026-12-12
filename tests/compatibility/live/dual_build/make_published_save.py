"""Make the save fixture for an upgrade from a published Super Big Map release.

    python tests/compatibility/live/dual_build/make_published_save.py RELEASE COMMIT [--zoom PERCENT]

Checks out the release commit in a temporary worktree and starts the retained slowest site
(57S168E) with it on game revision 405907, as players had it, with no DLC like every suite game.
--build nda makes the same save on the Steam 1.2 build (players who ran the release there): Steam
1.2 refuses saves from 405907 ("from an older version"), so its upgrade jobs need their own fixtures,
stored as RELEASE@nda.
Pauses after T1, saves, and records the colony with live/published_save_snapshot.lua. The save,
its SHA-256, the folder it was written to and the snapshot go to published.json under RELEASE.
The upgrade job loads that save with the candidate on each build (copying it, checksum verified,
into a build's own save folder when the builds use different profiles) and compares the colony
with this snapshot. The release save itself is never modified.

With --zoom the player quits, loads that save in a fresh game (where 1213 and 1214 add Max Zoom Level),
sets Max Zoom Level (under Options / Display in 1213 and 1214) to PERCENT, APPLIES it and saves; the fixture is stored as RELEASE-zoomPERCENT with "zoom", and the
upgrade job then also checks the value on Options / Mods / Super Big Map and the camera.
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import checks  # noqa: E402
from game import Game, ROOT  # noqa: E402
from run import FIXTURES, LIVE, SAVE_PATH, SITES, sha256, site_params  # noqa: E402


ZOOM_APPLY = """(function()
 local o = OptionsCreateAndLoad()
 local listed = false
 for _, p in ipairs(o:GetProperties()) do
  if p.id == "SuperBigMapMaxZoom" then listed = tostring(p.category) end
 end
 o:SetProperty("SuperBigMapMaxZoom", %d)
 ApplyOptionsObj(o)
 return {listed = listed, session = g_SessionOptions.SuperBigMapMaxZoom or false}
end)()"""


GAME_LABELS = {"local": "405907", "nda": "Steam 1.2"}


def fixture_key(release, zoom=None, build="local"):
    """published.json key: RELEASE[-zoomPERCENT], with @nda for a save made on Steam 1.2."""
    key = f"{release}-zoom{zoom}" if zoom else release
    return key if build == "local" else f"{key}@{build}"


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], check=True, capture_output=True,
                          encoding="utf-8").stdout.strip()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("release")
    parser.add_argument("commit")
    parser.add_argument("--zoom", type=int, help="Max Zoom Level percent the player applied before saving")
    parser.add_argument("--build", choices=sorted(GAME_LABELS), default="local",
                        help="game build the release ran on: local (405907) or nda (Steam 1.2)")
    parser.add_argument("--harness", default=str(ROOT.parent / "smr-harness"))
    parser.add_argument("--out", default=str(ROOT / "_ralph/tmp/published_fixture"))
    args = parser.parse_args(argv)
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    commit = git("rev-parse", "--verify", args.commit + "^{commit}")
    version = git("show", f"{commit}:metadata.lua")
    if f"'version', {args.release}," not in version:
        raise SystemExit(f"{args.commit} is not version {args.release}")
    key = fixture_key(args.release, args.zoom, args.build)
    game_label = GAME_LABELS[args.build]
    worktree = ROOT.parent / f"sbm-published-{key.replace('@', '-')}"
    if worktree.exists():
        raise SystemExit(f"{worktree} already exists")
    git("worktree", "add", "--detach", str(worktree), commit)
    site = SITES["sites"][0]["site"]
    record = {"release": args.release, "key": key, "commit": commit[:7], "site": site, "game": game_label,
              "dlcs": [], "zoom": args.zoom}
    try:
        game = Game(args.harness, args.build, f"sbm-published-{key}".replace("@", "-"), [worktree], out / "work", print)
        with game:
            boot = game.start()
            record["boot"] = boot
            problems = checks.dlc_problems(boot)
            if sorted(boot.get("mods") or []) != ["SuperBigMap"] or not (boot.get("sbm_path") or ""):
                problems.append(f"loaded mods {boot.get('mods')!r}")
            if problems:
                raise SystemExit("; ".join(problems))
            label = f"SBM published {key} {site} {game_label} no DLC"
            game.run("fresh_colony.lua", site_params(site, phobos=False, save=True, label=label))
            created = game.wait("SBM_DUAL_FRESH", ("done", "error"))
            record["created"] = created
            problems = checks.t1_problems(created)
            saved = (created.get("saves") or {}).get("Mars") or {}
            if problems or saved.get("error") or not saved.get("file"):
                raise SystemExit(f"START failed: {problems} {saved!r}")
            if not args.zoom:
                game.run_file(LIVE / "published_save_snapshot.lua")
                snapshot = game.state("SBMPublishedSaveSnapshot")
                folder = Path(game.state(SAVE_PATH))
        errors = checks.parse_lua_errors(game.log_text())
        if args.zoom:
            # 1213 and 1214 add Max Zoom Level when an expanded save is loaded in a fresh process (not
            # to the colony just started), so the player quits, starts the game, loads the save and
            # sets it. What the release's APPLY does with the slider moved: SaveToTables (the
            # savegame's g_SessionOptions) and Msg("OptionsApply").
            game = Game(args.harness, args.build, f"sbm-published-{key}-reload".replace("@", "-"), [worktree], out / "work", print)
            with game:
                game.start()
                game.run("load_save.lua", {"file": saved["file"]})
                record["zoom_load"] = loaded = game.wait("SBM_DUAL_LOAD", ("done", "error"), 600,
                                                         on_poll=lambda: game.run("load_anyway.lua"))
                if loaded.get("error") or not loaded.get("expanded"):
                    raise SystemExit(f"loading the T1 save failed: {loaded!r}")
                record["zoom_applied"] = applied = game.state(ZOOM_APPLY % args.zoom)
                if applied.get("session") != args.zoom or not applied.get("listed"):
                    raise SystemExit(f"the release did not take Max Zoom Level {args.zoom}: {applied!r}")
                game.run("save_game.lua", {"label": f"SBM published {key} {site} {game_label} no DLC"})
                saved = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
                if saved.get("error") or not saved.get("file"):
                    raise SystemExit(f"save failed: {saved!r}")
                game.run_file(LIVE / "published_save_snapshot.lua")
                snapshot = game.state("SBMPublishedSaveSnapshot")
                folder = Path(game.state(SAVE_PATH))
            errors += checks.parse_lua_errors(game.log_text())
        if errors:
            raise SystemExit(f"Lua errors in the release game: {checks.error_summary(errors)}")
        path = folder / saved["file"]
        fixtures = json.loads(FIXTURES.read_text(encoding="utf-8")) if FIXTURES.exists() else {"releases": {}}
        setting = (f", loaded in a fresh process, Max Zoom Level {args.zoom}% applied under Options / Display and saved"
                   if args.zoom else "")
        fixture = {
            "source": f"Super Big Map {args.release} (release commit {commit[:7]}) on {game_label} with no DLC, "
                      f"exact {site}, paused after T1{setting}",
            "file": saved["file"], "sha256": sha256(path), "folder": str(folder), "snapshot": snapshot}
        fixture["build"] = args.build
        if args.zoom:
            fixture["zoom"] = args.zoom
        fixtures["releases"][key] = fixture
        FIXTURES.write_text(json.dumps(fixtures, indent=2) + "\n", encoding="utf-8")
        record["fixture"] = fixture
        print(json.dumps(record["fixture"], indent=2))
    finally:
        (out / f"published_{key}.json").write_text(json.dumps(record, indent=2, default=str) + "\n",
                                                            encoding="utf-8")
        git("worktree", "remove", "--force", str(worktree))
    return 0


if __name__ == "__main__":
    sys.exit(main())
