# HANDOFF.md — Super Big Map

Update this file at the end of every agent session and whenever stopping early. Another agent should be
able to continue from `AGENTS.md` + this file, without chat history.

## 1. Session metadata

```text
Last updated: 2026-11-27
Agent/tool: Claude Code (Opus 5.5), one agent, no subagents (owner rule)
Session span: 2026-11-06 .. 2026-11-27
Repository path: D:\PROJS\SMR\super-big-map
Branch: reoptimize (main is the PR base; nothing pushed this session)
Latest commit: c14f37f (AGENTS.md: Blender MCP rule; docs only)
Latest mod commit: 0b6d3df (metadata version 1257, deployed)
Working tree: three files show as modified but differ only in line endings, no content change:
  Code/sbm_diagnostics.lua, Code/sbm_underground_darkness.lua,
  tests/compatibility/underground_darkness_payload_test.lua
  (git diff --ignore-cr-at-eol is empty). Do not commit them as changes.
```

## 2. Mod identity

```text
Display name: Super Big Map      Mod id: SuperBigMap      metadata.lua version: 1257
Deploy: python _ralph/tools/deploy.py sync   (copies the payload, deletes stale files, then audits)
Destination: C:\Users\fazevedo\AppData\Roaming\Surviving Mars Relaunched\Mods\super-big-map
Live testing: smr-harness (D:\PROJS\SMR\smr-harness), always --instance super-big-map
  (or SMR_INSTANCE=super-big-map), MarsDebug.exe from C:\Games\Surviving Mars Relaunched.
Release Mars.exe needs a UAC click: only with the owner present.
```

## 3. What was done this session (by version)

All committed, deployed, with a regression test proven red on the previous commit and the full suite
green (145 Lua tests at 1257).

Overview background (Options -> Mods -> Super Big Map -> Background: Classic / Rotating Mars / Static Mars,
default Static; account option, also in the main menu):
- Up to 1242: star/Milky Way sky with haze in the overview; a Mars globe behind the map (chain of scaled
  objects, never saved, earlier stored globes removed on load); own globe shader = the game's
  `PlanetObject.fx` mounted from `GlobeShaders/` with six zero-byte `GlobeShaderCache/` entries hiding the
  precompiled programs (no reShaderCache assert); clouds; terraforming inputs; side-on pose.
- 1244: the globe lights itself like the Options menu film (own sun, faint ambient, film water and
  vegetation colours, halo on the cloud shell).
- 1245/1247: terraforming over the whole globe at once (seas and plants fade in everywhere); owner
  preferred this over the 1246 rising sea, which was reverted. Terraform values read continuously
  (raw `GetTerraformParam`), colours at 80% saturation, sun strength 1.2.
- 1247: Rotating Mars lit from the front left (85% of the disc lit).
- 1248: life with height (lush near the sea, tundra higher, barren plateau), summit snow caps.
- 1246/1248: sky fixed day and night: stars 4, Milky Way 2.0 (owner: "midterm" between 0.4 and 7).
  Stars twinkle (the game's own star blinking; measured).
- 1251: Rotating Mars turns smoothly (the minute fraction was integer-divided to 0 by the engine's Lua).

Planet view ("Admire Mars", `Code/sbm_admire_mars.lua`):
- 1249: zooming out past the overview plays an animation (camera pulls back, the map shrinks onto Mars),
  then hides the map (near plane past the map); zooming in brings it back. Two stages only. Hooks on
  the game's `OverviewModeDialog` class (CheckAboveZoomLimit, CheckBelowZoomLimit, OnShortcut).
- 1253: sun shadows off during the planet view (reShadowmapMath.cpp(183) assert).
- 1255/1257: camera kept inside the engine's sane range (geObject.cpp(1702) assert): pull-back capped at
  6,000,000 per axis; the zoom cap is raised only as far as needed and the camera pinned (raising it by
  the whole ratio threw the camera out to 7.47M first).
- 1256: Planet Zoom option (On/Off, default On, account option, main menu too) gates the planet view.

Other fixes:
- 1252: rock seating no longer fails a map when a planned seat is unconfirmed: it lowers the rock in
  small steps (5..80 units, at most 1/5 of its height and 1 m) until the rendered check confirms it
  (owner's 35N128E, seed DHOVmPSJ assert "1 surface rocks have unresolved support"). Owner rejected
  removing rocks.
- 1254: overview shadow range is its own setting (2,000,000) instead of the far plane's 12,000,000
  (reShadowmapMath.cpp(183) assert during map generation, which runs under the overview camera).
- 1250: temporary release Mars.exe check of 1242-1249 (owner present): all passed; reverted (0a5f418).
- c14f37f: AGENTS.md rule: always use the Blender MCP for Blender work.

Verified live: 35N128E (owner's seed) plus 61N136W, 24S74W, 45S120W, 17S11W, 15S67E generate with 0
rejected and 0 unresolved rocks, 68-89 s in the harness; old saves made with 1213/1227/1235 load with
0 mod errors.

## 4. Open items / next steps

1. Release Mars.exe check of 1251-1257 (owner present for UAC): smooth rotation, seating retry, planet
   view with shadows off and the camera cap, Planet Zoom On/Off, the 2,000,000 shadow range. Use the
   temporary release-only autostart in `Code/sbm_diagnostics.lua` (results through the engine's
   `print`, no file I/O), commit as TEMPORARY, run once, revert immediately (see the 1250 commit 2922d12).
2. Owner to confirm on their own machine that zooming out past the overview (and pressing Print Screen
   during it) no longer asserts. Their overview camera starts higher than the harness's, so the
   geObject.cpp(1702) case could not be reproduced here; 1257 was verified by per-frame camera tracking
   (peak 5,999,999).
3. Before publishing: switch off the TEMPORARY Complete Terraforming button
   (`config.TerraformTestButton = true` in `Code/sbm_config.lua`; `Code/sbm_terraform_button.lua`).
   Push only when the owner asks.
4. Offered, not done: make summit snow caps subtler (thinner, patchier). Owner asked "the white on top is
   ice?"; awaiting a decision.
5. Timing: 1252 (seating retry) and 1254 change the generation path. Per AGENTS.md, a release-equivalent
   timing round (runner `--debug-hooks release`, idle machine, 61N136W then 24S74W first) has not been
   run since; harness times (68-89 s) are not acceptance timings.
6. Main-menu Mods page with Planet Zoom was checked programmatically (options list); a click-through UI
   walk (`mm_options.lua`) hung once and was not repeated.

## 5. Working rules learned this session (also in the memory folder)

- Engine asserts may report once per process: verify fixes in a fresh game, with `print` markers in the
  log; diagnose with a per-frame state sampler.
- `Maps` lists each map twice (by index and by itself): iterate with `ipairs` when counting.
- `git checkout`/`git revert` rewrite files as CRLF here (core.autocrlf=true); source-pattern tests
  (decoration_leaf_pruning_test) then fail. Convert touched files back to LF before the suite.
- Writing Lua strings with `\n` through heredocs gets unescaped by the tool: write such scripts with the
  file-writing tool.
- `WriteScreenshot` omits the UI; `smr screenshot <out>` captures it.
- After the pipeline, the decoration validator's context is gone (`VerifyCorrection` returns nil): probe
  seating inside the pass by wrapping `DecorationValidation.VerifyCorrection`.

## 6. Resume prompt for the next agent

```text
Read AGENTS.md and this HANDOFF.md first. Work on branch reoptimize from 0b6d3df/c14f37f; the three
line-ending-only modified files are not changes. Every change: regression test proven red on the
previous commit, full suite green, bump metadata 'version', commit (no AI attribution trailers),
deploy with python _ralph/tools/deploy.py sync, report the short hash. Test live only under
--instance super-big-map. Start with the open items in section 4.
```
