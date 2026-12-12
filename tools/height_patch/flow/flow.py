"""Live flow of the height patch option on Steam 1.2 MarsDebug.exe through smr-harness:
option on -> new expanded colony (15S67E) -> patch bound during the stretch -> save -> load ->
Apply -> option off (uninstalled). Results in out/flow.json."""
import json, sys, time
from pathlib import Path
HERE = Path(__file__).resolve().parent
DB = HERE.parents[2] / "tests" / "compatibility" / "live" / "dual_build"
sys.path.insert(0, str(DB))
from game import Game, ROOT, TCL, prelude  # noqa: E402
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
g = Game(Path("D:/PROJS/SMR/smr-harness"), "nda", "sbm-hp-flow-rel" if RETAIL else "sbm-hp-flow",
         [ROOT, TCL], OUT / "work", log)
res = {}
try:
    res["boot"] = g.start()
    res["option_on"] = flow(g, "hp_option.lua", "option_on", on=True)
    log("option on: %s" % json.dumps(res["option_on"]))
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
    res["option_off"] = flow(g, "hp_option.lua", "option_off", on=False)
    res["after_off"] = flow(g, "hp_state.lua", "after_off")
    log("after off: %s" % json.dumps(res["after_off"]))
    g.screenshot(OUT / "off.png")
finally:
    (OUT / "flow.json").write_text(json.dumps(res, indent=1, default=str))
    try:
        (OUT / "game.log").write_text(g.log_text() or "", encoding="utf-8")
    except Exception:
        pass
    g.stop()
