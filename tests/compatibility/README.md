# 1.1 compatibility regression fixtures

## Finding tests by gameplay feature

| Feature | Representative tests in this directory |
| --- | --- |
| Expanded START, controller input and session lifecycle | `pregame_controller_test.lua`, `lifecycle_registry_test.lua` |
| Playable edges, terrain and heat queries | `map_bounds_restore_test.lua`, `terrain_write_test.lua`, `expanded_heat_queries_test.lua` |
| Overview, per-save zoom and the zoom new colonies start with | `overview_curtains_test.lua`, `overview_camera_rebind_test.lua`, `zoom_session_option_test.lua`, `zoom_new_colony_test.lua`, `zoomplus_integration_test.lua` |
| Sector scanning, deposits and anomalies | `mixed_city_scan_test.lua`, `scan_visibility_test.lua`, `commander_deposit_test.lua`, `anomaly_requested_quota_test.lua` |
| Decoration cloning, scaling, collision and seating | `object_clone_policy_test.lua`, `map_decoration_axis_scale_test.lua`, `decoration_vertex_upload_test.lua`, `cosmetic_support_seating_test.lua` and the live checks below |
| Elevator placement and reveal buttons | `elevator_template_persist_test.lua`, `elevator_button_completion_test.lua` |
| Rocket landing heights before and after terrain expansion | `rocket_ground_landing_test.lua` |
| Underground access, survey and wonders | `passage_failure_recovery_test.lua`, `underground_survey_test.lua`, `wonder_surfaces_test.lua` |
| Legacy colonies and deferred underground generation | `axis_scale_startup_persistence_test.lua`, `legacy_surface_recovery_test.lua`, `live/published_save_snapshot.lua`, `live/published_save_underground.lua` |
| Game build detection (Steam `nda_server` and 1.1.1.405907) and per-build shader and mesh routes | `game_build_test.lua`, `underground_darkness_test.lua`, `underground_darkness_payload_test.lua` |
| Phobos - Mining Colony saves in both mod sandboxes | `phobos_save_buffer_test.lua`, `phobos_save_sandbox_test.lua`, `live/phobos_save_snapshot.lua` |
| Fresh-restart notice in both mod sandboxes | `restart_notice_sandbox_test.lua` |
| Options / Mods / Super Big Map page (shared Mods category, alphabetical entry, Info, scaling checkbox) | `mod_options_page_test.lua`, `axis_scale_startup_persistence_test.lua` |
| Translations (eight language tables, IDs, placeholders, registration, English fallback) | `localization_test.lua`; regenerate with `python tools/localization/build_csv.py` |
| Platforms without custom shaders or rock meshes (consoles): darkness and seating fallbacks | `underground_darkness_test.lua`, `seating_route_fallback_test.lua`, `surface_seating_readiness_test.lua` |
| Upload package contents | `package_ignore_test.lua` |
| In-game checks on both builds (T1 by site, save/reload, upgrades from published 1214 and 1213, darkness, notice, options page from the main menu and in an expanded game, release Mars.exe, console fallbacks, then Phobos) | `live/dual_build/run.py`, host rules in `live/dual_build/test_dual_build.py` |

The host fixtures exercise Lua behavior with simulated engine services. Actual
rendering, controller interaction in the running game, and loading performance
also need in-game checks. A passing host suite alone cannot qualify those.

## In-game checks

### Dual-build live suite

`live/dual_build/run.py` runs the in-game checks below on both supported
builds. By default it uses the release executables players run: the Steam
`nda_server` `Mars.exe` and the local 405907 `Mars.exe`. They have no debugger,
so `release_game.py` starts each one with a per-process boot hook. The hook
removes the DLC, loads exactly the suite's mod folders and starts
`lua/bridge.lua`. The bridge runs the runner's commands from files
(`cmd_<n>.lua` scripts in the real globals, `eval_<n>.lua` state queries that
cannot raise the undefined-global error) and writes `res_<n>.json`. Every job
therefore runs unchanged there. `--exe debug` uses the harness's
`MarsDebug.exe` games instead, adding the one-shot `retail` and
`retail-reload` jobs. The suite uses one owned game per check and fails on
any problem. Its pass/fail rules, generated Lua and launcher have host tests:

```powershell
python -m unittest discover -s tests/compatibility/live/dual_build -p "test_*.py"
python tests/compatibility/live/dual_build/run.py --parallel
```

Jobs run in the runtime testing order. The slowest mode runs first: the
independent job STARTs a vanilla twin of 57S168E (no expansion) and records
every decoration's pose. It then turns on "Independent X, Y, Z scaling of
decorations" the way the page's APPLY stores it, STARTs 57S168E to T1 and turns
the option off again (the colony keeps its own choice; the runner turns it off
even when START fails, because the choice is stored with the account). The
twin comparison requires every vanilla decoration on the expanded surface with
its position, height above the ground and scale multiplied by the map's X, Y
and Z factors. Vanilla's scatter is not deterministic between processes
(57S168E twins differed by 6 of 12,557 small stones, and on the Steam build one
twin had a dune 79 above the ground where two more had it 79 below), so counts
may differ by 0.2% and heights above the ground by 0.05% of the decorations. Per-axis meshes are expected only where the heights were compressed; on
57S168E X = Y = Z, so the uniform scale is the same transform. It opens the
dark underground, which scales its own decorations, and saves there. The Mars
save made at T1 and the underground save each load in a fresh process. Every
scaled decoration must again show its scaled entity and rebuilt render meshes
at the same position, and the censuses and poses must match the saved colony.
Every other fresh colony must start with the option off and nothing scaled per
axis. The decorations job does the same census with the default uniform
scaling: every vanilla decoration on the expanded surface, and every original
the stretch placed (`map.SuperBigMapStretchDecorCensus`) still present on both
layers and inside the map. Decoration scales are clamped only at the engine's
object limit (`const.GameObjectMaxScale`, 2047): vanilla authors decorations up
to 600%. The retained 57S168E START with the default uniform scaling follows, then its
save/reload qualification (a fresh save, then upgrades from
the published 1214 and 1213 releases, one 1214 save with a player-set zoom), underground darkness, the restart
notice, the options page from the main menu and from an expanded colony, the
release `Mars.exe` jobs and the console fallbacks. The remaining retained
sites follow, slowest first (`sites.json`: 61N136W, 17S11W, 24S74W, 45S120W,
15S67E, the release-executable order of 2026-12-06). The Phobos job runs last, and only once every
other job on that build has passed. Every game starts with no DLC: the
per-process boot hook `live/dual_build/lua/no_dlc.lua` has the engine drop
each DLC before it loads, and a game with any DLC available fails its boot
check. Neither the installation nor the account's DLC is changed. Every game
also boots in release-equivalent mode. Its log is scanned for `[LUA ERROR]` after it exits;
a `state` expression cannot count errors. Any error from Super Big Map, or with
no owning mod, fails the job. Phobos must run cleanly on 405907. On the Steam
build, where Phobos itself is not supported, a control game without Super Big
Map runs first. Phobos and Helium-3 errors pass only when the control game has
the same fault. If Phobos cannot run there at all, the job is skipped. The
darkness job compares screenshots of one underground view with complete
darkness and at the game's own strength. Complete darkness must add
exact-black pixels, and switching back must restore them. The notice job
closes the dialog through its harmless choice and never writes profile
storage. The options job opens Options / Mods / Super Big Map as a player
does, screenshots each step, and shows the page again with the mod's French
table loaded (then restores English). There Max Zoom Level is the first row
and shows the account's value for new expanded colonies (900% unless chosen);
the savegame's own row must be absent.
The options-expanded job opens the in-game menu of a fresh 57S168E colony.
First it opens Options / Display, which must not list Max Zoom Level (1213
and 1214 had it there), and the options object must list the slider once,
on the mod's page. On that page Max Zoom Level must be the first row at 900%.
The far zoom of the selection camera must be 9 times vanilla (600, from
`Lua/Config/camera.lua`). The job drags the slider to 100% and presses APPLY
(vanilla, ZoomPlus off), then to 500% (3000). It saves, reloads in a fresh
process, and expects 500% on the page, in the savegame and on the camera. The
zoom-new-colony job sets Max Zoom Level to 600% from the main menu, STARTs
57S168E and expects 600% (far zoom 3600) in the new colony, with only the
savegame's row on the page. It saves, then in a fresh process sets the main
menu value to 700% and loads that save (600%), the published `1214-zoom500`
save (500%) and the published 1213 save (900%, never stored): a savegame's
value always wins. The main menu value is set back to the default before each
game closes. The
console-fallback job forces the
no-mesh route on this PC: rocks are seated from bounding boxes, the decor
top-up is skipped, and the underground darkness fallback (strength 100,
screen-space reflections off) must match the shader route's black.
Runs alongside other games are functional evidence, not timings.

Host tests that load mod modules replace `assert` with the game's version,
which raises but returns nothing: mod code must not use its result.

### Both supported game builds

One package serves the Steam `nda_server` build (app 3215050, Lua 411442,
assets 35150) and 1.1.1.405907 (`C:\Games\Surviving Mars Relaunched`, Lua
405907, assets 33225). After the game reaches the main menu, read
`SuperBigMap.GameBuild.Status()` from the mod environment. Expect `nda_server`
with mesh route `console` in Steam's debugging mode. Its shader route is
`recovered` where `ModEditor.Open`'s environment can be inspected, else
`ged_unserialize` (through `GedUnserialize`'s engine-environment compile), else
the `editor` fallback. In the release `Mars.exe`, expect shader route
`ged_unserialize` and mesh route `recovered`. Expect `legacy_1_1` with shader route `direct` and mesh route `direct`
on 405907. Both must report `darkness_active = true`. Then run the exact
retained 57S168E expanded start to T1 on each build. Rocks must be seated,
and the map must have 400 sectors with no Lua errors.

### Phobos save compatibility on both builds

Use a copy of the reported Sol 101 save with its original playset, including
Phobos v50, Helium-3 & Hydrogen v43 and Second Colony. Confirm that the
three-map colony can save at the engine's stock archive capacity. Then
create Phobos, dismiss its arrival notification, and save to a new slot
both from Mars and from Phobos. Compare
`live/phobos_save_snapshot.lua` before saving and after a fresh-process
reload. Live grid dimensions, height and terrain-type hashes, building
counts and unit counts should match for all four maps. Confirm that the
archive capacity returns to its original value once the save completes.

Repeat on both builds (Steam `nda_server` and the local 1.1.1.405907
`MarsDebug.exe`). When the reported playset is not installed, use a fresh
exact 57S168E expanded colony with only Super Big Map, Helium-3 & Hydrogen
and Phobos. Save once before creating the moon, which must write at the stock
capacity. Then save from Mars and from Phobos, which must write at 128 MiB.
Reload every save in a fresh process and compare the snapshots.

Without Phobos, the compatibility path must stay inert. With only Super Big
Map loaded on each build, the `Fobos_Ficha` global must not exist, an expanded
colony must save at the stock capacity, and a fresh-process reload must match
the snapshot.

### Retail diagnostics on Steam

The optional [Retail Probe](live/retail_probe) mod writes records when a
gameplay map opens or a save loads. Each record includes the Lua revision,
map layer, dimensions and sector count. The probe waits up to five minutes for
the loading screen and any notification popup to close before requesting a PNG
through the game's screenshot API. Use the image for visual inspection.
The records are useful for diagnostics
even if the game's mod environment does not expose screenshot capture.

Install the probe as a separate local mod and enable it alongside the Super
Big Map build under test using the normal playset. Start the retail executable
through the harness process launcher. The existing `daemon start --steam`
command selects the debugging executable.

```powershell
python tests/compatibility/live/launch_nda_retail.py ../smr-harness _ralph/tmp/nda-retail.log
```

Load a test save or change layers, then close the test game normally to flush
its log. Use the matching process's stdout or engine log to collect evidence.
The launcher requires a new stdout file. Add `--require-capture` to require at
least one PNG. Rendered appearance still needs an image review.

```powershell
python tests/compatibility/live/retail_probe_report.py _ralph/tmp/nda-retail.log `
  --appdata "$env:APPDATA/Surviving Mars Relaunched" --revision 411442 --require-capture
```

The probe uses fixed diagnostics and has no interactive debugger. Local
regression tests exercise event selection, loading-screen handling and
screenshot failures, plus host-side revision filtering and PNG evidence.

For decoration scaling, generate the retained 57S168E expanded surface with
independent scaling enabled and unequal terrain ratios. Keeping terrain height
unchanged gives X/Y = 4/3 and Z = 1. After T1, run
`live/decoration_scale_census.lua` through the game's mod-creator harness. It
checks native meshes, top-up classification, placement support, and the largest
axis factor. On the paused map run `live/decoration_scale_snapshot.lua`, save,
and rerun the snapshot after loading in a fresh game process. Compare the
`SBMDecorationScaleSnapshot` tables. Counts, render bounds, native collision
bounds, poses, and scales must agree. The snapshot checks the packed rock
vertex layout at each level of detail. Per-axis rocks must exist only in a colony
started with independent X, Y, Z scaling. The Place Elevator, Reveal Surface
Sectors and Reveal Underground All testing aids must follow the config, which
turns them off by default.
Both scripts leave the player's objects and camera in place.

The upgrade jobs use `live/dual_build/published.json`, written by
`live/dual_build/make_published_save.py RELEASE COMMIT`. It checks out the
release commit in a temporary worktree and starts 57S168E with it on 405907,
with no DLC. Then it pauses after T1, saves, records the snapshot below, and
removes the worktree. The job copies the save into the other build's profile
after verifying its checksum, and never changes the original. Fixtures: 1214
(`2ceb99c`, the published release) and 1213 (`89d1633`). With `--zoom 500` the
player quits and loads the T1 save in a fresh 1214 game, where 1214 adds Max
Zoom Level under Display. The player sets it to 500%, presses APPLY and saves:
fixture `1214-zoom500`. Its upgrade job also opens the in-game page after
loading and again after the upgraded save is reloaded. Each time it expects
500% on Options / Mods / Super Big Map only, and a far zoom of 3000.

The earlier manual procedure, kept for reference. For the upgrade from published Super Big Map 1213, start the retained 57S168E
expanded colony with release commit `89d1633` on game revision 405907. Pause
after T1, make a separate save and run `live/published_save_snapshot.lua`.
For a cross-build test, use a release installation whose active DLC is also
installed on the target. The game records that list in the save and checks it
before loading the map. Keep the release save as the input. If the executables
use different save profiles, copy the save and verify its checksum. Load it
with the candidate in a fresh process on each supported game revision. Set
`SBMPublishedSaveExpected` to the recorded `SBMPublishedSaveSnapshot` table
and rerun the script. It checks every field, including scan states, deposits and
rock poses, scales and collision bounds. Save the upgraded colony under a new
name and compare again after reload. A published colony has no axis edit
recipes. Version 1213 and earlier saves default to uniform scaling. Run
`live/published_save_underground.lua` on a reloaded copy with a deferred
underground and check `SBMPublishedUndergroundResult.passed`. It checks the
first underground visit with the current code setting enabled. For new
colonies, expanded START stores the code setting for both layers.

The 57S168E version 1213 upgrade retained 400 sector scan states, 505 deposit
markers and 17,238 rock transforms and collision bounds on game revisions
405907 and 411442. Both first underground visits completed with independent
scaling off. The cross-build fixture used the `norman` DLC shared by both
installations. The Steam game presented its standard older-save confirmation.
An archived version 1210 colony on 405907 also retained its 400 sectors, 505
deposit markers and 17,194 rocks after saving and reopening in a fresh process.

The temporary elevator-button fixture covers paused two-map completion, native
message-registry replacement after Lua reload, duplicate-event prevention, and
ordinary construction remaining unchanged. Native build 1202 evidence includes
paused placement, linked finished buildings, underground visitation and save/reload.

The candidate now has 128 host fixture files. The release 1207 configuration hides
all four temporary controls. A deterministic contact-basis mutation fixture proves
that rotated geometry invalidates matrix-derived bounds, including a previously
missed Lua 5.3 random draw; the prior implementation fails that fixture.
Release 1207 passed ten new expanded random configurations and the retained
57S168E control twice. The second round adds fresh decoration top-up targets,
surviving object counts and complete CObject censuses for both layers. Detailed
evidence is in `_ralph/runs/release1207-content-20261008/summary.json`.
Cosmetic-contact seating coverage
and exact heightfield parity cover mixed-LOD repair nomination, per-query terrain
cell reuse, early rejection of non-floating proposals, and unchanged complete
clearance extrema. Native build 1206 passed ten additional expanded random
configurations, a retained slow control, and both original 2N31W layouts.
Cosmetic-contact seating coverage
checks that a rock supported at one LOD but floating at others reaches the
existing correction planner, while unknown geometry, non-rock contacts, and
incoming dependencies retain their safety checks. The legacy-mod fixtures cover
Mars Expedition Deluxe v55's removed map query API with per-callback map ownership,
Omega Telescope v37's undeclared counters, mod/version isolation, reload/unload,
and the exact debug Load-screen ellipsis correction. Native Meklon qualification
is recorded separately; host fixtures do not establish a successful game load.
Feedback-save coverage includes
failed-map identity after metadata synchronization, mixed-size city scanning,
per-placement anomaly search budgets, narrow and idempotent legacy recovery,
completed elevators kept in place, deferred starting technology rewards, and
native property setters with failed/ignored-write rejection. The passage and T1
fixtures also cover foreign vanilla-size surfaces and reward completion before
final geometry validation. Native save/reload and full-mod evidence is recorded
in `SURFACE_LOADING_ACCEPTANCE.md`.

The initialization campaign adds residual anomaly hex-search coverage, exact
repulsion-disk exclusion parity, bounded candidate budgets, native underground
relocation ordering, native rock keep-in-place policy, entrance reachability
dominance with directed paths, versioned negative-sphere reachability evidence,
and oasis movement restoring strict anomaly placement capacity. All 122 fixtures
passed for metadata 1200, including native apron area/height-spread policy; the broader native configuration campaign is ongoing.

Commander discovery coverage checks
Astrogeologist and Hydro Engineer grants through scan cleanup, hidden placements,
depletion, old-save repair, and repeated initialization without scanning extra sectors.
Entrance-last coverage checks
ownership-scoped provisional exclusions, their absence from final validation,
settled-rock clearance including terrain-cut faces outside the render bounds,
nearest valid entrance rings, and failure gates before readiness. Translated
scenes exercise the same algorithm without scenario coordinates.
`decoration_nomination_bounds_test.lua` covers rotated component boxes extending
beyond native bounds, unchanged correct neighbours, and unknown-geometry vetoes.
`overview_camera_rebind_test.lua` covers retained wrappers across reinstallation.

The native-composition fixtures
keep physical support status separate from source-equivalence evidence: complete
geometry identity, every fragment frame and a preserved rooted contact path are
required. Alternative contacts are tested against the captured source triangles,
not inferred from current support alone. Missing source transforms, changed mesh
content, moved native bone frames, unrooted cycles and source-side gaps fail.

Surface-performance fixtures also check one-time nomination geometry reuse with
fresh post-movement proof, one classification per overlapping neighbour (including
negative decisions), and 200 randomized union queries with unchanged selection
order. Positive zero-offset
proofs and fused clearance calculations agree with the full reference planner in
500 placement cases, alongside 1000 cached/uncached contact comparisons.

Particle-attachment coverage verifies the game's assigned FX object, active recipe,
compiled particle identity, exact parent/spot/offset/orientation/scale and absence
of a rendering override or physical flags. It does not exempt arbitrary empty
entities or claim to decode every rendered particle. Rubble-height coverage tests
the affine source-height transform at arbitrary scale/datum, without seed-specific
coordinates and without resampling the expanded terrain beneath the pivot.

Frame comparison bounds the full affine displacement over every component's box,
using the existing two-world-unit contact tolerance. This covers all enclosed
vertices and triangles, including long inverse-bind lever arms. Tests reject
actual displacement, missing bounds and non-finite matrices; coefficient noise
alone is not treated as a moved fragment.

Run each fixture in a separate Lua 5.3+ process from the repository root:

```powershell
Get-ChildItem tests/compatibility -Filter '*_test.lua' | ForEach-Object {
    lua $_.FullName
    if ($LASTEXITCODE -ne 0) { throw $_.Name }
}
```

These tests exercise the production implementation with protocol doubles. They
cover allocation isolation, native delegation, real-path query semantics,
environment and footprint API changes, terrain write ownership/padding, forced
mask replacement, bounded class-query varargs, and discovery at initial placement
(including a prohibition on whole-map discovery sweeps, save-state defaults,
pending-only scans, and underground/vanilla isolation), plus the EXPAND MAP
controller action's selection/arming, repeat filtering and dialog lifecycle.
Wonder fixtures cover native surface finalization for all four classes, preserving
source-cleared terrain, flag restoration, current-map/vanilla gates, and completion
without an Elevator. Lifecycle registration is checked against both module-only
reloads and replacement of the engine's message registry.
Decoration fixtures cover preserving elevated rock stacks, retaining native
terrain-support correction, excluding the known unskinned airborne cave-in submesh
while retaining its animated rubble and gameplay state (including fresh placement,
load/map activation and newly spawned cave-ins),
and anchoring underground height scaling to the original floor without changing
surface normalization or silently exceeding the height budget.
The controller fixture uses platform protocol doubles, not console hardware.
Passage safety fixtures exercise the complete bootstrap/final-surface/deferred
planner, ordered nearest-valid hex rings (including a 17-ring case), immutable
underground coordinates, pre-flatten validation, persisted entrance commitments,
and surface-failure/readiness gates. A surface offset is allowed only when closer
hexes cannot fit the Elevator footprint; it is not an automatic alignment failure.
The surface uses the native construction shape, not the generator's extra three
clearance rings; an invalid padding-only hex must not reject a valid building site.
They do not replace live
engine generation, movement, obstacle, save/load, or first-underground-access
tests. Live evidence and limitations are recorded in `COMPATIBILITY_1_1.md`.

The fixtures are not mod payload and do not alter the installed game.

`release_quiet_test.lua` checks that normal terrain/census summaries require
opt-in logging, that release wonder placement makes no report-only native queries,
and that disabling observation preserves placement verdicts, nearest-valid repairs
and RNG consumption. The deferred report-only surface census must not schedule in
release mode, including an opt-in job disabled before execution. Configuration
coverage also rejects test controls, reveal cheats and terrain-dump paths.

Surface optimization fixtures compare exact placement/rejection results against
the previous full-vertex formula, bound invariant-matrix reads, prove one-time
nomination-geometry reuse and mandatory post-movement reconstruction, and check
monotone contact caching against 1000 uncached queries. An already-rejected stamp
can short-circuit only when a component has no possible remaining rooted path;
deferred support chains and legitimate stacks must still pass. Native timings and
pose comparisons remain separate requirements.

`decor_topup_transform_test.lua` checks the candidate's common XYZ similarity
around a native prefab centre, preserving explicit vertical offsets and relative
positions while retaining vanilla terrain-relative scatter semantics.
`decor_support_island_test.lua` checks common seating of rooted formations,
visibility preservation, multiple roots and rejection of missing evidence.
Live whole-map acceptance is separate from these host fixtures.

## Active five-scenario follow-up

`decoration_followup.json` selects five cases from `decoration_seeds.json`:
14N134W, 15S67E, 60S120W, 20S45E, and **30S146E from Test2.savegame.sav**.
The first two retain the four-wonder coverage; the next two retain known
surface-fragment regression cases. Test2 is one of the five, not a sixth case.
The original twenty catalog entries remain unchanged for historical comparisons.

Work on **15S67E first** (the hardest observed case: Bottomless Pit, Crystal Cave,
cave-in findings and a post-load map-identity failure). Do not advance to the other
four until this primary case is release-ready. Earlier partial checks of 14N134W
are retained as evidence, not a completed campaign gate.

Test2's full recovered generation identity is recorded, not just its terrain:
game seed text `jJRXM7pE`, surface seed `-8259618194048590238`, underground
**generator** seed `8351877768356166168`, templates `BlankBigTerraceCMix_19` /
`BlankUnderground_03`, regular mode, IMM, Rocket Scientist and Rough Terrain.
Its underground mapdata seed is the surface seed; that is not the underground
generator seed. Keep numeric seeds as decimal strings until Lua integer parsing.
The save's revision is 396349; tests on revision 403908 must report any version
differences rather than promise byte-identical geometry. The source save was
inspected read-only and must not be overwritten.

Adding a scenario is not a passing result: fresh generation, same-input vanilla
comparison, lifecycle and fragment checks remain required. Record START to T1
and underground preparation separately, using averages. The release configuration
must prepare the underground in less than 60 seconds. The user subsequently
authorized disabling exhaustive diagnostics on both layers for primary-case
release timing and lifecycle checks before the remaining four cases. This is
recorded in `decoration_followup.json`; it is not a five-case passing result.
Scoped correction safety and rollback remain active.

Guard 324 passed the primary release-mode save/load, map-switch, entrance,
movement, new-cave-in and all-17-blocker clearing tests. Performance work remains:
the guard-325 cold single measured 108.436 s START to T1 and 60.104 s underground.
These are not final-candidate averages. The scalar SAT regression fixture compares
12,000 decisions against the original vector implementation. Support-vertex
deduplication is exact-only; contact caching rejects uncertain scale/tolerance
cases and falls back to the original world-space proof.

The map-identity fixture reproduces stale sandbox MainMap/MainCity shadows after
load, and verifies resolution through the live registry without overriding a live
temporary native source. Diagnostic-off support fixtures cover both layers,
preserved corrective placement, legitimate stacks, unknown-neighbour vetoes, and
retention of full-map diagnostic reports rather than replacing them with a partial
correction-only pass.

The seating fixture also covers partly buried top-up foundations: visible-height
requirements are measured once before candidate searching, and every component
must retain its own minimum. A counterexample rejects burying an already-small
visible tip. The separation fixture covers disjoint triangles with overlapping
boxes, conservative unknown-neighbour vetoes, exact transformed bounds, and
positive terrain contact inside a triangle face rather than only at vertices.

Sector-cleanup coverage reproduces orphan scan-notification workers surviving
their deleted native object. Only discarded owners' workers are cancelled, kept
sectors remain untouched, and failed/self cancellation defers destruction.

`decoration_terrain_interval_test.lua` proves whole-triangle separation over
sloping terrain and rejects interior terrain peaks, missing data and exhausted
proof budgets. Native-group correction coverage retains visible components and
vetoes attachments; candidate-placement coverage rejects volume containment as
well as intersecting triangles. `decor_topup_cleanup_test.lua` verifies complete,
idempotent owned-object cleanup with injected exceptions and ignored deletions.
Known-pose fixtures additionally verify translated references without moving
the game camera. There are now 30 host fixture files; their passing result does
not substitute for the primary live campaign gate.

Known-pose cleanup also rejects ignored native deletions, retains owned reference
objects across ClearCache, avoids allocating another batch while cleanup fails,
and recovers after deletion becomes available. The native fault-injection repeat
left the object census unchanged. The guard-318 primary lifecycle repeat passed
save/load, switching, entrances and six player-command rover moves, then restored
its checkpoint. New cave-in geometry remains a separate failing gate. The three
measured original-rubble gap points are impassable for both drone and rover path
classes; this does not certify every possible route through or around the rubble.


Build1208 adds anomaly_requested_quota_test.lua: exact native random quotas, no rerolls, absent categories/donors, finite-pool preservation, legacy fallback and cleanup. The heightfield parity fixture also covers expanded diagonal planes, reversed winding and degenerate faces. All129 fixture files pass; twelve final-payload native scenarios pass. Evidence: _ralph/runs/release1208-extra10-20261008/summary.json.

Generator guard485 fixes deferred entrance preparation beneath preserved vanilla
cave-in rubble. The passage safety fixture was red on the original planner; it
now accepts CaveInRubble while continuing to reject tunnel walls and unrelated
buildings. passage_failure_recovery_test.lua checks the production eligibility
gate and entry path: exact failed stage, immutable anchors, foreign maps,
incomplete geometry, retry prevention, and readiness waits that preserve the
original failure evidence. All130 fixtures passed; the recovery entry fixture
was rerun after the final readiness-order correction.

Native MarsDebug evidence for the original Sol95 save, save/reload, cold reload
and the retained expanded57S168E case is under
_ralph/runs/sol95-underground1210-20261014. The SBM-only fresh case deliberately
places cave-in rubble at both deferred entrances and verifies it survives
expansion and reload. Surface START-to-T1:85.783s; underground:35.907s; accepted
with release hooks/prefab names and no Lua errors. Full-mod Sol95 gameplay checks
pass, but its strict log gate remains unclean because of the pre-existing Red
Horizon LowGHydrosynthsis assertion. Available Automated Food Farm12 differs
from the save's13. These limitations are not suppressed by the tests.

Generator guard486 adds topup_slope_seating_test.lua, proven red before the fix.
It exercises the production correction service and terrain-face refinement with
a steep plane where rounded point samples falsely suggest contact. The final
independent check requires actual contact and retained visible height. Added
rocks already nominated for correction now receive the existing bounded face
refinement before planning; full-map nomination and final validation are unchanged.
All131 fixture files and40 production Lua syntax checks pass.

The ten new random expanded configurations and exact retained57S168E control
pass on guard486. Coverage includes five rough/five normal maps, ten commanders,
eight sponsors, four mysteries, nine companion-mod combinations and five cases
with cave-in rubble injected at both entrances. Both layers pass content/top-up
censuses, quotas, support, save/reload, scanning and underground revisit checks.
Evidence: _ralph/runs/guard486-random10-20261014/summary.json and report.html.
The preceding guard485 round and its5N73E failure remain preserved.
