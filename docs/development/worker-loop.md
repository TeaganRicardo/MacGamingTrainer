# Build and run a Worker without the App

Use this loop on macOS with Swift and Python 3; the Reference Worker also runs on Linux.

## Edit and build

```sh
bash Tools/build_swift_worker.sh GAME_ID --debug --output /tmp/worker
```

Omit `--debug` for the optimized product build; use `--typecheck` to check without linking. Failed builds keep the previous executable. [Rebuild and drop the pack](game-pack-workbench.md#try-a-pack) to try it in Core; a local update needs no version bump.

## Send commands to it

[run_backend.py](../../Tools/run_backend.py) uses the real protocol with a temporary home, not a sandbox. Run trusted Workers you built.

```sh
bash Tools/build_swift_worker.sh deadcells --debug --output /tmp/worker
python3 Tools/run_backend.py --module deadcells --worker /tmp/worker \
  --request '{"command":"pack_set_desired","params":{"control":"gameSpeed","value":1.5}}'
```

Repeat `--request` to send commands in order. This example saves an offline preference. List commands (including offline refresh) in `tests/fixtures/headless.json` only if neither startup nor the command can reach a game, real saves or arbitrary files. A command that needs no trusted target is not necessarily offline-safe.

## Use the Reference Worker

The [Reference fixture](../../ContractFixtures/reference_module/README.md) provides setup, `--scenario reference-smoke` (synthetic round trip) and `--scenario reference-save` (untouched save). Recovery builds its own Worker; run it separately:

```sh
python3 Tools/run_backend.py --scenario reference-recovery
```

After a lost reply, check no replay, uncertainty for the original target and only saved settings restored to a new target.

## Read the report

`steps` records the greeting, requests/replies and before/after status. `sameReceipt` alone does not prove single execution. In `stateDiff`, absent differs from null, false and zero. `startupThroughHelloMs` measures startup through hello; `warmMs` measures commands and both statuses. Exit 0: success; 1: refusal; 2: invalid input, startup, unknown outcome or protocol error. No retries.

For comparable cache/build/start timings on the same machine and toolchain:

```sh
python3 tests/measure_worker_loop.py --samples 20 --clean-samples 3
```
