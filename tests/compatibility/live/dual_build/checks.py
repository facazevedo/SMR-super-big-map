"""Pass/fail rules for the dual-build live regression suite.

Every function takes recorded evidence (plain dicts from the game, or image statistics) and
returns a list of problems; an empty list is a pass. Nothing here talks to a game, so the rules
are covered by host tests (test_dual_build.py).
"""

import math
import re

STOCK_BUFFER = 96 * 1024 * 1024
PHOBOS_BUFFER = 128 * 1024 * 1024
MARK_FLAG = 1396853041
EXPECTED_BUILD = {
    # Steam app 3215050: the public 1.2 release since 2026-12-09 (nda_server, Lua 411442, preceded it).
    "nda": {"id": "steam_1_2", "lua": 411514, "assets": 35171, "shader_route": "recovered", "mesh_route": "console"},
    "local": {"id": "legacy_1_1", "lua": 405907, "assets": 33225, "shader_route": "direct", "mesh_route": "direct"},
}
# The release executables (the default; what players run). The Steam release Mars.exe reaches the
# engine table through GedUnserialize; 405907 needs no route.
EXPECTED_RELEASE = {
    "nda": {"shader_route": "ged_unserialize", "mesh_route": "recovered"},
    "local": {"shader_route": "direct", "mesh_route": "direct"},
}
# NDA shader routes: "recovered" where mod code can inspect ModEditor.Open's environment,
# "ged_unserialize" through GedUnserialize's engine-environment compile (the release Mars.exe), else
# the "editor" fallback that calls ModEditor.Open itself. Any passes only with darkness active.
NDA_SHADER_ROUTES = ("recovered", "ged_unserialize", "editor")
EXPECTED_NOTICE_BUTTONS = {
    "nda": ["OK", "Don't show again"],
    "local": ["Restart", "Cancel", "Don't show again"],
}
NDA_RESTART_HINT = "Quit and start the game again before starting an expanded colony."
# Complete darkness writes exact black over unexplored cave; the game's own 90% lets the lit cave
# show through. Thresholds are fractions of the screenshot's pixels.
MIN_DARK_GAIN = 0.02


def build_problems(build, status, release=False):
    want = dict(EXPECTED_BUILD[build], **(EXPECTED_RELEASE[build] if release else {}))
    problems = []
    if not isinstance(status, dict):
        return [f"no build status: {status!r}"]
    for key in ("id", "lua", "assets", "shader_route", "mesh_route"):
        if key == "shader_route" and build == "nda" and not release and status.get(key) in NDA_SHADER_ROUTES:
            continue
        if status.get(key) != want[key]:
            problems.append(f"build {key} is {status.get(key)!r}, expected {want[key]!r}")
    if status.get("known") is not True:
        problems.append("build not recognised")
    if status.get("darkness_active") is not True:
        problems.append("underground darkness is not active")
    if status.get("debug_executable") is not (not release):
        problems.append("expected the " + ("release" if release else "debugging") + " executable, got "
                        + ("the debugging one" if status.get("debug_executable") else "the release one"))
    return problems


def dlc_problems(boot):
    """Every suite game runs with no DLC (lua/no_dlc.lua): none may be available."""
    dlcs = boot.get("dlcs") if isinstance(boot, dict) else None
    if dlcs is None or (isinstance(dlcs, dict) and not dlcs):
        dlcs = []
    if not isinstance(dlcs, list) or dlcs:
        return [f"DLC active: {dlcs!r} (the no-DLC boot hook removed {boot.get('dlcs_removed')!r})"]
    return []


def boot_problems(build, boot, expected_mods, release=False):
    """release: the game is a release Mars.exe (release_game.py), which needs no release hooks."""
    problems = dlc_problems(boot)
    if boot.get("revision") != EXPECTED_BUILD[build]["lua"]:
        problems.append(f"Lua revision {boot.get('revision')!r}")
    if sorted(boot.get("mods") or []) != sorted(expected_mods):
        problems.append(f"loaded mods {boot.get('mods')!r}, expected {sorted(expected_mods)!r}")
    if boot.get("stock") != STOCK_BUFFER:
        problems.append(f"save buffer at boot is {boot.get('stock')!r}")
    mod_errors = boot.get("mod_errors")
    # Phobos is not supported on the Steam build; its own load errors there are not Super Big Map's.
    if mod_errors and (build != "nda" or "Fobos" not in expected_mods or "SuperBigMap" in str(mod_errors)
                       or "Super Big Map" in str(mod_errors)):
        problems.append(f"mod load errors: {mod_errors!r}")
    # The account options are shared by every game on the machine; a height patch flow that left
    # the option on made the suite's colonies patched (2026-12-12). The suite tests the default.
    if boot.get("height_patch_option"):
        problems.append("Apply Height Patch for Uniform Stretching is on in the account options; "
                        "the suite tests the default (off)")
    if "Fobos" not in expected_mods and boot.get("fobos_global"):
        problems.append("Fobos_Ficha exists without Phobos")
    if not release and (boot.get("release_hooks") != "true" or boot.get("release_prefab_names") != "true"):
        problems.append("release-equivalent mode is not active")
    if release and (boot.get("release_hooks") or boot.get("release_prefab_names")):
        problems.append("debugging-build release hooks are installed in a release game")
    return problems + build_problems(build, boot.get("build"), release)


def mod_folder_problems(sbm_path, expected):
    """The game loaded Super Big Map from the folder the run asked for (run.py --mod). The 405907
    build reports the OS path; the Steam build reports its boot mount (SMRBootProjects/<label>),
    which the boot hook makes from that same folder, so only an OS path can be compared."""
    if not sbm_path:
        return ["Super Big Map's folder is unknown"]
    path = str(sbm_path).replace("\\", "/").rstrip("/")
    if ":" not in path:
        return []
    want = str(expected).replace("\\", "/").rstrip("/")
    return [] if path.lower() == want.lower() else [f"Super Big Map loaded from {sbm_path}, expected {expected}"]


def t1_problems(result, independent=False):
    """A fresh expanded colony at T1. independent: whether it started with Independent X, Y, Z
    scaling of decorations (off unless a job turned the option on)."""
    if not isinstance(result, dict):
        return [f"no result: {result!r}"]
    problems = []
    if result.get("error"):
        problems.append(f"scenario error: {result['error']}")
    if result.get("t1") is not True:
        problems.append("surface did not reach T1")
    if result.get("surface_error"):
        problems.append(f"surface expansion failed: {result['surface_error']!r}")
    if result.get("expanded") is not True:
        problems.append("map is not expanded")
    if result.get("sectors") != 400:
        problems.append(f"{result.get('sectors')!r} sectors, expected 400")
    if not result.get("rocks_seated"):
        problems.append("rocks were not seated before T1")
    if result.get("independent") is not independent:
        problems.append(f"the colony started with independent X, Y, Z scaling {result.get('independent')!r}, "
                        f"expected {independent!r}")
    # The surface stretch differs per axis only where tall mountains were compressed under the height
    # cap; elsewhere independent scaling has nothing to do and decorations scale uniformly.
    per_axis = independent and result.get("z_compressed") is True
    if per_axis and not (result.get("axis_stretch") and result.get("axis_edits")):
        problems.append(f"heights were compressed but no decoration was scaled per axis "
                        f"(stretch {result.get('axis_stretch')!r}, {result.get('axis_edits')!r} scaled)")
    if not per_axis and (result.get("axis_edits") or result.get("axis_stretch")):
        problems.append(f"{result.get('axis_edits')!r} decorations scaled per axis "
                        f"(option {'on' if independent else 'off'}, heights compressed "
                        f"{result.get('z_compressed')!r})")
    return problems


def seating_bbox_problems(report):
    """A colony generated on the bounding-box seating route (no mesh loader)."""
    if not isinstance(report, dict):
        return [f"no seating report: {report!r}"]
    layer = report.get("layer") or "surface"
    if report.get("error"):
        return [f"{layer} seating report: {report['error']}"]
    problems = []
    if report.get("route") != "bbox" or report.get("process_route") != "bbox":
        problems.append(f"{layer}: seating route {report.get('route')!r} (process {report.get('process_route')!r}), expected bbox")
    surface = report.get("surface") or {}
    if surface.get("route") != "bbox" or surface.get("rejected"):
        problems.append(f"{layer}: seating report {surface!r}, expected the bounding-box route with no rejections")
    grounding = report.get("grounding") or {}
    if grounding.get("failures"):
        problems.append(f"{layer}: rock grounding failures {grounding.get('failures')!r}")
    if layer == "surface" and grounding.get("strict_final_handoff") is not False:
        problems.append("surface: rock grounding handed seating to the mesh pass")
    topup = report.get("topup") or {}
    if layer == "surface" and (topup.get("reason") != "no mesh data" or topup.get("placed")):
        problems.append(f"surface: decor top-up {topup!r}, expected skipped for missing mesh data")
    if report.get("independent") is not False:
        problems.append(f"independent X, Y, Z scaling {report.get('independent')!r} without meshes")
    return problems


def save_problems(label, save, expected_buffer):
    if not isinstance(save, dict):
        return [f"{label}: no save recorded"]
    problems = []
    if save.get("error") or (save.get("event") or {}).get("error"):
        problems.append(f"{label}: save failed: {save.get('error') or save['event']['error']!r}")
    if save.get("at_write") != expected_buffer:
        problems.append(f"{label}: written with a {save.get('at_write')!r}-byte buffer, expected {expected_buffer}")
    if save.get("before") != STOCK_BUFFER or save.get("after") != STOCK_BUFFER:
        problems.append(f"{label}: buffer before/after save {save.get('before')!r}/{save.get('after')!r}")
    if not save.get("file"):
        problems.append(f"{label}: no save file")
    return problems


def fresh_save_plan(phobos):
    """The saves a fresh colony makes and the buffer each must be written with."""
    if phobos:
        return {"before Phobos": STOCK_BUFFER, "Mars": PHOBOS_BUFFER, "Phobos": PHOBOS_BUFFER}
    return {"Mars": STOCK_BUFFER}


def fresh_problems(phobos, created, independent=False):
    problems = t1_problems(created, independent)
    if created.get("phobos_detected") is not phobos:
        problems.append(f"Phobos detected = {created.get('phobos_detected')!r}")
    plan = fresh_save_plan(phobos)
    saves = created.get("saves") or {}
    if sorted(saves) != sorted(plan):
        problems.append(f"saves {sorted(saves)!r}, expected {sorted(plan)!r}")
    for label, buffer in plan.items():
        problems += save_problems(label, saves.get(label), buffer)
    if phobos and not created.get("moon"):
        problems.append("Phobos moon map was not created")
    if not phobos and created.get("moon"):
        problems.append("a moon exists without Phobos")
    return problems


def reload_problems(label, saved, loaded, moon=None):
    if not isinstance(loaded, dict):
        return [f"{label}: no reload result"]
    problems = []
    if loaded.get("error"):
        problems.append(f"{label}: reload error: {loaded['error']}")
    if loaded.get("expanded") is not True:
        problems.append(f"{label}: reloaded colony is not expanded")
    if loaded.get("sol") != saved.get("sol"):
        problems.append(f"{label}: sol {loaded.get('sol')!r} != saved {saved.get('sol')!r}")
    if loaded.get("snapshot") != saved.get("snapshot"):
        problems.append(f"{label}: colony snapshot changed across save and reload")
    if moon is not None and loaded.get("moon") != moon:
        problems.append(f"{label}: moon slot {loaded.get('moon')!r}, expected {moon!r}")
    if loaded.get("buffer") != STOCK_BUFFER:
        problems.append(f"{label}: save buffer after load is {loaded.get('buffer')!r}")
    return problems


def older_game_problems(loaded, menu):
    """Steam 1.2 loading a save from the older game (405907): the game refuses it with its own
    message, the load ends with an error, and the game is back at a working main menu with Super
    Big Map loaded and not active (old saves must never crash or hang the game)."""
    problems = []
    loaded = loaded if isinstance(loaded, dict) else {}
    if not loaded.get("older_game_refused"):
        problems.append(f"the game did not refuse the older game's save: {loaded!r}"[:600])
    if loaded.get("stage") != "error":
        problems.append(f"the refused load did not end with an error: stage {loaded.get('stage')!r}")
    if not isinstance(menu, dict):
        return problems + [f"no main menu state after the refused load: {menu!r}"]
    if not menu.get("menu") or menu.get("gameplay") or menu.get("loading"):
        problems.append(f"the game is not back at the main menu after the refused load: {menu!r}")
    if not menu.get("mod"):
        problems.append("Super Big Map is not loaded after the refused load")
    if menu.get("active"):
        problems.append("Super Big Map stayed active after the refused load")
    if menu.get("modal") == "StdMessageDialog":
        problems.append("a message is still showing after the refused load")
    return problems


def upgrade_problems(expected, first, resave, second, underground, original_ok):
    problems = []
    if first != expected:
        problems.append(f"published save changed on first load: {first!r}")
    problems += save_problems("upgraded save", resave, STOCK_BUFFER)
    if second != expected:
        problems.append(f"upgraded save changed after reload: {second!r}")
    if not isinstance(underground, dict) or underground.get("passed") is not True:
        problems.append(f"first underground visit failed: {underground!r}")
    if not original_ok:
        problems.append("the published release save was modified")
    return problems


def gameplay_problems(result):
    """lua/gameplay.lua: what a player does on an expanded colony (see job_gameplay)."""
    if not isinstance(result, dict):
        return [f"gameplay: no result: {result!r}"]
    if result.get("error"):
        return [f"gameplay: {result['error']}"]
    problems = []
    steps = result.get("steps") or {}
    for name in ("landing", "building", "elevator", "underground"):
        step = steps.get(name)
        if not isinstance(step, dict):
            problems.append(f"{name}: did not run")
        elif step.get("error"):
            problems.append(f"{name}: {step['error']}")
    if problems:
        return problems
    landing, building = steps["landing"], steps["building"]
    elevator, underground = steps["elevator"], steps["underground"]
    if landing.get("placed") is not True:
        problems.append("landing: the landing site was not placed")
    if landing.get("landed") is not True:
        problems.append(f"landing: the rocket did not land (command {landing.get('command')!r})")
    for when in ("after_place", "after_landing"):
        if (landing.get(when) or {}).get("changed") != 0:
            problems.append(f"landing: the ground under the pad changed {when}: {landing.get(when)!r}")
    if landing.get("landed") and abs(landing.get("rocket_above_ground") or 0) > 300:
        problems.append(f"landing: the rocket stands {landing.get('rocket_above_ground')!r} above the ground")
    if building.get("placed") is not True or building.get("completed") is not True:
        problems.append("building: the Fuel Factory was not built")
    elif (building.get("pad_spread") or 0) > 50:
        problems.append(f"building: the Fuel Factory's pad is not flat (spread {building.get('pad_spread')!r})")
    if elevator.get("placed") is not True or elevator.get("cursor_ok") is not True:
        problems.append("elevator: the Elevator could not be placed on the surface passage")
    if elevator.get("elevator_maps") != [1, 2]:
        problems.append(f"elevator: Elevator ends on maps {elevator.get('elevator_maps')!r}, expected [1, 2]")
    if elevator.get("unlocked") is not True:
        problems.append("elevator: the underground was not unlocked")
    for end in ("surface", "underground"):
        if (elevator.get(end) or {}).get("changed") != 0:
            problems.append(f"elevator: the ground at the {end} end changed: {elevator.get(end)!r}")
    if underground.get("current") is not True or underground.get("prepared") is not True:
        problems.append(f"underground: the HUD button did not open a prepared underground "
                        f"(failed {underground.get('failed')!r})")
    else:
        problems += darkness_state_problems("underground", underground.get("darkness"), True)
    if underground.get("back") is not True:
        problems.append("underground: the HUD's surface button did not return to the surface")
    if result.get("boxes"):
        problems.append("a popup was still open at the end")
    return problems


def main_menu_problems(menu):
    if not isinstance(menu, dict):
        return [f"main menu: no result: {menu!r}"]
    if menu.get("error"):
        return [f"main menu: {menu['error']}"]
    problems = []
    if menu.get("menu") is not True:
        problems.append("main menu: leaving the colony did not reach the main menu")
    if menu.get("gameplay"):
        problems.append("main menu: the game still reports gameplay")
    return problems


def played_problems(played):
    """lua/gameplay_loaded.lua: the gameplay job's colony after save, main menu and load."""
    if not isinstance(played, dict):
        return [f"after load: no result: {played!r}"]
    if played.get("error"):
        return [f"after load: {played['error']}"]
    problems = []
    if played.get("elevator_maps") != [1, 2]:
        problems.append(f"after load: Elevator ends on maps {played.get('elevator_maps')!r}")
    if played.get("factories") != 1:
        problems.append(f"after load: {played.get('factories')!r} Fuel Factories")
    if played.get("unlocked") is not True or played.get("underground_prepared") is not True:
        problems.append("after load: the underground is no longer unlocked and prepared")
    if not played.get("landed_rockets"):
        problems.append("after load: no landed rocket")
    return problems


def darkness_state_problems(where, state, complete):
    if not isinstance(state, dict):
        return [f"{where}: no darkness state"]
    problems = []
    if state.get("current") is not True:
        problems.append(f"{where}: map is not current")
    status = state.get("status") or {}
    if complete:
        if state.get("environment") != "Underground" or state.get("expanded") is not True:
            problems.append(f"{where}: not an expanded underground ({state.get('environment')!r})")
        if state.get("strength") != 100:
            problems.append(f"{where}: darkness strength {state.get('strength')!r}, expected 100")
        if state.get("mark") != MARK_FLAG or status.get("marking") is not True:
            problems.append(f"{where}: reflection marks are off (flag {state.get('mark')!r})")
    else:
        if state.get("mark") == MARK_FLAG or status.get("marking") is True:
            problems.append(f"{where}: reflection marks left on")
    return problems


def darkness_fallback_problems(where, state):
    """The fallback without the shaders: strength 100, no marks, screen-space reflections off."""
    if not isinstance(state, dict):
        return [f"{where}: no darkness state"]
    problems = []
    status = state.get("status") or {}
    if state.get("current") is not True or state.get("expanded") is not True:
        problems.append(f"{where}: not the current expanded underground")
    if state.get("strength") != 100:
        problems.append(f"{where}: darkness strength {state.get('strength')!r}, expected 100")
    if state.get("mark") == MARK_FLAG or status.get("marking") is True:
        problems.append(f"{where}: reflection marks on in the fallback")
    if state.get("reflections") != 0 or status.get("mode") != "reflections_off":
        problems.append(f"{where}: screen-space reflections {state.get('reflections')!r}, "
                        f"mode {status.get('mode')!r}; expected 0 and reflections_off")
    return problems


def darkness_fallback_image_problems(fallback, complete, vanilla):
    """The fallback must be as dark as the shader route over the same view, and darker than vanilla."""
    if not fallback or fallback.get("width", 0) < 64 or fallback.get("height", 0) < 64:
        return [f"fallback screenshot missing or too small: {fallback!r}"]
    problems = []
    if fallback["black"] - vanilla["black"] < MIN_DARK_GAIN:
        problems.append(f"the fallback adds too little exact black: {fallback['black']:.4f} vs vanilla {vanilla['black']:.4f}")
    if fallback["mean"] >= vanilla["mean"]:
        problems.append(f"the fallback is not darker: mean {fallback['mean']:.3f} vs {vanilla['mean']:.3f}")
    if fallback["black"] < complete["black"] - MIN_DARK_GAIN / 2:
        problems.append(f"the fallback leaves covered pixels lit: black {fallback['black']:.4f} "
                        f"vs shader route {complete['black']:.4f}")
    return problems


def image_stats(path):
    """Fractions of exactly black and of near-black pixels, and mean brightness (0-255)."""
    import numpy
    from PIL import Image
    with Image.open(path) as image:
        pixels = numpy.asarray(image.convert("RGB"), dtype=numpy.int16)
    peak = pixels.max(axis=2)
    return {"width": int(pixels.shape[1]), "height": int(pixels.shape[0]),
            "black": float((peak == 0).mean()), "near_black": float((peak <= 4).mean()),
            "mean": float(pixels.mean())}


def darkness_image_problems(complete, vanilla, restored):
    problems = []
    for name, stats in (("complete", complete), ("vanilla", vanilla), ("restored", restored)):
        if not stats or stats.get("width", 0) < 64 or stats.get("height", 0) < 64:
            problems.append(f"{name} screenshot missing or too small: {stats!r}")
    if problems:
        return problems
    if vanilla["near_black"] >= 0.999:
        problems.append("the vanilla view is entirely black; the camera shows nothing to compare")
    if complete["black"] - vanilla["black"] < MIN_DARK_GAIN:
        problems.append(f"complete darkness adds too little exact black: {complete['black']:.4f} "
                        f"vs vanilla {vanilla['black']:.4f}")
    if complete["mean"] >= vanilla["mean"]:
        problems.append(f"complete darkness is not darker: mean {complete['mean']:.3f} vs {vanilla['mean']:.3f}")
    if abs(restored["black"] - complete["black"]) > MIN_DARK_GAIN / 2:
        problems.append(f"switching back did not restore the darkness: {restored['black']:.4f} "
                        f"vs {complete['black']:.4f}")
    return problems


def notice_problems(build, probe):
    if not isinstance(probe, dict):
        return [f"no notice result: {probe!r}"]
    if probe.get("skipped"):
        return []
    problems = []
    if probe.get("error"):
        return [f"notice error: {probe['error']}"]
    names = [b.get("name") for b in probe.get("buttons") or []]
    if names != EXPECTED_NOTICE_BUTTONS[build]:
        problems.append(f"buttons {names!r}, expected {EXPECTED_NOTICE_BUTTONS[build]!r}")
    if probe.get("can_quit") is not (build == "local"):
        problems.append(f"quit visible to the mod = {probe.get('can_quit')!r}")
    hint = NDA_RESTART_HINT in (probe.get("text") or "")
    if hint is not (build == "nda"):
        problems.append("restart instruction " + ("missing" if build == "nda" else "shown although Restart works"))
    if probe.get("closed") is not True or probe.get("shown_marker") is not True:
        problems.append("the notice did not show and close normally")
    if probe.get("hidden_after") is not False:
        problems.append("closing the notice changed the stored preference")
    return problems


ERROR_START = "[LUA ERROR]"
_MOD_PATH = re.compile(r"Mod/([^/\s]+)/")
_MOD_DEF = re.compile(r"object ModDef '([^']+)'")
_FRAME = re.compile(r"^\s+(\S+\(\d+\)):")


def parse_lua_errors(text):
    """Every [LUA ERROR] block of a game log: message, owning mod (or None) and a signature.

    The owner is the first mod path in the message or stack, else the ModDef in the locals. The
    signature is the owner with the first stack frame, so the same fault matches across runs.
    """
    errors = []
    lines = (text or "").splitlines()
    i = 0
    while i < len(lines):
        if not lines[i].startswith(ERROR_START):
            i += 1
            continue
        message = lines[i][len(ERROR_START):].strip()
        block = [lines[i]]
        i += 1
        while i < len(lines) and not lines[i].startswith(ERROR_START) and (
                not lines[i] or lines[i][0] in " \t" or lines[i].startswith("Locals:")):
            block.append(lines[i])
            i += 1
        text_block = "\n".join(block)
        mod = _MOD_PATH.search(text_block) or _MOD_DEF.search(text_block)
        frame = next((m.group(1) for m in map(_FRAME.match, block[1:]) if m), None)
        owner = mod.group(1) if mod else None
        errors.append({"message": message, "mod": owner, "signature": f"{owner}|{frame or message}"})
    return errors


def error_problems(errors, allowed_signatures=None):
    """Any Super Big Map or unattributed error fails. Another mod's error passes only when the
    same fault (signature) also happens in a control game without Super Big Map."""
    problems, seen = [], set()
    allowed = set(allowed_signatures or ())
    for error in errors:
        if error["signature"] in seen:
            continue
        seen.add(error["signature"])
        count = sum(1 for e in errors if e["signature"] == error["signature"])
        if error["mod"] == "SuperBigMap":
            problems.append(f"Super Big Map Lua error x{count}: {error['message']}")
        elif error["mod"] is None:
            problems.append(f"unattributed Lua error x{count}: {error['message']}")
        elif error["signature"] not in allowed:
            problems.append(f"{error['mod']} Lua error x{count} not seen without Super Big Map: {error['message']}")
    return problems


def error_summary(errors):
    summary = {}
    for error in errors:
        entry = summary.setdefault(error["signature"], {"mod": error["mod"], "count": 0, "message": error["message"]})
        entry["count"] += 1
    return summary


def retail_boot_problems(result, info):
    """The release executable booted Super Big Map with working shader and mesh routes."""
    if not isinstance(result, dict):
        return [f"no driver result (exit {info.get('exit_code')!r}, timed out {info.get('timed_out', False)})"]
    problems = []
    if result.get("error"):
        problems.append(f"driver error: {result['error']}")
    boot = result.get("boot") or {}
    if boot.get("revision") != EXPECTED_BUILD["nda"]["lua"]:
        problems.append(f"Lua revision {boot.get('revision')!r}")
    if "SuperBigMap" not in (boot.get("mods") or []):
        problems.append(f"Super Big Map not loaded: {boot.get('mods')!r}")
    if boot.get("mod_errors"):
        problems.append(f"mod load errors: {boot['mod_errors']!r}")
    problems += dlc_problems(boot)
    status = boot.get("build") or {}
    if status.get("id") != EXPECTED_BUILD["nda"]["id"] or status.get("known") is not True:
        problems.append(f"build detected as {status.get('id')!r}")
    if status.get("debug_executable") is not False:
        problems.append("the release executable was taken for the debugging one")
    if status.get("shader_route") not in NDA_SHADER_ROUTES or status.get("darkness_active") is not True:
        problems.append(f"underground darkness unavailable: shader route {status.get('shader_route')!r}, "
                        f"{status.get('shader_reason')!r}")
    after = (result.get("after_start") or {}).get("build") or status
    if after.get("mesh_route") not in ("direct", "console", "recovered"):
        problems.append(f"no mesh route in the release executable ({after.get('mesh_route')!r})")
    return problems


def retail_darkness_problems(result):
    """Underground complete darkness, the vanilla comparison, the restore and the surface."""
    if result.get("underground_error"):
        return [f"underground: {result['underground_error']}"]
    problems = darkness_state_problems("underground", result.get("underground"), True)
    problems += darkness_state_problems("vanilla", result.get("set_vanilla"), False)
    problems += darkness_state_problems("restored", result.get("set_restored"), True)
    problems += darkness_state_problems("surface", result.get("surface"), False)
    return problems


def retail_problems(result, info, save=False):
    """The Steam nda_server release executable must run Super Big Map like the debugging one.
    With save, the START also saves from Mars at T1 and from the underground."""
    problems = retail_boot_problems(result, info)
    if not isinstance(result, dict):
        return problems
    fresh = result.get("fresh")
    if fresh is None:
        return problems + ["the expanded START did not run"]
    problems += [f"START: {p}" for p in (fresh_problems(False, fresh) if save else t1_problems(fresh))]
    if not fresh.get("t1"):
        return problems
    problems += retail_darkness_problems(result)
    if save:
        problems += save_problems("underground", result.get("underground_save"), STOCK_BUFFER)
    return problems


def retail_reload_problems(label, saved, result, info):
    """A fresh release process loads a release save: same colony, then complete darkness again."""
    problems = retail_boot_problems(result, info)
    if not isinstance(result, dict):
        return problems
    loaded = result.get("loaded")
    problems += reload_problems(label, saved, loaded)
    if not isinstance(loaded, dict) or loaded.get("error"):
        return problems
    return problems + retail_darkness_problems(result)


SCALING_OPTION = "SuperBigMapIndependentDecorationScale"
SCALING_LABEL = "Independent X, Y, Z scaling of decorations"
FRENCH_SCALING_LABEL = "Mise à l'échelle indépendante X, Y, Z des décorations"
FRENCH_EXPAND_MAP = "AGRANDIR LA CARTE"
OPTIONS_SHOTS = ["options", "mods", "page", "info", "page_french"]


def options_problems(probe):
    """Options / Mods / Super Big Map as a player sees it, in English and in French."""
    if not isinstance(probe, dict):
        return [f"no options result: {probe!r}"]
    if probe.get("error"):
        return [f"options error: {probe['error']}"]
    problems = []
    category = probe.get("category") or {}
    if (probe.get("categories") or []).count(category.get("id")) != 1:
        problems.append(f"Mods category {category!r} is not listed exactly once in {probe.get('categories')!r}")
    # The shared category reads MODS (owner rule 2026-12-08), even when it is the engine's own
    # "Mod Options" category; its mod list's subtitle too.
    if (probe.get("mods_row") or "").strip() != "MODS":
        problems.append(f"Options row {probe.get('mods_row')!r} is not MODS")
    subtitle = re.sub(r"<[^>]*>", "", probe.get("mods_subtitle") or "").replace("/", "").strip()
    if subtitle != "MODS":
        problems.append(f"Mods list subtitle {probe.get('mods_subtitle')!r} is not MODS")
    if (probe.get("option_rows") or []).count("MODS") != 1:
        problems.append(f"Options rows {probe.get('option_rows')!r} do not have exactly one MODS")
    mods = probe.get("mods_entries") or []
    if "Super Big Map" not in mods:
        problems.append(f"Mods list {mods!r} has no Super Big Map entry")
    if [m.lower() for m in mods] != sorted(m.lower() for m in mods):
        problems.append(f"Mods list {mods!r} is not alphabetical")
    page = probe.get("page") or {}
    if page.get("info_entry") != "Info":
        problems.append(f"page Info entry {page.get('info_entry')!r}")
    scaling = [row for row in page.get("rows") or [] if row.get("id") == SCALING_OPTION]
    if len(scaling) != 1:
        problems.append(f"page rows {page.get('rows')!r} lack the scaling option")
    else:
        row = scaling[0]
        if row.get("name") != SCALING_LABEL:
            problems.append(f"scaling label {row.get('name')!r}")
        if not row.get("checkbox"):
            problems.append("the scaling option has no checkbox")
        if row.get("enabled") is not True:
            problems.append("the scaling row is disabled")
        expected = probe.get("account_value") is True
        if bool(row.get("checked")) is not expected:
            problems.append(f"checkbox checked={row.get('checked')!r} with account value {probe.get('account_value')!r}")
    clicks = probe.get("clicks") or []
    start = probe.get("account_value") is True
    expected_clicks = [{"checked": not start, "value": not start}, {"checked": start, "value": start}]
    if clicks != expected_clicks:
        problems.append(f"clicking the row twice gave {clicks!r}, expected {expected_clicks!r}")
    problems += new_colony_zoom_row_problems(page, probe.get("new_colony_zoom"))
    info = probe.get("info") or {}
    if not info.get("panel") or len(info.get("lines") or []) < 10:
        problems.append(f"the Info guide is missing or short: {info!r}")
    french = probe.get("french") or {}
    names = [row.get("name") for row in french.get("rows") or [] if row.get("id") == SCALING_OPTION]
    if names != [FRENCH_SCALING_LABEL]:
        problems.append(f"French scaling label {names!r}")
    if french.get("info_entry") != "Infos":
        problems.append(f"French Info entry {french.get('info_entry')!r}")
    if french.get("expand_map") != FRENCH_EXPAND_MAP:
        problems.append(f"French EXPAND MAP {french.get('expand_map')!r}")
    if french.get("phase") != "Agrandissement de la carte souterraine. Veuillez patienter.":
        problems.append(f"French loading phase {french.get('phase')!r}")
    if probe.get("restored_expand_map") != "EXPAND MAP":
        problems.append(f"English not restored: {probe.get('restored_expand_map')!r}")
    if probe.get("loctables") != 8 or probe.get("french_rows", 0) < 80:
        problems.append(f"loctables {probe.get('loctables')!r}, French rows {probe.get('french_rows')!r}")
    if probe.get("shots") != OPTIONS_SHOTS:
        problems.append(f"screenshots {probe.get('shots')!r}")
    if probe.get("closed") is not True:
        problems.append("Options did not close back to the main menu")
    return problems


ZOOM_OPTION = "SuperBigMapMaxZoom"  # the savegame's own value (session storage)
# The value new expanded colonies start with (account storage), shown outside an expanded game.
ACCOUNT_ZOOM_OPTION = "SuperBigMapMaxZoomNewColonies"
ZOOM_LABEL = "Max Zoom Level"
MOD_PAGE = "SuperBigMap"  # ModOptions.PAGE_ID, the Options / Mods / Super Big Map page
ZOOM_DEFAULT = 900
# Applied in this order in a fresh expanded game: vanilla zoom, then a value kept through save/reload.
ZOOM_SEQUENCE = [100, 500]


# The overview's Background and Planet Zoom rows come first (owner 2026-11-06: "an option above Max
# Zoom Level"), then Max Zoom Level.
OVERVIEW_ROWS = [("SuperBigMapOverviewBackground", "Background"), ("SuperBigMapPlanetZoom", "Planet Zoom")]


def overview_rows_problems(name, page):
    rows = (page or {}).get("rows") or []
    got = [(row.get("id"), row.get("name")) for row in rows[:len(OVERVIEW_ROWS)]]
    if got != OVERVIEW_ROWS:
        return [f"the overview rows {name} are {got!r}, expected {OVERVIEW_ROWS!r} first"]
    return []


def first_setting_row(page):
    """The first row after the overview's Background and Planet Zoom."""
    rows = (page or {}).get("rows") or []
    ids = {row_id for row_id, _ in OVERVIEW_ROWS}
    rest = [row for row in rows if row.get("id") not in ids]
    return rest[0] if rest else None


def zoom_row(page):
    row = first_setting_row(page)
    return row if row and row.get("id") == ZOOM_OPTION else None


def zoom_camera_problems(name, camera, percent, vanilla):
    """The selection camera's far zoom is the vanilla distance times the percent (100% is vanilla
    with ZoomPlus off). Overview uses its own camera, so a reading taken there proves nothing."""
    camera = camera or {}
    problems = []
    if camera.get("mode") != "selection":
        problems.append(f"{name}: the camera was read in {camera.get('mode')!r} mode, not selection")
    zoom_out = camera.get("zoom_out")
    expected = vanilla * percent / 100
    if not isinstance(zoom_out, (int, float)) or abs(zoom_out - expected) > 1:
        problems.append(f"{name}: far zoom {zoom_out!r}, expected {expected:g} ({percent}% of vanilla {vanilla:g})")
    if (camera.get("zoom_plus") is True) != (percent > 100):
        problems.append(f"{name}: ZoomPlus {'off' if percent > 100 else 'on'} at {percent}%")
    return problems


def new_colony_zoom_row_problems(page, expected):
    """The main menu page: one Max Zoom Level row, the account's value for new expanded colonies,
    first on the page, as a slider; never the savegame's own row (no savegame is loaded)."""
    rows = (page or {}).get("rows") or []
    problems = []
    if any(row.get("id") == ZOOM_OPTION for row in rows):
        problems.append("the savegame's Max Zoom Level is shown outside an expanded game")
    zoom = [row for row in rows if row.get("id") == ACCOUNT_ZOOM_OPTION]
    if len(zoom) != 1:
        return problems + [f"page rows {rows!r} lack the new-colony Max Zoom Level"]
    row = zoom[0]
    problems += overview_rows_problems("on the main menu page", page)
    if first_setting_row(page) is not row:
        problems.append(f"Max Zoom Level does not follow the overview rows: {[r.get('id') for r in rows]!r}")
    if row.get("name") != ZOOM_LABEL:
        problems.append(f"new-colony zoom label {row.get('name')!r}")
    if row.get("enabled") is not True:
        problems.append("the new-colony Max Zoom Level row is disabled")
    if not isinstance(expected, int) or row.get("value") != expected or row.get("slider") != expected:
        problems.append(f"the new-colony Max Zoom Level row shows {row.get('value')!r} "
                        f"(slider {row.get('slider')!r}), the account holds {expected!r}")
    return problems


def zoom_account_problems(name, probe, percent):
    """lua/zoom_account.lua: the new-colony Max Zoom Level set to percent (None: the default, which
    is then absent from account storage)."""
    if not isinstance(probe, dict):
        return [f"new-colony zoom {name}: no result {probe!r}"]
    if probe.get("error"):
        return [f"new-colony zoom {name}: {probe['error']}"]
    problems = []
    if probe.get("listed") != MOD_PAGE:
        problems.append(f"new-colony zoom {name}: listed under {probe.get('listed')!r}, expected {MOD_PAGE!r}")
    stored = "unset" if percent in (None, ZOOM_DEFAULT) else percent
    if probe.get("account") != stored:
        problems.append(f"new-colony zoom {name}: account storage {probe.get('account')!r}, expected {stored!r}")
    if probe.get("new_colony") != (percent or ZOOM_DEFAULT):
        problems.append(f"new-colony zoom {name}: a new colony would start at {probe.get('new_colony')!r}%")
    return problems


def zoom_new_colony_problems(new_colony, account, loaded, restored, vanilla=600):
    """A new expanded colony starts at the Max Zoom Level chosen outside a map; a savegame keeps
    its own value whatever the account holds. new_colony: in-game probe of the colony started with
    the account at `account`. loaded: {name: (in-game probe, expected percent)} for saves loaded
    with the account at another value. restored: whether the account option was set back."""
    problems = []
    page = zoom_page_problems("in the new colony", new_colony)
    problems += page or zoom_value_problems(f"a new colony started with the account at {account}%",
                                            new_colony, account, vanilla)
    for name, (probe, percent) in loaded.items():
        page = zoom_page_problems(name, probe)
        problems += page or zoom_value_problems(name, probe, percent, vanilla)
        if not page and probe.get("steps"):
            problems.append(f"{name}: the check changed the zoom")
    if not restored:
        problems.append("the new-colony Max Zoom Level was not set back to the default")
    return problems


def zoom_page_problems(name, probe):
    """The in-game page as a player sees it: Max Zoom Level first and editable, the scaling option
    below it, and the slider nowhere else (up to 1214 it was under Options / Display)."""
    if not isinstance(probe, dict) or probe.get("error"):
        return [f"in-game options {name}: {probe.get('error') if isinstance(probe, dict) else probe!r}"]
    problems = []
    if probe.get("closed") is not True:
        problems.append(f"the in-game menu stayed open {name}")
    problems += overview_rows_problems(name, probe.get("page"))
    row = zoom_row(probe.get("page"))
    if not row:
        problems.append(f"Max Zoom Level does not follow the overview rows {name}: {(probe.get('page') or {}).get('rows')!r}")
    elif row.get("enabled") is not True:
        problems.append(f"the Max Zoom Level row is disabled {name}")
    if not any(r.get("id") == SCALING_OPTION for r in (probe.get("page") or {}).get("rows") or []):
        problems.append(f"the scaling option is missing {name}")
    if any(r.get("id") == ACCOUNT_ZOOM_OPTION for r in (probe.get("page") or {}).get("rows") or []):
        problems.append(f"the new-colony Max Zoom Level is shown in an expanded game {name}")
    display = probe.get("display")
    if not isinstance(display, list) or not display:
        problems.append(f"Options / Display was not read {name}: {display!r}")
    elif ZOOM_OPTION in display:
        problems.append(f"Max Zoom Level is still under Options / Display {name}")
    if probe.get("zoom_categories") != [MOD_PAGE]:
        problems.append(f"Max Zoom Level categories {name}: {probe.get('zoom_categories')!r}, "
                        f"expected only [{MOD_PAGE!r}]")
    return problems


def zoom_value_problems(name, probe, percent, vanilla):
    """The savegame's value on the page, in the session options and on the selection camera."""
    row = zoom_row(probe.get("page")) or {}
    problems = []
    if probe.get("percent") != percent or row.get("value") != percent or row.get("slider") != percent:
        problems.append(f"{name}: the zoom is {probe.get('percent')!r}% (row {row!r}), expected {percent}%")
    if percent != ZOOM_DEFAULT and probe.get("session_value") != percent:
        problems.append(f"{name}: the savegame holds {probe.get('session_value')!r}, expected {percent}")
    camera = probe.get("camera") or {}
    if camera.get("vanilla_zoom_out") != vanilla:
        problems.append(f"{name}: vanilla far zoom {camera.get('vanilla_zoom_out')!r}, expected {vanilla!r}")
    return problems + zoom_camera_problems(name, camera, percent, vanilla)


def upgraded_zoom_problems(percent, first, second, vanilla=600):
    """A published save whose player set Max Zoom Level (under Options / Display then): after the
    upgrade the value is on Options / Mods / Super Big Map only and drives the camera, and it is
    kept by a save to a new slot and a reload in a fresh process. Vanilla far zoom: Lua/Config/camera.lua."""
    problems = []
    for name, probe in (("after the upgrade", first), ("after the upgraded save reloaded", second)):
        page = zoom_page_problems(name, probe)
        problems += page or zoom_value_problems(name, probe, percent, vanilla)
        if not page and probe.get("steps"):
            problems.append(f"{name}: the check changed the zoom")
    return problems


def options_expanded_problems(first, second, sequence=ZOOM_SEQUENCE):
    """Max Zoom Level on Options / Mods / Super Big Map in an expanded game: first on the page with
    the default for a new colony; each value moved on the slider and APPLIED reaches the savegame's
    options and the camera (100% is the vanilla far zoom); the last one survives a save and a
    reload in a fresh process."""
    problems = []
    for name, probe in (("in the new colony", first), ("after reload", second)):
        if not isinstance(probe, dict) or probe.get("error"):
            return zoom_page_problems(name, probe)
        problems += zoom_page_problems(name, probe)
    if problems:
        return problems
    camera = first.get("camera") or {}
    vanilla = camera.get("vanilla_zoom_out")
    row = zoom_row(first["page"])
    if first.get("percent") != ZOOM_DEFAULT or row.get("value") != ZOOM_DEFAULT or row.get("slider") != ZOOM_DEFAULT:
        problems.append(f"a new colony starts at {first.get('percent')!r}% (row {row!r}), expected {ZOOM_DEFAULT}%")
    if not isinstance(vanilla, (int, float)) or vanilla <= 0:
        return problems + [f"no vanilla far zoom to compare with: {camera!r}"]
    problems += zoom_camera_problems("a new colony", camera, ZOOM_DEFAULT, vanilla)
    steps = first.get("steps") or []
    if [s.get("target") for s in steps] != list(sequence):
        return problems + [f"slider steps {steps!r}, expected {sequence!r}"]
    for step in steps:
        target = step["target"]
        for key in ("slider", "edited", "session_value", "percent", "page_value"):
            if step.get(key) != target:
                problems.append(f"{target}%: {key} is {step.get(key)!r}")
        problems += zoom_camera_problems(f"{target}%", step.get("camera"), target, vanilla)
    last = steps[-1]
    reloaded = zoom_row(second["page"])
    if second.get("session_value") != last["target"] or second.get("percent") != last["target"] \
            or reloaded.get("value") != last["target"] or reloaded.get("slider") != last["target"]:
        problems.append(f"after reload the zoom is {second.get('percent')!r}% (saved {second.get('session_value')!r}, "
                        f"row {reloaded!r}), expected {last['target']}%")
    reload_vanilla = (second.get("camera") or {}).get("vanilla_zoom_out")
    if reload_vanilla != vanilla:
        problems.append(f"after reload the vanilla far zoom is {reload_vanilla!r}, before saving {vanilla!r}")
    problems += zoom_camera_problems("after reload", second.get("camera"), last["target"], vanilla)
    if second.get("steps"):
        problems.append("the reload check changed the zoom")
    return problems


def scaling_option_problems(name, probe, on):
    """lua/scaling_option.lua: Independent X, Y, Z scaling set to `on` through the options object.
    Off is the default, so it is then absent from account storage."""
    if not isinstance(probe, dict):
        return [f"scaling option {name}: no result {probe!r}"]
    if probe.get("error"):
        return [f"scaling option {name}: {probe['error']}"]
    problems = []
    if probe.get("listed") != MOD_PAGE:
        problems.append(f"scaling option {name}: listed under {probe.get('listed')!r}, expected {MOD_PAGE!r}")
    expected = True if on else "unset"
    if probe.get("account") != expected:
        problems.append(f"scaling option {name}: account storage {probe.get('account')!r}, expected {expected!r}")
    if probe.get("choice") is not on:
        problems.append(f"scaling option {name}: a new colony would start with {probe.get('choice')!r}")
    return problems


def axis_scale_problems(name, report, account, before=None):
    """lua/axis_scale_report.lua on a colony started with independent X, Y, Z scaling. account: what
    the account holds now ("unset" once the option is off again; the colony keeps its own choice).
    before: the same layer's report before a save and a reload in a fresh process. Decorations are
    scaled per axis only on a surface whose heights were compressed under the height cap (the
    underground always keeps Z equal to X and Y); elsewhere nothing may be scaled per axis."""
    if not isinstance(report, dict):
        return [f"{name}: no scaling report {report!r}"]
    if report.get("error"):
        return [f"{name}: scaling report: {report['error']}"]
    problems = []
    if report.get("colony") is not True or report.get("enabled") is not True:
        problems.append(f"{name}: colony choice {report.get('colony')!r} (enabled {report.get('enabled')!r}), "
                        "expected independent scaling")
    if report.get("account") != account:
        problems.append(f"{name}: account option {report.get('account')!r}, expected {account!r}")
    edits = report.get("edits") or {}
    count = edits.get("count") or 0
    per_axis = report.get("z_compressed") is True
    if before is not None and before.get("z_compressed") != report.get("z_compressed"):
        problems.append(f"{name}: height compression {report.get('z_compressed')!r} after the reload, "
                        f"{before.get('z_compressed')!r} before")
    if not per_axis:
        if count or (before is None and report.get("stretch")):
            problems.append(f"{name}: {count} decorations scaled per axis (stretch {report.get('stretch')!r}) "
                            "where heights scale like X and Y")
        return problems
    if not count:
        problems.append(f"{name}: no decoration is scaled per axis")
    else:
        if edits.get("valid") != count:
            problems.append(f"{name}: {count - (edits.get('valid') or 0)} of {count} scaled decorations are gone")
        if edits.get("shown") != edits.get("valid"):
            problems.append(f"{name}: {edits.get('shown')!r} of {edits.get('valid')!r} scaled decorations show "
                            "their scaled entity")
        if edits.get("lods") != edits.get("valid"):
            problems.append(f"{name}: {edits.get('lods')!r} of {edits.get('valid')!r} scaled decorations have "
                            "their scaled render meshes")
        if not edits.get("non_uniform"):
            problems.append(f"{name}: every scaled decoration has the same scale on all three axes")
    if before is None:
        stretch = report.get("stretch") or {}
        if not stretch.get("scaled"):
            problems.append(f"{name}: the map stretch scaled no decorations per axis: {report.get('stretch')!r}")
        elif stretch.get("x") == stretch.get("z") and stretch.get("y") == stretch.get("z"):
            problems.append(f"{name}: the map stretch is uniform {stretch!r}")
    else:
        old = (before or {}).get("edits") or {}
        if count != old.get("count"):
            problems.append(f"{name}: {count} scaled decorations after the reload, {old.get('count')!r} before")
        elif edits.get("digest") != old.get("digest"):
            problems.append(f"{name}: the scaled decorations changed across save and reload")
    return problems

def census_problems(name, census, stretched=True):
    """lua/decor_census.lua on one layer. Every decoration inside the map. On an expanded layer
    (stretched), every original decoration the stretch placed is still there: the live originals
    per source entity equal the stretch's own census of its inputs, and each input was placed."""
    if not isinstance(census, dict):
        return [f"{name}: no decoration census {census!r}"]
    if census.get("error"):
        return [f"{name}: decoration census: {census['error']}"]
    problems = []
    if not census.get("originals"):
        problems.append(f"{name}: no decorations on the map")
    if census.get("outside"):
        problems.append(f"{name}: {census['outside']} decorations outside the map, e.g. "
                        f"{census.get('outside_samples')!r}")
    if not stretched:
        return problems
    stretch = census.get("stretch")
    if not isinstance(stretch, dict) or not stretch.get("inputs_total"):
        return problems + [f"{name}: the stretch recorded no decoration census: {stretch!r}"]
    if stretch.get("placed_total") != stretch.get("inputs_total"):
        problems.append(f"{name}: the stretch placed {stretch.get('placed_total')!r} of "
                        f"{stretch.get('inputs_total')!r} original decorations")
    live = census.get("by_entity") or {}
    inputs = stretch.get("inputs") or {}
    missing = {e: n - live.get(e, 0) for e, n in inputs.items() if live.get(e, 0) < n}
    extra = {e: n - inputs.get(e, 0) for e, n in live.items() if n > inputs.get(e, 0)}
    if missing:
        problems.append(f"{name}: {sum(missing.values())} original decorations are gone: "
                        f"{dict(sorted(missing.items())[:8])!r}")
    if extra:
        problems.append(f"{name}: {sum(extra.values())} decorations the stretch did not place are "
                        f"counted as originals: {dict(sorted(extra.items())[:8])!r}")
    return problems


def reload_census_problems(name, before, before_rows, after, after_rows):
    """The same layer before a save and after loading it in a fresh process (decor_census.lua with
    records "all"). The addition flag and the stretch's census are not saved, so every decoration
    is compared: the counts per source entity and each one's pose (position, height above the
    ground, scale per axis, angle and axis) must be identical."""
    problems = census_problems(name, after, stretched=False)
    if problems:
        return problems
    old, new = (before or {}).get("all_by_entity") or {}, after.get("all_by_entity") or {}
    if not old:
        return [f"{name}: no decorations recorded before the save"]
    if new != old:
        changed = {e: (old.get(e, 0), new.get(e, 0)) for e in set(old) | set(new) if old.get(e, 0) != new.get(e, 0)}
        problems.append(f"{name}: decorations per entity changed across save and reload "
                        f"({sum(old.values())} → {sum(new.values())}): {dict(sorted(changed.items())[:8])!r}")
    if before_rows is not None or after_rows is not None:
        old_rows = sorted(map(repr, before_rows or []))
        new_rows = sorted(map(repr, after_rows or []))
        if old_rows != new_rows:
            gone = sorted(set(old_rows) - set(new_rows))
            problems.append(f"{name}: {len(gone)} decoration poses changed across save and reload, e.g. "
                            f"{gone[:3]!r}")
    return problems


# Twin comparison tolerances (world units / percent): rounding of the stretched position and the
# resampled ground height under it.
TWIN_DZ_TOLERANCE = 30
TWIN_DZ_RELATIVE = 0.02
TWIN_SCALE_TOLERANCE = 1.0
# Vanilla's own scatter is not fully deterministic between processes: two vanilla generations of
# 57S168E on 2026-12-07 differed by 6 of 12,563 small red stones. The twin may differ by this share
# per direction; the stretch's own census of what it placed stays exact (census_problems).
TWIN_COUNT_TOLERANCE = 0.002
# Vanilla's ground or height under a decoration also varies between processes: on the Steam build
# (2026-12-07) one vanilla twin had a DecDune_01 at 57S168E 79 above the ground, while two more vanilla
# twins and the expanded source all had it 79 below. Up to this share of the matched decorations may
# differ from the twin in height above the ground; scale and rotation stay exact.
TWIN_POSE_TOLERANCE = 0.0005


def twin_factors(vanilla, expanded, z_scale=None):
    """(X/Y factor, Z factor) of the stretch: the map grows by the ratio of the two map sizes, and
    heights by z_scale (mul, div) when the surface stamped one, else like X and Y."""
    xy = expanded["size"][0] / vanilla["size"][0]
    z = z_scale[0] / z_scale[1] if z_scale else xy
    return xy, z


def twin_problems(name, vanilla, expanded, vanilla_records, expanded_records, z_scale=None, exact=True):
    """The same site started vanilla (EXPAND MAP off) and expanded. Every vanilla decoration is on the
    expanded map: the same count per entity. With exact (independent X, Y, Z scaling keeps each
    original's stretched pose), each one is found at its vanilla X and Y times the stretch, at its
    vanilla height above the ground times the Z factor, with its vanilla scale times the X, Y and Z
    factors and its vanilla rotation."""
    problems = []
    for census, label in ((vanilla, "vanilla"), (expanded, "expanded")):
        if not isinstance(census, dict) or census.get("error"):
            return [f"{name}: no {label} census: {census!r}"]
    want, have = vanilla.get("by_entity") or {}, expanded.get("by_entity") or {}
    missing = {e: n - have.get(e, 0) for e, n in want.items() if have.get(e, 0) < n}
    extra = {e: n - want.get(e, 0) for e, n in have.items() if n > want.get(e, 0)}
    allowed = TWIN_COUNT_TOLERANCE * max(1, sum(want.values()))
    unknown = sorted(e for e in extra if e not in want)
    if unknown or sum(missing.values()) > allowed or sum(extra.values()) > allowed:
        problems.append(f"{name}: originals per entity differ from the vanilla twin: missing "
                        f"{dict(sorted(missing.items())[:8])!r}, extra {dict(sorted(extra.items())[:8])!r}")
    if not exact:
        return problems
    if not vanilla_records or not expanded_records:
        return problems + [f"{name}: no decoration records to compare"]
    xy, z = twin_factors(vanilla, expanded, z_scale)
    index = {}
    for record in expanded_records:
        index.setdefault((record[0], record[1], record[2]), []).append(record)
    unmatched, pose, scaled, turned, samples = 0, 0, 0, 0, []
    for v in vanilla_records:
        entity, x, y = v[0], v[1], v[2]
        ex, ey = math.floor(x * xy + 0.5), math.floor(y * xy + 0.5)
        found = None
        for dx in (0, -1, 1):
            for dy in (0, -1, 1):
                bucket = index.get((entity, ex + dx, ey + dy))
                if bucket:
                    found = bucket.pop()
                    break
            if found:
                break
        if not found:
            unmatched += 1
            if len(samples) < 5:
                samples.append(("missing", entity, x, y))
            continue
        if v[3] is not False and found[3] is not False:
            want_dz = v[3] * z
            if abs(found[3] - want_dz) > TWIN_DZ_TOLERANCE + TWIN_DZ_RELATIVE * abs(want_dz):
                pose += 1
                if len(samples) < 5:
                    samples.append(("height above ground", entity, x, y, v[3], found[3], round(want_dz)))
        want_scale = (v[4] * xy, v[5] * xy, v[6] * z)
        if any(abs(a - b) > TWIN_SCALE_TOLERANCE + 0.01 * b for a, b in zip(found[4:7], want_scale)):
            scaled += 1
            if len(samples) < 5:
                samples.append(("scale", entity, x, y, v[4:7], found[4:7], [round(s, 1) for s in want_scale]))
        if found[7] != v[7] or any(abs(a - b) > 2 for a, b in zip(found[8:11], v[8:11])):
            turned += 1
    if unmatched > allowed:
        problems.append(f"{name}: {unmatched} of {len(vanilla_records)} vanilla decorations not found at "
                        f"their stretched position")
    if pose > TWIN_POSE_TOLERANCE * max(1, len(vanilla_records)):
        problems.append(f"{name}: {pose} decorations not at their vanilla height above ground times {z:.4f}")
    if scaled:
        problems.append(f"{name}: {scaled} decorations not scaled by ({xy:.4f}, {xy:.4f}, {z:.4f})")
    if turned:
        problems.append(f"{name}: {turned} decorations turned from their vanilla rotation")
    if samples and problems:
        problems.append(f"{name}: e.g. {samples!r}")
    return problems