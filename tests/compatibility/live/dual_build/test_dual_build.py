"""Host tests for the dual-build live regression suite (no game needed).

    python -m unittest discover -s tests/compatibility/live/dual_build -p "test_*.py"
"""
import contextlib
import io
import shutil
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import checks  # noqa: E402
import game  # noqa: E402
import launch  # noqa: E402
import run  # noqa: E402

LUA_EXE = shutil.which("lua")
MIB = 1024 * 1024


def lua_parses(source):
    p = subprocess.run([LUA_EXE, "-e", "local s = io.read('*a') assert(load(s, 'script'))"],
                       input=source, capture_output=True, text=True)
    return p.returncode == 0, p.stderr


def build_status(build, **changes):
    status = dict(checks.EXPECTED_BUILD[build], known=True, darkness_active=True, debug_executable=True)
    status.update(changes)
    return status


def boot(which, mods, **changes):
    value = {"revision": checks.EXPECTED_BUILD[which]["lua"], "mods": list(mods), "stock": 96 * MIB,
             "mod_errors": False, "fobos_global": False, "release_hooks": "true",
             "release_prefab_names": "true", "build": build_status(which), "dlcs": [],
             "dlcs_removed": ["norman", "thomas"]}
    value.update(changes)
    return value


def save(at_write, **changes):
    value = {"error": False, "event": {"error": False}, "at_write": at_write, "before": 96 * MIB,
             "after": 96 * MIB, "file": "x.savegame.sav", "sol": 1, "snapshot": {"maps": [1]}}
    value.update(changes)
    return value


def created(phobos, **changes):
    value = {"t1": True, "expanded": True, "sectors": 400, "rocks_seated": True, "surface_error": False,
             "independent": False, "axis_edits": 0, "axis_stretch": False, "z_compressed": False,
             "phobos_detected": phobos, "moon": 3 if phobos else False,
             "saves": {label: save(buffer) for label, buffer in checks.fresh_save_plan(phobos).items()}}
    value.update(changes)
    return value


class LuaLiteralTest(unittest.TestCase):
    def test_values(self):
        self.assertEqual(game.lua_literal({"a": True, "b": [1, "x"], "c": None}), '{a = true, b = {1, "x"}, c = nil}')
        self.assertEqual(game.lua_literal(-464233839360934945), "-464233839360934945")
        self.assertEqual(game.lua_literal(-2 ** 63), "math.mininteger")
        self.assertEqual(game.lua_literal('say "hi"\n'), '"say \\"hi\\"\\n"')

    def test_rejects(self):
        for bad in (2 ** 63, {"not ok": 1}, {1: 2}, object()):
            with self.assertRaises((ValueError, TypeError)):
                game.lua_literal(bad)


@unittest.skipUnless(LUA_EXE, "host lua not found")
class ScriptTest(unittest.TestCase):
    PARAMS = {
        "fresh_colony.lua": run.site_params("57S168E", phobos=True, save=True, label="L"),
        "load_save.lua": {"file": "a.sav"}, "save_game.lua": {"label": "L"},
        "darkness_set.lua": {"mode": "vanilla"},
        "vanilla_colony.lua": run.site_params("57S168E", label="L"),
        "retail_driver.lua": {"loader": "l.lua", "result": "r.json", "scripts": {"fresh": "f.lua"},
                              "shots": {"complete": "c.png"}},
        "options_ingame.lua": {"sequence": [100, 500], "shot": "ingame_page"},
        "scaling_option.lua": {"on": True}, "axis_scale_report.lua": {"layer": "surface"},
        "decor_census.lua": {"layer": "surface", "records": True},
        "bridge.lua": {"dir": "D:/w/x.bridge", "loader": False},
    }

    def test_every_script_renders_and_parses(self):
        names = sorted(p.name for p in game.LUA.glob("*.lua"))
        self.assertTrue({"restart_notice.lua", "vanilla_colony.lua", "fresh_colony.lua"} <= set(names))
        for name in names:
            source = game.render(name, self.PARAMS.get(name))
            ok, err = lua_parses(source)
            self.assertTrue(ok, f"{name}: {err}")
            self.assertNotRegex(source, r"__[A-Z]+__", name)

    def test_scripts_make_no_runtime_errors_of_their_own(self):
        # The game reports a message handler registered at runtime, or a new global assigned
        # directly, as a Lua error. Only the boot-time release driver registers handlers.
        import re
        live = game.LUA.parent.parent
        for path in list(game.LUA.glob("*.lua")) + [live / "published_save_snapshot.lua",
                                                     live / "published_save_underground.lua"]:
            source = path.read_text(encoding="utf-8")
            if path.name not in ("retail_driver.lua", "no_dlc.lua", "bridge.lua"):  # boot time: handlers allowed
                self.assertNotRegex(source, r"OnMsg\.\w+\s*=", path.name)
            self.assertNotRegex(source, r"(?m)^\s*(SBM\w+|SBMPublished\w+)\s*=", path.name)

    def test_loads_are_not_silent(self):
        source = (game.LUA / "load_save.lua").read_text(encoding="utf-8")
        self.assertNotIn("silent = true", source)

    def test_prelude_carries_parameters_and_snapshot(self):
        source = game.render("load_save.lua", {"file": "x.sav"})
        self.assertIn('local P = {file = "x.sav"}', source)
        self.assertIn("local function snapshot()", source)
        self.assertNotIn("SBMPhobosSaveSnapshot =", source)

    def test_gather_hook_parses_and_lists_folders(self):
        hook = launch.gather_hook([Path("D:/a b/SuperBigMap"), Path("C:/w/3816946208")])
        ok, err = lua_parses(hook)
        self.assertTrue(ok, err)
        self.assertIn('folders[1]={source="additional",path="D:/a b/SuperBigMap"}', hook)
        self.assertIn('folders[2]={source="additional",path="C:/w/3816946208"}', hook)


    def test_super_big_map_runs_alone(self):
        # Owner 2026-12-12: the mod is independent of any other mod, so the live tooling loads it
        # alone; other mods appear only in the jobs that test compatibility with them.
        self.assertEqual(run.BASE_MODS, ["SuperBigMap"])
        self.assertFalse(hasattr(game, "TCL"))
        repo = HERE.parents[3]
        sources = [p for p in (repo / "tests" / "compatibility" / "live").rglob("*.py") if p.name != Path(__file__).name]
        sources += list((repo / "tools").rglob("*.py")) + list((repo / "Code").glob("*.lua")) + [repo / "metadata.lua"]
        for path in sources:
            text = path.read_text(encoding="utf-8", errors="replace")
            for name in ("TCLoff7", "toggle-console-log-off"):
                self.assertNotIn(name, text, f"{path.relative_to(repo)} names {name}")
        metadata = (repo / "metadata.lua").read_text(encoding="utf-8")
        self.assertNotRegex(metadata, r"'dependencies'\s*,\s*\{\s*PlaceObj", "metadata.lua requires another mod")

    def test_boot_reads_real_globals(self):
        # In the debugger's evaluation environment rawget(_G, name) misses real globals, which
        # once hid every Lua error and the Phobos global from the boot check.
        self.assertNotIn("rawget(_G", game.BOOT)
        self.assertIn("debug.getregistry()[2]", game.BOOT)
        self.assertNotIn("lua_errors", game.BOOT)
        ok, err = lua_parses("return " + game.BOOT)
        self.assertTrue(ok, err)

    def test_notice_marker_lives_in_the_mod_environment(self):
        source = (game.LUA / "restart_notice.lua").read_text(encoding="utf-8")
        self.assertNotIn('rawget(_G, "SuperBigMapRestartNoticeShown")', source)
        self.assertIn('rawget(env, "SuperBigMapRestartNoticeShown")', source)
        self.assertIn('"^Choice(%d+)$"', source)


class ReleaseExecutableTest(unittest.TestCase):
    def release_boot(self, which, **changes):
        status = build_status(which, debug_executable=False, **checks.EXPECTED_RELEASE[which])
        value = boot(which, run.BASE_MODS, release_hooks=False, release_prefab_names=False, build=status)
        value.update(changes)
        return value

    def test_release_is_the_default(self):
        self.assertNotIn("retail", run.default_jobs())
        self.assertNotIn("retail-reload", run.default_jobs())
        self.assertIn("retail", run.default_jobs(release=False))
        self.assertTrue(run.Runner(Path("."), "nda", Path(tempfile.mkdtemp()), print).release)

    def test_release_boot(self):
        for build in ("nda", "local"):
            self.assertEqual(checks.boot_problems(build, self.release_boot(build), run.BASE_MODS, True), [])
            # The debugging executable, or its release hooks, fail a release game; and the reverse.
            self.assertTrue(checks.boot_problems(build, boot(build, run.BASE_MODS), run.BASE_MODS, True))
            self.assertTrue(checks.boot_problems(build, self.release_boot(build), run.BASE_MODS))
        # The account's height patch option must be off (the default) for every suite game.
        patched = checks.boot_problems("nda", self.release_boot("nda", height_patch_option=True), run.BASE_MODS, True)
        self.assertTrue(any("Height Patch" in p for p in patched), patched)
        self.assertIn("height_patch_option", game.BOOT)
        no_shader = self.release_boot("nda", build=build_status("nda", debug_executable=False, shader_route="editor",
                                                                mesh_route="recovered"))
        self.assertTrue(checks.boot_problems("nda", no_shader, run.BASE_MODS, True))
        no_mesh = self.release_boot("local", build=build_status("local", debug_executable=False, mesh_route=None))
        self.assertTrue(checks.boot_problems("local", no_mesh, run.BASE_MODS, True))

    def test_bridge_hook_and_boot_probe(self):
        import release_game
        for kwargs in ({"loader": Path("D:/h/lua/boot_mod_projects.lua")}, {"gather": [Path("D:/a/SuperBigMap")]}):
            hook = release_game.hook_text(Path("D:/w/x.bridge"), **kwargs)
            self.assertTrue(hook.startswith(launch.NO_DLC.read_text(encoding="utf-8")))
            ok, err = lua_parses(hook)
            self.assertTrue(ok, err)
            self.assertIn('dir = "D:/w/x.bridge"', hook)
        ok, err = lua_parses("return " + release_game.RELEASE_BOOT)
        self.assertTrue(ok, err)
        self.assertNotIn("debug.getregistry", release_game.RELEASE_BOOT)
        bridge = (game.LUA / "bridge.lua").read_text(encoding="utf-8")
        # Queries must not raise the engine's undefined-global error (it is logged as a Lua error).
        self.assertIn('loadfile(path, "t", quiet_env)', bridge)


class NoDlcTest(unittest.TestCase):
    def test_boot_hook_removes_dlc_first(self):
        no_dlc = launch.NO_DLC.read_text(encoding="utf-8")
        self.assertIn('dlc.pre_load = function() return "remove" end', no_dlc)
        self.assertIn("OnMsg.AccountStorageLoaded", no_dlc)
        local = launch.boot_hook(gather=[Path("D:/a/SuperBigMap")])
        chained = launch.boot_hook(chain=Path("D:/h/lua/boot_mod_projects.lua"))
        for hook in (local, chained):
            self.assertTrue(hook.startswith(no_dlc))
            ok, err = lua_parses(hook)
            self.assertTrue(ok, err)
        self.assertIn("GatherModDefFolders", local)
        self.assertIn('loadfile("D:/h/lua/boot_mod_projects.lua")', chained)
        self.assertNotIn("GatherModDefFolders", chained)

    def test_release_driver_starts_with_no_dlc(self):
        import inspect
        import retail
        self.assertIn("NO_DLC.read_text", inspect.getsource(retail.run_release))

    def test_any_dlc_fails_every_game(self):
        self.assertEqual(checks.dlc_problems({"dlcs": []}), [])
        self.assertEqual(checks.dlc_problems({"dlcs": {}}), [])  # an empty Lua table
        self.assertTrue(checks.dlc_problems({"dlcs": ["norman"]}))
        self.assertTrue(checks.boot_problems("local", boot("local", run.BASE_MODS, dlcs=["thomas"]), run.BASE_MODS))
        retail_boot = {"boot": {"dlcs": ["alan"]}}
        self.assertTrue(any("DLC" in p for p in checks.retail_boot_problems(retail_boot, {})))


class LaunchTest(unittest.TestCase):
    def test_parse_specs(self):
        ids, folders = launch.parse_specs(["Fobos=C:/w/1", "D:/p"], lambda path: "FromMetadata")
        self.assertEqual(ids, ["Fobos", "FromMetadata"])
        self.assertEqual(folders, [Path("C:/w/1").resolve(), Path("D:/p").resolve()])

    def test_accept_packed(self):
        expr = 'x if mod.path ~= "SMRBootProjects/" .. mod.id .. "/" then y'
        self.assertIn("/ModContent.fpk", launch.accept_packed(expr))
        with self.assertRaises(RuntimeError):
            launch.accept_packed("changed")


class BootTest(unittest.TestCase):
    def test_each_build(self):
        for build in ("nda", "local"):
            self.assertEqual(checks.boot_problems(build, boot(build, run.BASE_MODS), run.BASE_MODS), [])

    def test_wrong_build_routes_and_state(self):
        bad = boot("nda", run.BASE_MODS, build=build_status("nda", mesh_route="direct", darkness_active=False))
        problems = checks.boot_problems("nda", bad, run.BASE_MODS)
        self.assertTrue(any("mesh_route" in p for p in problems))
        self.assertTrue(any("darkness" in p for p in problems))
        self.assertTrue(checks.boot_problems("local", boot("nda", run.BASE_MODS), run.BASE_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", run.BASE_MODS, mod_errors="x"), run.BASE_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", ["SuperBigMap", "OtherMod"]), run.BASE_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", run.BASE_MODS, release_hooks=False), run.BASE_MODS))

    def test_mod_load_errors(self):
        phobos_error = "Fobos: SolarStorms_EscudoMagnetico"
        self.assertEqual(checks.boot_problems("nda", boot("nda", run.PHOBOS_MODS, fobos_global=True,
                                                          mod_errors=phobos_error), run.PHOBOS_MODS), [])
        self.assertTrue(checks.boot_problems("local", boot("local", run.PHOBOS_MODS, fobos_global=True,
                                                           mod_errors=phobos_error), run.PHOBOS_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", run.PHOBOS_MODS, fobos_global=True,
                                                         mod_errors="SuperBigMap: x"), run.PHOBOS_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", run.PHOBOS_MODS, fobos_global=True,
                                                         mod_errors="Mod Super Big Map: x"), run.PHOBOS_MODS))
        self.assertTrue(checks.boot_problems("nda", boot("nda", run.BASE_MODS, mod_errors="x"), run.BASE_MODS))

    def test_mod_folder(self):
        installed = "C:\\Users\\p\\AppData\\Roaming\\Surviving Mars Relaunched\\Mods\\super-big-map"
        self.assertEqual(checks.mod_folder_problems("C:/Users/p/AppData/Roaming/Surviving Mars Relaunched/Mods/"
                                                    "super-big-map/", installed), [])
        self.assertEqual(checks.mod_folder_problems(run.ROOT.as_posix() + "/", run.ROOT), [])
        # The worktree loaded when the installed copy was asked for (or the reverse) fails.
        self.assertTrue(checks.mod_folder_problems("D:/PROJS/SMR/super-big-map-steam-hotfix/", installed))
        # The Steam build reports its boot mount, made from the folder that was passed.
        self.assertEqual(checks.mod_folder_problems("SMRBootProjects/SuperBigMap/", installed), [])
        self.assertTrue(checks.mod_folder_problems(None, installed))

    def test_runner_loads_the_requested_folder(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(run.Runner(Path(tmp), "local", Path(tmp), print).mod, run.ROOT)
            self.assertEqual(run.Runner(Path(tmp), "local", Path(tmp), print, True, Path(tmp)).mod, Path(tmp))
            with self.assertRaises(SystemExit):
                with contextlib.redirect_stderr(io.StringIO()):
                    run.main(["--mod", tmp, "--out", tmp])

    def test_phobos_global(self):
        self.assertTrue(checks.boot_problems("local", boot("local", run.BASE_MODS, fobos_global=True), run.BASE_MODS))
        self.assertEqual(checks.boot_problems("local", boot("local", run.PHOBOS_MODS, fobos_global=True),
                                              run.PHOBOS_MODS), [])


class FreshTest(unittest.TestCase):
    def test_plans(self):
        self.assertEqual(checks.fresh_save_plan(False), {"Mars": 96 * MIB})
        self.assertEqual(checks.fresh_save_plan(True), {"before Phobos": 96 * MIB, "Mars": 128 * MIB,
                                                        "Phobos": 128 * MIB})

    def test_pass(self):
        self.assertEqual(checks.fresh_problems(True, created(True)), [])
        self.assertEqual(checks.fresh_problems(False, created(False)), [])

    def test_buffer_rules(self):
        plain = created(False)
        plain["saves"]["Mars"]["at_write"] = 128 * MIB
        self.assertTrue(checks.fresh_problems(False, plain), "no larger buffer without Phobos")
        with_moon = created(True)
        with_moon["saves"]["Phobos"]["at_write"] = 96 * MIB
        self.assertTrue(checks.fresh_problems(True, with_moon))
        early = created(True)
        early["saves"]["before Phobos"]["at_write"] = 128 * MIB
        self.assertTrue(checks.fresh_problems(True, early), "stock buffer before the moon exists")
        leaked = created(True)
        leaked["saves"]["Mars"]["after"] = 128 * MIB
        self.assertTrue(checks.fresh_problems(True, leaked), "buffer must be restored")

    def test_detection_and_t1(self):
        self.assertTrue(checks.fresh_problems(False, created(False, phobos_detected=True)))
        self.assertTrue(checks.fresh_problems(True, created(True, phobos_detected=False)))
        self.assertTrue(checks.fresh_problems(False, created(False, sectors=100)))
        self.assertTrue(checks.fresh_problems(False, created(False, rocks_seated=False)))
        self.assertTrue(checks.fresh_problems(False, created(False, t1=False)))
        self.assertTrue(checks.fresh_problems(True, created(True, moon=False)))
        missing = created(True)
        del missing["saves"]["Phobos"]
        self.assertTrue(checks.fresh_problems(True, missing))

    def test_independent_scaling_switch(self):
        tall = {"z_compressed": True}
        # Off (every ordinary job): uniform scaling, nothing scaled per axis, even on a tall site.
        self.assertEqual(checks.fresh_problems(False, created(False, **tall)), [])
        self.assertTrue(checks.fresh_problems(False, created(False, independent=True, axis_edits=40,
                                                             axis_stretch=True, **tall)))
        self.assertTrue(checks.fresh_problems(False, created(False, axis_edits=3, **tall)))
        self.assertTrue(checks.fresh_problems(False, created(False, axis_stretch=True)))
        self.assertTrue(checks.fresh_problems(False, created(False, independent=None)))
        # On, on a site whose heights were compressed: decorations scaled per axis.
        on = created(False, independent=True, axis_edits=40, axis_stretch=True, **tall)
        self.assertEqual(checks.fresh_problems(False, on, independent=True), [])
        self.assertTrue(checks.fresh_problems(False, created(False, **tall), independent=True))
        self.assertTrue(checks.fresh_problems(False, created(False, independent=True, **tall), independent=True))
        self.assertTrue(checks.fresh_problems(False, created(False, independent=True, axis_stretch=True, **tall),
                                              independent=True), "a stretch must scale decorations")
        # On, where heights scale like X and Y: nothing to scale per axis.
        flat = created(False, independent=True)
        self.assertEqual(checks.fresh_problems(False, flat, independent=True), [])
        self.assertTrue(checks.fresh_problems(False, created(False, independent=True, axis_edits=5), independent=True))


class DecorationCensusTest(unittest.TestCase):
    @staticmethod
    def census(by_entity=None, stretch=True, **changes):
        by_entity = by_entity or {"RockA": 3, "RockB": 2}
        value = {"originals": sum(by_entity.values()), "added": 4, "outside": 0, "outside_samples": [],
                 "by_entity": dict(by_entity), "size": [819200, 819200],
                 "stretch": {"inputs": dict(by_entity), "placed": dict(by_entity),
                             "inputs_total": sum(by_entity.values()), "placed_total": sum(by_entity.values())}
                 if stretch else False}
        value.update(changes)
        return value

    def test_every_original_is_still_on_the_map(self):
        self.assertEqual(checks.census_problems("surface", self.census()), [])
        self.assertEqual(checks.census_problems("vanilla", self.census(stretch=False), stretched=False), [])
        gone = self.census()
        gone["by_entity"]["RockA"] = 2
        self.assertTrue(checks.census_problems("surface", gone), "a lost original fails")
        extra = self.census()
        extra["by_entity"]["RockC"] = 1
        self.assertTrue(checks.census_problems("surface", extra), "an unplaced object counted as an original")
        unplaced = self.census()
        unplaced["stretch"]["placed_total"] = 4
        self.assertTrue(checks.census_problems("surface", unplaced), "an original the stretch could not place")
        self.assertTrue(checks.census_problems("surface", self.census(outside=2)), "outside the map")
        self.assertTrue(checks.census_problems("surface", self.census(stretch=False)), "no stretch census")
        self.assertTrue(checks.census_problems("surface", self.census(originals=0, by_entity=None)))
        self.assertTrue(checks.census_problems("surface", {"error": "boom"}))

    def twin(self, records, size=614400):
        return self.census({"RockA": len(records)}, stretch=False, size=[size, size])

    def test_vanilla_twin(self):
        # Vanilla: two rocks; the stretch is 4/3 on X and Y and 1.2 on Z.
        vanilla = [["RockA", 300, 600, 40, 100, 100, 100, 5400, 0, 0, 4096],
                   ["RockA", 3000, 30, 0, 80, 80, 80, 0, 0, 0, 4096]]
        good = [["RockA", 400, 800, 48, 133.3, 133.3, 120, 5400, 0, 0, 4096],
                ["RockA", 4000, 40, 0, 106.7, 106.7, 96, 0, 0, 0, 4096]]
        v, e, z = self.twin(vanilla), self.twin(good, 819200), (6, 5)
        self.assertEqual(checks.twin_problems("surface", v, e, vanilla, good, z), [])
        self.assertEqual(checks.twin_problems("surface", v, e, None, None, z, exact=False), [])
        for i, value, why in ((1, 410, "moved"), (3, 90, "height above ground"), (6, 133.3, "Z scaled like X"),
                              (7, 0, "turned"), (0, "RockB", "another entity")):
            bad = [list(r) for r in good]
            bad[0][i] = value
            self.assertTrue(checks.twin_problems("surface", v, e, vanilla, bad, z), why)
        fewer = self.twin(vanilla[:1], 819200)
        self.assertTrue(checks.twin_problems("surface", v, fewer, None, None, z, exact=False), "a lost decoration")
        self.assertTrue(checks.twin_problems("surface", v, e, vanilla, None, z), "no records")

    def test_vanilla_scatter_variance(self):
        # Two vanilla generations of 57S168E differed by 6 of 12,563 small red stones.
        vanilla = self.census({"StonesRedSmall_02": 2291, "DecCrater_01": 10262}, stretch=False)
        expanded = self.census({"StonesRedSmall_02": 2297, "DecCrater_01": 10262})
        self.assertEqual(checks.twin_problems("surface", vanilla, expanded, None, None, exact=False), [])
        lost = self.census({"StonesRedSmall_02": 2291, "DecCrater_01": 10200})
        self.assertTrue(checks.twin_problems("surface", vanilla, lost, None, None, exact=False), "62 craters lost")
        foreign = self.census({"StonesRedSmall_02": 2291, "DecCrater_01": 10262, "Alien": 1})
        self.assertTrue(checks.twin_problems("surface", vanilla, foreign, None, None, exact=False),
                        "an entity vanilla never placed")

    def test_vanilla_height_variance(self):
        # Steam build, 2026-12-07: one vanilla twin had a dune 79 above the ground where two more vanilla
        # twins and the expanded colony had it 79 below. A few height outliers are vanilla's, many are not.
        vanilla = [["RockA", 300 * k, 600, 40, 100, 100, 100, 0, 0, 0, 4096] for k in range(1, 4001)]
        good = [["RockA", 400 * k, 800, 53, 133.3, 133.3, 133.3, 0, 0, 0, 4096] for k in range(1, 4001)]
        v, e = self.twin(vanilla), self.twin(good, 819200)
        self.assertEqual(checks.twin_problems("surface", v, e, vanilla, good), [])
        one = [list(r) for r in good]
        one[7][3] = -53
        self.assertEqual(checks.twin_problems("surface", v, e, vanilla, one), [], "one vanilla outlier")
        many = [list(r) for r in good]
        for k in range(0, 40, 10):
            many[k][3] = -53
        self.assertTrue(checks.twin_problems("surface", v, e, vanilla, many), "four of 4000 is not vanilla's")
        scaled = [list(r) for r in good]
        scaled[7][6] = 100
        self.assertTrue(checks.twin_problems("surface", v, e, vanilla, scaled), "scale stays exact")

    def test_reload_compares_every_decoration(self):
        # Live 2026-12-07: after loading, the 12,563 originals and 5,310 additions were all there, but the
        # addition flag and the stretch's census are not saved, so every decoration is compared.
        rows = [["RockA", 400, 800, 48, 133, 133, 133, 5400, 0, 0, 4096],
                ["RockB", 4000, 40, 0, 107, 107, 107, 0, 0, 0, 4096]]
        before = self.census({"RockA": 1}, all_by_entity={"RockA": 1, "RockB": 1})
        after = self.census({"RockA": 1, "RockB": 1}, stretch=False, added=0,
                            all_by_entity={"RockA": 1, "RockB": 1})
        self.assertEqual(checks.reload_census_problems("mars save, surface", before, rows, after,
                                                       list(reversed(rows))), [])
        self.assertEqual(checks.reload_census_problems("s", before, None, after, None), [])
        fewer = dict(after, all_by_entity={"RockA": 1})
        self.assertTrue(checks.reload_census_problems("s", before, rows, fewer, rows), "a decoration lost")
        moved = [list(r) for r in rows]
        moved[1][3] = 545
        self.assertTrue(checks.reload_census_problems("s", before, rows, after, moved), "floating after reload")
        rescaled = [list(r) for r in rows]
        rescaled[0][6] = 100
        self.assertTrue(checks.reload_census_problems("s", before, rows, after, rescaled), "lost its Z scale")
        self.assertTrue(checks.reload_census_problems("s", before, rows, after, None), "no records after")
        self.assertTrue(checks.reload_census_problems("s", before, rows, dict(after, outside=1), rows))
        self.assertTrue(checks.reload_census_problems("s", {}, rows, after, rows), "nothing recorded before")
        self.assertTrue(checks.reload_census_problems("s", before, rows, {"error": "boom"}, rows))


class IndependentScalingTest(unittest.TestCase):
    @staticmethod
    def option(on, **changes):
        value = {"listed": checks.MOD_PAGE, "account": True if on else "unset", "choice": on}
        value.update(changes)
        return value

    @staticmethod
    def report(edits=None, **changes):
        value = {"colony": True, "enabled": True, "account": "unset", "choice": False, "z_compressed": True,
                 "stretch": {"x": 2.0, "y": 2.0, "z": 1.0, "scaled": 40, "uniform": 2, "skipped": {}},
                 "edits": {"count": 40, "valid": 40, "shown": 40, "lods": 40, "non_uniform": 40,
                           "variants": 12, "digest": "77"}}
        value["edits"].update(edits or {})
        value.update(changes)
        return value

    def test_option(self):
        for on in (True, False):
            self.assertEqual(checks.scaling_option_problems("x", self.option(on), on), [])
            self.assertTrue(checks.scaling_option_problems("x", self.option(on), not on))
        self.assertTrue(checks.scaling_option_problems("x", self.option(True, listed="Display"), True))
        self.assertTrue(checks.scaling_option_problems("x", self.option(False, account=False), False),
                        "off is the default and must leave nothing stored")
        self.assertTrue(checks.scaling_option_problems("x", self.option(True, choice=False), True))
        self.assertTrue(checks.scaling_option_problems("x", {"error": "boom"}, True))

    def test_generated_colony(self):
        self.assertEqual(checks.axis_scale_problems("surface", self.report(), "unset"), [])
        bad = [self.report(colony=False), self.report(enabled=False), self.report(account=True),
               self.report(stretch=False), self.report(stretch={"x": 2.0, "y": 2.0, "z": 2.0, "scaled": 4}),
               self.report({"count": 0, "valid": 0, "shown": 0, "lods": 0, "non_uniform": 0}),
               self.report({"valid": 39}), self.report({"shown": 30}), self.report({"lods": 0}),
               self.report({"non_uniform": 0}), {"error": "boom"}, None]
        for report in bad:
            self.assertTrue(checks.axis_scale_problems("surface", report, "unset"), report)

    def test_layer_without_compressed_heights(self):
        # The underground, or a surface whose heights scale like X and Y: nothing scaled per axis.
        flat = self.report({"count": 0, "valid": 0, "shown": 0, "lods": 0, "non_uniform": 0, "digest": "0"},
                           z_compressed=False, stretch=False)
        self.assertEqual(checks.axis_scale_problems("underground", flat, "unset"), [])
        self.assertEqual(checks.axis_scale_problems("underground", flat, "unset", flat), [])
        self.assertTrue(checks.axis_scale_problems("underground", self.report(z_compressed=False), "unset"))
        self.assertTrue(checks.axis_scale_problems("underground", dict(flat, stretch={"x": 2, "z": 1, "scaled": 0}),
                                                   "unset"))
        self.assertTrue(checks.axis_scale_problems("underground", dict(flat, colony=False), "unset"))
        self.assertTrue(checks.axis_scale_problems("reload", flat, "unset", self.report()),
                        "height compression must survive the reload")

    def test_reloaded_colony(self):
        before = self.report()
        # A loaded colony has no generation record; it must keep every scaled decoration.
        self.assertEqual(checks.axis_scale_problems("reload", self.report(stretch=False), "unset", before), [])
        self.assertTrue(checks.axis_scale_problems("reload", self.report({"count": 39, "valid": 39, "shown": 39,
                                                                          "lods": 39, "non_uniform": 39}),
                                                   "unset", before))
        self.assertTrue(checks.axis_scale_problems("reload", self.report({"digest": "78"}), "unset", before))
        self.assertTrue(checks.axis_scale_problems("reload", self.report({"lods": 10}), "unset", before),
                        "render meshes must be rebuilt after a load")


class ReloadTest(unittest.TestCase):
    def loaded(self, **changes):
        value = {"expanded": True, "sol": 1, "snapshot": {"maps": [1]}, "moon": 3, "buffer": 96 * MIB}
        value.update(changes)
        return value

    def test_reload(self):
        saved = save(128 * MIB)
        self.assertEqual(checks.reload_problems("Mars", saved, self.loaded(), 3), [])
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(snapshot={"maps": [2]}), 3))
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(moon=False), 3))
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(expanded=False)))
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(sol=2)))
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(buffer=128 * MIB)))
        self.assertTrue(checks.reload_problems("Mars", saved, self.loaded(error="LoadGame: x")))

    def test_upgrade(self):
        expected = {"deposit_hash": "1", "deposits": 505, "rock_hash": "2", "rocks": 17238,
                    "sector_hash": "3", "sectors": 400}
        ok = {"passed": True}
        self.assertEqual(checks.upgrade_problems(expected, dict(expected), save(96 * MIB), dict(expected), ok, True), [])
        changed = dict(expected, rocks=1)
        self.assertTrue(checks.upgrade_problems(expected, changed, save(96 * MIB), expected, ok, True))
        self.assertTrue(checks.upgrade_problems(expected, expected, save(96 * MIB), changed, ok, True))
        self.assertTrue(checks.upgrade_problems(expected, expected, save(96 * MIB), expected, {"passed": False}, True))
        self.assertTrue(checks.upgrade_problems(expected, expected, save(96 * MIB), expected, ok, False))
        self.assertTrue(checks.upgrade_problems(expected, expected, save(128 * MIB), expected, ok, True))


class DarknessTest(unittest.TestCase):
    def state(self, **changes):
        value = {"current": True, "environment": "Underground", "expanded": True, "strength": 100,
                 "mark": checks.MARK_FLAG, "status": {"marking": True}}
        value.update(changes)
        return value

    def test_states(self):
        self.assertEqual(checks.darkness_state_problems("u", self.state(), True), [])
        self.assertTrue(checks.darkness_state_problems("u", self.state(strength=90), True))
        self.assertTrue(checks.darkness_state_problems("u", self.state(mark=0, status={"marking": False}), True))
        self.assertTrue(checks.darkness_state_problems("u", self.state(expanded=False), True))
        off = self.state(environment="Surface", strength=0, mark=0, status={"marking": False})
        self.assertEqual(checks.darkness_state_problems("s", off, False), [])
        self.assertTrue(checks.darkness_state_problems("s", self.state(environment="Surface"), False))

    def test_image_stats_and_comparison(self):
        import numpy
        from PIL import Image
        with tempfile.TemporaryDirectory() as tmp:
            def image(name, black_rows, glow):
                pixels = numpy.full((100, 100, 3), 60, dtype=numpy.uint8)
                pixels[:black_rows] = glow
                path = Path(tmp) / name
                Image.fromarray(pixels).save(path)
                return checks.image_stats(path)

            complete = image("complete.png", 40, 0)   # unexplored cave exact black
            vanilla = image("vanilla.png", 40, 6)     # 90%: the cave shows through faintly
            restored = image("restored.png", 40, 0)
            self.assertAlmostEqual(complete["black"], 0.4)
            self.assertEqual(vanilla["black"], 0.0)
            self.assertEqual(checks.darkness_image_problems(complete, vanilla, restored), [])
            self.assertTrue(checks.darkness_image_problems(vanilla, vanilla, vanilla), "no darker view")
            self.assertTrue(checks.darkness_image_problems(complete, vanilla, vanilla), "not restored")
            all_black = image("black.png", 100, 0)
            self.assertTrue(checks.darkness_image_problems(all_black, all_black, all_black), "nothing on screen")
            self.assertTrue(checks.darkness_image_problems(complete, None, restored))
            # The fallback without the shaders: as black as the shader route, darker than vanilla.
            self.assertEqual(checks.darkness_fallback_image_problems(complete, complete, vanilla), [])
            self.assertTrue(checks.darkness_fallback_image_problems(vanilla, complete, vanilla), "no darker")
            partial = image("partial.png", 30, 0)
            self.assertTrue(checks.darkness_fallback_image_problems(partial, complete, vanilla), "glints left")
            self.assertTrue(checks.darkness_fallback_image_problems(None, complete, vanilla))

    def test_fallback_state(self):
        good = self.state(mark=0, reflections=0, status={"marking": False, "mode": "reflections_off"})
        self.assertEqual(checks.darkness_fallback_problems("f", good), [])
        self.assertTrue(checks.darkness_fallback_problems("f", dict(good, reflections=1)))
        self.assertTrue(checks.darkness_fallback_problems("f", dict(good, strength=90)))
        self.assertTrue(checks.darkness_fallback_problems("f", dict(good, mark=checks.MARK_FLAG)))
        self.assertTrue(checks.darkness_fallback_problems("f", dict(good, status={"mode": "shader"})))
        self.assertTrue(checks.darkness_fallback_problems("f", None))


class NoticeTest(unittest.TestCase):
    def probe(self, build, **changes):
        names = checks.EXPECTED_NOTICE_BUTTONS[build]
        value = {"buttons": [{"id": f"Choice{i}", "name": n} for i, n in enumerate(names, 1)],
                 "can_quit": build == "local", "closed": True, "shown_marker": True, "hidden_after": False,
                 "text": "A fresh restart is recommended." + ("\n\n" + checks.NDA_RESTART_HINT if build == "nda" else "")}
        value.update(changes)
        return value

    def test_each_build(self):
        for build in ("nda", "local"):
            self.assertEqual(checks.notice_problems(build, self.probe(build)), [])

    def test_failures(self):
        self.assertTrue(checks.notice_problems("nda", self.probe("local")), "Restart cannot work on NDA")
        self.assertTrue(checks.notice_problems("local", self.probe("nda")))
        self.assertTrue(checks.notice_problems("nda", self.probe("nda", hidden_after=True)))
        self.assertTrue(checks.notice_problems("nda", self.probe("nda", text="no hint")))
        self.assertTrue(checks.notice_problems("local", self.probe("local", closed=False)))
        self.assertTrue(checks.notice_problems("local", {"error": "the notice did not open"}))
        self.assertEqual(checks.notice_problems("local", {"skipped": "the profile hides the notice"}), [])


SAMPLE_LOG = """Lua 0:00:22:921
[LUA ERROR] (item.mod == self)
  CommonLua/Modding/Mod.lua(1335):   <>
  CommonLua/Modding/Mod.lua(1334):  method LoadItems
        --- end of stack
Locals:
	                item |   object ModItemBuildingTemplate 'X'
	                self |   object ModDef 'Fobos'
[mod] Loaded mod items for: SuperBigMap, TCLoff7, Helio3, Fobos
[LUA ERROR] Mod/Helio3/Code/Helio3.lua:2196: attempt to index a nil value (field 'Building')
  Mod/Helio3/Code/Helio3.lua(2196):  local filter
							Lua 0:00:24:487
[LUA ERROR] A.upgrade1_id assignment - object should not have dynamic members
  Mod/Fobos/Code/SolarStorms_Proteccion.lua(192):  upvalue PonerMejora
[LUA ERROR] B.upgrade1_icon assignment - object should not have dynamic members
  Mod/Fobos/Code/SolarStorms_Proteccion.lua(192):  upvalue PonerMejora
[LUA ERROR] Mod/SuperBigMap/Code/sbm_lifecycle.lua:10: boom
  Mod/SuperBigMap/Code/sbm_lifecycle.lua(10):  local f
[LUA ERROR] engine trouble
  [C](-1):  global error
Done
"""


class LuaErrorTest(unittest.TestCase):
    def test_parse_and_attribute(self):
        errors = checks.parse_lua_errors(SAMPLE_LOG)
        self.assertEqual([e["mod"] for e in errors], ["Fobos", "Helio3", "Fobos", "Fobos", "SuperBigMap", None])
        self.assertEqual(errors[0]["signature"], "Fobos|CommonLua/Modding/Mod.lua(1335)")
        self.assertEqual(errors[2]["signature"], errors[3]["signature"], "same fault, different building")
        self.assertEqual(checks.error_summary(errors)[errors[2]["signature"]]["count"], 2)
        self.assertEqual(checks.parse_lua_errors(None), [])
        self.assertEqual(checks.parse_lua_errors("all quiet\n"), [])

    def test_policy(self):
        errors = checks.parse_lua_errors(SAMPLE_LOG)
        foreign = [e for e in errors if e["mod"] not in ("SuperBigMap", None)]
        self.assertEqual(len(checks.error_problems(foreign)), 3, "other mods' errors fail without a control")
        allowed = {e["signature"] for e in foreign}
        self.assertEqual(checks.error_problems(foreign, allowed), [], "errors the control also has pass")
        problems = checks.error_problems(errors, allowed)
        self.assertEqual(len(problems), 2)
        self.assertTrue(any("Super Big Map" in p for p in problems))
        self.assertTrue(any("unattributed" in p for p in problems))
        self.assertEqual(checks.error_problems([]), [])

    def test_phobos_is_strict_on_405907(self):
        self.assertFalse(run.uses_phobos_control("local"))
        self.assertTrue(run.uses_phobos_control("nda"))
        self.assertEqual(run.CONTROL_MODS, ["Helio3", "Fobos"])
        self.assertNotIn("SuperBigMap", run.CONTROL_MODS)


class RetailTest(unittest.TestCase):
    def result(self, **changes):
        status = build_status("nda", debug_executable=False)
        dark = {"current": True, "environment": "Underground", "expanded": True, "strength": 100,
                "mark": checks.MARK_FLAG, "status": {"marking": True}}
        off = dict(dark, environment="Surface", strength=0, mark=0, status={"marking": False})
        value = {"boot": {"revision": checks.EXPECTED_BUILD["nda"]["lua"], "mods": ["SuperBigMap"], "mod_errors": False, "build": status},
                 "after_start": {"build": status}, "fresh": created(False, saves={}),
                 "underground": dark, "set_vanilla": dict(off, environment="Underground", strength=90),
                 "set_restored": dark, "surface": off}
        value.update(changes)
        return value

    def test_pass(self):
        self.assertEqual(checks.retail_problems(self.result(), {}), [])

    def test_save_start_needs_both_saves(self):
        saving = self.result(fresh=created(False), underground_save=save(96 * MIB))
        self.assertEqual(checks.retail_problems(saving, {}, save=True), [])
        no_mars = self.result(fresh=created(False, saves={}), underground_save=save(96 * MIB))
        self.assertTrue(any("Mars" in p for p in checks.retail_problems(no_mars, {}, save=True)))
        no_underground = self.result(fresh=created(False))
        self.assertTrue(any("underground" in p for p in checks.retail_problems(no_underground, {}, save=True)))
        failed = self.result(fresh=created(False), underground_save=save(96 * MIB, error="disk full"))
        self.assertTrue(checks.retail_problems(failed, {}, save=True))

    def loaded(self, **changes):
        value = {"stage": "done", "expanded": True, "sol": 1, "snapshot": {"maps": [1]}, "buffer": 96 * MIB}
        value.update(changes)
        return value

    def test_reload_same_colony_and_darkness(self):
        saved = save(96 * MIB)
        reload = self.result(fresh=None, loaded=self.loaded())
        self.assertEqual(checks.retail_reload_problems("underground", saved, reload, {}), [])
        changed = self.result(fresh=None, loaded=self.loaded(snapshot={"maps": [2]}))
        self.assertTrue(any("snapshot" in p for p in checks.retail_reload_problems("underground", saved, changed, {})))
        failed = self.result(fresh=None, loaded=self.loaded(error="LoadGame: corrupt"))
        problems = checks.retail_reload_problems("underground", saved, failed, {})
        self.assertTrue(any("reload error" in p for p in problems))
        light = self.result(fresh=None, loaded=self.loaded(), underground=dict(self.result()["underground"], strength=90))
        self.assertTrue(any("strength" in p for p in checks.retail_reload_problems("mars", saved, light, {})))
        self.assertTrue(checks.retail_reload_problems("mars", saved, None, {"exit_code": 1}))

    def test_editor_fallback_passes_with_darkness_active(self):
        # The release Mars.exe cannot inspect ModEditor.Open's environment; the editor fallback
        # mounts the same payload and must count as working darkness.
        status = build_status("nda", debug_executable=False, shader_route="editor")
        result = self.result(boot={"revision": checks.EXPECTED_BUILD["nda"]["lua"], "mods": ["SuperBigMap"], "build": status})
        self.assertFalse(any("darkness" in p for p in checks.retail_problems(result, {})))
        self.assertEqual(checks.build_problems("nda", build_status("nda", shader_route="editor")), [])
        ged = build_status("nda", debug_executable=False, shader_route="ged_unserialize", mesh_route="recovered")
        result = self.result(boot={"revision": checks.EXPECTED_BUILD["nda"]["lua"], "mods": ["SuperBigMap"], "build": ged},
                             after_start={"build": ged})
        self.assertEqual(checks.retail_problems(result, {}), [])
        self.assertTrue(checks.build_problems("nda", build_status("nda", shader_route="direct")))
        self.assertTrue(checks.build_problems("local", build_status("local", shader_route="editor")))

    def test_failures(self):
        self.assertTrue(checks.retail_problems(None, {"exit_code": 1}))
        no_mesh = build_status("nda", debug_executable=False, mesh_route="unavailable")
        self.assertTrue(any("mesh route" in p for p in checks.retail_problems(
            self.result(after_start={"build": no_mesh}), {})))
        debug = build_status("nda")
        self.assertTrue(checks.retail_problems(self.result(boot={"revision": checks.EXPECTED_BUILD["nda"]["lua"], "mods": ["SuperBigMap"],
                                                                 "build": debug}), {}))
        no_shader = build_status("nda", debug_executable=False, shader_route="not mounted", darkness_active=False)
        self.assertTrue(any("darkness" in p for p in checks.retail_problems(
            self.result(boot={"revision": checks.EXPECTED_BUILD["nda"]["lua"], "mods": ["SuperBigMap"], "build": no_shader}), {})))
        failed = created(False, saves={}, t1=False, surface_error="CPU mesh resource unavailable")
        self.assertTrue(any("START" in p for p in checks.retail_problems(self.result(fresh=failed), {})))
        self.assertTrue(checks.retail_problems(self.result(fresh=None), {}))
        self.assertTrue(checks.retail_problems(self.result(set_restored=None), {}))


class SeatingFallbackTest(unittest.TestCase):
    def report(self, **changes):
        value = {"layer": "surface", "route": "bbox", "process_route": "bbox",
                 "surface": {"route": "bbox", "rejected": 0},
                 "grounding": {"failures": 0, "strict_final_handoff": False},
                 "topup": {"reason": "no mesh data", "placed": 0}, "independent": False}
        value.update(changes)
        return value

    def test_bbox_report(self):
        self.assertEqual(checks.seating_bbox_problems(self.report()), [])
        self.assertTrue(checks.seating_bbox_problems(self.report(route="mesh")))
        self.assertTrue(checks.seating_bbox_problems(self.report(surface={"route": None})))
        self.assertTrue(checks.seating_bbox_problems(self.report(grounding={"strict_final_handoff": True})))
        self.assertTrue(checks.seating_bbox_problems(self.report(grounding={"failures": 2, "strict_final_handoff": False})))
        self.assertTrue(checks.seating_bbox_problems(self.report(topup={"reason": None, "placed": 40})))
        self.assertTrue(checks.seating_bbox_problems(self.report(independent=True)))
        self.assertTrue(checks.seating_bbox_problems(self.report(error="boom")))
        self.assertTrue(checks.seating_bbox_problems(None))
        # The underground has no top-up and no strict handoff requirement.
        underground = self.report(layer="underground", topup={}, grounding={"failures": 0})
        self.assertEqual(checks.seating_bbox_problems(underground), [])


class OptionsPageTest(unittest.TestCase):
    @staticmethod
    def probe(**changes):
        probe = {
            "stage": "done", "categories": ["Video", "ModOptions"],
            "category": {"id": "ModOptions", "name": "Mods", "created_by_sbm": True},
            "mods_row": "MODS", "mods_entries": ["Copy and Paste", "Super Big Map"],
            "mods_subtitle": "<color 1> / </color>MODS",
            "option_rows": ["DISPLAY", "VIDEO", "MODS", "CREDITS"],
            "account_value": "unset", "new_colony_zoom": 900,
            "page": {"info_entry": "Info", "entries": ["Info"], "rows": [
                {"id": checks.OVERVIEW_ROWS[0][0], "name": checks.OVERVIEW_ROWS[0][1], "enabled": True},
                {"id": checks.OVERVIEW_ROWS[1][0], "name": checks.OVERVIEW_ROWS[1][1], "enabled": True},
                {"id": checks.ACCOUNT_ZOOM_OPTION, "name": checks.ZOOM_LABEL, "checkbox": False, "checked": False,
                 "enabled": True, "value": 900, "slider": 900},
                {"id": checks.SCALING_OPTION, "name": checks.SCALING_LABEL, "checkbox": True, "checked": False,
                 "enabled": True, "value": False, "slider": False}]},
            "clicks": [{"checked": True, "value": True}, {"checked": False, "value": False}],
            "info": {"panel": True, "title": "Super Big Map", "lines": ["line"] * 16},
            "french": {"info_entry": "Infos", "expand_map": checks.FRENCH_EXPAND_MAP,
                       "phase": "Agrandissement de la carte souterraine. Veuillez patienter.",
                       "rows": [{"id": checks.SCALING_OPTION, "name": checks.FRENCH_SCALING_LABEL}]},
            "restored_expand_map": "EXPAND MAP", "loctables": 8, "french_rows": 84,
            "shots": list(checks.OPTIONS_SHOTS), "closed": True,
        }
        probe.update(changes)
        return probe

    def test_player_view_passes(self):
        self.assertEqual(checks.options_problems(self.probe()), [])

    def test_account_choice_is_shown(self):
        checked = self.probe(account_value=True)
        self.assertTrue(checks.options_problems(checked))
        checked["page"]["rows"][3]["checked"] = True
        self.assertTrue(checks.options_problems(checked))
        checked["clicks"] = [{"checked": False, "value": False}, {"checked": True, "value": True}]
        self.assertEqual(checks.options_problems(checked), [])

    def test_disabled_row_or_dead_clicks_fail(self):
        disabled = self.probe()
        disabled["page"]["rows"][3]["enabled"] = False
        self.assertTrue(checks.options_problems(disabled))
        self.assertTrue(checks.options_problems(self.probe(clicks=[{"checked": False, "value": False}] * 2)))
        self.assertTrue(checks.options_problems(self.probe(clicks=[])))

    def test_mods_category_reads_mods(self):
        # The engine's own category is "Mod Options"; the player must see MODS on the row and the list.
        self.assertTrue(checks.options_problems(self.probe(mods_row="MOD OPTIONS")))
        self.assertTrue(checks.options_problems(self.probe(mods_subtitle="<color 1> / </color>MOD OPTIONS")))
        self.assertTrue(checks.options_problems(self.probe(mods_subtitle=False)))
        self.assertTrue(checks.options_problems(self.probe(option_rows=["DISPLAY", "MOD OPTIONS", "CREDITS"])))
        self.assertTrue(checks.options_problems(self.probe(option_rows=["MODS", "MODS"])))

    def test_new_colony_zoom_row(self):
        # Outside a map the page shows the zoom new expanded colonies start with, as the account holds it.
        chosen = self.probe(new_colony_zoom=600)
        self.assertTrue(checks.options_problems(chosen))
        chosen["page"]["rows"][2]["value"] = chosen["page"]["rows"][2]["slider"] = 600
        self.assertEqual(checks.options_problems(chosen), [])
        for broken in ("missing", "session", "second", "label", "disabled", "slider"):
            probe = self.probe()
            rows = probe["page"]["rows"]
            if broken == "missing":
                del rows[2]
            elif broken == "session":
                rows.append({"id": checks.ZOOM_OPTION, "name": checks.ZOOM_LABEL, "enabled": True})
            elif broken == "second":
                rows.reverse()
            elif broken == "label":
                rows[2]["name"] = "Max Zoom"
            elif broken == "disabled":
                rows[2]["enabled"] = False
            else:
                rows[2]["slider"] = 100
            self.assertTrue(checks.options_problems(probe), broken)
        self.assertTrue(checks.options_problems(self.probe(new_colony_zoom=None)))

    def test_failures(self):
        self.assertTrue(checks.options_problems(None))
        self.assertTrue(checks.options_problems(self.probe(error="boom")))
        self.assertTrue(checks.options_problems(self.probe(categories=["ModOptions", "ModOptions"])))
        self.assertTrue(checks.options_problems(self.probe(mods_entries=["Super Big Map", "Copy and Paste"])))
        self.assertTrue(checks.options_problems(self.probe(mods_entries=["Copy and Paste"])))
        self.assertTrue(checks.options_problems(self.probe(page={"info_entry": "Info", "rows": []})))
        self.assertTrue(checks.options_problems(self.probe(page={"info_entry": "Info", "rows": [
            {"id": checks.SCALING_OPTION, "name": "Independent x,y,z scaling", "checkbox": True}]})))
        self.assertTrue(checks.options_problems(self.probe(page={"info_entry": "Info", "rows": [
            {"id": checks.SCALING_OPTION, "name": checks.SCALING_LABEL, "checkbox": True, "checked": True}]})))
        self.assertTrue(checks.options_problems(self.probe(french={})))
        self.assertTrue(checks.options_problems(self.probe(restored_expand_map="AGRANDIR LA CARTE")))
        self.assertTrue(checks.options_problems(self.probe(closed=False)))
        self.assertTrue(checks.options_problems(self.probe(info={"panel": False})))


class OptionsExpandedTest(unittest.TestCase):
    # Vanilla far zoom (Lua/Config/camera.lua); 900% is 9x, 500% 5x, 100% vanilla with ZoomPlus off.
    VANILLA = 600

    def camera(self, percent, mode="selection"):
        return {"mode": mode, "zoom_out": self.VANILLA * percent / 100, "vanilla_zoom_out": self.VANILLA,
                "default_zoom_out": self.VANILLA * percent / 100, "zoom_plus": percent > 100}

    def probe(self, value, steps=()):
        rows = [{"id": checks.OVERVIEW_ROWS[0][0], "name": checks.OVERVIEW_ROWS[0][1], "enabled": True},
                {"id": checks.OVERVIEW_ROWS[1][0], "name": checks.OVERVIEW_ROWS[1][1], "enabled": True},
                {"id": checks.ZOOM_OPTION, "enabled": True, "value": value, "slider": value},
                {"id": checks.SCALING_OPTION, "enabled": True, "value": False, "slider": False}]
        return {"stage": "done", "closed": True, "page": {"rows": rows}, "percent": value,
                "display": ["Brightness", "UIScale"], "zoom_categories": [checks.MOD_PAGE],
                "session_value": value if value != checks.ZOOM_DEFAULT else False,
                "camera": self.camera(value), "steps": list(steps)}

    def step(self, target):
        return {"target": target, "slider": target, "edited": target, "session_value": target, "percent": target,
                "page_value": target, "camera": self.camera(target)}

    def passing(self):
        first = self.probe(900, [self.step(100), self.step(500)])
        return first, self.probe(500)

    def test_pass(self):
        self.assertEqual(checks.options_expanded_problems(*self.passing()), [])

    def test_failures(self):
        first, second = self.passing()
        first["page"]["rows"].reverse()
        self.assertTrue(checks.options_expanded_problems(first, second))  # not the first row
        first, second = self.passing()
        first["steps"][0]["camera"]["zoom_out"] = 5000
        self.assertTrue(checks.options_expanded_problems(first, second))  # 100% is not vanilla
        first, second = self.passing()
        first["steps"][0]["camera"]["zoom_plus"] = True
        self.assertTrue(checks.options_expanded_problems(first, second))  # ZoomPlus left on at 100%
        first, second = self.passing()
        first["steps"][1]["session_value"] = 900
        self.assertTrue(checks.options_expanded_problems(first, second))  # APPLY did not store it
        first, second = self.passing()
        first["steps"][1]["camera"]["zoom_out"] = 5400
        self.assertTrue(checks.options_expanded_problems(first, second))  # camera did not follow
        first, second = self.passing()
        first["camera"] = self.camera(900, mode="overview")
        first["camera"]["zoom_out"] = 20000
        self.assertTrue(checks.options_expanded_problems(first, second))  # read in overview
        first, second = self.passing()
        second["percent"] = second["page"]["rows"][2]["value"] = 900
        self.assertTrue(checks.options_expanded_problems(first, second))  # lost on reload
        first, second = self.passing()
        second["camera"]["zoom_out"] = 5400
        self.assertTrue(checks.options_expanded_problems(first, second))  # camera lost on reload
        first, second = self.passing()
        second["camera"]["vanilla_zoom_out"] = 5400
        self.assertTrue(checks.options_expanded_problems(first, second))  # patched constant taken as vanilla
        first, second = self.passing()
        second["display"].append(checks.ZOOM_OPTION)
        self.assertTrue(checks.options_expanded_problems(first, second))  # still under Display
        first, second = self.passing()
        first["zoom_categories"] = ["Display", checks.MOD_PAGE]
        self.assertTrue(checks.options_expanded_problems(first, second))  # listed twice
        first, second = self.passing()
        del first["display"]
        self.assertTrue(checks.options_expanded_problems(first, second))  # Display not looked at
        first, second = self.passing()
        first["closed"] = False
        self.assertTrue(checks.options_expanded_problems(first, second))
        first, second = self.passing()
        first["percent"] = 500
        self.assertTrue(checks.options_expanded_problems(first, second))  # wrong default
        self.assertTrue(checks.options_expanded_problems({"error": "x"}, second))

    def test_upgraded_zoom(self):
        # A 1214 colony set to 500% under Options / Display keeps it on the mod's page and camera.
        self.assertEqual(checks.upgraded_zoom_problems(500, self.probe(500), self.probe(500)), [])
        for broken in ("lost", "display", "camera", "default", "changed"):
            first, second = self.probe(500), self.probe(500)
            if broken == "lost":
                second["percent"] = second["page"]["rows"][2]["value"] = second["page"]["rows"][2]["slider"] = 900
            elif broken == "display":
                first["display"].append(checks.ZOOM_OPTION)
            elif broken == "camera":
                first["camera"] = self.camera(900)
            elif broken == "default":
                second["session_value"] = False
            else:
                second["steps"] = [self.step(100)]
            self.assertTrue(checks.upgraded_zoom_problems(500, first, second), broken)
        self.assertTrue(checks.upgraded_zoom_problems(500, {"error": "x"}, self.probe(500)))


class ZoomNewColonyTest(unittest.TestCase):
    probe = OptionsExpandedTest().probe

    @staticmethod
    def account(percent):
        return {"stage": "done", "listed": checks.MOD_PAGE, "new_colony": percent or 900,
                "account": "unset" if percent in (None, 900) else percent}

    def loaded(self):
        return {"the new colony's save": (self.probe(600), 600), "the published 1214-zoom500 save": (self.probe(500), 500),
                "the published 1213 save": (self.probe(900), 900)}

    def test_account_option(self):
        self.assertEqual(checks.zoom_account_problems("set", self.account(600), 600), [])
        self.assertEqual(checks.zoom_account_problems("restored", self.account(None), None), [])
        self.assertTrue(checks.zoom_account_problems("restored", self.account(600), None))  # still stored
        self.assertTrue(checks.zoom_account_problems("set", dict(self.account(600), new_colony=900), 600))
        self.assertTrue(checks.zoom_account_problems("set", dict(self.account(600), listed="Display"), 600))
        self.assertTrue(checks.zoom_account_problems("set", {"error": "boom"}, 600))
        self.assertTrue(checks.zoom_account_problems("set", None, 600))

    def test_pass(self):
        self.assertEqual(checks.zoom_new_colony_problems(self.probe(600), 600, self.loaded(), True), [])

    def test_failures(self):
        # A new colony at the default: the choice made outside the map was ignored.
        self.assertTrue(checks.zoom_new_colony_problems(self.probe(900), 600, self.loaded(), True))
        # A save took the account's value instead of its own.
        for name in self.loaded():
            loaded = self.loaded()
            loaded[name] = (self.probe(700), loaded[name][1])
            self.assertTrue(checks.zoom_new_colony_problems(self.probe(600), 600, loaded, True), name)
        # The new-colony row must not be on the page of an expanded game.
        first = self.probe(600)
        first["page"]["rows"].append({"id": checks.ACCOUNT_ZOOM_OPTION, "enabled": True})
        self.assertTrue(checks.zoom_new_colony_problems(first, 600, self.loaded(), True))
        loaded = self.loaded()
        loaded["the new colony's save"][0]["steps"] = [{"target": 100}]
        self.assertTrue(checks.zoom_new_colony_problems(self.probe(600), 600, loaded, True))  # the check changed it
        self.assertTrue(checks.zoom_new_colony_problems(self.probe(600), 600, self.loaded(), False))  # not restored
        self.assertTrue(checks.zoom_new_colony_problems({"error": "x"}, 600, self.loaded(), True))

    def test_account_is_always_set_back(self):
        runner = run.Runner(Path("."), "local", Path(tempfile.mkdtemp()), lambda m: None)
        calls = []

        @contextlib.contextmanager
        def session(entry, name, *args, **kwargs):
            entry.setdefault("sessions", []).append({"name": name})
            yield object()

        def zoom_account(game, entry, key, percent):
            calls.append(percent)
            return True

        def fresh(*args, **kwargs):
            raise run.GameError("START failed")

        runner.session, runner.zoom_account, runner.fresh = session, zoom_account, fresh
        report = runner.run(["zoom-new-colony"])
        self.assertFalse(report["passed"])
        self.assertEqual(calls, [run.Runner.NEW_COLONY_ZOOM, None])


def played_result():
    """A gameplay.lua result where everything a player did worked."""
    untouched = {"changed": 0, "max": 0, "samples": 441}
    return {"stage": "done", "boxes": False, "steps": {
        "landing": {"placed": True, "landed": True, "command": "CmdUnload", "after_place": dict(untouched),
                    "after_landing": dict(untouched), "rocket_above_ground": 0},
        "building": {"placed": True, "completed": True, "pad_spread": 0, "ground": {"changed": 30, "max": 90}},
        "elevator": {"placed": True, "cursor_ok": True, "elevator_maps": [1, 2], "unlocked": True,
                     "surface": dict(untouched), "underground": dict(untouched)},
        "underground": {"current": True, "prepared": True, "failed": False, "back": True,
                        "darkness": {"current": True, "environment": "Underground", "expanded": True,
                                     "strength": 100, "mark": checks.MARK_FLAG, "status": {"marking": True}}},
    }}


class GameplayTest(unittest.TestCase):
    def test_a_colony_played_as_a_player_does_passes(self):
        self.assertEqual(checks.gameplay_problems(played_result()), [])

    def test_each_player_action_that_goes_wrong_is_reported(self):
        cases = [
            (("landing", "after_landing"), {"changed": 12, "max": 900}, "ground under the pad changed"),
            (("landing", "landed"), False, "did not land"),
            (("building", "pad_spread"), 400, "pad is not flat"),
            (("elevator", "surface"), {"changed": 3, "max": 50}, "surface end changed"),
            (("elevator", "elevator_maps"), [1], "Elevator ends on maps"),
            (("elevator", "unlocked"), False, "not unlocked"),
            (("underground", "prepared"), False, "did not open a prepared underground"),
            (("underground", "back"), False, "did not return"),
        ]
        for (step, key), value, expected in cases:
            result = played_result()
            result["steps"][step][key] = value
            problems = checks.gameplay_problems(result)
            self.assertTrue(any(expected in p for p in problems), (step, key, problems))

    def test_a_step_that_errors_or_never_ran_is_reported(self):
        result = played_result()
        result["steps"]["elevator"] = {"error": "no linked surface passage"}
        del result["steps"]["underground"]
        self.assertEqual(checks.gameplay_problems(result),
                         ["elevator: no linked surface passage", "underground: did not run"])
        self.assertEqual(checks.gameplay_problems({"error": "boom"}), ["gameplay: boom"])

    def test_the_underground_must_be_completely_dark(self):
        result = played_result()
        result["steps"]["underground"]["darkness"]["strength"] = 0
        self.assertTrue(any("darkness strength" in p for p in checks.gameplay_problems(result)))

    def test_main_menu_and_the_loaded_colony(self):
        self.assertEqual(checks.main_menu_problems({"menu": True, "gameplay": False}), [])
        self.assertTrue(checks.main_menu_problems({"menu": False, "gameplay": True}))
        played = {"elevator_maps": [1, 2], "factories": 1, "unlocked": True, "underground_prepared": True,
                  "landed_rockets": 1}
        self.assertEqual(checks.played_problems(played), [])
        for key, value in (("elevator_maps", []), ("factories", 0), ("underground_prepared", False),
                           ("landed_rockets", 0)):
            broken = dict(played, **{key: value})
            self.assertTrue(checks.played_problems(broken), key)

    def test_the_job_plays_saves_leaves_and_loads_in_one_game(self):
        source = (HERE / "run.py").read_text(encoding="utf-8")
        body = source[source.index("def job_gameplay"):source.index("def job_console_fallback")]
        order = [body.index(name) for name in ('"gameplay.lua"', '"save_game.lua"', '"main_menu.lua"',
                                               "self.load(", '"gameplay_loaded.lua"')]
        self.assertEqual(order, sorted(order))
        self.assertEqual(body.count("self.session("), 1)
        script = (HERE / "lua" / "gameplay.lua").read_text(encoding="utf-8")
        # The UI paths: placement as the construction mode's click does (from_ui), the HUD buttons.
        self.assertIn("c:Place(nil, nil, nil, nil, true, true)", script)
        self.assertIn("rocket:OnPinClicked(false)", script)
        self.assertIn('IsKindOf(w, "HUDButtonMapSwitch")', script)
        self.assertNotIn("ChangeCurrentMapSlot", script)


class OrderAndFixtureTest(unittest.TestCase):
    def test_slowest_site_and_its_save_reload_come_first(self):
        jobs = run.default_jobs()
        # Independent X, Y, Z scaling is the slowest mode: it runs first, on the slowest site.
        self.assertEqual(jobs[0], "independent")
        self.assertEqual(jobs[1:3], ["t1:57S168E", "decorations"])
        self.assertEqual(jobs[3:8], ["fresh-plain", "upgrade:1214-zoom500", "upgrade:1214", "upgrade:1213",
                                     "older-game-save"])
        self.assertEqual(jobs[8:15], ["darkness", "gameplay", "notice", "options", "options-expanded",
                                      "zoom-new-colony", "console-fallback"])
        # The release-executable order of 2026-12-06 (AGENTS.md).
        self.assertEqual(jobs[15:20], ["t1:61N136W", "t1:17S11W", "t1:24S74W", "t1:45S120W", "t1:15S67E"])
        # Phobos (other mods) only after everything else.
        self.assertEqual(jobs[20:], ["fresh-phobos"])

    def test_each_build_upgrades_from_its_own_saves(self):
        # Steam 1.2 refuses saves from 405907 ("from an older version"): its upgrade jobs load saves
        # the release made on Steam 1.2 (published.json key RELEASE@nda).
        fixtures = {"1214": {"file": "local"}, "1214@nda": {"file": "nda"}, "1300": {"file": "local"}}
        with unittest.mock.patch.dict(run.PUBLISHED, fixtures, clear=True):
            self.assertEqual(run.published_fixture("1214", "local")["file"], "local")
            self.assertEqual(run.published_fixture("1214", "nda")["file"], "nda")
            self.assertIsNone(run.published_fixture("1213", "nda"))
            self.assertEqual([j for j in run.default_jobs() if j.startswith("upgrade:")], ["upgrade:1300", "upgrade:1214"])
            runner = run.Runner(Path("."), "nda", Path(tempfile.mkdtemp()), lambda m: None)
            # A release that runs on Steam 1.2 needs its Steam 1.2 save: a missing one fails loudly.
            entry = {"problems": []}
            runner.job_upgrade("upgrade:1300", entry)
            self.assertTrue(entry["problems"] and "--build nda" in entry["problems"][0], entry)
            # 1213 and 1214 cannot start an expanded colony on Steam 1.2: skipped, with the reason.
            for release in ("1214", "1214-zoom500", "1213"):
                entry = {"problems": []}
                with unittest.mock.patch.dict(run.PUBLISHED, {release: {"file": "local"}}, clear=True):
                    runner.job_upgrade(f"upgrade:{release}", entry)
                self.assertEqual(entry["problems"], [])
                self.assertIn("Steam 1.2", entry["skipped"])

    def test_a_load_fails_on_an_unanswered_question(self):
        waited = {"stage": "loading", "question": {"class": "StdMessageDialog", "text": "older version | OK",
                                                   "waited": run.UNANSWERED_MS + 1}}
        self.assertIn("older version", run.unanswered_question(waited))
        self.assertIsNone(run.unanswered_question(dict(waited, question=dict(waited["question"], waited=10))))
        self.assertIsNone(run.unanswered_question({"stage": "loading"}))
        g = game.Game(Path("."), "nda", "x", [], Path(tempfile.mkdtemp()), lambda m: None)
        g.state = lambda expr, timeout=15: waited
        with self.assertRaises(game.GameError) as caught:
            g.wait("SBM_DUAL_LOAD", ("done", "error"), 30, fail=run.unanswered_question)
        self.assertIn("unanswered StdMessageDialog", str(caught.exception))
        source = (game.LUA / "load_anyway.lua").read_text(encoding="utf-8")
        ok, err = lua_parses(game.render("load_anyway.lua", {"older_game": True}))
        self.assertTrue(ok, err)
        self.assertIn("older version", source)

    def test_older_game_save_ends_at_a_working_main_menu(self):
        loaded = {"stage": "error", "older_game_refused": "older version | OK"}
        menu = {"menu": True, "gameplay": False, "loading": False, "mod": True, "active": False, "modal": False}
        self.assertEqual(checks.older_game_problems(loaded, menu), [])
        self.assertTrue(checks.older_game_problems(dict(loaded, older_game_refused=None), menu))
        self.assertTrue(checks.older_game_problems(dict(loaded, stage="loading"), menu))
        self.assertTrue(checks.older_game_problems(loaded, None))
        for change in ({"menu": False}, {"gameplay": True}, {"loading": True}, {"mod": False}, {"active": True},
                       {"modal": "StdMessageDialog"}):
            self.assertTrue(checks.older_game_problems(loaded, dict(menu, **change)), change)
        self.assertIn("older-game-save", run.default_jobs())

    def test_independent_scaling_option_is_always_turned_off_again(self):
        runner = run.Runner(Path("."), "local", Path(tempfile.mkdtemp()), lambda m: None)
        calls = []

        @contextlib.contextmanager
        def session(entry, name, *args, **kwargs):
            entry.setdefault("sessions", []).append({"name": name})
            yield object()

        def scaling_option(game, on):
            calls.append(on)
            return IndependentScalingTest.option(on)

        def fresh(*args, **kwargs):
            raise run.GameError("START failed")

        runner.session, runner.scaling_option, runner.fresh = session, scaling_option, fresh
        runner.vanilla_twin = lambda entry, site: ({"by_entity": {}}, [])
        report = runner.run(["independent"])
        self.assertFalse(report["passed"])
        self.assertEqual(calls, [True, False])
        self.assertTrue(report["jobs"][0]["option_restored"])

    def test_phobos_runs_only_after_every_other_job_passed(self):
        for failing in (None, "t1:57S168E"):
            runner = run.Runner(Path("."), "local", Path(tempfile.mkdtemp()), lambda m: None)
            ran = []

            def job(name, entry, failing=failing):
                ran.append(name)
                if name == failing:
                    entry["problems"].append("boom")

            runner.job_t1 = runner.job_fresh = job
            report = runner.run(["t1:57S168E", "fresh-plain", "fresh-phobos"])
            phobos = report["jobs"][-1]
            if failing:
                self.assertEqual(ran, ["t1:57S168E", "fresh-plain"])
                self.assertFalse(phobos["passed"])
                self.assertIn("not run", phobos["problems"][0])
            else:
                self.assertEqual(ran, ["t1:57S168E", "fresh-plain", "fresh-phobos"])
                self.assertTrue(report["passed"])

    def test_sites(self):
        for site in run.SITES["sites"]:
            self.assertTrue(-2 ** 63 <= site["underground_seed"] < 2 ** 63, site["site"])
            self.assertTrue(site["seed_text"])
        self.assertNotEqual(run.SITES["colony"]["mystery"], "MirrorSphereMystery")

    def test_published_fixtures(self):
        # The upgrade comes from the published release (1214) and the one before it, each made on
        # 405907 with no DLC so one save serves both builds; one 1214 save has a player-set zoom.
        self.assertEqual(sorted(run.PUBLISHED), ["1213", "1214", "1214-zoom500"])
        self.assertEqual(run.PUBLISHED["1214-zoom500"]["zoom"], 500)
        self.assertNotIn("zoom", run.PUBLISHED["1214"])
        self.assertEqual(run.PUBLISHED["1214-zoom500"]["snapshot"], run.PUBLISHED["1214"]["snapshot"])
        for release, entry in run.PUBLISHED.items():
            self.assertEqual(len(entry["sha256"]), 64)
            self.assertTrue(entry["file"].endswith(".savegame.sav"))
            self.assertIn(release, entry["file"])
            self.assertIn("no DLC", entry["source"])
            self.assertTrue(Path(entry["folder"]).is_absolute())
            self.assertEqual(entry["snapshot"]["sectors"], 400)

    def test_published_save_is_copied_only_when_verified(self):
        origin, target = Path(tempfile.mkdtemp()), Path(tempfile.mkdtemp())
        (origin / "a.savegame.sav").write_bytes(b"release")
        published = {"file": "a.savegame.sav", "folder": str(origin), "sha256": run.sha256(origin / "a.savegame.sav")}
        placed = run.Runner.place_published(published, target)
        self.assertEqual(placed.read_bytes(), b"release")
        self.assertEqual(run.Runner.place_published(published, origin), origin / "a.savegame.sav")
        (target / "a.savegame.sav").unlink()
        with self.assertRaises(run.GameError):
            run.Runner.place_published(dict(published, sha256="0" * 64), target)
        self.assertFalse((target / "a.savegame.sav").exists())

    def test_cli_rejects_unknown_build(self):
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            run.main(["--builds", "retail", "--out", tempfile.mkdtemp()])


if __name__ == "__main__":
    unittest.main()
