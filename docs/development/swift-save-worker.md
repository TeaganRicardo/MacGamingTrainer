# Swift Save worker boundary

The Reference fixture uses `WorkerSave` over the existing Host commands. Hades I, Hades II and Dead Cells use Swift Save workers built on `WorkerSave`, and DAVE THE DIVER uses `CoreSaveService` directly inside its Swift worker. The [historical Python footprint](../reference/core/shipped-python-footprint.md) records the pre-switch builds. Restarting a worker ends its workspace session; it does not convert the snapshot store.

## Porting a provider

Create **one** `WorkerSave(dataDirectory:codec:provider:)` per worker. Pass the selected module's data directory, forward `core.save.*` and `save_editor_*` to that instance, and call `editor.close()` on shutdown. Keep calls ordered on the worker's command loop. A new worker cannot accept an old document ID. See the [Reference codec](../../ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift).

- `SaveProvider` receives the manifest roots and declared files. Return member keys, never replacement paths. Supply game-specific busy detection and snapshot naming if needed. The default provider selects the declared set.
- `SaveEditorCodec` supplies eligible sources/destinations, the preferred source, byte round trips, semantic rows, warnings and edits. Use a value document so reviewing a draft cannot mutate its baseline. Preserve unknown data and keep round-trippable values editable. Validate the complete draft before Apply.
- Core owns physical destination checks, generations, retention, protected backups, restore claims and recovery. A changed destination **content** is captured at Apply; the selected destination **path** must still match. The verified disk receipt carries `runtimeReloaded: false`.

## Save Editor contract

Core renders one bounded, native Save Editor. The shapes it reads are a versioned contract (`TrainerSaveEditorContract`, version 1) between Core and every Worker, because a game pack brings no Swift UI of its own ([#2077](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2077) stage 1).

- Core sends `"contract": 1` with `save_editor_open`. The workspace answers in Core's shapes until it closes. An unsupported number is refused before any file is read. A module frontend that sends no number keeps its own shapes; Hades II answers both, Hades I refuses the contract for now.
- `save_editor_inventory` lists sources, targets and recovery targets. `save_editor_open` and `save_editor_target` answer with the workspace, its baseline, `domains` (`id`, `title`) and the current review. `save_editor_query` returns pages of rows, `save_editor_detail` one complete row. `save_editor_stage`, `save_editor_unstage`, `save_editor_cancel` and `save_editor_review` answer with the review: each action's name, before and after as text, its value and its linked effects. `save_editor_apply` answers with the verified receipt.
- The Worker owns parsing, legal edits, validation, linked effects, display text and the reason for a refusal. Core shows that reason as it is.
- A value only its game understands has the type `typedText`. Core shows and edits the text and returns it unread, so signed zero, non-finite numbers, large integers and binary strings stay exact. A query leaves the text out; detail and review carry it.
- Core's reads name no baseline. Every reply names the one it read, and every change must name the current one.
- When the target changes, the Worker prepares the review first. A reply that fails must not leave the Worker on a target the player never saw.

The [Hades II contract test](../../Modules/hades2/tests/hades2_save_core_contract.py) and the [native journey](../../Modules/hades2/tests/fixtures/SaveCoreEditorJourney.swift) drive Core's own model and window through a separate source and target, a typed edit, review, apply, a refused value, a moved target, a lost Worker, an unconfirmed apply and slot recovery.

### What Core's editor still lacks for Hades II

The shipped Hades II editor stays until these have a generic mechanism in Core (#2077 stage 5):

| Hades II has | Mechanism to add |
| --- | --- |
| Save header, extra payloads and tree browsing | Open a row as a container by its row ID |
| Adding and removing table members | One generic member operation |
| Dialogue evidence and spoken lines | Read-only detail blocks supplied by the Worker |
| Discovery filters | Filters declared by the Worker |
| "Evidence unavailable" notice | A notice for the whole page |
| Copying drafts that a lost Worker or an apply retired | A list of retired drafts |
| Drafts that survive an apply | Send `draftEntryIds` with `save_editor_apply` |
| Descriptions of choices | Optional help text on a choice |
| Editing short raw values in the list | Typed text in the row for short values |

## Restarting a worker and checking recovery

Use disposable trees. Run `swift test --filter SaveProbeTests` for multi-file hot writes, staged claims, rollback and process loss. `python3 tests/test_reference_swift_worker.py` also exercises reopening and restoring a checkpoint across separate Swift worker lifetimes.

After an interrupted operation, inspect `recoveryPaths` and the physical target markers in `transactions/.rollback-*/unresolved-targets.json`. The worker leaves unresolved copies in place. Neither worker startup nor restart authorizes replay. A staged claim with an unknown outcome needs explicit reconciliation.

The Host looks for `staged-restore.json` before it starts a worker, so its place is part of the Host protocol (`BackendDataLayout`). The file and its claims carry `schemaVersion: 1`; a marker without a version is read as version 1. A marker from a newer version is left unchanged and blocks other restores. A marker or backup that cannot be read stays queued and is reported. Only a malformed marker, or one whose backup no longer exists, is renamed to `staged-restore.json.corrupt-*` and shown in Save Management.

For a large-file sample, build the probe with `swift build -c release --product SaveProbe`, place a synthetic 64 MiB file at `<temp>/fixture/Slot1.json`, and run `/usr/bin/time -l .build/release/SaveProbe <temp> measure`. On the development Mac, one hot backup plus verified inventory took 220 ms in Swift (12.5 MB max RSS, 5.2 MB peak footprint) and 217 ms in Python 3.15 (35.4 MB max RSS, 22.7 MB peak footprint) on separate trees. This measures the file engine, not game decoding or Host startup.

## Migration conformance evidence

This section records the migration evidence, including historical test names; it is not a list of current CI entrypoints. Run the existing Linux and macOS checks from `AGENTS.md` for the current suite. The portable tests check
fixture-owned expectations; the macOS module tests also exercise the native codecs.
These are generated inputs, not player data. No comparison needs two workers attached
to a game. A codec passing a case is not a product switch.

- **Core (#1367).** `tests/swift_worker_development_fixture.py` reuses its clean Swift Reference
  executable for `reference_save_conformance.py`. Independent worker lifetimes stage one top-level
  Gold edit, repeat Apply, reject an old generation, restore the previous worker's
  checkpoint and reopen. Compare the exact file including the nested Gold, escape,
  decimal spelling and whitespace. Truncated, duplicate and future input must be
  refused unchanged. Compare scopes, explicit nulls, editability, warning, typed
  errors and repeated results. IDs and generations are local: compare their identity
  within a journey, not their spelling across roots. Diagnostics may describe the
  parser differently; error code and presentation must agree.
- **State and recovery.** [The portable Save probe](../../tests/SwiftPM/SaveProbeTests.swift)
  checks previous and future preference formats. [The native archive tests](../../tests/SwiftPM/ReferenceSaveArchiveTests.swift)
  open, restore and edit [two frozen Reference checkpoints](../../tests/fixtures/reference_fixture/historical_reference_save/README.md)
  captured with the old Python implementation, without running the legacy worker. Use [the Reference recovery scenario](headless-backend.md#synthetic-transition-replay)
  for synthetic lost-receipt behavior across worker restarts.
- **Hades (#1370).** [The Swift Save replay](../../Modules/hades/tests/test_hades_worker_save_replay.py)
  compares decoded Lua streams to the independent [fixture writer](../../Modules/hades/tests/fixtures/hades_save.py).
  It checks duplicate and type-distinct keys, allocation counts, binary strings,
  scalar bits and extra roots. The earlier Python document check is historical,
  not an active entrypoint or complete adapter parity evidence.
- **Hades II (#1371).** [The native Save replay](../../Modules/hades2/tests/test_hades2_worker_save_replay.py)
  runs the [independent corpus](../../Modules/hades2/tests/hades2_raw_corpus.py)
  against the macOS codec. It preserves unrelated header and Lua bytes when
  editing the physical layouts and refuses ambiguous mutation keys.
  The macOS Save Editor worker test separately replays `hades2_save_transaction.py`
  with `python -I -S` and only a prebuilt Swift Host and fixture Worker. It checks
  mixed header, scalar and membership edits, hot rollback and retry, checkpoint
  bytes, generation rotation, and exact untouched data without the Python backend.
  The [Linux offline suite](../../Modules/hades2/tests/test_hades2_offline_save_contracts.py)
  exercises six independent Swift Save groups: advanced edits, transactions
  and recovery, history scaling, investigation, staged operations and workspace.
  The [macOS player journeys](../../Modules/hades2/tests/test_hades2_save_journeys_macos.py)
  mount the native Save UI against synthetic data; they are a separate entrypoint.
  [#1909](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1909) landed these
  replacements without making a connected-parity claim.
  The retired `test_hades2_public_mutation_patches.py` checked the Python distinction
  between a clear, an unchanged field and repeated operation receipts. An equivalent
  complete Swift resident-session projection is not established by the codec tests.
- **Dead Cells (#1372).** The independent codec case in
  `test_deadcells_worker_save_provider.py` widens a profile scalar across its compact integer
  boundary and compares every framed chunk, including an unsupported checkpoint and
  opaque future data. This does not establish live controls or Workshop Export parity.

Unchanged documents must round-trip byte for byte. After edits, LZ4 or zlib may
choose different matches, so compare the entire decompressed stream instead of
the compressed representation. Compressed sizes and integrity fields must validate
against the new bytes. Negative controls remove an unknown JSON field, coalesce
duplicate Lua keys and omit a real null patch; each must fail the normal comparator.
Keep fixture bytes and expected effects independent of product encoders. These
fixtures verify file and protocol behavior; they do not verify the rendered App
or a real game session.
