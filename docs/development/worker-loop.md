# Build and run a Worker without the App

Use this loop while changing Worker code. You need a Mac with Swift and Python 3; the Reference Worker also builds and runs on Linux. No App or running game is involved.

## Edit and build

```sh
bash Tools/build_swift_worker.sh GAME_ID --development --output /tmp/worker
```

`--development` builds a debug Worker for your machine and reports which files it recompiled. On macOS it uses the module’s deployment target and the selected SDK. A failed build leaves the last working executable in place. Add `--clean` to start over. Without `--development` you get the optimized build that a pack ships. Add `--typecheck` to only check the code.

To keep a private copy of the runtime data, add `--snapshot-runtime` and choose an output in a fresh directory. The build copies `module.json` and every file listed in `appResources` into `runtime/` beside the Worker, preserving each destination path. The pack builder handles native libraries.

To try the change in the App, [build the pack](game-pack-workbench.md#try-a-pack) and drop it on the window again. Keep the same `packVersion`: Core sees that the content changed.

## Send commands to it

[`run_backend.py`](../../Tools/run_backend.py) starts a new Worker with a temporary home and talks to it over the real protocol. The home keeps your data out of the way; it is not a sandbox, so run only Workers you built.

```sh
bash Tools/build_swift_worker.sh deadcells --development --output /tmp/worker
python3 Tools/run_backend.py --module deadcells --worker /tmp/worker \
  --request '{"command":"pack_set_desired","params":{"control":"gameSpeed","value":1.5}}'
```

Repeat `--request` to send several commands in order. This example changes the saved choice of a Worker without a game, not a game.

A module takes part by listing its safe commands in `tests/fixtures/headless.json`, including the refresh its workbench uses offline. Only Dead Cells does so far. List a command only if neither it nor the Worker's start can reach a game, real saves or an arbitrary file. That a command needs no trusted target doesn't make it offline.

## Use the Reference Worker

The [Reference fixture](../../ContractFixtures/reference_module/README.md) shows how to build its Worker in a temporary project. It then runs two ready-made scenarios:

- `--scenario reference-smoke` connects to a synthetic target, sets Gold and reads it back.
- `--scenario reference-save` opens a generated save, reads it, closes it and checks that the file is unchanged.

A third scenario builds its own Worker, so run it alone:

```sh
python3 Tools/run_backend.py --scenario reference-recovery
```

It loses the reply to a one-time action and then restarts the Worker and the target. The action must happen once, its outcome must stay unknown for as long as that target lives, and a new target must get back only saved settings. On a mismatch it stops at the first wrong step and shows the expected and observed values.

## Read the report

The tool prints one JSON report and exits with 0 for success, 1 if the Worker refused a command, or 2 for invalid input, a failed start, an unknown outcome or a protocol error. It stops at the first refusal or unknown outcome and never retries.

- `steps` holds every request and reply, including the greeting and a status before and after your commands. If you reuse a request `id`, `sameReceipt` says whether the two replies match. That alone doesn't prove the command ran once.
- `stateDiff` compares the two statuses. A missing side means the field was absent, which differs from `null`, `false` and `0`.
- Times are in milliseconds. `startupThroughHelloMs` covers the start through the greeting, `warmMs` the commands and both statuses.

To time builds and starts, run `python3 tests/measure_worker_loop.py --samples 20 --clean-samples 3`. Compare results only from the same machine and toolchain.
