"""Dual-build live regression suite for Super Big Map.

Runs the in-game checks on the Steam nda_server build (MarsDebug.exe, debugging mode) and the
local 1.1.1.405907 MarsDebug.exe, each in its own owned harness game, and fails on any problem.

    python tests/compatibility/live/dual_build/run.py [--builds nda,local] [--jobs ...] [--parallel]

Jobs, in the AGENTS.md runtime testing order (slowest retained site first, its save/reload
qualification before the faster sites):
    independent     the slowest mode first: "Independent X, Y, Z scaling of decorations" turned on in
                    Options / Mods / Super Big Map, START on the slowest site to T1 with decorations
                    scaled per axis, the option turned off again (the colony keeps its choice), the
                    underground opened dark with its own scaled decorations, saves from Mars and from
                    the underground each reloaded in a fresh process with every scaled decoration
    t1:57S168E      expanded START to T1 (400 sectors, rocks seated, uniform decoration scaling, every
                    original decoration the stretch placed still on the map)
    decorations     the same site started vanilla (EXPAND MAP off) and expanded: every vanilla
                    decoration is on the expanded surface, and every original on both layers is still
                    on the map, inside it (independent also matches each one's stretched pose)
    fresh-plain     stock-buffer save from Mars, fresh-process reload matches
    upgrade:<rel>   a save made by published release <rel> (published.json, newest first): unchanged
                    on load, after re-save and reload, first underground visit, original untouched.
                    Each build loads saves made on that build (RELEASE@nda for Steam 1.2); 1213 and
                    1214 cannot start an expanded colony on Steam 1.2, so there they are skipped
    older-game-save Steam 1.2: the published 405907 save is refused by the game ("from an older
                    version"); after OK the game is back at a working main menu, no Lua error
    darkness        expanded underground: complete darkness and marks on, darker than vanilla in
                    the same view, restored on switching back, marks off on the surface
    gameplay        played as a player does on the fastest site: the waiting rocket lands through its
                    pin on a spot picked with the cursor (no pad dug or raised), a Fuel Factory is
                    built (vanilla flattens its pad), an Elevator on the surface passage (both ends
                    untouched, underground unlocked), the HUD's underground button opens a prepared,
                    completely dark underground and its surface button returns; saved, left for the
                    main menu and loaded in the same process with everything still there
    notice          restart notice buttons for the build; closing it changes nothing
    options         main menu Options / Mods / Super Big Map: shared Mods category, alphabetical
                    entry, Info, the scaling checkbox off by default, no Max Zoom Level, the guide,
                    and the page in French
    options-expanded  the same page from the in-game menu of an expanded colony: Max Zoom Level
                    first at 900%, the slider and APPLY reach the savegame and the camera (100% is
                    the vanilla far zoom), and the value survives a save and a fresh-process reload
    retail          Steam build: the same mod in the release Mars.exe (no debugger; a boot-hook
                    driver runs the START and darkness checks): routes, T1, complete darkness
    retail-reload   Steam release Mars.exe saves from Mars at T1 and from the underground; each save
                    loads in a fresh release process with the same colony and complete darkness again
    console-fallback  what a console gets, forced on this PC: no mesh loader (rocks seated by bounding
                    boxes, decor top-up skipped, uniform scaling) on the slowest site, and the
                    underground darkness fallback (strength 100, screen-space reflections off)
    t1:<site>       the remaining retained sites, slowest first
    fresh-phobos    last, and only once every other job on the build has passed: with Helium-3 and
                    Phobos, stock buffer before the moon, 128 MiB from Mars and from Phobos, every
                    save reloads unchanged in a fresh process. On 405907 any Lua error fails; on the
                    Steam build (where Phobos is unsupported) a control game without Super Big Map
                    runs first and Phobos errors pass only if it has them too

Every game starts with no DLC (lua/no_dlc.lua; the boot check fails if any DLC is available) and
boots in release-equivalent mode (release debug hook and prefab names), and has its log checked for
Lua errors after it exits. Elapsed times are recorded, but runs alongside other games are not valid
timings. Reports and screenshots go to --out (default _ralph/tmp/dual_build_live).
"""
import argparse
import contextlib
import hashlib
import json
import shutil
import sys
import threading
import time
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import checks  # noqa: E402
from game import Game, GameError, PHOBOS_SPECS, ROOT, lua_literal  # noqa: E402
from release_game import ReleaseGame  # noqa: E402

SITES = json.loads((HERE / "sites.json").read_text(encoding="utf-8"))
# Saves made by each published release (make_published_save.py), newest release first.
FIXTURES = HERE / "published.json"
PUBLISHED = json.loads(FIXTURES.read_text(encoding="utf-8"))["releases"] if FIXTURES.exists() else {}
LIVE = HERE.parent
# Super Big Map runs alone (owner 2026-12-12: independent of any mod); other mods appear only in
# the jobs that test compatibility with them.
BASE_MODS = ["SuperBigMap"]
PHOBOS_MODS = BASE_MODS + ["Helio3", "Fobos"]
CONTROL_MODS = ["Helio3", "Fobos"]
SAVE_PATH = '(function() return ConvertToOSPath(GetPCSaveFolder()) end)()'
# The main menu after a load ended; read from the game's globals like game.BOOT.
MENU_STATE = r'''(function()
 local G = debug.getregistry()[2]
 local sbm
 for _, m in ipairs(G.ModsLoaded) do if m.id == "SuperBigMap" then sbm = m end end
 local S = sbm and rawget(sbm.env, "SuperBigMap")
 local modal = G.terminal.desktop:GetModalWindow()
 return {menu = G.GetPreGameMainMenu() ~= nil, gameplay = G.GameState.gameplay and true or false,
  loading = G.GetLoadingScreenDialog and G.GetLoadingScreenDialog() and true or false,
  map = G.CurrentMapName or false, mod = S ~= nil,
  active = S and S.Lifecycle and S.Lifecycle.IsActive() or false,
  modal = modal and modal.class or false}
end)()'''


# Jobs that need other mods (Phobos and Helium-3) run last, and only once every other job on the
# build has passed (owner rule 2026-12-06).
AFTER_ALL_PASS = ("fresh-phobos",)


# The one-shot release-driver jobs; in the default release mode every job already runs there.
DEBUG_ONLY = ("retail", "retail-reload")


# A load waiting this long on a question nobody answers fails with the question's text.
UNANSWERED_MS = 60000
# Steam 1.2 refuses saves from the older game (405907): the older-game-save job loads this release's.
OLDER_GAME_RELEASE = "1214"
# Published releases that cannot start an expanded colony on Steam 1.2, so no player has such a save
# made there: 1213 and 1214 both fail at START ("surface decoration correction failed: 11997 surface rocks have
# unresolved support", make_published_save.py --build nda, 2026-12-12); Steam 1.2 support came with
# 1259. Their only saves are 405907's, which Steam 1.2 itself refuses (older-game-save).
NOT_ON_STEAM_1_2 = ("1213", "1214")


def published_fixture(release, build):
    """The upgrade fixture of a published release for a build: its 405907 save on the local build,
    the one made on Steam 1.2 (published.json key RELEASE@nda) on the Steam build, which refuses
    saves from 405907. None when the build has no fixture for the release."""
    return PUBLISHED.get(release if build == "local" else f"{release}@{build}")


def unanswered_question(result):
    """A load result that waits on a dialog nobody answered for UNANSWERED_MS: its text."""
    question = result.get("question") if isinstance(result, dict) else None
    if isinstance(question, dict) and (question.get("waited") or 0) > UNANSWERED_MS:
        return f"the load waits on an unanswered {question.get('class')}: {question.get('text')}"
    return None


def default_jobs(release=True):
    sites = [s["site"] for s in SITES["sites"]]
    # Newest release first; "1214-zoom500" is the 1214 release with a player setting (see published.json).
    releases = [key for key in PUBLISHED if "@" not in key]
    upgrades = [f"upgrade:{key}" for key in sorted(releases, key=lambda k: (int(k.split("-")[0]), k), reverse=True)]
    upgrades.append("older-game-save")
    middle = ["darkness", "gameplay", "notice", "options", "options-expanded", "zoom-new-colony", "retail", "retail-reload", "console-fallback"]
    if release:
        middle = [job for job in middle if job not in DEBUG_ONLY]
    return ["independent", f"t1:{sites[0]}", "decorations", "fresh-plain"] + upgrades + middle + \
        [f"t1:{site}" for site in sites[1:]] + list(AFTER_ALL_PASS)


def uses_phobos_control(build):
    """Phobos is supported on 405907 only: there its errors always fail the Phobos job."""
    return build == "nda"


def site_params(site, **extra):
    entry = next(s for s in SITES["sites"] if s["site"] == site)
    return dict(entry, **SITES["colony"], **extra)


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class Runner:
    def __init__(self, harness, build, out, log, release=True, mod=ROOT):
        """mod: the Super Big Map folder to load (the worktree, or an installed copy)."""
        self.harness, self.build, self.out, self.log, self.release = harness, build, out, log, release
        self.mod = Path(mod)
        self.report_path = out / f"report_{build}.json"
        self.report = {"build": build, "executable": "release" if release else "debug", "mod": str(self.mod),
                       "jobs": []}

    def save_report(self):
        self.report_path.write_text(json.dumps(self.report, indent=2) + "\n", encoding="utf-8")

    @contextlib.contextmanager
    def session(self, entry, name, mods=BASE_MODS, allowed_errors=None):
        """One game: started and boot-checked; on exit stopped and its log checked for Lua errors."""
        # A packed Workshop download has no metadata.lua to read the id from: name it.
        mod_spec = self.mod if (self.mod / "metadata.lua").is_file() else f"SuperBigMap={self.mod}"
        specs = ([mod_spec] if "SuperBigMap" in mods else []) + (PHOBOS_SPECS if "Fobos" in mods else [])
        instance = f"sbm-dual-{self.build}-{name}".replace(":", "-").replace(" ", "-").lower()
        game = (ReleaseGame if self.release else Game)(self.harness, self.build, instance, specs,
                                                        self.out / "work", self.log)
        record = {"name": name, "mods": mods}
        entry.setdefault("sessions", []).append(record)
        try:
            boot = record["boot"] = game.start()
            record["process"] = game.process()
            if "SuperBigMap" in mods:
                entry["problems"] += [f"{name}: {p}" for p in checks.boot_problems(self.build, boot, mods,
                                                                                    self.release)]
                entry["problems"] += [f"{name}: {p}" for p in checks.mod_folder_problems(boot.get("sbm_path"),
                                                                                          self.mod)]
            else:
                if sorted(boot.get("mods") or []) != sorted(mods):
                    entry["problems"].append(f"{name}: loaded mods {boot.get('mods')!r}")
                entry["problems"] += [f"{name}: {p}" for p in checks.dlc_problems(boot)]
            yield game
        finally:
            try:
                game.stop()
            finally:
                errors = checks.parse_lua_errors(game.log_text())
                record["lua_errors"] = checks.error_summary(errors)
                record["log"] = getattr(game, "started_log", None)
                record["errors"] = errors
                if allowed_errors is not None:
                    allowed_errors.update(e["signature"] for e in errors)
                self.save_report()

    def check_errors(self, entry, allowed=None):
        for record in entry.get("sessions", []):
            if record.get("control"):
                continue
            entry["problems"] += [f"{record['name']}: {p}"
                                  for p in checks.error_problems(record.pop("errors", []), allowed)]
        for record in entry.get("sessions", []):
            record.pop("errors", None)

    def fresh(self, game, entry, params, key="created", limit=1200):
        game.run("fresh_colony.lua", params)
        created = game.wait("SBM_DUAL_FRESH", ("done", "error"), limit)
        entry[key] = created
        return created

    def load(self, game, file, older_game=False):
        """older_game: answer Steam 1.2's refusal of a save from an older game version with OK."""
        game.run("load_save.lua", {"file": file})
        return game.wait("SBM_DUAL_LOAD", ("done", "error"), 600, fail=unanswered_question,
                         on_poll=lambda: game.run("load_anyway.lua", {"older_game": older_game}))

    # Jobs -----------------------------------------------------------------------------------

    def job_t1(self, job, entry):
        site = job.split(":", 1)[1]
        with self.session(entry, job) as game:
            created = self.fresh(game, entry, site_params(site, phobos=False, save=False, label=""))
            entry["problems"] += checks.t1_problems(created)
            if created.get("t1"):
                census = entry["census"] = self.census(game, "surface")[0]
                entry["problems"] += checks.census_problems("surface", census)
        self.check_errors(entry)

    def census(self, game, layer, records=False):
        """lua/decor_census.lua: (census, per-decoration records or None)."""
        game.run("decor_census.lua", {"layer": layer, "records": records})
        census = game.wait("SBM_DUAL_CENSUS", ("done", "error"), 300)
        rows = None
        if records and not census.get("error"):
            rows = game.state("SBM_DUAL_CENSUS_RECORDS", timeout=240)
        return census, rows

    def vanilla_twin(self, entry, site):
        """The same site started with EXPAND MAP off: the reference set of decorations."""
        with self.session(entry, f"twin-{site}") as game:
            created = self.fresh(game, entry, site_params(site, phobos=False, save=False, label="", expand=False),
                                 key="twin_created")
            if created.get("error") or not created.get("vanilla"):
                entry["problems"].append(f"vanilla twin: {created.get('error') or 'did not start'}")
                return None, None
            census, rows = self.census(game, "surface", True)
        entry["twin"] = census
        if census.get("error"):
            entry["problems"].append(f"vanilla twin census: {census['error']}")
            return None, None
        entry["problems"] += checks.census_problems("vanilla twin", census, stretched=False)
        return census, rows

    def job_decorations(self, job, entry):
        """Default uniform scaling: every vanilla decoration of the site is on the expanded surface
        (the same count per entity as its vanilla twin), every original the stretch placed on either
        layer is still there, and all decorations are inside the map."""
        site = job.split(":", 1)[1] if ":" in job else SITES["sites"][0]["site"]
        entry["site"] = site
        try:
            twin, _ = self.vanilla_twin(entry, site)
            if twin is None:
                return
            with self.session(entry, job) as game:
                created = self.fresh(game, entry, site_params(site, phobos=False, save=False, label=""))
                entry["problems"] += checks.t1_problems(created)
                if not created.get("t1"):
                    return
                surface = entry["surface"] = self.census(game, "surface")[0]
                entry["problems"] += checks.census_problems("surface", surface)
                entry["problems"] += checks.twin_problems("surface", twin, surface, None, None, exact=False)
                game.run("darkness_underground.lua")
                result = game.wait("SBM_DUAL_DARKNESS", ("underground", "error"), 1200)
                if result.get("error"):
                    entry["problems"].append(f"underground: {result['error']}")
                    return
                underground = entry["underground"] = self.census(game, "underground")[0]
                entry["problems"] += checks.census_problems("underground", underground)
        finally:
            self.check_errors(entry)

    def phobos_control(self, entry, allowed):
        """Phobos and Helium-3 without Super Big Map: their own errors on this build."""
        params = site_params(SITES["sites"][0]["site"], label=f"SBM dual control {self.build}")
        with self.session(entry, "phobos-control", CONTROL_MODS, allowed) as game:
            entry["sessions"][-1]["control"] = True
            game.run("vanilla_colony.lua", params)
            control = entry["control"] = game.wait("SBM_DUAL_VANILLA", ("done", "error"))
        if control.get("error"):
            entry["problems"].append(f"control game failed: {control['error']}")
            return
        for label, saved in control["saves"].items():
            with self.session(entry, f"phobos-control-reload-{label}", CONTROL_MODS, allowed) as game:
                entry["sessions"][-1]["control"] = True
                loaded = self.load(game, saved["file"])
                entry.setdefault("control_reloads", {})[label] = loaded
                if loaded.get("error"):
                    entry["problems"].append(f"control reload {label}: {loaded['error']}")

    def job_fresh(self, job, entry):
        phobos = job == "fresh-phobos"
        mods = PHOBOS_MODS if phobos else BASE_MODS
        allowed = set()
        # Phobos must run cleanly on 405907: no control, so any of its errors fails. On the Steam
        # build Phobos itself is not supported; a control without Super Big Map shows which of
        # its errors are its own, and if it cannot run there at all the job is skipped.
        if phobos and uses_phobos_control(self.build):
            try:
                self.phobos_control(entry, allowed)
            except Exception as error:
                entry["problems"].append(f"{type(error).__name__}: {error}")
            entry["control_error_signatures"] = sorted(allowed)
            if entry["problems"]:
                entry["skipped"] = "Phobos does not run on this build without Super Big Map: " + "; ".join(entry["problems"])
                entry["problems"] = []
                return
        with self.session(entry, job, mods) as game:
            params = site_params(SITES["sites"][0]["site"], phobos=phobos, save=True,
                                 label=f"SBM dual {self.build} {job}")
            created = self.fresh(game, entry, params)
            entry["problems"] += checks.fresh_problems(phobos, created)
        if not checks.fresh_problems(phobos, created):
            for label in checks.fresh_save_plan(phobos):
                name = label.lower().replace(" ", "-")
                moon = created.get("moon") if phobos and label != "before Phobos" else None
                with self.session(entry, f"{job}-reload-{name}", mods) as game:
                    loaded = self.load(game, created["saves"][label]["file"])
                    entry.setdefault("reloads", {})[name] = loaded
                    entry["problems"] += checks.reload_problems(name, created["saves"][label], loaded, moon)
        self.check_errors(entry, allowed)

    def expectation(self, published):
        path = self.out / "work" / f"published_expected_{self.build}.lua"
        path.write_text(f'rawset(_G, "SBMPublishedSaveExpected", {lua_literal(published["snapshot"])})\n',
                        encoding="utf-8")
        return path

    def published_snapshot(self, game, published):
        game.run_file(self.expectation(published))
        game.run_file(LIVE / "published_save_snapshot.lua")
        return game.state("SBMPublishedSaveSnapshot")

    @staticmethod
    def place_published(published, folder):
        """The release save in this build's save folder: the builds may use different profiles, so
        copy it there from the folder it was made in, checksum verified, when it is missing."""
        target = Path(folder) / published["file"]
        if not target.exists():
            origin = Path(published["folder"]) / published["file"]
            if sha256(origin) != published["sha256"]:
                raise GameError(f"published save {origin} does not match the fixture")
            shutil.copy2(origin, target)
        return target

    def job_upgrade(self, job, entry):
        release = job.split(":", 1)[1]
        published = published_fixture(release, self.build)
        entry["release"] = release
        if published is None and self.build == "nda" and release.split("-")[0] in NOT_ON_STEAM_1_2:
            entry["skipped"] = (f"release {release.split('-')[0]} cannot start an expanded colony on Steam 1.2, "
                                "and Steam 1.2 refuses its 405907 saves (see older-game-save)")
            return
        if published is None:
            entry["problems"].append(f"no {self.build} fixture for release {release}: make it with "
                                     f"make_published_save.py {release} <commit> --build {self.build}")
            return
        with self.session(entry, job) as game:
            source = self.place_published(published, game.state(SAVE_PATH))
            entry["published_save"] = str(source)
            entry["published_sha256_before"] = sha256(source)
            if entry["published_sha256_before"] != published["sha256"]:
                entry["problems"].append(f"published save {source} does not match the fixture")
                return
            loaded = entry["first_load"] = self.load(game, published["file"])
            if loaded.get("error"):
                raise GameError(f"first load: {loaded['error']}")
            first = entry["first"] = self.published_snapshot(game, published)
            if published.get("zoom"):
                entry["zoom_first"] = self.ingame_options(game, entry, [], "upgraded_zoom")
            game.run("save_game.lua", {"label": f"SBM dual upgraded {release} {self.build}"})
            resave = entry["resave"] = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
        with self.session(entry, job + "-reload") as game:
            loaded = entry["second_load"] = self.load(game, resave["file"])
            entry["problems"] += checks.reload_problems("upgraded save", resave, loaded)
            second = entry["second"] = self.published_snapshot(game, published)
            if published.get("zoom"):
                entry["zoom_second"] = self.ingame_options(game, entry, [], "upgraded_zoom_reloaded")
            game.run_file(LIVE / "published_save_underground.lua")
            deadline, underground = time.monotonic() + 600, None
            while time.monotonic() < deadline and not underground:
                time.sleep(4)
                try:
                    underground = game.state("SBMPublishedUndergroundResult or false")
                except (GameError, ValueError):
                    continue
            entry["underground"] = underground
        entry["published_sha256_after"] = sha256(source)
        entry["problems"] += checks.upgrade_problems(
            published["snapshot"], first, resave, second, underground,
            entry["published_sha256_after"] == published["sha256"])
        if published.get("zoom"):
            entry["problems"] += checks.upgraded_zoom_problems(
                published["zoom"], entry.get("zoom_first"), entry.get("zoom_second"))
        self.check_errors(entry)

    def job_older_game_save(self, job, entry):
        """Steam 1.2 refuses a save from the older game (405907) with an OK message. Loading the
        published release's save that players made there must end at a working main menu: no crash,
        no hang, no Lua error, Super Big Map still loaded and not active."""
        if self.build != "nda":
            entry["skipped"] = "only the Steam build refuses saves from 405907"
            return
        published = PUBLISHED[OLDER_GAME_RELEASE]
        with self.session(entry, job) as game:
            source = self.place_published(published, game.state(SAVE_PATH))
            entry["published_save"] = str(source)
            loaded = entry["load"] = self.load(game, published["file"], older_game=True)
            menu, deadline = None, time.monotonic() + 120
            while time.monotonic() < deadline:
                try:
                    menu = game.state(MENU_STATE)
                except (GameError, ValueError):
                    menu = None
                if isinstance(menu, dict) and menu.get("menu") and not menu.get("loading"):
                    break
                time.sleep(3)
            entry["menu"] = menu
        entry["problems"] += checks.older_game_problems(loaded, menu)
        self.check_errors(entry)

    def job_darkness(self, job, entry):
        shots = self.out / f"darkness_{self.build}"
        shots.mkdir(parents=True, exist_ok=True)
        with self.session(entry, job) as game:
            created = self.fresh(game, entry, site_params(SITES["sites"][0]["site"], phobos=False, save=False, label=""))
            entry["problems"] += checks.t1_problems(created)
            if entry["problems"]:
                return
            game.run("darkness_underground.lua")
            result = game.wait("SBM_DUAL_DARKNESS", ("underground", "error"), 600)
            entry["underground"] = result.get("underground")
            if result.get("error"):
                entry["problems"].append(f"underground: {result['error']}")
                return
            entry["problems"] += checks.darkness_state_problems("underground", result["underground"], True)
            images = entry["images"] = {}
            # "fallback" is what a console or a PC without the shader route gets.
            for name, mode in (("complete", None), ("vanilla", "vanilla"), ("fallback", "fallback"),
                               ("restored", "complete")):
                if mode:
                    game.run("darkness_set.lua", {"mode": mode})
                    state = entry[f"set_{name}"] = game.state("SBM_DUAL_DARKNESS_SET")
                    if mode == "fallback":
                        entry["problems"] += checks.darkness_fallback_problems(name, state)
                    else:
                        entry["problems"] += checks.darkness_state_problems(name, state, mode == "complete")
                time.sleep(2.5)
                images[name] = checks.image_stats(game.screenshot(shots / f"{name}.png"))
            entry["problems"] += checks.darkness_image_problems(images["complete"], images["vanilla"], images["restored"])
            entry["problems"] += checks.darkness_fallback_image_problems(images["fallback"], images["complete"],
                                                                         images["vanilla"])
            restored = entry.get("set_restored") or {}
            if restored.get("reflections") != (entry.get("set_vanilla") or {}).get("reflections"):
                entry["problems"].append("the shader route did not give the player's reflections back after the fallback")
            game.run("darkness_surface.lua")
            result = game.wait("SBM_DUAL_DARKNESS", ("surface", "error"), 300)
            entry["surface"] = result.get("surface")
            if result.get("error"):
                entry["problems"].append(f"surface: {result['error']}")
            else:
                entry["problems"] += checks.darkness_state_problems("surface", result["surface"], False)
        self.check_errors(entry)

    def job_gameplay(self, job, entry):
        site = SITES["sites"][-1]["site"]
        with self.session(entry, job) as game:
            created = self.fresh(game, entry, site_params(site, phobos=False, save=False, label=""))
            # Boot problems are reported but do not stop the play (a release that predates the
            # build still gets compared); a colony that did not reach T1 does.
            started = checks.t1_problems(created)
            entry["problems"] += started
            if started:
                return
            game.run("gameplay.lua")
            played = entry["played"] = game.wait("SBM_DUAL_GAMEPLAY", ("done", "error"), 900)
            problems = checks.gameplay_problems(played)
            entry["problems"] += problems
            if problems:
                return
            game.run("save_game.lua", {"label": f"SBM dual {self.build} gameplay"})
            saved = entry["saved"] = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
            problems = checks.save_problems("gameplay", saved, checks.STOCK_BUFFER)
            entry["problems"] += problems
            if problems:
                return
            game.run("main_menu.lua")
            menu = entry["menu"] = game.wait("SBM_DUAL_MENU", ("done", "error"), 180)
            entry["problems"] += checks.main_menu_problems(menu)
            loaded = entry["loaded"] = self.load(game, saved["file"])
            entry["problems"] += checks.reload_problems("gameplay", saved, loaded)
            if not loaded.get("error"):
                game.run("gameplay_loaded.lua")
                entry["problems"] += checks.played_problems(game.state("SBM_DUAL_PLAYED"))
        self.check_errors(entry)

    def job_console_fallback(self, job, entry):
        """What a console without the shader route or the mesh loader gets, forced on this PC:
        bounding-box rock seating on the slowest site, then the underground with the reflections
        darkness fallback."""
        shots = self.out / f"console_fallback_{self.build}"
        shots.mkdir(parents=True, exist_ok=True)
        with self.session(entry, job) as game:
            game.run("seating_bbox.lua")
            created = self.fresh(game, entry, site_params(SITES["sites"][0]["site"], phobos=False, save=False, label=""))
            entry["problems"] += checks.t1_problems(created)
            if entry["problems"]:
                return
            game.run("seating_report.lua", {"layer": "surface"})
            report = entry["seating"] = game.wait("SBM_DUAL_SEATING", ("done", "error"), 600)
            entry["problems"] += checks.seating_bbox_problems(report)
            game.run("darkness_underground.lua")
            result = game.wait("SBM_DUAL_DARKNESS", ("underground", "error"), 600)
            if result.get("error"):
                entry["problems"].append(f"underground: {result['error']}")
                return
            game.run("seating_report.lua", {"layer": "underground"})
            report = entry["underground_seating"] = game.wait("SBM_DUAL_SEATING", ("done", "error"), 120)
            entry["problems"] += checks.seating_bbox_problems(report)
            images = entry["images"] = {}
            for name in ("vanilla", "fallback"):
                game.run("darkness_set.lua", {"mode": name})
                state = entry[f"set_{name}"] = game.state("SBM_DUAL_DARKNESS_SET")
                if name == "fallback":
                    entry["problems"] += checks.darkness_fallback_problems(name, state)
                time.sleep(2.5)
                images[name] = checks.image_stats(game.screenshot(shots / f"{name}.png"))
            if images["fallback"]["black"] - images["vanilla"]["black"] < checks.MIN_DARK_GAIN:
                entry["problems"].append(f"the darkness fallback adds too little black: {images['fallback']!r}")
            game.run("darkness_surface.lua")
            result = game.wait("SBM_DUAL_DARKNESS", ("surface", "error"), 300)
            if result.get("error"):
                entry["problems"].append(f"surface: {result['error']}")
            elif (result.get("surface") or {}).get("reflections") != (entry.get("set_vanilla") or {}).get("reflections"):
                entry["problems"].append("the surface did not get the player's reflections back")
        self.check_errors(entry)

    def scaling_option(self, game, on):
        """Options / Mods / Super Big Map "Independent X, Y, Z scaling of decorations" set and applied."""
        game.run("scaling_option.lua", {"on": on})
        return game.wait("SBM_DUAL_SCALING_OPTION", ("done", "error"), 60)

    def axis_report(self, game, layer):
        game.run("axis_scale_report.lua", {"layer": layer})
        return game.wait("SBM_DUAL_AXIS", ("done", "error"), 180)

    def restore_scaling_option(self, game, entry):
        """The option is stored with the account: turn it off again before any other job runs."""
        off = entry["option_off"] = self.scaling_option(game, False)
        problems = checks.scaling_option_problems("turned off", off, False)
        entry["problems"] += problems
        entry["option_restored"] = not problems
        return not problems

    def job_independent(self, job, entry):
        """Independent X, Y, Z scaling of decorations on the slowest site, turned on as a player does,
        then off again once the colony has started (each colony keeps the choice it started with)."""
        site = job.split(":", 1)[1] if ":" in job else SITES.get("independent_site", SITES["sites"][0]["site"])
        label = f"SBM dual {self.build} independent {site}"
        entry["site"] = site
        before, censuses, twin = {}, {}, {}

        def start(game):
            on = entry["option_on"] = self.scaling_option(game, True)
            entry["problems"] += checks.scaling_option_problems("turned on", on, True)
            if entry["problems"]:
                return None
            # Independent scaling builds a mesh per scaled decoration: allow it a longer START.
            params = site_params(site, phobos=False, save=True, label=label, t1_limit_ms=2400000)
            created = self.fresh(game, entry, params, limit=2700)
            entry["problems"] += checks.fresh_problems(False, created, independent=True)
            if not self.restore_scaling_option(game, entry):
                return None
            if created.get("t1"):
                # Also on a failed START: what the stretch did is the diagnosis.
                before["surface"] = entry["surface"] = self.axis_report(game, "surface")
                entry["problems"] += checks.axis_scale_problems("surface", before["surface"], "unset")
                # Every vanilla decoration at its stretched pose, scaled by the stretch's X, Y, Z.
                census, rows = self.census(game, "surface", True)
                censuses["surface"] = entry["surface_census"] = census
                entry["problems"] += checks.census_problems("surface", census)
                entry["problems"] += checks.twin_problems("surface", twin["census"], census, twin["records"], rows,
                                                          created.get("z_scale") or None, exact=True)
                # What the reloads are compared with: every decoration, additions included.
                censuses["surface_all"] = self.census(game, "surface", "all")
            if entry["problems"]:
                return None
            game.run("darkness_underground.lua")
            result = game.wait("SBM_DUAL_DARKNESS", ("underground", "error"), 1200)
            entry["darkness"] = result.get("underground")
            if result.get("error"):
                entry["problems"].append(f"underground: {result['error']}")
                return None
            entry["problems"] += checks.darkness_state_problems("underground", result["underground"], True)
            before["underground"] = entry["underground"] = self.axis_report(game, "underground")
            entry["problems"] += checks.axis_scale_problems("underground", before["underground"], "unset")
            censuses["underground_all"] = self.census(game, "underground", "all")
            censuses["underground"] = entry["underground_census"] = censuses["underground_all"][0]
            entry["problems"] += checks.census_problems("underground", censuses["underground"])
            # The surface again, as the underground save will hold it.
            censuses["surface_all_underground"] = self.census(game, "surface", "all")
            game.run("save_game.lua", {"label": f"{label} underground"})
            saved = entry["underground_save"] = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
            entry["problems"] += checks.save_problems("underground save", saved, checks.STOCK_BUFFER)
            return {"mars": (created["saves"]["Mars"], ["surface"]),
                    "underground": (saved, ["surface", "underground"])}

        try:
            twin["census"], twin["records"] = self.vanilla_twin(entry, site)
            if twin["census"] is None:
                return
            with self.session(entry, job) as game:
                try:
                    saves = start(game)
                finally:
                    if entry.get("option_on") and not entry.get("option_restored"):
                        self.restore_scaling_option(game, entry)
            if entry["problems"] or not saves:
                return
            self.reload_independent(job, entry, saves, before, censuses)
        finally:
            self.check_errors(entry)

    def reload_independent(self, job, entry, saves, before, censuses):
        for name, (save, layers) in saves.items():
            with self.session(entry, f"{job}-reload-{name}") as game:
                loaded = entry.setdefault("reloads", {})[name] = self.load(game, save["file"])
                entry["problems"] += checks.reload_problems(f"{name} save", save, loaded)
                if loaded.get("error"):
                    continue
                for layer in layers:
                    report = entry.setdefault("reloaded", {}).setdefault(name, {})[layer] = \
                        self.axis_report(game, layer)
                    entry["problems"] += checks.axis_scale_problems(f"{name} save, {layer}", report, "unset",
                                                                    before[layer])
                    census, rows = self.census(game, layer, "all")
                    entry["reloaded"][name][layer + "_census"] = census
                    key = "surface_all_underground" if (name, layer) == ("underground", "surface") else layer + "_all"
                    old_census, old_rows = censuses[key]
                    entry["problems"] += checks.reload_census_problems(f"{name} save, {layer}", old_census, old_rows,
                                                                       census, rows)

    def job_notice(self, job, entry):
        with self.session(entry, job) as game:
            game.run("restart_notice.lua")
            probe = entry["notice"] = game.wait("SBM_DUAL_NOTICE", ("done", "error"), 120)
            if probe.get("skipped"):
                entry["skipped"] = probe["skipped"]
            entry["problems"] += checks.notice_problems(self.build, probe)
        self.check_errors(entry)

    def job_options(self, job, entry):
        with self.session(entry, job) as game:
            game.run("options_page.lua")
            shots = entry["screenshots"] = {}
            while True:
                probe = game.wait("SBM_DUAL_OPTIONS", ("done", "error") + tuple(
                    f"shot_{name}" for name in ("options", "mods", "page", "info", "page_french")), 120)
                stage = probe.get("stage", "")
                if not stage.startswith("shot_"):
                    break
                name = stage[len("shot_"):]
                shots[name] = str(game.screenshot(self.out / f"{self.build}_options_{name}.png"))
                resume = self.out / "work" / f"{game.instance}.options_continue.lua"
                resume.write_text("rawget(_G, 'SBM_DUAL_OPTIONS').stage = 'continue'", encoding="utf-8")
                game.run_file(resume)
            entry["options"] = probe
            entry["problems"] += checks.options_problems(probe)
        self.check_errors(entry)

    def ingame_options(self, game, entry, sequence, shot):
        """The in-game Options / Mods / Super Big Map page (lua/options_ingame.lua)."""
        game.run("options_ingame.lua", {"sequence": sequence, "shot": shot})
        shots = entry.setdefault("screenshots", {})
        while True:
            probe = game.wait("SBM_DUAL_OPTIONS_INGAME", ("done", "error", f"shot_{shot}"), 180)
            if probe.get("stage") != f"shot_{shot}":
                return probe
            shots[shot] = str(game.screenshot(self.out / f"{self.build}_options_{shot}.png"))
            resume = self.out / "work" / f"{game.instance}.options_ingame_continue.lua"
            resume.write_text("rawget(_G, 'SBM_DUAL_OPTIONS_INGAME').stage = 'continue'", encoding="utf-8")
            game.run_file(resume)

    def job_options_expanded(self, job, entry):
        """Max Zoom Level in an expanded game: the slider and APPLY reach the savegame and the camera,
        and the value survives a save and a reload in a fresh process."""
        with self.session(entry, job) as game:
            created = self.fresh(game, entry, site_params(SITES["sites"][0]["site"], phobos=False, save=False, label=""))
            entry["problems"] += checks.t1_problems(created)
            if entry["problems"]:
                return
            first = entry["first"] = self.ingame_options(game, entry, checks.ZOOM_SEQUENCE, "ingame_page")
            if first.get("error"):
                entry["problems"].append(f"in-game options: {first['error']}")
                return
            game.run("save_game.lua", {"label": f"SBM dual options {self.build}"})
            saved = entry["save"] = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
        if saved.get("error"):
            entry["problems"].append(f"save: {saved['error']}")
            return
        with self.session(entry, job + "-reload") as game:
            loaded = entry["load"] = self.load(game, saved["file"])
            entry["problems"] += checks.reload_problems("options save", saved, loaded)
            entry["second"] = self.ingame_options(game, entry, [], "ingame_reloaded")
        entry["problems"] += checks.options_expanded_problems(first, entry["second"])
        self.check_errors(entry)

    def zoom_account(self, game, entry, key, percent):
        """Options / Mods / Super Big Map Max Zoom Level outside a map (new expanded colonies) set
        to percent and applied; None sets the default, which removes the stored entry."""
        game.run("zoom_account.lua", {"percent": percent or False})
        probe = entry[key] = game.wait("SBM_DUAL_ZOOM_ACCOUNT", ("done", "error"), 60)
        problems = checks.zoom_account_problems(key, probe, percent)
        entry["problems"] += problems
        return not problems

    # Account Max Zoom Level values: a new colony starts at the first; saves load with the second.
    NEW_COLONY_ZOOM, OTHER_ZOOM = 600, 700

    def job_zoom_new_colony(self, job, entry):
        """A new expanded colony starts at the Max Zoom Level chosen outside a map, and every save
        keeps its own value whatever that choice is: the new colony's save, a published save whose
        player chose 500%, and a published save that never chose (900%). The account option is set
        back to the default before each game closes."""
        restored = []
        with self.session(entry, job) as game:
            try:
                if not self.zoom_account(game, entry, "account_set", self.NEW_COLONY_ZOOM):
                    return
                created = self.fresh(game, entry, site_params(SITES["sites"][0]["site"], phobos=False, save=False,
                                                              label=""))
            finally:
                restored.append(self.zoom_account(game, entry, "account_restored", None))
            entry["problems"] += checks.t1_problems(created)
            if entry["problems"]:
                return
            first = entry["new_colony"] = self.ingame_options(game, entry, [], "zoom_new_colony")
            game.run("save_game.lua", {"label": f"SBM dual zoom new colony {self.build}"})
            saved = entry["save"] = game.wait("SBM_DUAL_SAVE", ("done", "error"), 300)
        if saved.get("error"):
            entry["problems"].append(f"save: {saved['error']}")
            return
        loaded = {}
        with self.session(entry, job + "-reload") as game:
            folder = game.state(SAVE_PATH)
            saves = [("the new colony's save", saved["file"], self.NEW_COLONY_ZOOM)]
            for release, percent in (("1214-zoom500", (published_fixture("1214-zoom500", self.build) or {}).get("zoom")),
                                     ("1213", checks.ZOOM_DEFAULT)):
                fixture = published_fixture(release, self.build)
                if fixture and percent:
                    saves.append((f"the published {release} save", self.place_published(fixture, folder).name,
                                  percent))
            try:
                if not self.zoom_account(game, entry, "account_other", self.OTHER_ZOOM):
                    return
                for name, file, percent in saves:
                    load = entry.setdefault("loads", {})[name] = self.load(game, file)
                    if load.get("error"):
                        entry["problems"].append(f"{name}: {load['error']}")
                        continue
                    shot = "zoom_" + "_".join(name.split()[1:3]).replace("'", "")
                    loaded[name] = (self.ingame_options(game, entry, [], shot), percent)
            finally:
                restored.append(self.zoom_account(game, entry, "account_restored_again", None))
        entry["loaded"] = {name: probe for name, (probe, _) in loaded.items()}
        entry["problems"] += checks.zoom_new_colony_problems(first, self.NEW_COLONY_ZOOM, loaded,
                                                             all(restored) and len(restored) == 2)
        self.check_errors(entry)

    @staticmethod
    def retail_scripts(first, save_label=None):
        """Driver scripts for one release game: first is ("fresh", params) or ("load", file)."""
        scripts = {"underground": ("darkness_underground.lua", {}),
                   "vanilla": ("darkness_set.lua", {"mode": "vanilla"}),
                   "complete": ("darkness_set.lua", {"mode": "complete"}),
                   "surface": ("darkness_surface.lua", {})}
        kind, value = first
        if kind == "fresh":
            scripts["fresh"] = ("fresh_colony.lua", value)
        else:
            scripts["load"] = ("load_save.lua", {"file": value})
            scripts["load_anyway"] = ("load_anyway.lua", {})
        if save_label:
            scripts["save"] = ("save_game.lua", {"label": save_label})
        return {"scripts": scripts}

    def retail_game(self, entry, name, params, rules):
        """One release Mars.exe game; rules(result, info) gives its problems."""
        import retail
        result, stdout, info = retail.run_release(self.harness, self.out / "work" / name, params, log=self.log)
        record = {"name": name, "retail": result, "process": info}
        entry.setdefault("retail_games", []).append(record)
        errors = checks.parse_lua_errors(stdout)
        record["lua_errors"] = checks.error_summary(errors)
        problems = rules(result, info) + checks.error_problems(errors)
        ready = bool(result and ((result.get("fresh") or {}).get("t1")
                                 or (result.get("loaded") and not result["loaded"].get("error"))))
        shots = info.get("shots") or {}
        if ready and len(shots) == 3:
            images = record["images"] = {k: checks.image_stats(v) for k, v in shots.items()}
            problems += checks.darkness_image_problems(images["complete"], images["vanilla"], images["restored"])
        elif ready:
            problems.append(f"darkness screenshots missing: {sorted(shots)}")
        entry["problems"] += [f"{name}: {p}" for p in problems] if name != "retail" else problems
        self.save_report()
        return result

    def job_retail(self, job, entry):
        if self.build != "nda":
            entry["skipped"] = "the release-executable job covers the Steam build"
            return
        site = site_params(SITES["sites"][0]["site"], phobos=False, save=False, label="")
        result = self.retail_game(entry, "retail", self.retail_scripts(("fresh", site)), checks.retail_problems)
        entry["retail"], entry["process"] = result, entry["retail_games"][-1]["process"]
        entry["images"] = entry["retail_games"][-1].get("images")

    def job_retail_reload(self, job, entry):
        """Release saves: START with a Mars save at T1 and an underground save after the darkness
        checks, then each save loads in a fresh release process with the same colony and darkness."""
        if self.build != "nda":
            entry["skipped"] = "the release-executable job covers the Steam build"
            return
        label = f"SBM retail {self.build}"
        site = site_params(SITES["sites"][0]["site"], phobos=False, save=True, label=label)
        created = self.retail_game(entry, "retail-save",
                                   self.retail_scripts(("fresh", site), f"{label} underground"),
                                   lambda result, info: checks.retail_problems(result, info, save=True))
        if entry["problems"] or not created:
            return
        saves = {"mars": created["fresh"]["saves"]["Mars"], "underground": created["underground_save"]}
        entry["saves"] = {name: saved.get("file") for name, saved in saves.items()}
        for name, saved in saves.items():
            self.retail_game(entry, f"retail-reload-{name}", self.retail_scripts(("load", saved["file"])),
                             lambda result, info, n=name, sv=saved: checks.retail_reload_problems(n, sv, result, info))

    def run(self, jobs):
        methods = {"fresh-plain": self.job_fresh, "fresh-phobos": self.job_fresh,
                   "independent": self.job_independent, "decorations": self.job_decorations,
                   "options-expanded": self.job_options_expanded, "zoom-new-colony": self.job_zoom_new_colony,
                   "darkness": self.job_darkness, "gameplay": self.job_gameplay, "notice": self.job_notice, "options": self.job_options, "retail": self.job_retail,
                   "retail-reload": self.job_retail_reload, "console-fallback": self.job_console_fallback,
                   "older-game-save": self.job_older_game_save}
        for job in jobs:
            entry = {"job": job, "problems": [], "started": time.strftime("%Y-%m-%d %H:%M:%S")}
            self.report["jobs"].append(entry)
            self.save_report()
            method = methods.get(job) or (self.job_t1 if job.startswith("t1:") else None) or \
                (self.job_independent if job.startswith("independent:") else None) or \
                (self.job_decorations if job.startswith("decorations:") else None) or \
                (self.job_upgrade if job.startswith("upgrade:") else None)
            failed = [e["job"] for e in self.report["jobs"][:-1] if not e["passed"]]
            if job in AFTER_ALL_PASS and failed:
                entry["problems"].append("not run: it runs only after every other job passed; failed: "
                                         + ", ".join(failed))
            try:
                if entry["problems"]:
                    pass
                elif method is None:
                    raise ValueError(f"unknown job {job}")
                else:
                    method(job, entry)
            except Exception as error:
                entry["problems"].append(f"{type(error).__name__}: {error}")
                entry["traceback"] = traceback.format_exc()
                self.check_errors(entry)
            entry["passed"] = not entry["problems"]
            entry["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")
            verdict = "PASS" if entry["passed"] else "FAIL " + "; ".join(entry["problems"])
            if entry.get("skipped"):
                verdict += f" (skipped: {entry['skipped']})"
            self.log(f"[{self.build}] {job}: {verdict}")
            self.save_report()
        self.report["passed"] = all(e["passed"] for e in self.report["jobs"])
        self.save_report()
        return self.report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--harness", default=str(ROOT.parent / "smr-harness"))
    parser.add_argument("--builds", default="nda,local")
    parser.add_argument("--exe", choices=("release", "debug"), default="release",
                        help="release Mars.exe (default, as players run it) or the debugging MarsDebug.exe")
    parser.add_argument("--jobs", help="comma-separated jobs (default: every job for the executable)")
    parser.add_argument("--parallel", action="store_true", help="run the builds side by side (functional only)")
    parser.add_argument("--out", default=str(ROOT / "_ralph/tmp/dual_build_live"))
    parser.add_argument("--mod", default=str(ROOT),
                        help="Super Big Map folder to load (default: this worktree; e.g. the installed Mods copy, "
                             "or a Workshop download folder holding the published ModContent.fpk)")
    args = parser.parse_args(argv)
    if not any((Path(args.mod) / name).is_file() for name in ("metadata.lua", "ModContent.fpk")):
        parser.error(f"--mod {args.mod} has neither metadata.lua nor ModContent.fpk")
    builds = [b for b in args.builds.split(",") if b]
    release = args.exe == "release"
    jobs = [j for j in (args.jobs or ",".join(default_jobs(release))).split(",") if j]
    if not builds or not set(builds) <= set(checks.EXPECTED_BUILD):
        parser.error("--builds takes nda and/or local")
    out = Path(args.out).resolve()
    if (out / "work").exists():
        shutil.rmtree(out / "work")
    out.mkdir(parents=True, exist_ok=True)
    lock = threading.Lock()

    def log(message):
        with lock:
            print(message, flush=True)

    runners = [Runner(Path(args.harness), build, out, log, release, Path(args.mod).resolve()) for build in builds]
    if args.parallel:
        threads = [threading.Thread(target=r.run, args=(jobs,)) for r in runners]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
    else:
        for r in runners:
            r.run(jobs)
    summary = {r.build: {e["job"]: ("pass" if e["passed"] else e["problems"]) for e in r.report["jobs"]}
               for r in runners}
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2))
    return 0 if all(r.report.get("passed") for r in runners) else 1


if __name__ == "__main__":
    sys.exit(main())
