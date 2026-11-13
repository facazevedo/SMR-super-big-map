# Runtime testing order

The owner requires the slowest cases to be tested first in every regression or
optimization round. Rank scenarios by their worst measured surface START-to-T1
time, using underground loading time as a secondary ordering criterion. Use
current evidence and retain the exact difficult seeds; do not substitute easier
draws. The current first priorities are 61N136W, then 24S74W.

Timings are measured in the owner's release-equivalent mode (2026-09-24): the
runner's default `--debug-hooks release` gives game threads the release build's
debug hook instead of the harness debugger's call/return/line hook, and rejects
runs where that cannot be verified. Never compare them with older debugger-hook
timings. Rock seating must finish before T1. Since metadata 1115 the default
`--prefab-names release` also makes the debug build resolve prefab markers the
way release Mars.exe does, so the decor top-up places the players' layout;
decor results from before it are not release-equivalent. Keep the machine idle
during timed runs (no agents or test suites in parallel).

The metadata 1135 order is 61N136W, 24S74W, 45S120W, 17S11W, then 15S67E
(worst release-mode surface times 73.473, 71.337, 65.783, 65.617, 59.634
seconds in the matrix; 45S120W's worst is its set-aside MirrorSphere run; 14S36W was not in
this round). A/B pairs whose random mystery is MirrorSphereMystery differ by design (its prefab
stamps terrain); re-run that slot with `VERIFY_MYSTERY` pinned to the twin's mystery. Runs that
overlap other agents' activity (build 1133: a Codex session added up to 10 s) are not valid
timings; set them aside and re-run on an idle machine. Refresh this ranking from current evidence before a new round;
do not keep a stale order when newer measurements change it. Include save/reload
qualification of the slowest case before moving on to faster cases.

When changing order during a running batch, let the owned native game finish and
close cleanly, then reorder subsequent launches. Keep completed evidence; do not
restart already-passed identical-payload cases solely to change their order.

## Parallel Harness Games

smr-harness (`D:\PROJS\SMR\smr-harness`) runs several games at the same time, one per session (verified with four games at once). Details: `D:\PROJS\SMR\smr-harness\AGENTS.md`, "Parallel games" and "Mods per instance". When this project is tested in a live game:

* Run every `smr` command for this project under its own instance, named after this project folder: `--instance super-big-map` on each command, or `SMR_INSTANCE=super-big-map` in the environment. An instance has its own game, daemon record and DAP port. The default instance (port 8165) belongs to Flood; do not use it for this project.
* If this project's game is still running under the default instance from before this rule, finish or stop it there (`smr daemon stop` without `--instance`) before starting it under `--instance super-big-map`.
* Games that `smr daemon list` shows under another instance are other sessions' work, not untracked processes. Never stop, reload, deploy into, or inspect them. When checking for untracked game processes, count only the ones `smr daemon list` does not show.
* `smr deploy` enables this project's mod only in this instance's game. If the game boots with another project's mod enabled, turn it off for this game only: `smr mods off <id>` or `smr daemon start --mods-off <id>`. `smr mods list` shows what the game runs and the list every game boots with.
* Shared by every game: the Mods folder, saves and `AppData\Surviving Mars Relaunched\crashes`. Never undeploy, overwrite or delete another project's files there, and never deploy a mod id that another session is deploying.
* Each extra game costs CPU, GPU and memory; game-time waits run slower while several games run.

## Regression tests

The owner requires a regression test for every change (feature, fix, revert or behavior change), committed with it:

* Add or update a test under `tests/compatibility/` (`*_test.lua`, run from the repository root with `lua`; Python checks against the installed game may sit beside them). Exercise the production module through stubs of the engine API, and check the source wiring when the behavior depends on load order or lifecycle calls.
* Prove each new test red first: run it against the previous commit (for example in a temporary `git worktree`) and record that it fails there, then green on the change.
* Run the whole suite before every commit and only commit when it passes: `Get-ChildItem tests/compatibility -Filter '*_test.lua' | ForEach-Object { lua $_.FullName; if ($LASTEXITCODE -ne 0) { throw $_.Name } }`.
* A behavior verified only in a live game still needs a test that pins the cause found there (for example a recorded engine quirk), so the regression cannot return silently.

## Blender

The owner requires the Blender MCP for all Blender work (2026-11-13):

* Whenever a task uses Blender (inspecting, editing, rendering or exporting models, scenes or `.blend` files), work through the Blender MCP tools (`mcp__blender__*`) on the running Blender instance.
* Do not drive Blender any other way: no command-line `blender` runs and no standalone `bpy` scripts outside the MCP.
* If the Blender MCP is not connected, ask the owner to start Blender with the MCP add-on instead of falling back to another route.
