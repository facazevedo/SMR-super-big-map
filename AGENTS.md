# Project handoff

## Launching Super Big Map

Use Steam app 3215050 on the installed `nda_server` branch. In Steam's launch
dialog select **Play Surviving Mars: Relaunched (debugging mode for mod
creators)**. Load only this worktree (`SuperBigMap`): the mod is independent
of any other mod (owner, 2026-12-12), and tests prove it by loading it alone.
Other mods are loaded only by the jobs that test compatibility with them. From
`smr-harness`, run:

```powershell
.\smr.cmd daemon start --steam --headless --instance super-big-map `
  --mod-project D:\PROJS\SMR\super-big-map-upgrades
```

Use `--headed` for a visible window and a distinct instance name for each
additional game.

## Shader access on the NDA build

The owner wants the existing complete-underground-darkness shader behavior to
work on `nda_server` through an ordinary Lua mod, without changing the game
binary. They have requested development and live testing of a Lua-mod-only
method that restores custom shader access despite the updated mod sandbox
restrictions. `full-gpu-access` may be read for ideas, but must not be modified
as part of this hotfix.

The installed Steam app 3215050 is `nda_server` build 26787813, Lua revision
411442, assets revision 35150. `Code/sbm_game_build.lua` selects `ShadersNda/`
and `ShaderCacheNda/` on that build and `Shaders/` and `ShaderCache/` on
1.1.1.405907. Do not mistake a menu-ready game for proof that the shader
feature works.

The shipped `CommonLua/Modding/Mod.lua` hides `MountFolder`, `MountsByLabel`,
`UnmountByLabel`, `AsyncFileToString`, the `debug` library and other names
from mod code, and filters `ResourceManager.LoadToolResource`. `FuncResolver`
checks `IsGlobalHiddenFromMods`. `Code/sbm_underground_darkness.lua` reaches
the engine's real `_G` by the first route that works, in this order:

1. `recovered`: the `_ENV` upvalue of `ModEditor.Open`, read through
   `debug.getupvalue` or the Lua debugger. This works only where those are
   reachable.
2. `ged_unserialize`: `GedUnserialize(name)` (`CommonLua/GedOps.lua`) calls
   `LuaCodeToTuple(code, _G)`, so the name is compiled in the engine's own
   environment. It is not on `ModEnvBlacklist` and loads in goldmaster builds.
   This is the route for the release `Mars.exe`, which has no `debug` library
   or `luadebugger` (`config.EnableHaerald` is off). Only identifiers are
   looked up.
3. `editor`: calling `ModEditor.Open` with a synthetic receiver. Its mounts
   have no label and shadow the whole folder, so they rely on the complete
   NDA payloads.

Routes 1 and 2 mount `priority:high,seethrough` labelled overlays and verify
that `Shaders/Reflections.fx` includes `SbmReflectionMark.fh`. The same
engine-table lookup supplies the unfiltered `ResourceManager`, which the
release executable needs for rock seating (`Geometry.ToolResources`, mesh
route `recovered`). The debugging executable uses `g_ConsoleFENV` (mesh route
`console`). `GameBuild.Status()` reports `shader_route` and `mesh_route`.

Evidence so far: route 3 with the console mesh route reached T1 on exact
57S168E in MarsDebug.exe on 2026-11-27, with the underground covered view black and kept
after a fresh-process reload (`NDA_SHADER_STRATEGY_REVIEW.md`). On release
`Mars.exe` (2026-12-06), route 3 mounted and activated darkness, but the
expansion stopped at rock seating with no mesh route. Later the same day,
route 2 ran in release `Mars.exe` (goldmaster) through the dual-build `retail`
job. It reported shader route `ged_unserialize`, mesh route `recovered`, and
darkness active. Exact 57S168E reached T1 with 400 sectors, rocks seated and
no Lua errors. The underground cave region was exact black at strength 100,
while strength 90 showed the cave layout. Edge atmosphere fog, up to 21/255,
appears in both. The runner passed (report under
`_ralph/tmp/retail_ged_20261206/`). That run overlapped another game, so its
51-second START is not a timing. The `retail-reload` job then saved from Mars
at T1 and from the underground. Each save reloaded in a fresh release process
with the same colony snapshot and complete darkness again; that job also
passed (`_ralph/tmp/retail_reload_20261206/`). Route 1
has not been observed live. Through the release bridge with no DLC
(`_ralph/tmp/release_smoke_20261206/`, `release_smoke_local_20261206/`), the
darkness job passed on both release executables. On the Steam release
(`ged_unserialize`/`recovered`), complete darkness gave 18.1% exact-black pixels
against 0% at the game's own strength. On the 405907 release (`direct`/`direct`),
it gave 18.1% against 7.0%.

## Platforms without shader or mesh access (consoles)

Consoles (`Platform.console`, or not `Platform.pc`) skip every mount route.
Where no shader route works, `Darkness.ApplyForMap` uses the `reflections_off`
fallback: reveal strength 100 plus `hr.EnableScreenSpaceReflections = 0` while
an expanded underground is current. The player's value is restored on the
surface, in vanilla sessions, on unload and in `RestoreVanillaBehavior`. It is
applied again on `OptionsApply`. On 2026-12-06 the fallback's underground view
matched the shader route's exact black on both PC builds (0.1753 of the pixels).

Without the mesh loader, `Geometry.ChooseSeatingRoute(map)` picks `bbox` and
stores it in `map.SuperBigMapSeatingRoute`. Rocks are then grounded from
RockGrounding's bounding boxes and `IntersectSegment` rays. Composition
capture, the decor top-up, exact seating and the mesh census are skipped, and
decorations scale uniformly. A map with no route refuses the expansion. The
owner chose this fallback over disabling EXPAND MAP. The `console-fallback`
live job forces it on a PC: 57S168E reached T1 with 400 sectors on both builds.

## Options page and translations

The mod's settings live in Options → Mods → Super Big Map
(`Code/sbm_mod_options.lua`, a port of Copy & Paste's page). It reuses any
existing Mods category and creates one only when none exists. The engine always
has its own "Mod Options" category (`ModOptions`), so that is normally the one
shared. The player sees it as MODS (owner rule, 2026-12-08), both on the Options row
and in the mod list's subtitle, where the engine writes "MOD OPTIONS". Entries are
sorted A to Z by displayed name. Every owner mod sharing the list sorts the same way
(Copy & Paste since version 52, Mute Notifications), so their chained sort hooks
agree. The mod rows' names come from each row's context, so translate with it.
The page holds Info, Max Zoom Level and "Independent X, Y, Z scaling of decorations".
The scaling option is account storage, off by default, and copied to each colony at START.

Max Zoom Level is on that page only (owner rule, 2026-12-06): 1213 and 1214 had it
under Options → Display. Its range stays 100–1200% with 900% as the default (owner
confirmed; not a cap). It is per-save (`g_SessionOptions.SuperBigMapMaxZoom`, the same
ID as 1213 and 1214), so old saves keep a value set under Display.

Max Zoom Level is always on the page (owner rule, 2026-12-08). In an expanded game the row is the
savegame's own value. Everywhere else (main menu, vanilla games) it is the account option
`SuperBigMapMaxZoomNewColonies`, and START copies it into the new expanded colony
(`ZoomOption.StartExpandedColony`, from `SetStartArmed`). The savegame's value always wins: a
save never takes the account value, and a save that never stored one stays at 900%. The two
rows never show together: the account row is `no_edit` while the per-save row is installed.
The engine keeps
`OptionsObj` outside the Options dialog and caches its property list in `props_cache`.
`ZoomOption` therefore refreshes the live objects whenever it adds or removes the row.
`Lifecycle.Apply` adds the row back for every expanded map, because
`NormalizeVanillaRuntimeState` removes it while the source map is current during START.
1213 and 1214 had the same gap: their option appeared only after the save was loaded in a
fresh process. The far zoom is 600 (`Lua/Config/camera.lua`) times the percent. ZoomPlus
multiplies `const.DefaultCameraRTS`, and overview has its own camera at 20000.

Old saves must stay compatible with every change (owner rule, 2026-12-06). Neither
published release had independent scaling, so their colonies have no stored choice and
keep the uniform scale they were generated with. Player
text goes through `Code/sbm_localization.lua`, whose IDs are permanent. The
tables are `Localization/sbm_<Language>.csv` for the game's eight other
languages, generated from `tools/localization/translations.py` by
`python tools/localization/build_csv.py`. The game's `assert` returns nothing,
so mod code must never use its result.

`AccountStorage` is on the game's `ModEnvBlacklist`, so mod code sees nil. Read account
options through the engine's `GetAccountStorageOptionValue` (`ModOptions.AccountValue`);
before 2026-12-07 the independent-scaling switch read nil and START ignored it.

## Decoration scaling

The stretch scales heights by the X/Y factor (4/3) except on surfaces whose mountains would
exceed the height cap, where Z is compressed. Per-axis meshes are built only where the
factors differ (owner decision, 2026-12-07); where X = Y = Z the uniform scale is the same
transform. With independent scaling on, every original decoration keeps its vanilla pose
multiplied by the map's X, Y and Z factors (`SuperBigMapRetainNativeDecorationPositions`):
no re-seating. Ground reshaped after placement (the outer resource pass) carries the
originals in its regions with it. Scales are clamped only at the engine's object limit,
`const.GameObjectMaxScale` (2047, measured on both builds; `const.MaxScale` 250 is the
editor slider). Vanilla authors decorations up to 600%, so the old 500% clamp left 404 of
57S168E's decorations smaller than in vanilla. Vanilla's own scatter is not deterministic
between processes (two 57S168E twins differed by 6 of 12,557 stones; on the Steam build one
twin had a dune 79 above the ground where two more twins and the expanded colony had it 79
below), so twin comparisons allow 0.2% in counts and 0.05% in height above the ground. The live `independent` and `decorations` jobs compare each expanded colony with
a vanilla twin.

# Runtime testing order

The owner requires the slowest cases to be tested first in every regression or
optimization round. Rank scenarios by their worst measured surface START-to-T1
time, using underground loading time as a secondary ordering criterion. Use
current evidence and retain the exact difficult seeds; do not substitute easier
draws. Later guard486 evidence retains 57S168E as the first slow control,
ahead of the older 61N136W and 24S74W priorities. Refresh the full order from
current evidence before each new round.

Timings are measured in the owner's release-equivalent mode (2026-09-24): the
runner's default `--debug-hooks release` gives game threads the release build's
debug hook instead of the harness debugger's call/return/line hook, and rejects
runs where that cannot be verified. Never compare them with older debugger-hook
timings. Rock seating must finish before T1. Since metadata 1115 the default
`--prefab-names release` also makes the debug build resolve prefab markers the
way release Mars.exe does, so the decor top-up places the players' layout;
decor results from before it are not release-equivalent. Keep the machine idle
during timed runs (no agents or test suites in parallel).

The release-executable table below now sets the order. The older metadata 1135 order was 61N136W, 24S74W, 45S120W, 17S11W, then 15S67E
(worst release-mode surface times 73.473, 71.337, 65.783, 65.617, 59.634
seconds in the matrix; 45S120W's worst is its set-aside MirrorSphere run; 14S36W was not in
this round). A/B pairs whose random mystery is MirrorSphereMystery differ by design (its prefab
stamps terrain); re-run that slot with `VERIFY_MYSTERY` pinned to the twin's mystery. Runs that
overlap other agents' activity (build 1133: a Codex session added up to 10 s) are not valid
timings; set them aside and re-run on an idle machine. Refresh this ranking from current evidence before a new round;
do not keep a stale order when newer measurements change it. Include save/reload
qualification of the slowest case before moving on to faster cases.

Live testing runs mostly on the release executables (owner rule, 2026-12-06):
the Steam `nda_server` `Mars.exe` and the local 405907
`C:\Games\Surviving Mars Relaunched\Mars.exe`. `run.py` defaults to
`--exe release`. The release game has no debugger, so `release_game.py` drives it
through files (`lua/bridge.lua`, loaded by the per-process boot hook). Every
job then runs unchanged on it. Its boot check requires the darkness shader to be
reachable: route `ged_unserialize` with mesh route `recovered` on the Steam
release, and `direct`/`direct` on the 405907 release. `--exe debug` keeps the
`MarsDebug.exe` route. The local `Mars.exe` carries a "Run as administrator"
compatibility flag in the user's profile. The launcher starts its own process
with `__COMPAT_LAYER=RunAsInvoker` (normal rights) and leaves the setting alone.

Normal testing runs with no DLC (owner rule, 2026-12-06). The dual-build suite's
boot hook (`tests/compatibility/live/dual_build/lua/no_dlc.lua`) has the engine
drop every DLC before it loads, and any game with a DLC available fails its boot
check. The Phobos test (`fresh-phobos`, with Helium-3 and Phobos) runs last, and
only once every other job on that build has passed. Upgrade saves are made the
same way (`make_published_save.py`), so one save serves both builds. They are
the 1213 and 1214 colonies at T1. A third is the 1214 colony loaded in a fresh process
with Max Zoom Level set to 500% under Display and saved again (`1214-zoom500`). Its
upgrade must show 500% on the mod page only, with a far zoom of 3000, after loading and
again after a save to a new slot.

Release-executable timings, 2026-12-06 (`_ralph/tmp/release_full_20261206/`), one run each,
run sequentially. The machine was not fully idle: VS Code, remote desktop and editing
averaged about 22% total CPU (`load.csv`). START to T1 in seconds, local 405907 / Steam nda:

| Site | local 405907 | Steam nda |
|---|---|---|
| 57S168E | 64.7 | 60.4 |
| 61N136W | 57.9 | 55.1 |
| 17S11W | 57.3 | 52.5 |
| 24S74W | 55.1 | 52.4 |
| 45S120W | 53.5 | 47.9 |
| 15S67E | 52.1 | 46.4 |

These are release `Mars.exe` times, a different basis from the matrix times above, so do
not compare them directly. The order for the next round is 57S168E, 61N136W, 17S11W,
24S74W, 45S120W, then 15S67E. All 30 jobs passed, including the upgrades and
`fresh-phobos`.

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

Every feature change and bug fix requires regression coverage. Add or update tests
for each affected behavior, including enabled and disabled paths for switches.
Run the relevant tests before declaring the change complete. For changes to map
generation, rendering, gameplay UI, or persistence, verify the affected behavior
in game on the supported builds and follow the runtime testing order above.
For save-format or generation changes, include an upgrade from the published
Super Big Map release. Compare the same colony before and after loading, then
save to a new slot and verify it again. Preserve the original release save.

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

## Publishing to Steam Workshop and Paradox Mods

After every upload, copy the uploaded mod's `metadata.lua` back into this repository and commit
and push it: an upload updates the mod's metadata (Paradox writes `pdx_version`, the published
Paradox version). The upload is made from the installed copy
(`%APPDATA%\Surviving Mars Relaunched\Mods\super-big-map\metadata.lua`); when the upload route
skips the engine's own save of the mod, first set `pdx_version` there to the version Paradox
reports, then copy that file into the repository.
