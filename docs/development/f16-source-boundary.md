# F16: completed source split and remaining ownership boundaries

This is the limited source-organization follow-up to [#2121](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2121), not closure of F16 or the [#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077) pack migration.

## Completed without changing runtime behavior

The [Hades II Save Editor separation](../../Modules/hades2/evidence/save-editor-host-boundary.md) moves values, narrative detail and reply decoding out of its Host model. The separate SnapshotReader source file is a byte-equivalent relocation of its existing Swift declaration. Observable state, Worker dispatch, admission and protocol remain unchanged; the evidence link records local checks and outstanding macOS verification.

## Remaining files, measured from Git

| Source | Lines / bytes | SHA-256 |
| --- | ---: | --- |
| `Modules/hades2/runtime/hades.lua` | 16,188 / 800,698 | `488776b5b5405117ab1206d94fde981973a9eae5092fdd5fa2bece25203507a2` |
| `Modules/deadcells/native/CommandMailbox.c` | 1,766 / 80,073 | `02fe2606020d34ae2f9b5eaf5c91556cab8eb707e4eab4aa9c721e5b8dd68fda` |
| `Modules/deadcells/tools/build_live_boot.py` | 1,833 / 100,987 | `77617b3d33137bb10fe0c6a9edaee5ae415562b3b69de1e5d56cb476d47e5a4c` |

- **Hades II Lua:** the manifest declares the tracked `runtime/hades.lua` as one staged runtime artifact. Forty-six tracked code/test files reference the path. Ordered byte-preserving assembly is possible, but separating its source while retaining the same committed artifact introduces a duplicate generated file; removing the committed artifact instead changes build input, staging and fixture ownership. Neither choice is approved for this mechanical cleanup. Defer to the independently built pack's source/artifact contract under #2077. Its first acceptance must account for exact preserved bytes and existing runtime/resource verification, not merely equivalent filenames.
- **Dead Cells C:** the module declares one C translation unit; the native library manifest does not declare multiple module source files. Moving code into separately compiled units would affect private linkage and the module build contract. Textual source fragments could retain one translation unit, but would still require tracked dependency discovery and macOS native artifact/ABI verification. No such relocation or runtime change is included here.
- **Dead Cells Python source tool:** the large emitter class is coupled to the active overlay-generation path. Moving small declarations would not meaningfully address F16; a larger separation would require an explicit module/source ownership decision and independent output/ABI parity. Defer that work to the relevant module/pack task; do not alter active runtime logic during hygiene cleanup.

The mechanical F16 source splitting itself did not modify these three remaining files. The separate F12 retirement removed the obsolete implicit Dead Cells output and its uncalled file transport/recipe; the selected Direct branch, explicit output interface, and committed active overlay are unchanged. The table records the final combined source contents. Do not duplicate the Lua artifact, introduce a new production generator path, change the packaging contract, or mark the remaining F16 concerns complete on the basis of the pure Swift split.
