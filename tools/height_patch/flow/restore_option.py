"""Leave "Apply Height Patch for Uniform Stretching" off when a height patch flow ends. The option
lives in the account options, which every game on this machine shares: left on, it silently changes
later runs (the dual-build suite's colonies were patched, 2026-12-12). The colony locks the option,
so the game first leaves to the main menu."""
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
OFF = ("(function() local S; for _, m in ipairs(ModsLoaded or {}) do if m.id == 'SuperBigMap' then S = rawget(m.env, 'SuperBigMap') end end"
       " return {menu = GetPreGameMainMenu() ~= nil, gameplay = GameState.gameplay and true or false,"
       " option = S and S.HeightPatch.OptionOn() or false} end)()")


def restore_option_off(g, flow, log):
    """Returns None when the option is off, else a problem text."""
    try:
        state = g.state(OFF, timeout=15)
        if isinstance(state, dict) and state.get("gameplay"):
            g.run_file(HERE / "hp_exit.lua")
            deadline = time.monotonic() + 180
            while time.monotonic() < deadline:
                time.sleep(3)
                try:
                    state = g.state(OFF, timeout=10)
                except Exception:
                    continue
                if isinstance(state, dict) and state.get("menu") and not state.get("gameplay"):
                    break
        result = flow(g, "hp_option.lua", "restore_off", on=False)
        log("option restored: %s" % result)
        if result.get("error") or result.get("option") or result.get("account") is True:
            return "the height patch option could not be turned off again: %s" % result
        return None
    except Exception as e:  # the game may already be gone
        return "the height patch option could not be turned off again: %s" % e
