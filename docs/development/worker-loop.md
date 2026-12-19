# Native worker development loop

[Tracking issue #1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) · [migration #1360](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1360)

**Historical #1393 result:** the Reference module fit the local edit and offline case targets at the measured revision. The hosted Core job took longer with the extra coverage. This is not a post-cleanup baseline or a CI deadline. See the [cleanup status and hosted receipts](../reference/core/backend-test-inventory.md#phase-53-closeout-1729) for the current layout.

## Reproduce the offline run

Use the [Reference prerequisites](../../ContractFixtures/reference_module/README.md) and a clean checkout. The benchmark is opt-in, not a discovered test. It installs the Swift Reference template in a disposable copy, edits only the copy, checks actual Swift driver inputs and verifies readbacks. No App, game, live process or user data is required.

```sh
git status --short
python3 -B tests/measure_worker_loop.py --samples 20 --clean-samples 3 > loop.json
python3 Tools/ci_scope.py --base HEAD^ --plan    # plan for the current commit
python3 Tools/test_platform.py linux             # declared portable entrypoints
bash Tools/run_linux_checks.sh                  # actual outcomes, with CI prerequisites
```

[Measured checkout](https://github.com/TeaganRicardo/MacGamingTrainer/commit/bf32e70895bb66cd040373b85e1e90a455a0aaa3) on 2026-12-13: Debian 13 x86-64 cloud VM, AMD EPYC 9V74, 9 visible CPUs, 9.7 GiB RAM, Swift 6.2.3, Python 3.15.0. Other work including the portable suite ran concurrently. New worker cache per invocation; `--clean` resets development objects, not system filesystem or Swift SDK caches. Default unoptimized development mode uses four compiler jobs; optimized is a separate whole-module build. The JSON includes the checkout revision, platform, CPU count, toolchain, raw samples, first value, median and nearest-rank p95. With three samples p95 is the maximum, not a tail estimate.

### Build phases (seconds, median / p95)

| Reference workload | n | Source inputs compiled | Through compile | Link only | Through publication | Builder CLI wall |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clean development | 3 | 31 | 1.909 / 2.253 | 0.348 / 0.368 | 2.358 / 2.760 | 2.510 / 2.909 |
| No change | 20 | 0 | 0.203 / 0.221 | 0 / 0 | 0.317 / 0.358 | 0.467 / 0.521 |
| Module body | 20 | 1 | 0.401 / 0.517 | 0.385 / 0.456 | 0.899 / 1.092 | 1.037 / 1.233 |
| Shared interface | 20 | 6 | 0.980 / 1.112 | 0.374 / 0.472 | 1.445 / 1.614 | 1.581 / 1.823 |
| Clean optimized | 3 | whole module | — | — | — | 25.275 / 25.366 |

- Through compile starts at builder entry and includes generation, input checks and the driver even on a no-op. Link times the separate `swiftc` link call; no standalone signing step on this Linux run. Publication is cumulative and includes revalidation and atomic replacement, or confirming the existing output. CLI wall includes Python startup. No readback or worker restart is in those clocks. Do not add percentiles.
- The first clean development CLI run took 2.909 s; the first optimized run took 25.275 s. First module edit: 0.523 s through compile, 1.207 s through publication. At p95 the module edit leaves 2.483 s against the 3 s compile goal and 3.908 s against the 5 s publication goal.
- A body edit rebuilt only `ReferenceWorker.swift`; a changed defaulted wire parameter rebuilt `BackendWire`, `ReferenceProfiles`, `WorkerBinding`, `WorkerMain`, `WorkerRouter` and `WorkerSave`. The readbacks change on each iteration. Host and sibling compile-error sentinels never entered the build. Installing the template requires no Core or App implementation edit; the sentinels and shared-interface edit are deliberate probes, not module integration steps.

### Startup and ready-worker case

Each of 20 [headless CLI](headless-backend.md) invocations starts a fresh worker and validates hello before timing status → synthetic connect → mutation → readback. First / median / p95, milliseconds:

| Phase | First | Median | p95 |
| --- | ---: | ---: | ---: |
| Start through verified hello | 21.43 | 18.22 | 21.51 |
| Of which: hello exchange | 17.11 | 14.20 | 17.36 |
| Ready-worker case | 1.11 | 1.16 | 1.46 |

The hello exchange is nested in startup. The ready-worker case has about 998.5 ms headroom against 1 s. These are not rendered App latency or live-game results. [Development Host restart #1390](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1390) is absent from this revision: measure candidate build, admission to retirement, replacement hello and post-hello readiness separately there. A fresh CLI launch is **not** that handoff.

## Portable denominator

For the current inventory use [`Tools/test_platform.py`](../../Tools/test_platform.py),
not the historical totals below: `python3 Tools/test_platform.py linux --scope core`
and `python3 Tools/test_platform.py macos --scope core` list the Reference/Core
entries. The [CI planner](../../Tools/ci_scope.py) assigns scopes and uses the
hosted estimates to balance macOS lanes, not to select or skip individual tests.
The [Dead Cells Save provider](../../Modules/deadcells/tests/test_deadcells_worker_save_provider.py)
is now portable; the product archive and AppKit checks remain on macOS. The
measurements below were not rerun, and the hosted weights were not refreshed.

The [Linux contracts push on the benchmark base](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080967138) executed and passed **327/327** declared portable entrypoints (Core 84, Dead Cells 26, Hades 56, Hades II 161). Six are shared with macOS, not counted twice. This is runnable behavior, not line coverage. There were 56 additional macOS-only entrypoints (23 / 6 / 12 / 15 respectively), including AppKit/Host lifecycle, Darwin metadata and process probes, LLDB, signing/packaging and native module tests. Some shared entrypoints also have platform-specific branches. To list the exclusions exactly at the measured revision:

```sh
PYTHONPATH=Tools python3 -c 'from test_platform import select_tests; print(*sorted(set(select_tests("macos")) - set(select_tests("linux"))), sep="\n")'
```

## Hosted Core cost

Compare the same Core jobs on full `main` pushes: three consecutive revisions before the tooling series, then three starting with the first revision containing all four changes. Same workflow definitions and runner families (Ubuntu x64, macOS Arm64 Core 1/1). Each link shows **queue / job runtime / test step** in seconds. Queue is job creation to start, not the wait for upstream planning; runtime is start to completion including setup; the test step is inside it. These are not sums of overlapping jobs or total PR elapsed time.

| Revision | Linux contracts: checks (core) | Build 2 macOS: tests (core, 1/1) |
| --- | ---: | ---: |
| `0656815` | [1 / 118 / 73](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49040323863/job/150844959400) | [1173 / 305 / 277](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49040323864/job/150844964081) |
| `43c5e62` | [2 / 142 / 97](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49041386018/job/150848438245) | [628 / 320 / 297](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49041386022/job/150848433786) |
| `6df9480` | [2 / 123 / 83](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49070969845/job/150944224330) | [2 / 353 / 332](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49070969850/job/150944222480) |
| `67b0725` | [1 / 204 / 171](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49078175700/job/150966941657) | [3 / 435 / 403](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49078175702/job/150966947794) |
| `93c9098` | [2 / 206 / 171](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080106476/job/150972979848) | [569 / 338 / 318](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080106447/job/150972986447) |
| `ca91d19` | [2 / 249 / 201](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080357298/job/150973804642) | [1073 / 344 / 327](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080357247/job/150973789379) |

| Core scope, n=3 each | Queue median / p95 | Job median / p95 | Test step median / p95 |
| --- | ---: | ---: | ---: |
| Linux before, 78 tests | 2 / 2 | 123 / 142 | 83 / 97 |
| Linux after, 84 tests | 2 / 2 | 206 / 249 | 171 / 201 |
| macOS before, 26 tests | 628 / 1173 | 320 / 353 | 297 / 332 |
| macOS after, 28 tests | 569 / 1073 | 344 / 435 | 327 / 403 |

All six Mac and the first three Linux jobs had exact Swift test-cache hits. The latter Linux group had two prefix restores then an exact hit. **Median Core runtime increased by 83 s on Linux and 24 s on macOS**; preserving elapsed time is still open. These are comparable scopes, not controlled repetitions of the same code. Queue, cache and runner variation preclude attributing the entire change to one PR.

For example, on `67b0725`, the six newly portable Core entrypoints took about 84 s from Linux log timestamps: development build 36, replay 21, Reference worker 17, Save 6, state 3 and headless CLI 2 (rounded individually). On macOS only the development and replay entrypoints were new, at 61 and 20 s. Core build/test owners should profile repeated fixture compilation before sharing any artifacts; preserve independent worker inputs and cold-build assertions. Module-only scopes should not inherit these Core tests.

For a repeat comparison, use `gh api repos/TeaganRicardo/MacGamingTrainer/actions/runs/RUN_ID/jobs` for job and step timestamps; check the runner logs for the executed counts and `SWIFT_HIT`. Match event, scope, shard, cache state and test set. Use a representative product port when comparing product behavior. Do not extrapolate Reference measurements to product startup or packaging, or compare a queued job that never ran with a completed test duration.
