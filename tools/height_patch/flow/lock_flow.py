"""Live check of the height patch row's lock (version 1262) on Steam 1.2 MarsDebug.exe:
main menu (editable) -> option on -> load the patched save from flow.py, Apply -> in the colony the
row is read-only, a reset of the page to defaults leaves it on and the patch bound.
Needs out/flow.json from flow.py (its save). Results in out_lock/lock.json."""
import json, sys, time
from pathlib import Path
HERE = Path(__file__).resolve().parent
DB = HERE.parents[2] / "tests" / "compatibility" / "live" / "dual_build"
sys.path.insert(0, str(DB))
from game import Game, ROOT, TCL, prelude  # noqa: E402
from restore_option import restore_option_off  # noqa: E402

OUT = HERE / "out_lock"; OUT.mkdir(exist_ok=True)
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

# --retail: Steam's Mars.exe (release) instead of MarsDebug.exe, with the save of flow.py --retail.
RETAIL = "--retail" in sys.argv[1:]
if RETAIL:
    import os
    os.environ["SBM_DUAL_BUILD_RETAIL"] = "1"
    OUT = HERE / "out_lock_retail"; OUT.mkdir(exist_ok=True)
save = json.loads((HERE / ("out_retail" if RETAIL else "out") / "flow.json").read_text())["save"]
g = Game(Path("D:/PROJS/SMR/smr-harness"), "nda", "super-big-map", [ROOT, TCL], OUT / "work", log)
res, problems = {}, []
try:
    res["boot"] = g.start()
    res["menu"] = flow(g, "hp_lock.lua", "menu")
    log("menu: %s" % json.dumps(res["menu"]))
    m = res["menu"]
    if m.get("gameplay") or m.get("locked") or m.get("read_only") or m.get("reset_skips") or m.get("hidden"):
        problems.append("the main menu row is not editable")
    res["option_on"] = flow(g, "hp_option.lua", "option_on", on=True)
    g.run("load_save.lua", {"file": save})
    deadline, answered = time.monotonic() + 600, False
    while time.monotonic() < deadline and not answered:
        time.sleep(3)
        try:
            run(g, "hp_answer.lua", {"answer": "ok"})
            answered = g.state("SBM_HP_ANSWER", timeout=10) is True
        except Exception:
            pass
    res["answered"] = answered
    loaded = g.wait("SBM_DUAL_LOAD", ("done", "error"), 600)
    res["loaded"] = {k: loaded.get(k) for k in ("stage", "error", "expanded", "active_slot")}
    time.sleep(5)
    res["colony"] = flow(g, "hp_lock.lua", "colony", tamper=True)
    log("colony: %s" % json.dumps(res["colony"]))
    c = res["colony"]
    if not (c.get("gameplay") and c.get("locked") and c.get("read_only") is True and c.get("reset_skips")):
        problems.append("the colony row is not locked")
    if c.get("hidden"):
        problems.append("the locked row is hidden")
    if not (c.get("bound") and c.get("value_after_reset") is True and c.get("option_after_reset") is True
            and c.get("bound_after_reset")):
        problems.append("a reset to defaults changed the option or the patch")
    g.screenshot(OUT / "colony.png")
finally:
    problem = restore_option_off(g, flow, log)
    if problem:
        problems.append(problem)
    res["problems"] = problems
    (OUT / "lock.json").write_text(json.dumps(res, indent=1, default=str))
    try:
        (OUT / "game.log").write_text(g.log_text() or "", encoding="utf-8")
    except Exception:
        pass
    g.stop()
log("problems: %s" % (problems or "none"))
sys.exit(1 if problems else 0)
