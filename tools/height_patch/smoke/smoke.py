"""Live smoke test of the native height patch on Steam 1.2 MarsDebug.exe (15S67E expanded)."""
import json, subprocess, sys, time
from pathlib import Path
HERE = Path(__file__).resolve().parent
DB = Path("D:/PROJS/SMR/super-big-map-upgrades/tests/compatibility/live/dual_build")
sys.path.insert(0, str(DB))
from game import Game, ROOT, TCL  # noqa: E402
import run as R  # noqa: E402

HELPER = HERE.parent / "helper" / "sbm_height_patch.exe"
OUT = HERE / "out"; OUT.mkdir(exist_ok=True)
log = lambda m: print(m, flush=True)

def helper(pid, *args):
    p = subprocess.run([str(HELPER), *map(str, args), "--pid", str(pid), "--"], capture_output=True, text=True, timeout=60)
    log("helper %s -> %s %s" % (" ".join(map(str, args)), p.returncode, p.stdout.strip()))
    return p.stdout.strip()

def exercise(g, label, write=False, run_ms=0):
    path = OUT / ("ex_%s.lua" % label)
    path.write_text("local P = {label=%r, write=%s, run_ms=%d}\n" % (label, "true" if write else "false", run_ms)
                    + (HERE / "exercise.lua").read_text(), encoding="utf-8", newline="\n")
    g.run_file(path)
    return g.wait("SBM_HP_EX and SBM_HP_EX[%r]" % label, ("done", "error"), run_ms / 1000 + 300)


def probe(g, label):
    path = OUT / ("probe_%s.lua" % label)
    path.write_text("local P = {label=%r}\n" % label + (HERE / "probe.lua").read_text(), encoding="utf-8")
    g.run_file(path)
    return g.state("SBM_HP_SMOKE[%r]" % label, timeout=30)

g = Game(Path("D:/PROJS/SMR/smr-harness"), "nda", "sbm-hp-smoke", [ROOT, TCL], OUT / "work", log)
results = {}
try:
    results["boot"] = g.start()
    pid = g.process()["pid"]
    log("pid %s" % pid)
    created = g.run("fresh_colony.lua", R.site_params("15S67E", phobos=False, save=False, label=""))
    created = g.wait("SBM_DUAL_FRESH", ("done", "error"), 1500)
    results["created"] = {k: created.get(k) for k in ("stage", "t1", "error")}
    results["status0"] = helper(pid, "status")
    results["before"] = probe(g, "before")
    g.run_file(HERE / "view.lua")
    results["view"] = g.wait("SBM_HP_VIEW", ("done", "error"), 120)
    time.sleep(2)
    g.screenshot(OUT / "before.png")
    st = results["status0"]
    rw = int(st.split(" rw=")[1].split()[0]); rh = int(st.split(" rh=")[1].split()[0])
    catcher = subprocess.Popen([sys.executable, str(HERE.parent / "catcher.py"), str(pid), "400", str(OUT / "catch.json")],
                               stdout=open(OUT / "catch.log", "w"), stderr=subprocess.STDOUT)
    time.sleep(3)
    results["enable"] = helper(pid, "enable", rw, rh)
    time.sleep(3)
    g.screenshot(OUT / "on_view.png")
    results["on"] = probe(g, "on")
    results["status_on"] = helper(pid, "status")
    results["ex_on"] = exercise(g, "on", write=True, run_ms=60000)
    g.screenshot(OUT / "on_after_run.png")
    results["on2"] = probe(g, "on2")
    time.sleep(2)
    g.screenshot(OUT / "on.png")
    results["disable"] = helper(pid, "disable")
    time.sleep(2)
    results["off"] = probe(g, "off")
    results["ex_off"] = exercise(g, "off")
    g.screenshot(OUT / "off.png")
    results["status_off"] = helper(pid, "status")
finally:
    try:
        catcher.wait(120)
    except Exception:
        pass
    (OUT / "results.json").write_text(json.dumps(results, indent=1, default=str))
    g.stop()
    text = g.log_text() or ""
    (OUT / "game.log").write_text(text, encoding="utf-8")
