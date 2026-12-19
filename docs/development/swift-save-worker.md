# Swift Save worker boundary

The Reference fixture uses `WorkerSave` over the existing Host commands. Hades I, Hades II and Dead Cells use Swift Save workers. The [historical Python footprint](../reference/core/shipped-python-footprint.md) records the pre-switch builds. Restarting a worker ends its workspace session; it does not convert the snapshot store.

## Porting a provider

Create **one** `WorkerSave(dataDirectory:codec:provider:)` per worker. Pass the selected module's data directory, forward `core.save.*` and `save_editor_*` to that instance, and call `editor.close()` on shutdown. Keep calls ordered on the worker's command loop. A new worker cannot accept an old document ID. See the [Reference codec](../../ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift).

- `SaveProvider` receives the manifest roots and declared files. Return member keys, never replacement paths. Supply game-specific busy detection and snapshot naming if needed. The default provider selects the declared set.
- `SaveEditorCodec` supplies eligible sources/destinations, the preferred source, byte round trips, semantic rows, warnings and edits. Use a value document so reviewing a draft cannot mutate its baseline. Preserve unknown data and keep round-trippable values editable. Validate the complete draft before Apply.
- Core owns physical destination checks, generations, retention, protected backups, restore claims and recovery. A changed destination **content** is captured at Apply; the selected destination **path** must still match. The verified disk receipt carries `runtimeReloaded: false`.

## Restarting a worker and checking recovery

Use disposable trees. Run `python3 tests/test_swift_backend_save.py` for multi-file hot writes, staged claims, rollback and process loss. `python3 tests/test_reference_swift_worker.py` also exercises reopening and restoring a checkpoint across separate Swift worker lifetimes.

After an interrupted operation, inspect `recoveryPaths` and the physical target markers in `transactions/.rollback-*/unresolved-targets.json`. The worker leaves unresolved copies in place. Neither worker startup nor restart authorizes replay. A staged claim with an unknown outcome needs explicit reconciliation.

For a large-file sample, compile the transaction journey used by `tests/test_swift_backend_save.py` with `-O -whole-module-optimization`, place a synthetic 64 MiB file at `<temp>/fixture/Slot1.json` and run `/usr/bin/time -l SaveProbe <temp> measure`. On the development Mac, one hot backup plus verified inventory took 220 ms in Swift (12.5 MB max RSS, 5.2 MB peak footprint) and 217 ms in Python 3.15 (35.4 MB max RSS, 22.7 MB peak footprint) on separate trees. This measures the file engine, not game decoding or Host startup.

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
- **State and recovery.** [The portable Save test](../../tests/test_swift_backend_save.py)
  checks previous and future preference formats and uses [two frozen Reference checkpoints](../../tests/fixtures/reference_fixture/historical_reference_save/README.md)
  captured with the old Python implementation. The current test opens, restores and
  edits them with Swift; it does not rerun Python. Use [the Reference recovery scenario](headless-backend.md#synthetic-transition-replay)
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
  The [Linux offline entry](../../Modules/hades2/tests/test_hades2_offline_save_contracts.py)
  and [macOS Save journeys](../../Modules/hades2/tests/test_hades2_save_journeys_macos.py)
  use synthetic saves. At [`aba76ec4`](https://github.com/TeaganRicardo/MacGamingTrainer/blob/aba76ec42acd8b30ea9febc84fd8551d6a7c6223/Modules/hades2/tests/test_hades2_offline_save_contracts.py),
  Linux ran history scaling only; macOS had separate history, gift and quest reward coverage.
  The [#1728](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1728) candidate
  `e15cc417` ran the same six Save groups on both platforms: advanced edits,
  transactions and recovery, history scaling, bilingual history investigation,
  staged operations, and workspace. The candidate was tested separately, not on this main revision.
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
