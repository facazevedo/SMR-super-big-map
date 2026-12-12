"""Live check of Cancel on the height patch load question (version 1263) on Steam 1.2 MarsDebug.exe:
load the patched save from flow.py, answer Cancel -> the game is back at the main menu with no
colony running and the patch unbound. Needs out/flow.json from flow.py. Results in out_cancel/."""
import json, sys, time
from pathlib import Path
HERE = Path(__file__).resolve().parent
DB = HERE.parents[2] / "tests" / "compatibility" / "live" / "dual_build"
sys.path.insert(0, str(DB))
from game import Game, ROOT, TCL, prelude  # noqa: E402
from restore_option import restore_option_off  # noqa: E402

OUT = HERE / "out_cancel"; OUT.mkdir(exist_ok=True)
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

MENU = ("(function() local S; for _, m in ipairs(ModsLoaded or {}) do if m.id == 'SuperBigMap' then S = rawget(m.env, 'SuperBigMap') end end"
        " return { menu = GetPreGameMainMenu() ~= nil,"
        " gameplay = GameState.gameplay and true or false, main_map = rawget(_G, 'MainMap') and true or false,"
        " bound = S and S.HeightPatch.Status().bound or false } end)()")

# --retail: Steam's Mars.exe (release) instead of MarsDebug.exe, with the save of flow.py --retail.
RETAIL = "--retail" in sys.argv[1:]
if RETAIL:
    import os
    os.environ["SBM_DUAL_BUILD_RETAIL"] = "1"
    OUT = HERE / "out_cancel_retail"; OUT.mkdir(exist_ok=True)
save = json.loads((HERE / ("out_retail" if RETAIL else "out") / "flow.json").read_text())["save"]
g = Game(Path("D:/PROJS/SMR/smr-harness"), "nda", "super-big-map", [ROOT, TCL], OUT / "work", log)
res, problems = {}, []
try:
    res["boot"] = g.start()
    g.run("load_save.lua", {"file": save})
    deadline, answered = time.monotonic() + 600, False
    while time.monotonic() < deadline and not answered:
        time.sleep(3)
        try:
            run(g, "hp_answer.lua", {"answer": "cancel"})
            answered = g.state("SBM_HP_ANSWER", timeout=10) is True
        except Exception:
            pass
    res["answered"] = answered
    if not answered:
        problems.append("the load question never appeared")
    state = None
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        time.sleep(3)
        try:
            state = g.state(MENU, timeout=10)
        except Exception:
            continue
        if isinstance(state, dict) and state.get("menu") and not state.get("gameplay"):
            break
    res["after_cancel"] = state
    log("after cancel: %s" % json.dumps(state))
    if not (isinstance(state, dict) and state.get("menu") and not state.get("gameplay") and not state.get("bound")):
        problems.append("Cancel did not return to the main menu")
    g.screenshot(OUT / "after_cancel.png")
finally:
    problem = restore_option_off(g, flow, log)
    if problem:
        problems.append(problem)
    res["problems"] = problems
    (OUT / "cancel.json").write_text(json.dumps(res, indent=1, default=str))
    try:
        (OUT / "game.log").write_text(g.log_text() or "", encoding="utf-8")
    except Exception:
        pass
    g.stop()
log("problems: %s" % (problems or "none"))
sys.exit(1 if problems else 0)
