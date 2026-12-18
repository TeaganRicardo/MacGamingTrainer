# Swift Save worker boundary

The Reference fixture uses `WorkerSave` over the existing Host commands. Hades I, Hades II and Dead Cells use Swift Save workers. The [historical Python footprint](../reference/core/shipped-python-footprint.md) records the pre-switch builds. A worker switch ends the old workspace session; it does not convert the snapshot store.

## Porting a provider

Create **one** `WorkerSave(dataDirectory:codec:provider:)` per worker. Pass the selected module's data directory, forward `core.save.*` and `save_editor_*` to that instance, and call `editor.close()` on shutdown. Keep calls ordered on the worker's command loop. A new worker cannot accept an old document ID. The Reference implementation is in `ContractFixtures/reference_module/worker/Save`.

- `SaveProvider` receives the manifest roots and declared files. Return member keys, never replacement paths. Supply game-specific busy detection and snapshot naming if needed. The default provider selects the declared set.
- `SaveEditorCodec` supplies eligible sources/destinations, the preferred source, byte round trips, semantic rows, warnings and edits. Use a value document so reviewing a draft cannot mutate its baseline. Preserve unknown data and keep round-trippable values editable. Validate the complete draft before Apply.
- Core owns physical destination checks, generations, retention, protected backups, restore claims and recovery. A changed destination **content** is captured at Apply; the selected destination **path** must still match. The verified disk receipt carries `runtimeReloaded: false`.

## Switching workers and checking recovery

Use disposable trees. Run `python3 tests/test_reference_swift_worker.py` to exercise the Host pipes in both worker orders. It edits a different destination, reopens the pre-edit backup in the other worker, restores it and switches back. Run `python3 tests/test_swift_backend_save.py` for multi-file hot writes, staged claims, rollback and process loss.

After an interrupted operation, inspect `recoveryPaths` and the physical target markers in `transactions/.rollback-*/unresolved-targets.json`. Both workers leave unresolved copies in place. Neither startup nor switching workers authorizes replay. A staged claim with an unknown outcome needs explicit reconciliation.

For a large-file sample, compile the transaction journey in the second test with `-O -whole-module-optimization`, place a synthetic 64 MiB file at `<temp>/fixture/Slot1.json` and run `/usr/bin/time -l SaveProbe <temp> measure`. On the development Mac, one hot backup plus verified inventory took 220 ms in Swift (12.5 MB max RSS, 5.2 MB peak footprint) and 217 ms in Python 3.15 (35.4 MB max RSS, 22.7 MB peak footprint) on separate trees. This measures the file engine, not game decoding or Host startup.

## Migration conformance evidence

This section records the migration evidence, including historical test names; it is not a list of current CI entrypoints. Run the existing Linux and macOS checks from `AGENTS.md` for the current suite. The portable tests check
fixture-owned expectations; the macOS module tests also exercise the native codecs.
These are generated inputs, not player data. No comparison needs two workers attached
to a game. A codec passing a case is not a product switch.

- **Core (#1367).** `tests/swift_worker_development_fixture.py` reuses its clean Reference
  executable for `reference_save_conformance.py`. Starting with identical JSON in
  separate homes, Python → Swift → Python and the reverse each stage one top-level
  Gold edit, repeat Apply, reject an old generation, restore the other worker's
  checkpoint and reopen. Compare the exact file including the nested Gold, escape,
  decimal spelling and whitespace. Truncated, duplicate and future input must be
  refused unchanged. Compare scopes, explicit nulls, editability, warning, typed
  errors and repeated results. IDs and generations are local: compare their identity
  within a journey, not their spelling across roots. Diagnostics may describe the
  parser differently; error code and presentation must agree.
- **State and recovery.** Run `python3 tests/test_swift_backend_save.py` for
  transaction and portable Swift preference checks, including loading an earlier
  settings format and refusing a newer one without changing its bytes. The
  historical `test_swift_backend_state.py` and `test_reference_offline_replay.py`
  supplied separate desired/observed state and lost-receipt evidence. A repeated
  response in one session does not authorize reissuing a write after restart.
- **Hades (#1370).** `test_hades_save_document.py` and
  `test_hades_worker_save_provider.py` compare decoded Lua streams to the independent
  writer in `fixtures/hades_save.py`. Preserve duplicate and type-distinct keys,
  allocation counts, binary strings, scalar bits and extra roots. The Python case
  edits one sibling; the Swift case increments the header counter and appends a root.
  These are not parity evidence for every semantic editor or a complete adapter.
- **Hades II (#1371).** Both Save document tests use `hades2_raw_corpus.py` to
  refuse duplicate string and numeric keys without changing the document, then
  edit only GameplayTime in two layouts. Preserve all other header and Lua bytes.
  The macOS Save Editor worker test separately replays `hades2_save_transaction.py`
  with `python -I -S` and only a prebuilt Swift Host and fixture Worker. It checks
  mixed header, scalar and membership edits, hot rollback and retry, checkpoint
  bytes, generation rotation, and exact untouched data without the Python backend.
  Run `python3 Modules/hades2/tests/test_hades2_offline_save_contracts.py` for
  the retained synthetic offline comparison cases.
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
Keep the fixture bytes and expected effects independent of product encoders when
the Python workers retire. Each module still needs its own end-to-end evidence
for its switch; none of these fixtures proves rendered App or real-game behavior.
