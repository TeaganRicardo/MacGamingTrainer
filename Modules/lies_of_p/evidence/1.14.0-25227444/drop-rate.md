# Enemy item drop rate

2026-12-27. Static inspection and owned fixture results for the arm64 Steam build in [module.json](../../module.json). The local Mach-O UUID matches [the supported build](README.md). Its file SHA-256 is `78f4d3cabce30a6e7d2188d93223e46728d1061152dae83e3784f480a4d55cee`, different from the historical stock digest. REA inspected the Mach-O without executing it. Apple LLVM, the symbol table and the indirect symbol entry for `_rand` establish the following offsets relative to the Mach-O image base.

## Which rolls change

| RVA | Native behavior | Effect of the switch |
| --- | --- | --- |
| `0x152726c` | `ALNPCCharacter::DeadCharacter` checks `ULReasonForDeathInfo::bEnableGenerateItem` at `+0x262` and calls `AddDropItemData` with owner and reason 1. | Preserves the check. Requires a live local binding, the current drop system, a dead hostile NPC in the player's world and its matching death record. |
| `0x16164c8` through `0x1616584` | `MakeDropItemData` evaluates first and repeat conditions, a positive package acquisition percentage at `+0x3c`, and the native buff adjustment. | Preserves all of these inputs and the random call. |
| `0x16165c8` | Compares the bounded random sample with the adjusted package threshold. | A miss against a positive threshold becomes an inclusive hit. The original drop-group exclusion and package lookup still run. |
| `0x16198a0` | `FindPackageConfigureInfoList` checks the New Game Plus round and world events. | Preserves the resulting groups. |
| `0x1617ee0` through `0x1617f64` | `CheckPackageConfigure` totals the item acquisition weights at `+0x64`. A group totaling below 100 receives a second chance roll. | The entry at `0x1617f50` applies the same adjustment to a positive group's missed roll. The original sum stays in `w19`. |
| `0x1617f7c`, `0x161806c` | The separate weighted choice and optional nested `CheckPackageConfigureByDropSet` select the actual item or weapon. | The game owns both random selections, the stack quantity and any repeated draws. No extra items are granted. |

The two sites each replay four register-only instructions and resume at the original comparison. Saved return addresses identify the direct death path through `0x1527288`, `0x1616134` and, for a group, `0x1616690`. The deferred NPC grant and simulator return through `0x1618384` and `0x161ed58`, outside this path. No enemy grade, respawn flag, kill method or Ergo award enters the decision. Disabling the effect or losing the owner or lease restores native samples immediately. There is no saved probability value or modified loot table to restore.

## Verification

Run from the module directory. The optional second invocation reads a matching local executable without loading it.

```sh
python3 tests/test_lies_of_p_drop_rate.py
python3 tests/test_lies_of_p_drop_rate.py "$EXE"
```

The Apple arm64 fixture executed both actual entry wrappers over 41,208 combinations of enabled state, chance and sample. It checked the resulting sample and the preserved package threshold or group weight. Tests also covered partial installation, wrong callers, simulator flags, disabled generation, friendly or stale actors, wrong world, changed lease and switch-off during an event. The optional file check matched both displaced instruction sequences, 14 surrounding signatures and four additional native nested-choice or count sequences. The portable branch and the Apple arm64 AddressSanitizer and UndefinedBehaviorSanitizer build passed.

This evidence does not establish observed drops in a running game. For live acceptance, compare the same eligible enemy with the switch off, on and off again. Record separate kills, item identities and quantities, then check an eligible boss or elite and a reward constrained by a first kill or world event. A target with no eligible item pool should receive no new reward.
