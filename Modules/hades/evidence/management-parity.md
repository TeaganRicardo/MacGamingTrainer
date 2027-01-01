# Hades management and Save Editor scope

Shipped under [#573](https://github.com/TeaganRicardo/MacGamingTrainer/issues/573); the Save Editor under [#584](https://github.com/TeaganRicardo/MacGamingTrainer/issues/584).

[Common and Boons & Effects](38284-10929685/combat_effects.md) and [Resources, Gathering, Rooms & Rewards](38284-10929685/rooms_resources.md) have their own source-backed maps. Their live one-shot state remains outside feature profiles.

## Management entrypoints

| Player task | Hades II owner | Hades I owner |
| --- | --- | --- |
| Refresh connection/runtime observation | Host session + game model | Same Host session, Hades `status` |
| Disable all continuous intent | Game Worker/runtime + process speed | Hades Worker/runtime + process speed |
| Save backups, staged restore, recovery | Core Save tool window | Same Core Save tool window, Hades membership provider |
| Shortcut settings | Host capture controls, game shortcut store | Same controls, Hades shortcut store |
| Feature presets | Hades II Profile service | Shared `ProfileStore` configured by `HadesPreferences.profiles`, with a separate `hades/profiles` directory and schema |
| Current session, history, completed-log cleanup | Host `TrainerLogSink` | Same Host owner, Hades target-process lifetime |
| Diagnostics and export | Game observation/report + Host logs | Hades observation/report + current Host-owned log files |
| Semantic Save Editor | Hades II document/workspace and codec | Hades-owned version-16 document, typed domains/Advanced, pinned workspaces and native tool windows; [evidence and execution boundary](38284-10929685/save_editor.md) |
| Re-sign/restore game image | Hades II image preparation | No Hades I preparation workflow is claimed |

The Management section uses Daily Actions, Settings & Profiles, and Maintenance & Diagnostics groups. Controls use the existing Host panels/buttons/sheets, collapse into vertical layouts when needed, and appear in bilingual workbench search. Profiles and diagnostics close their page-anchored sheets when the game page is hidden. The existing Save tool window keeps its original persistent game context.

## Feature profile semantics

A profile stores everything in `HadesPreferences.defaults`: feature toggles, multipliers and bonuses, the locked Life, Charon's Obol, reroll and permanent-resource values, boon rarity settings, Fishing Point and Chaos Gate probabilities, and game speed. It also stores optional normalized shortcut bindings (`shortcuts`). Older profiles without `shortcuts` keep existing bindings unchanged, and an unsupported shortcut layout version preserves existing shortcuts while showing a localized warning. It does not store native saves, unlocked hero/resource edits, acquisition/removal actions, room tokens, or the exits and encounters set for the current run. `Modules/hades/worker/HadesPreferences.swift` owns the format: the supported schema range `versions` (older versions migrate on read), `gameID: hades`, normalized name, update time, and validated `defaults` values. A Hades II/invalid profile is left out of the list without rewriting its bytes. A profile from a newer Trainer is listed as opaque, with its name and format version but none of its settings: it can be copied, exported or deleted as it is, but loading it is refused and a same-name save never replaces it. Names map to hashed filenames and cannot select arbitrary filesystem paths.

Save reads the durable preference owner. Apply validates the complete preset and persists desired state before entering the runtime. While connected, one native `configure` call reconciles resident settings through their existing native mounting/teardown, followed by `sgg::App::TimeScale` speed reconciliation when its desired value differs from the observed applied value. While disconnected, the preset remains desired until an explicit connection restores it. Feedback distinguishes that pending state. A lost configure result stops the flow; the action is never retried and game-speed mutation does not continue after that unknown outcome. Reconnection retains the existing runtime recovery journal guard.

Diagnostics performs an explicit status refresh only when already connected. An offline report does not attach a debugger or launch a game. The report identifies the supported image from the module manifest, the actual Worker/protocol, observed connection/hero/game-native speed multiplier, and durable desired settings. A supported-image declaration is not a new live image-verification result. Export refreshes the report, flushes Host diagnostics, and writes the report plus current Trainer log text to a user-selected JSON file. Native game logs and saves are excluded; the Host remains the log writer, retention and cleanup owner.

## Offline rollback to v0.5.1 (#1499)

**Switching the app alone does not roll back presets.** The [published v0.5.1](https://github.com/TeaganRicardo/MacGamingTrainer/releases/tag/v0.5.1)
(`808ca4a4`) reads schema 1. The [candidate archive](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934)
(`bb2fbf5a`) can read schema 1 but writes schema 6. One schema 6 preset makes v0.5.1 reject the entire list.
Writing both formats into that directory does not help; projecting everything onto schema 1 would lose newer fields and shortcut bindings.

### Between sessions

Before its first incompatible write, the Swift worker keeps the v0.5.1 pair under
`~/Library/Application Support/MacGamingTrainer/hades/legacy-settings/v0.5.1/`.
Its manifest records SHA-256 and missing members. A failed backup blocks that write.
It is retained unchanged; the Trainer never restores it or merges newer changes.
For data already written in an incompatible format, no legacy pair can be reconstructed.
This mechanism does not replace a separately verified pre-upgrade copy.

1. Before upgrading, quit the Trainer. Copy `preferences.json` and the **whole** `profiles/` directory from
   `~/Library/Application Support/MacGamingTrainer/hades/` to a separate, version-labelled location. Verify the copies
   against the originals and record anything absent. Keep this copy outside the live directory.
2. Before opening v0.5.1 again, quit the newer Trainer and save its pair separately the same way. Set aside the
   active pair and restore a working copy of the old pair, **not** an overlay. Leave previously absent items absent.
   Without a verified pre-upgrade copy this procedure cannot recover the original settings.
3. To return to the newer Trainer, quit v0.5.1, preserve its current pair separately, then restore the newer pair.
   **Presets created or edited during rollback do not merge back automatically.**

Only swap those two items. Do not restore the whole module directory, game saves, Save snapshots or
`runtime-request.json`. A version switch does not resolve or authorize replay of an unknown result.

### Observed with disposable data

On Apple Silicon macOS 27.0.1, both downloaded archives matched their published SHA-256 digests and both
ad-hoc signatures passed strict deep verification. The packaged workers ran sequentially in isolated homes
using the JSONL file channel and synthetic saves. Each case began with a v0.5.1 preset (`Classic`), 2.5× speed
and an unresolved synthetic receipt.

| Candidate action | Result in the published v0.5.1 worker |
| --- | --- |
| List presets and edit Darkness from 43 to 53 | Read 53 and saved another preset. The pre-write Save snapshot still contained 43. |
| Save a new preset (`Next`) without loading one | Listing failed with `profile_read_failed`. Saving another preset returned the same error **after writing the file**. Check disk before retrying. |
| Load `Classic` without creating a preset | Preferences became schema 6. Listing succeeded, but saving a preset failed with `preferences_failed`. |
| Load `Classic`, save `Next` and edit Darkness, then swap the pairs as above | Both errors reproduced before the swap. With the old pair, v0.5.1 listed `Classic` and saved `Rollback`. The restored newer pair listed `Classic` and `Next`, not `Rollback`. Both read 53. |

The original preset, unresolved receipt, second slot and companion files stayed byte-identical. This checks
offline worker compatibility, not a full UI session, live recovery, release performance or clean-Mac installation.

## Unified App offline co-load (#1499, #1509)

A single Host harness kept two `TrainerBackendSession` instances active in the same process.
It picked both helpers from the [signed unified CI archive at `bb2fbf5a`](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49590551012/artifacts/16908807934)
using the generated game descriptors. The archive hash matched GitHub and its app passed strict deep
signature verification. The harness used the Host session code from `993fa2a3` on Apple Silicon macOS
27.0.1. Only the helpers ran; neither game nor a connection was started.

The 24 accepted receipts covered both concurrent handshakes, saving a preset with the same name in
each module, applying edits to separate files both named `Profile1.sav`, and opening the Hades I session again
while Hades II remained active. Hades I kept its 2.5× preset and committed Darkness 43→53. Hades II
kept its own desired preference and committed gameplay time 100→123. Each write left the other
module’s save byte-identical; both companion files and active-profile selectors also stayed unchanged.
Hades II kept the same session lifecycle ID and still listed its preset and opened its save while Hades I was stopped.

The corresponding [historical Host fixture](https://github.com/TeaganRicardo/MacGamingTrainer/blob/6c6fe2288f83b79ab9cab085881f4efb8ad44261/tests/test_packaged_swift_workers.py) used two compiled peers and rejected a mismatched sibling. That test is no longer scheduled. The run above used the actual packaged workers and independent Hades I and Hades II synthetic saves. For current checks, see the [worker selection and artifact contract](../../../tests/test_tool_module_build_artifacts.py) and the [signed delivery verifier](../../../tests/test_delivered_archive_macos.py). Neither reruns this historical co-load.
It is not a rendered unified UI or live mixed-game acceptance run; it does not qualify diagnostic
builds, live recovery, or release performance. The [Hades II version rollback](../../hades2/evidence/offline-release-rollback.md)
is separate from this co-load check.


## Native Save inventory

Read-only source inspection used the supported native image declared in `module.json.supportedBuild`. The local scripts under `Game.macOS.app/Contents/Resources/Content/Scripts` establish these owners:

| Domain | Native evidence | Editor implication |
| --- | --- | --- |
| Serialization/loading | `Main.lua:1008–1040` strips room/run history then serializes eligible globals with `luabins.save`; `1071–1083` restores non-ignored globals | Preserve typed Lua tables and unknown serializable globals; do not infer the enclosing `.sav` format from the Lua payload alone |
| Resources and progression | `RunManager.lua:157–205` initializes `GameState.Resources`, `WeaponUnlocks`, Mirror unlock/selection/levels | Semantic edits must own proven linked state; seven runtime resource setters do not implement offline Save editing |
| Relationships | `GiftScripts.lua:1–5`, `190–220` initializes and changes `GameState.Gift` values | Gift levels and awarded traits need source-backed linked operations; direct stored values remain separately editable |
| Statistics/history/equipment | `RunManager.lua:1724–1958` appends run history, updates caches and weapon projections | Stored statistics remain directly editable; selected equipment and linked derived caches need explicit owner analysis |
| Save membership | Module `saveManagement` + `HadesSaveProvider` | Core manages profile `.sav`, `.sjson`, `.ctrls` and `activeProfile` files; backup names read only the active marker and the header of the save that the game would resume |

Native source hashes and official bilingual identity extraction are owned by `Modules/hades/data/save_catalog.json.sourceEvidence`.

The [Save Editor](38284-10929685/save_editor.md) implements those owners. Its native artifact map, representation differences from Hades II, linked Mirror/aspect operations, direct statistics and typed/path editing, recoverable replacement and authored complete journeys are recorded there. Unknown native impact receives an editable warning.

## Verification boundary

`Modules/hades/tests/hades_worker_profiles.py`, run by `test_hades_worker_catalog.py`, covers profile validation, migration and newer formats against archived replies. `test_hades_connected_state.py` covers desired state, connected reconciliation and locks; `test_hades_reconnect_recovery.py` covers which lost room commands a later Worker may settle; `fixtures/hades_worker_session.py` checks the offline and connected diagnostic reports. Core draws the management controls: `test_core_opens_shows_and_drives_a_declared_pack` covers their replies and profile dispatch, and `Modules/hades/tests/pack_parity/` the built Hades pack. Executed automation evidence belongs to each exact-source PR; native and rendered acceptance belong to the owner (see `AGENTS.md`). Native Save-load and later game-authored persistence require their own evidence.

## Independent replays

These checks came from retiring the Python Worker (#1527). They compare the Swift Worker with expectations that do not come from it:

| Test | What it checks |
| --- | --- |
| `hades_scene_contract.py` (run by `test_hades_resident_scene.py`) | Ordered bilingual catalogs, House → Courtyard → run → unnamed House → next slot, owner, warnings and stale replies. |
| `hades_reward_contract.py` (run by `test_hades_occurrence.py`) | Rejected, successful and uncertain receipts with dispatch counts, not live pickup creation. |
| `test_hades_cold_connect.py` | `ColdConnect --contract` checks unsupported refusal, first verified readiness, lost replies and no automatic retry. |
| `fixtures/hades_storage_contract.py` | An incompatible, uniquely named Host copy is observed without connecting. A 2.5× preference stays unobserved (null actual and active), even on duplicate status. |
| `fixtures/hades_worker_session.py` | The cooperative peer, reconnect, replacement and diagnostic reports. |
| `hades_worker_profiles.py` | Archived replies and the complete persisted JSON tree, including older schemas, shortcuts across restart and management of newer formats. Operations on unreadable versions refuse without changing the input bytes. |
| `hades_catalog_contract.py` | Bilingual catalog order and search, invalid arguments, duplicate replies, and the moved package's Host handshake. |
| `test_hades_worker_save_replay.py` | The Save-only Worker and real Host run archived editor and transaction receipts: pinned source, typed errors, structural and semantic edits, raw Lua and checksum, rollback after an external save, duplicate replies, snapshot restore and unchanged companions. Missing Save management or target is rejected at binding. |
| `test_hades_worker_save_provider.py` | Save membership, the active slot, backup names in both languages, and hot backup/restore. |
| `test_hades_save_error_presentation.py` | The typed error for a corrupt checksum and its actual English and Chinese strings. |

`test_hades_worker_catalog.py` builds the macOS fixtures once and runs the storage, session, catalog and profile contracts under its watchdog.
The child replayers can also use prebuilt fixtures: `python3 -I -S hades_worker_profiles.py HOST WORKER MODULE` and
`python3 -I -S hades_catalog_contract.py HOST WORKER MODULE checkout`. Use absolute paths to the prebuilt binaries,
manifest and sibling JSON catalogs.
