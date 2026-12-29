# Portable Reference Worker fixture

This worker-only fixture is not a game pack or a starter UI. For a new game use
the [declared Reference pack](../reference_pack/) and its
[workbench contract](../../docs/development/game-pack-workbench.md).
The old SwiftUI Reference frontend and its duplicate native journeys are retired.
The small real Swift Worker, JSON Save codec and locale tables remain for
shared protocol, numeric, recovery, Save transaction, native rendezvous and
source-independent runtime tests. The native rendezvous fixture owns its
synthetic target and mailbox source.

Use Swift 6 on PATH and Python only for disposable test setup/drivers. On Linux
install OpenSSL development headers (Ubuntu/Debian: `libssl-dev`) and use a
filesystem supporting atomic exchange and no-replace. No game is required.

```sh
work=$(mktemp -d)
PYTHONPATH=tests python3 -c 'import sys; from pathlib import Path; from reference_module_project import create_swift_project; create_swift_project(Path(sys.argv[1]))' "$work"
bash "$work/Tools/build_swift_worker.sh" reference_fixture --output "$work/Worker"
python3 Tools/run_backend.py --implementation swift --worker "$work/Worker" --scenario reference-smoke
python3 Tools/run_backend.py --implementation swift --worker "$work/Worker" --scenario reference-save
```

The scenarios run the real Worker in a disposable home. To exercise the
incremental Worker builder, edit only that exported worker, then run:

```sh
bash "$work/Tools/build_swift_worker.sh" reference_fixture --development --output "$work/DevWorker"
```

The native development builder reports compilation, linking and publication
separately. A compile failure leaves the last working executable unchanged.
Worker-only fixtures cannot be selected as a bundled App. Archive and build-input checks use Core-only or independent pack paths.

## Verification

- `python3 tests/test_core_backend_swiftpm.py` — static portable Core/Backend tests.
- `python3 tests/test_reference_swift_worker.py` — real relocated Worker, typed
  requests/readback, framing, profile, diagnostics and unknown-outcome handling.
- `python3 tests/test_sdk_reference_recovery_replay.py` — durable recovery without
  replaying an unresolved write.
- `python3 tests/test_sdk_reference_module_save_editor.py` and
  `python3 tests/test_sdk_reference_save_percent.py` — isolated Save round-trip,
  rollback, resource authority and exact numeric semantics.
- `python3 tests/test_pack_root_resolution_macos.py` — declared pack
  presentation, install/update/rollback and multi-game lifecycle in Core.

The scoped numeric gate validates the Worker contract, without a checked-in
frontend binding:

```sh
bash Tools/generate_module_commands.sh --check --scope core
```

See the [module standard](../../docs/development/game-module-standard.md) for
production pack authoring and evidence boundaries.
