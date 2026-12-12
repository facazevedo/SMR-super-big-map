"""Live flow of the height patch option on Steam 1.2 MarsDebug.exe through smr-harness:
option on -> new expanded colony (15S67E) -> patch bound during the stretch -> save -> load ->
Apply -> heights above 655.35 m (whole-map elevation reading, flatten at the highest vertex, a
720 m SetHeightCircle plateau made buildable and built on) -> option off in the colony keeps the patch bound (locked, version 1262) -> exit to the main
menu releases it. --retail: Steam's Mars.exe. --from-save: reuse the save of the previous run
instead of creating a colony. Results in out/flow.json (out_retail/)."""
import json, sys, time
from pathlib import Path
HERE = Path(__file__).resolve().parent
DB = HERE.parents[2] / "tests" / "compatibility" / "live" / "dual_build"
sys.path.insert(0, str(DB))
from game import Game, ROOT, TCL, prelude  # noqa: E402
from restore_option import restore_option_off  # noqa: E402
import run as R  # noqa: E402

OUT = HERE / "out"; OUT.mkdir(exist_ok=True)
log = lambda m: print(m, flush=True)
n = [0]

def run(g, name, params):
    n[0] += 1
    path = OUT / ("%02d_%s" % (n[0], name))
    path.write_text(prelude(params) + (HERE / name).read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    g.run_file(path)

def flow(g, name, label, limit=120, **params):
    run(g, name, dict(params, label=label))
    return g.wait("SBM_HP_FLOW and SBM_HP_FLOW[%r]" % label, ("done", "error"), limit)

# --retail: Steam's Mars.exe (release) instead of MarsDebug.exe, as its own instance.
RETAIL = "--retail" in sys.argv[1:]
if RETAIL:
    import os
    os.environ["SBM_DUAL_BUILD_RETAIL"] = "1"
    OUT = HERE / "out_retail"; OUT.mkdir(exist_ok=True)
g = Game(Path("D:/PROJS/SMR/smr-harness"), "nda", "super-big-map", [ROOT, TCL], OUT / "work", log)
MENU = ("(function() local S; for _, m in ipairs(ModsLoaded or {}) do if m.id == 'SuperBigMap' then S = rawget(m.env, 'SuperBigMap') end end"
        " return { menu = GetPreGameMainMenu() ~= nil,"
        " gameplay = GameState.gameplay and true or false, main_map = rawget(_G, 'MainMap') and true or false,"
        " bound = S and S.HeightPatch.Status().bound or false } end)()")
FROM_SAVE = "--from-save" in sys.argv[1:]
previous = json.loads((OUT / "flow.json").read_text()) if FROM_SAVE else {}
res, problems = {}, []
try:
    res["boot"] = g.start()
    res["option_on"] = flow(g, "hp_option.lua", "option_on", on=True)
    log("option on: %s" % json.dumps(res["option_on"]))
    if FROM_SAVE:
        created = {"t1": True, "saves": {"previous": {"file": previous["save"]}}}
    else:
        g.run("fresh_colony.lua", R.site_params("15S67E", phobos=False, save=True, label="hp"))
        created = g.wait("SBM_DUAL_FRESH", ("done", "error"), 1500)
    res["created"] = {k: v for k, v in created.items() if k not in ("snapshot",)}
    res["failures"] = g.state("(function() local S; for _, m in ipairs(ModsLoaded) do if m.id == 'SuperBigMap' then S = rawget(m.env, 'SuperBigMap') end end "
                              "return {stretch = MainMap and MainMap.SuperBigMapSurfaceStretchFailed, optimization = S and S.State.optimization_failures, "
                              "patch = S and S.HeightPatch.Status()} end)()", timeout=20)
    log("failures: %s" % json.dumps(res["failures"], default=str)[:3000])
    log("created: %s" % json.dumps(res["created"], default=str)[:600])
    if not created.get("t1"):
        res["diag"] = flow(g, "hp_diag.lua", "diag")
        log("diag: %s" % json.dumps(res["diag"], default=str)[:4000])
    res["new"] = flow(g, "hp_state.lua", "new")
    log("new: %s" % json.dumps(res["new"]))
    g.screenshot(OUT / "new.png")
    save = None
    for v in (created.get("saves") or {}).values():
        if isinstance(v, dict) and v.get("file"): save = v["file"]
    res["save"] = save
    if save:
        g.run("load_save.lua", {"file": save})
        deadline = time.monotonic() + 600
        answered = False
        while time.monotonic() < deadline and not answered:
            time.sleep(3)
            try:
                run(g, "hp_answer.lua", {"answer": "ok"})
                answered = g.state("SBM_HP_ANSWER", timeout=10) is True
            except Exception as e:  # loading
                pass
        res["answered"] = answered
        loaded = g.wait("SBM_DUAL_LOAD", ("done", "error"), 600)
        res["loaded"] = {k: loaded.get(k) for k in ("stage", "error", "expanded", "active_slot")}
        time.sleep(5)
        res["after_load"] = flow(g, "hp_state.lua", "after_load")
        log("after load: %s" % json.dumps(res["after_load"]))
        g.screenshot(OUT / "loaded.png")
    else:
        problems.append("no save was written")
    if not (res.get("after_load") or {}).get("bound"):
        problems.append("the loaded colony is not patched")
    res["high"] = flow(g, "hp_high.lua", "high", limit=300)
    log("high: %s" % json.dumps(res["high"], default=str))
    hi = res["high"]
    area, raw = hi.get("area") or {}, hi.get("raw") or {}
    if hi.get("error") or not hi.get("bound"):
        problems.append("the high probe did not run on the patched surface: %s" % hi.get("error"))
    elif raw.get("max", 0) > 49151 and not (65535 < area.get("max", 0) <= 87380
                                            and area["max"] >= hi.get("expected_max_at_least", 0)):
        problems.append("the whole-map elevation reading is capped: %s" % area)
    target = hi.get("target") or 0
    before, after = hi.get("before") or {}, hi.get("after") or {}
    if target <= 65535:
        problems.append("no ground above 655.35 m to flatten (target %s)" % target)
    elif not (abs(after.get("center", 0) - target) <= 150 and after.get("min", 0) >= min(before.get("min", 0), target) - 150):
        problems.append("the flatten above 655.35 m wrapped (%s): target %s before %s after %s"
                        % (hi.get("mode"), target, before, after))
    hexz = (hi.get("hex") or {}).get("z", 0)
    hext = (hi.get("hex") or {}).get("terrain", 0)
    if hexz and abs(hexz - hext) > 600:
        problems.append("BuildableGrid.GetZ is not in world units: z %s on ground at %s" % (hexz, hext))
    g.screenshot(OUT / "high.png")
    # Building above 655.35 m: a 720 m plateau from SetHeightCircle (and a 600 m control), the
    # buildable grid rebuilt, a construction flatten with a building's shape on it.
    Z = 72000
    res["plateau"] = flow(g, "hp_plateau.lua", "plateau", limit=600, x=6000, y=6000, inner=6000, outer=9000, cx=6000, cy=4800, cz=60000,
                          z=Z, bump_inner=1000, bump_outer=1400, bump_z=Z + 2000,
                          entities=["StirlingGenerator", "MoistureVaporator", "SolarPanelBig", "FuelFactory"])
    log("plateau: %s" % json.dumps(res["plateau"], default=str))
    pl = res["plateau"]
    circle, flat = pl.get("circle") or {}, pl.get("flatten") or {}
    if pl.get("error") or not pl.get("bound"):
        problems.append("the plateau probe did not run on the patched surface: %s" % pl.get("error"))
    else:
        if not (abs(circle.get("min", 0) - Z) <= 50 and abs(circle.get("max", 0) - Z) <= 50):
            problems.append("SetHeightCircle above 655.35 m did not reach %d: %s" % (Z, circle))
        if abs((pl.get("get_z") or 0) - Z) > 150:
            problems.append("the plateau hex is not buildable at its world height: GetZ %s" % pl.get("get_z"))
        if abs((pl.get("hex_max") or 0) - Z) > 150:
            problems.append("HexMaxHeight on the plateau is %s, not about %d" % (pl.get("hex_max"), Z))
        plateau_n = (pl.get("plateau_hexes") or {}).get("buildable", 0)
        control_n = (pl.get("control_hexes") or {}).get("buildable", 0)
        if plateau_n < 50 or plateau_n + 5 < control_n:
            problems.append("the 720 m plateau has %d buildable hexes, the 600 m control %d" % (plateau_n, control_n))
        if not pl.get("shape"):
            problems.append("no building flatten shape was found: %s" % pl.get("shapes"))
        if (pl.get("bump") or {}).get("center", 0) < Z + 1000:
            problems.append("the bump before the flatten was not raised: %s" % pl.get("bump"))
        if not (abs(flat.get("min", 0) - Z) <= 150 and abs(flat.get("max", 0) - Z) <= 150):
            problems.append("the construction flatten above 655.35 m did not level the bump to the plateau: %s" % flat)
    g.screenshot(OUT / "plateau.png")
    res["option_off"] = flow(g, "hp_option.lua", "option_off", on=False)
    res["after_off"] = flow(g, "hp_state.lua", "after_off")
    log("after off: %s" % json.dumps(res["after_off"]))
    if not res["after_off"].get("bound"):
        problems.append("turning the option off in a running colony released the patch")
    run(g, "hp_exit.lua", {})
    state, deadline = None, time.monotonic() + 180
    while time.monotonic() < deadline:
        time.sleep(3)
        try:
            state = g.state(MENU, timeout=10)
        except Exception:
            continue
        if isinstance(state, dict) and state.get("menu") and not state.get("gameplay"):
            break
    res["menu"] = state
    log("menu: %s" % json.dumps(state))
    if not (isinstance(state, dict) and state.get("menu") and not state.get("gameplay") and not state.get("bound")):
        problems.append("leaving the colony did not release the patch")
    g.screenshot(OUT / "menu.png")
finally:
    problem = restore_option_off(g, flow, log)
    if problem:
        problems.append(problem)
    res["problems"] = problems
    (OUT / "flow.json").write_text(json.dumps(res, indent=1, default=str))
    try:
        (OUT / "game.log").write_text(g.log_text() or "", encoding="utf-8")
    except Exception:
        pass
    g.stop()
log("problems: %s" % (problems or "none"))
sys.exit(1 if problems else 0)
