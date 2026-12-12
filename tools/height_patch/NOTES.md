# Height patch for uniform stretching (Steam 1.2 only) - working notes

Owner rulings (2026-12-12): full patch, both MarsDebug.exe and Mars.exe build 26812332, sites found
from scratch; LOCAL to the expanded surface with the option on; uninstalled when the option is off;
patched saves prompt Apply/Cancel on load; PC only (hidden on consoles); scale just enough (4/3).

Executables (SHA256):
- Mars.exe      EBDD551DD22BECC389B21B7F2B741ECCA905A9909681220E17BF3ABB9C2F0CAA
- MarsDebug.exe F496671F1E2FEE48B6C859D65B08A63A1DBFD4B8A3E496989F344DC232C05A11
IDA databases: ida/MarsDebug.exe.i64, ida/Mars.exe.i64 (idalib; query with q.py <db> <script> <out>).

## Engine facts (1.2 MarsDebug)
- map+0xD8 (216) = terrain. terrain+0x28 width (vertices), +0x2C height, +0x90 (144) uint16* heights,
  +0xC0 (192) optional XOR grid (heights stored xor'ed when present; sub_140463AC0 path).
- Stored value == world height (no scale). Samplers blend 3 vertices with weights out of 100, /100.
- Core sampler sub_1400983A0(terrain*, int pt[2]) - 97 callers. XOR sampler sub_140463AC0 (4 callers).
- Lua terrain table at 0x140DA74C0 (name, func) pairs: GetHeight sub_14062DCB0, GetHeightGrid
  sub_14064DC90, SetHeightGrid sub_140649560, GetSurfaceHeight sub_14062E4E0, GetTerrainNormal sub_140632290.
- AsyncExec exists in both executables (helper launch from the engine env).

## Design
- Patched map: stored raw unchanged by the stretch (raw = vanilla resampled); world = floor(raw*4/3).
- Per-load detours: each uint16 load from the heights array that is used as a WORLD height gets a cave:
  lea rDst,[mem]; range-check against [lo,hi) of the patched array; load; if in range
  rDst = (rDst*699052)>>19 (= floor(4x/3) exact for x<65536). Raw copies (GetHeightGrid, GPU upload,
  serialization) stay raw.
- Writers storing world heights need raw = round(world*3/4) and their 65535 clamps lifted on the patched map.
- lo/hi learned in the core sampler cave: if [rcx+0x28]==W and [rcx+0x2C]==H then lo=[rcx+0x90].
- GPU: TerrainHeightScale uniform per rendered map (native store detour) - to find in 1.2.
- Helper: C# (.NET Framework csc), VirtualAllocEx near the image for caves, suspend threads, write,
  verify; enable/disable/status; data block holds W,H,lo,hi.
- Flags: preserve EFLAGS in a cave only where flags are live across the replaced instruction.

## Inventory
dec_dbg/*.c decompiled candidates; h144_lines.txt height-pointer lines.

## Renderer (MarsDebug 1.2)
- FrameParams fill sub_1408102E0: [a1+0x30C] = 0.01f (TerrainHeightScale uniform), store at 0x140810368
  (mov dword [rcx+30Ch], 3C23D70Ah). +756/+760 = (float)dword_14134F738 / dword_14134F744 (render
  terrain dims: candidate per-map key for render code).
- 0.01f constant 0x1411B6DD8 (287 refs; most are world->render conversions, NOT heights). Terrain renderer
  uses: 0x14080E71C (sub_14080E680 shadow chunk AABB: raw min/max uint16 at chunk+8 ->+2,+4 * 0.01 = HEIGHT),
  0x1408104F9 (sub_140810430), 0x140813F19 (sub_140813E50, threshold?), 0x14081B485 (sub_14081B1E0, aux),
  0x140A38A91 (sub_140A38A10 trTerrainVis).
- Plan: per-frame updater (detour at the FrameParams store) sets data.render_hscale = 0.01 or 0.01*4/3 by
  comparing the render terrain key with the patched map; height-specific render sites get their rip disp32
  redirected to data.render_hscale (data block allocated within +-2GB); store site writes data.render_hscale.

## Inventory status (MarsDebug)
- master_dbg.json: union of static scans, 82 functions / 383 accesses; ctx_dbg.txt: decompiled context.
- match_dbg_rel.json: debug->release function pairs (name-string anchors + call propagation).
- Terrain object also has an OVERLAY height buffer: [t+0] qword, used when byte [t+8] != 0
  (sub_1402C8D50). Range checks must cover it.
- Runtime tracer (tracer.py) crashed the game in gameplay (guard pages vs render thread); quiet-colony
  traces: 9 RIPs, all in the inventory (sub_1402C8D50 hottest, l_GetHeight, sub_1400983A0).
- 16-bit arithmetic on heights is common in writers (flatten blends, clamps): world values > 65535
  cannot flow through them. => classify per FUNCTION: readers scale outputs (raw->world), writers
  convert world inputs to raw at entry and stay raw inside; codecs/copies stay raw.
- Classified so far:
  - raw (codec/serialization): 0x1402C0B60, 0x1402C20F0, memcpy 0x140D584D0, GetHeightGrid/SetHeightGrid.
  - samplers (scale result): 0x1400983A0, 0x1402C8D50, 0x1402D1BA0, 0x140463AC0, l_GetHeight inline.
  - editor-only writers (EDIT::l_AddToHeight/ClampHeightToLevels/ClampHeightToWalkables): check game use.
  - min/max region bounds: 0x1402BAFD0, 0x1402D1E50 (derived bounds - follow consumers).
  - flatten-style writer with 16-bit compares: 0x1402CF470; 0x1402D2300 slope checks (raw diffs vs
    thresholds -> thresholds need *3/4 or diffs *4/3).

## 2026-12-12 session 3: generator, helper, first live install
- gen_caves.py verified (verify_caves.py): no branch into displaced bytes, originals match, rip refs hit the
  right fields. Learn cave writes an empty overlay range (0,0) when the terrain has none (r10/r11 free at both
  sampler entries). New kinds: render_scale (FrameParams 0x140810368 store; picks RSCALE when the renderer
  terrain qword_1413B8050 has the registered W/H, publishes RENDER for culling redirects); {IMG:rva} imm64
  fixups for module globals.
- qword_1413B8050 = renderer terrain: live 15S67E showed it = surface terrain (8192x8192, heights == LO).
- mkprofile.py -> helper/sbm_height_patch_<sha16>.txt; helper/sbm_height_patch.cs (csc x64): enable W H |
  disable | status, --pid or game ancestor, hash-gated, suspends threads + RIP check, alloc kept on disable.
- Live smoke 1: install OK, learn hook filled LO/HI at once; game died with 0xC0000005 ~3 s later, no dump.
  catcher.py (native first-chance exception logger) wired into smoke/smoke.py.
- Unit domain decision: world units everywhere outside the raw buffer. 16-bit derived grids saturate:
  InitBuildableGrid (0x140C225A0 -> per-hex 0x140C22340) rejects vertices outside [map_min,map_max]
  (max <= 65535) so hexes above 655.35 m world become unbuildable (no overflow). 0x140C22340 reads raw
  *v26 directly -> needs a scale load.
- Writers seen by gameplay Lua: FlattenTerrainInShape 0x140C23960 (blend reads raw *v120 directly; writes
  via 0x1402D2C30(ptr, delta, x, y, uint16 z) -> store cave world->raw (3v+2)/4 clamp 65535). Open edge:
  blend result > 65535 truncated before the call (terrain > 655 m next to a flatten).
  SetHeightCircle 0x1406354B0 (regolith/excavator/construction), SmoothHeightCircle 0x140636160,
  ChangeHeightCircle 0x140636420, GetMinMaxHeight 0x14062E070, GetAreaHeight 0x1406341B0 (reader).
- Planet Dawn's Steam lists are for an older Steam build (FrameParams +0x2BC); only its categories help:
  trTerrainVis min/max pairs, chunk AABB (2), root AABB (1), LOD height uses (9). 1.2 renderer candidates:
  0x14080E71C/0x14080F06B (chunk AABB, xmm6), LOD fns 0x1408126A0/0x140812DA0/0x1408134E0/0x140813FE0
  (node raw min/max at +2/+4 * 0.01, xmm reg shared with XY in places -> per-insn caves), trTerrainVis
  0x140A38620/0x140A397B0 (raw*0.01 + offset).

## 2026-12-12 session 4
- gen_caves.py: composite windows (every requested transform inside one displaced window is rewritten
  in the same cave; later windows may not overlap claimed bytes). Kinds: scale_loads, scale_loads_sat
  (world value clamped to 0xFFFF for 16-bit consumers), unscale_stores, scale_cmps, scale_regs
  ({ea, ptr, regs, scratch}: scale registers holding raw heights when ptr is in a patched buffer,
  before the kept instruction at ea). Backup of the pre-composite generator: gen_caves_v3_backup.py.
- Binding: data field TERRAIN (0x40). learn caves require rcx == TERRAIN (and W/H); the render cave
  requires the render terrain pointer == TERRAIN. Helper `enable W H` reads the renderer's terrain
  global (the rendered map must be the expanded surface, W/H checked) and registers TERRAIN, LO/HI,
  LO2/HI2 directly (Register(): TERRAIN cleared first, set last). Expanded undergrounds are also
  8192x8192, so W/H alone was not local.
- MarsDebug site lists: v3 (composite fix), v4 (+readers: 1402bafd0 min/max worker, 1402d1e50,
  1402d2300 slope check + cmp, GetPitchYaw, 14053cf80 (2 sat), GridGetTerrainHeight (sat),
  GridIsOccluded, GetArea/GetBoxAreaHeight (sat), water grid 14062f1d0 (12 cmps + load), XOR sampler
  scale_regs at 0x140463c55 [rsp+0x78] edx/ecx/r12d), v5 (+SetHeightCircle core 1402cf470: 4 sat
  loads + 2 cmps; SmoothChangeHeightCircle load 140c37784; line fill store 1402d13cf).
- Live smoke (15S67E, MarsDebug): v3 smoke5, v4 smoke6, v5 smoke7 all pass: GetHeight exactly 4/3,
  disable restores exactly, no exceptions; smoke7 adds 60 s unpaused at speed 3 and a SetHeightCircle
  round trip (target hit exactly); GetMinMax/GetArea within 1 unit of 4/3 (blend rounding order);
  whole-map GetAreaHeight max saturates at 65535 (16-bit path; Elevation.lua reads it).
- Decided: GetHeightGrid stepped paths are world (they use the samplers; Flight.lua uses a 16-tile
  step into a float grid with const.TerrainHeightScale); unstepped full-res/memcpy paths stay raw;
  SetHeightGrid stays raw (the mod writes raw = world*3/4 for patched surfaces). SetHeightGrid's masked
  setter path (0x14064b192) is only reached with table options (map generation, before registration).
- Not patched (vanilla gameplay does not call them): ChangeHeight (SSE), QuantizeHeight and
  FixHeightBorder (generation), GridSetTerrain, editor EDIT::*, SetHeightTriangle Lua (engine object
  triangles 14027c520 do reach the line fill: world input, consistent).
- Setter 0x1402D2C30 callers (debug): 1402cf470, 1402d1290, 1406358e0, SetHeightGrid masked path,
  Landscaping 140c23960 (5 calls), SmoothChangeHeightCircle.
- Release (Mars.exe): FrameParams store 0x140715c2b ([rdi+0x88c] = 0x580 + 0x30c); renderer terrain
  global 0x1412640e0 (RVA 12640E0). scan_h2 on release -> h3_rel.json (59 funcs, 337 accesses).
  port2.py (ordinal by identical shape sequence) ported 105/165, port3.py (+word accesses) 5 more
  -> sites_rel_v5b.json. rel_uncovered.txt = release inventory accesses not yet covered, with debug
  counterparts. Release INLINES the setter into SetHeightCircle core (14027be60), line fill
  (14027db70), SetTerrainHeight (1405ccd50), Landscaping (140af5f40), SmoothChangeHeightCircle
  (140b09830): each inlined store needs its own unscale site. Inline sampler triplets in release:
  140275a40, 14037c0b0, 14037c5f0, 1403dd040, 1403dd410, 1405ef410 (x2), 1405efc40 (x2).
  Learn/render sites and render_const are not ported yet (port2 keeps debug values for those keys).

## 2026-12-12 session 5: buildable grid units (v7)
- Live 15S67E with the patch failed T1: a perfectly flat rocket pad at world 70114 was unbuildable.
  The buildable z grid is BitGrid<16> (InitBuildableGrid/ProcessBuildableGrid/FlattenTerrainInShape
  read and write it as packed uint16); 65535 is UnbuildableZ and InitBuildableGrid uses 65534 as a
  temporary "too many unbuildable neighbours" marker. Owner chose: patch the buildable grid.
- Design: on the bound terrain the z grid holds STORED units (world*3/4, cap 65533). Everything else
  stays world. Kind `terrain_regs` (gen_caves.py): gated on the function's terrain object ==
  data TERRAIN, converts registers: "unscale" (world -> stored, cap 65533) or "scale" (stored ->
  world, values >= 0xFFFF kept).
  - Hex evaluator (debug 0x140C22340, release 0x140AF48A0; called by InitBuildableGrid and
    GetBuildableTerrainZ): after `idiv r15d` (average), terrain = home slot [rsp+0xA0]. Both exes.
  - FlattenTerrainInShape (debug 0x140C23960 / release 0x140AF5F40): the two z reads through the
    grid's virtual get (+0x60), converted at their join points before the sentinel compare
    (debug 0x140C24059 r14d, 0x140C2475B r9d, terrain [rbp+0x38]; release 0x140AF66CE r14d,
    0x140AF6D2B esi, terrain [rbp-0x60]). The setter keeps converting world -> stored.
  - Landscape_FixBuildable (debug 0x140C27AA0 / release 0x140AFA140): six neighbour z values are
    compared with the landscape's world `height` (`mov eax, r8d; sub eax, [height]`); only eax (the
    compare copy) is scaled, r8d (written back into the grid) stays stored. Terrain [rbp+0x60] /
    [rbp-0x48]. Its other grid uses are equality/copies of z_start.
  - Unit-agnostic (no change): InitBuildableGrid object pass (world vs world terrain loads, sentinel
    writes), FloodfillBuildableGrid (equality), HexGridFindBuildable / BuildableGridRatio (sentinel),
    vanilla Lua IsTerrainFlatForPlacement / FindPassageSpawnPos / FindBuildableAround (equality).
  - Lua (Code/sbm_height_patch.lua InstallBuildableUnits): BuildableGrid.GetZ returns z*4//3 for the
    bound map's buildable (sentinel/marker kept); ProcessBuildableGrid mindelta/maxdelta *3/4 for hex
    grids InitBuildableGrid filled on the bound map; TryResolveStaleUnbuildableHexesInFootprint runs
    with raw GetZ (it writes a GetZ value back). Released patch: the stored grid equals the raw
    terrain, so GetZ stays consistent until RebuildDerivedGrids.
- hr.DebugWalkableSurfaces (LuaInt, value at obj+0x20: debug 0x1413A74D8, release 0x141256D68) is an
  unused int64 hr var Lua could set as a cave flag; not needed by the terrain-gated design.
- C:\Games\Surviving Mars Relaunched\*.exe is the Relaunched build (different hashes); the Steam 1.2
  copies are ida/MarsDebug.exe and ida/Mars.exe.

## 2026-12-12 session 6: heights above 655.35 m (v8, mod version 1264)
- Whole-map GetAreaHeight (debug 0x1406341B0, release 0x1405CB590) and its box twin (debug
  0x140634460, release 0x1405CB930): the edx == 1 path loops over the raw buffer with 16-bit
  min/max and a 64-bit sum. v7 saturated its loads (scale_loads_sat), so the reading capped at
  65535. v8 keeps the loop raw and converts eax/esi/edi (average, min, max) once after
  `div r14; movzx eax, ax` (terrain_regs op "height", terrain = [map slot] + 0xD8 via the new
  "terrain_off": map at [rbp+0x3B0] / [rbp+0x3A8]). The window is `div r14; movzx eax, ax` (the
  next instruction is a jmp); flags_live_after follows direct jmps for terrain_regs only, so every
  v7 cave stays byte-identical.
- FlattenTerrainInShape writes world heights that can exceed 65535: construction passes no z, so
  the target is the hex's own z (scaled at C2475B, up to the patched ceiling), and the blend
  (cvttss2si) lies between it and the current height. All five writes went through 16 bits, so
  building above 655 m dug a pit (the 15S67E landing site is at 701 m).
  - Release inlines the setter: its five stores (0x140AF6DD5, 0x140AF6E7D, 0x140AF6F9B,
    0x140AF6FEA, 0x140AF702C) hold the full value in edi/esi/ebx -> kind unscale_stores32
    (convert from the 32-bit register, clamp 0xFFFF; unpatched buffers store the low 16 bits as
    before).
  - Debug calls the setter 0x1402D2C30(ptr, delta, x, y, uint16 z). Its five call sites
    (C247ED, C2482A, C249A3, C249FF, C24A38) are rewritten (kind "replace", pinned by the original
    disassembly) to store the 32-bit value in the 8-byte argument slot plus the marker 'SBMZ'
    (0x5A4D4253) in its upper half. The setter's two loads (0x1402D2CB3, 0x1402D2CC4) take the
    dword when marked and clear the marker; its two stores are unscale_stores32. The setter's
    other callers write only the word and are unchanged.
  - The buildable z writes at C24815/C24A27 (SetZ of the Lua z param) only run with an explicit z
    (map generators, before the patch binds); not converted.
- Still 16-bit: SetHeightCircle core and GridGetTerrainHeight keep their saturated loads (inputs and
  derived grids capped at 65535).
- Live check: flow.py (hp_high.lua) compares terrain.GetAreaHeight with the raw grid maximum and
  flattens one hex on the highest buildable ground with FlattenTerrainInBuildShape.
- Live (version 1265, 15S67E, MarsDebug.exe and Mars.exe): GetAreaHeight and GetBoxAreaHeight max
  86257 (raw max 64687); explicit-z flatten at the 858.88 m peak keeps 85888 at the center (ring
  min 84128, was 84036 before); the seed has no buildable hex above 655 m, so the construction
  (r9w) path is pinned by the profile tests only. Option off in the colony keeps the patch bound,
  the main menu releases it; lock_flow and cancel_flow pass on Mars.exe; no Lua errors.
- Found live: BuildableGrid.GetZ was the game's own on the class (ClassesBuilt after code mods load
  replaced the wrapper installed at mod load), so Lua read stored z on the patched surface. 1265
  reinstalls the buildable units when the patch binds.
- Version 1266: the height circle core (debug 0x1402CF470, release 0x14027BE60; SetHeightCircle,
  SmoothHeightCircle, ChangeHeightCircle and 0x1406402C0 call it) blends, compares and clamps in 16
  bits, with a 16-bit target read from the callers' 32-bit 7th argument. On the registered terrain
  it now runs in stored units: the target load (`movzx ebp/r15d, word ptr [rsp+0xC8]`) is replaced
  by a 32-bit read converted world -> stored (clamp 0xFFFF; other terrains keep the low 16 bits);
  the 4 saturated loads and 2 scaled compares are gone; release's two inlined stores write the
  stored value unconverted; debug's two setter calls pass floor(stored * 4/3) marked, which the
  setter converts back to the same stored value ((3w+2)>>2 round trip, exact for 0..65535).
- HexMaxHeight (debug 0x14053CF80, release 0x1404D7A..; Deposit.lua's surface deposit z): its
  first compare is 16-bit (`cmp si, r11w`), so the first two loads stay raw and esi (the larger)
  is scaled after the cmovbe (scale_regs on the r15 heights pointer); its later compares are 32-bit.
- Only GridGetTerrainHeight keeps a saturated load: its output grid is 16-bit and only the prefab
  editor calls it (PrefabMarkerEdit.lua).
- Live check: flow.py hp_plateau.lua raises a 720 m plateau with SetHeightCircle, rebuilds the
  buildable grid, reads GetZ and HexMaxHeight on it, raises a 740 m bump on its middle hex and runs a construction
  flatten with the largest flatten shape of four buildings (Fuel Factory, 7 hexes).
- Version 1267: the SetHeightCircle Lua binding (debug 0x1406354B0, release 0x1405CC930) refuses a
  height above 0xFFFF before calling the core (`cmp ebx/edx, 0xffff; ja <error>`; found live: the
  plateau probe changed nothing). On the registered terrain (map in r12 / r13, terrain at +0xD8)
  the compare is against 87380 instead. Smooth/ChangeHeightCircle have no such gate.
- Version 1268: BuildableGrid:Build passes map_max_height = range.to*guim, or UnbuildableZ (65535
  world) when the map has no visible_height_range (15S67E's is nil), so the hex evaluator rejected
  every vertex above 655.35 m: no ground that high was ever buildable (live: a 720 m plateau had no
  buildable hex, a 600 m control 87). The mod's InitBuildableGrid wrapper passes the patched
  ceiling (87380) on the bound surface when the default is in place; real ranges are kept.
- Version 1269: the mod sandbox (CommonLua/Modding/Mod.lua, LuaModEnv) makes a mod's _G its own
  environment; `rawset(_G, name, f)` only shadowed the name inside the mod, so the InitBuildableGrid,
  ProcessBuildableGrid and TryResolveStaleUnbuildableHexesInFootprint wrappers never reached the
  game's callers (live: BuildableGrid:Build called the C InitBuildableGrid with map_max_height 65535).
  wrap_global clears any shadow and assigns `_G[name] = f`, which the sandbox's __newindex writes
  into the game's globals. Other modules still install engine wrappers with rawset(_G) (lifecycle,
  heat safety, loading UI): the same limitation applies to them (not changed here).
- Live, version 1269 (2026-12-12, 15S67E, MarsDebug from the saved colony and Mars.exe on a new
  colony, identical): SetHeightCircle reaches 72000 exactly; the 720 m plateau has 85 hexes
  buildable at GetZ 72000 (the 600 m control: 86 at 60000); HexMaxHeight 72000; the Fuel
  Factory's flatten levels the 740 m bump back to 72000 (min = max = 72000) and GetZ stays 72000;
  the 859 m explicit flatten, option lock and Cancel flows pass as before. No Lua errors in the
  game logs (retail: none at all).
