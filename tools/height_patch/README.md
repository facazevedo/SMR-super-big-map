# Height patch for uniform stretching: native side

`Code/sbm_height_patch.lua` starts `HeightPatch/sbm_height_patch.exe` through the engine's
AsyncExec. The helper reads the game's executable, checks its SHA-256 against a profile next to
it (`HeightPatch/sbm_height_patch_<first 16 hex digits>.txt`), and installs detours that make the
expanded surface read its stored heights times 4/3 and store world heights times 3/4. Other maps
are not affected.

Supported executables (Steam 1.2, build 26812332):

| File          | SHA-256                                                          | Profile                                 |
|---------------|------------------------------------------------------------------|-----------------------------------------|
| MarsDebug.exe | F496671F1E2FEE48B6C859D65B08A63A1DBFD4B8A3E496989F344DC232C05A11 | sbm_height_patch_F496671F1E2FEE48.txt   |
| Mars.exe      | EBDD551DD22BECC389B21B7F2B741ECCA905A9909681220E17BF3ABB9C2F0CAA | sbm_height_patch_EBDD551DD22BECC3.txt   |

## Commands

    sbm_height_patch.exe enable <W> <H> [--probe x,y,v ...] [--pid N] --
    sbm_height_patch.exe disable [--pid N] --
    sbm_height_patch.exe status [--pid N] --

Without `--pid` the target is the game process among the helper's ancestors. `enable` binds the
patch to the rendered map's terrain only when it is W x H vertices and holds the stored height
`v` at each probed vertex, so an expanded underground of the same size is never patched.
`disable` unbinds and restores every original instruction.

## Rebuilding

Requires Python with pefile, capstone and keystone-engine, and the .NET Framework C# compiler.

    python gen_caves.py <exe> sites_dbg_v7.json caves_dbg.json funcs_dbg.json
    python verify_caves.py caves_dbg.json funcs_dbg.json
    python mkprofile.py caves_dbg.json <exe> sbm_height_patch_<sha16>.txt
    csc -nologo -platform:x64 -optimize -out:sbm_height_patch.exe sbm_height_patch.cs

(the same with `sites_rel_v7.json` / `funcs_rel.json` for Mars.exe). The site lists were found
with IDA in both executables; NOTES.md records how each was classified.

`smoke/` is the live check used on MarsDebug.exe through smr-harness: it generates an expanded
colony, enables the patch, compares heights (exactly floor(4v/3)), writes with SetHeightCircle,
runs 60 s at speed 3, disables, and checks the heights return exactly.
