# Headless backend

Run these commands from the checkout on Linux or macOS. The developer tool starts a
new worker for each invocation. It uses the worker's production JSONL protocol and
private file channel, not an App, a running game, or a recorded Host reply. Only
use trusted workers built from this checkout. The temporary home isolates data;
it is not a sandbox for arbitrary executables.

## Reference

Build the Swift Reference worker in a disposable project and run the CLI against it:

```sh
scratch=$(mktemp -d)
PYTHONPATH=tests python3 -B -c 'from reference_module_project import create_swift_project; from pathlib import Path; import sys; create_swift_project(Path(sys.argv[1]))' "$scratch/project"
bash "$scratch/project/Tools/build_swift_worker.sh" reference_fixture --output "$scratch/reference-worker"
python3 Tools/run_backend.py --implementation swift --worker "$scratch/reference-worker" --scenario reference-smoke
python3 Tools/run_backend.py --implementation swift --worker "$scratch/reference-worker" --scenario reference-save
python3 tests/headless_backend_fixture.py "$scratch/reference-worker"
```

The smoke scenario connects to a synthetic target, sets Gold, and reads it back.
The Save scenario opens a generated document, queries its workspace and
generation, closes it and checks the original bytes. A development build at the
same path works with the same runner. The CLI accepts only Swift workers for direct requests.
[The Reference template test](../../tests/test_reference_template.py) separately verifies staging and command generation without the old backend layout.
Installed offline replay cases select their own worker: use `--scenario NAME` alone.

## A module example (macOS)

In a full checkout, the native standalone worker command builds its SwiftPM product and
reuses the SwiftPM build directory. Module-only exports like the Reference
project above still compile directly; `--direct` selects that compiler path in
a full checkout too. `--development` remains the per-checkout incremental workflow.

```sh
scratch=$(mktemp -d)
bash Tools/build_swift_worker.sh deadcells --output "$scratch/worker"
python3 Tools/run_backend.py --module deadcells --implementation swift --worker "$scratch/worker" \
  --request '{"command":"set_desired","params":{"feature":"gameSpeed","value":1.5}}'
```

This observes **desired** speed in a detached Swift worker, not a live effect.
The module must explicitly list its reviewed offline commands, including status,
in `tests/fixtures/headless.json` inside the module. The runner intersects that
list with the selected command contract before starting a process. Do not opt in
a worker whose startup or allowed paths can reach a game, user data, or arbitrary
file destinations. A command not requiring a trusted target is not necessarily
offline. The CLI never starts a product Python backend.

## Reading the result

- One JSON report on stdout. Exit 0 means success; 1 means a command was refused;
  2 means invalid input, startup, protocol, replay or transport failure. CLI syntax
  errors print usage to stderr. Malformed state or error fields are protocol
  failures, not ordinary refusals: the session stops before any further request,
  including the final status probe. A refused command stops the sequence. An unknown
  outcome, missing receipt or identity mismatch stops the session without retry.
- `steps` includes the initial hello, before/after status observations, actual
  request and reply envelopes, and frame indicators. Omitting `id` generates a
  fresh one. `previousStep` (zero-based) and `sameReceipt` compare replies for a
  reused ID; equality alone does not prove a cache hit. Explicit duplicate
  requests are sent to the real router, never deduplicated by the tool.
- `stateDiff` compares the two status results at the top level, not the latest
  command's partial or historical result. An omitted side means absent, distinct
  from null, false or zero. The worker's own error and target scope remain on the
  original receipt; the tool does not invent scope for a failure.
- All report timings are in milliseconds. `startupThroughHelloMs` measures
  session creation through hello; `warmMs` measures both status observations and
  intervening commands, excluding build, fixture creation, startup and teardown.
  Per-step `elapsedMs` measures the exchange through the control frame. These
  replace `startupThroughHelloSeconds`, `warmSeconds` and per-step `seconds`.
- Python also reports available correlated `phases`. Host and worker
  `OperationProfile` records use schema 2 with `elapsed_ms`; archived schema 1
  records used `seconds`. The CLI normalizes old phases on read. Nested intervals
  are not additive. Timings are diagnostic, not machine-specific test gates.
  Plain-text duration logs use an `ms` suffix. Historical log files are not rewritten.

## Synthetic transition replay

From a Linux or macOS checkout with Swift and Lua 5.2 (or `MGT_LUA52` pointing
at that interpreter), select one fixed sequence without a worker or input file:

```sh
python3 Tools/run_backend.py --scenario reference-recovery
```

Each case owns its disposable home, target generations and logical clock.
The report contains `initial`, ordered `steps` with the request ID, tick and
checked observations, and `warmMs`: elapsed milliseconds inside the steps, excluding
compilation, process creation and Reference handshakes. Compare the steps, not
the duration. A divergence stops the case at the first request and reports the
expected and observed values. Expected refusals count as a match, not a CLI error.

- Reference builds a temporary binding around the real Swift adapter, router,
  target session and recovery journal. A synthetic target keeps its own values
  and send history across worker restarts. The lost one-shot changes gold once.
  A read, a late receipt from an old binding and a new worker cannot clear the
  unknown outcome. The second context remains independent. A replacement with
  the same PID restores only the durable setting, never the one-shot.
  The [Linux Core recovery test](../../tests/test_reference_recovery_replay.py)
  added in [#1870](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1870)
  runs the same replay and checks the persisted journal and target file bytes.
- The Hades II replay still uses the retained Python router and adapter
  against the shipped resident in a local Lua pipe. It is a test-only
  [migration holdout](../reference/core/backend-test-inventory.md#phase-53-closeout-1729),
  not a second product worker. Synthetic engine changes drive the Crossroads, first room,
  boon picker, Trait Tray, death, slot change and exit. The fixture records
  the tray close and the single edit in order. No runtime discovery, game,
  installed text, existing saves or captured Host replies are used.

Neither scenario exercises the native transport, App rendering or a real game.
