# Swift Save worker boundary

The Reference fixture uses `WorkerSave` over the existing Host commands. The product modules keep their Python workers until each adapter can run its own complete journey. A worker switch ends the old workspace session; it does not convert the snapshot store.

## Porting a provider

Create **one** `WorkerSave(dataDirectory:codec:provider:)` per worker. Pass the selected module's data directory, forward `core.save.*` and `save_editor_*` to that instance, and call `editor.close()` on shutdown. Keep calls ordered on the worker's command loop. A new worker cannot accept an old document ID. The Reference implementation is in `ContractFixtures/reference_module/worker/Save`.

- `SaveProvider` receives the manifest roots and declared files. Return member keys, never replacement paths. Supply game-specific busy detection and snapshot naming if needed. The default provider selects the declared set.
- `SaveEditorCodec` supplies eligible sources/destinations, the preferred source, byte round trips, semantic rows, warnings and edits. Use a value document so reviewing a draft cannot mutate its baseline. Preserve unknown data and keep round-trippable values editable. Validate the complete draft before Apply.
- Core owns physical destination checks, generations, retention, protected backups, restore claims and recovery. A changed destination **content** is captured at Apply; the selected destination **path** must still match. The verified disk receipt carries `runtimeReloaded: false`.

## Switching workers and checking recovery

Use disposable trees. Run `python3 tests/test_reference_swift_worker.py` to exercise the Host pipes in both worker orders. It edits a different destination, reopens the pre-edit backup in the other worker, restores it and switches back. Run `python3 tests/test_swift_backend_save.py` for multi-file hot writes, staged claims, rollback and process loss.

After an interrupted operation, inspect `recoveryPaths` and the physical target markers in `transactions/.rollback-*/unresolved-targets.json`. Both workers leave unresolved copies in place. Neither startup nor switching workers authorizes replay. A staged claim with an unknown outcome needs explicit reconciliation.

For a large-file sample, compile the transaction journey in the second test with `-O -whole-module-optimization`, place a synthetic 64 MiB file at `<temp>/fixture/Slot1.json` and run `/usr/bin/time -l SaveProbe <temp> measure`. On the development Mac, one hot backup plus verified inventory took 220 ms in Swift (12.5 MB max RSS, 5.2 MB peak footprint) and 217 ms in Python 3.15 (35.4 MB max RSS, 22.7 MB peak footprint) on separate trees. This measures the file engine, not game decoding or Host startup.
