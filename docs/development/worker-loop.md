# Native worker development loop

[Tracking issue #1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) · [migration #1360](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1360)

**Historical #1393 result:** the Reference module fit the local edit and offline case targets at the measured revision. The hosted Core job took longer with the extra coverage. This is not a post-cleanup baseline or a CI deadline. See the [cleanup status and hosted receipts](../reference/core/backend-test-inventory.md#phase-53-closeout-1729) for the current layout.

## December 19 checkpoint (before source deletion)

The original [#1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) closed against its dated Reference measurements below. Keep these newer observations separate: the 123 legacy Python sources still existed at [`aba76ec4`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/aba76ec42acd8b30ea9febc84fd8551d6a7c6223). This is not the final post-cleanup baseline.

**Reference build:** [#1884](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1884) compared the same optimized Reference worker on `752ac262` (Apple silicon, macOS 27.3, Swift 6.4.4). The direct builder took 16.771 s clean and 16.503 s unchanged; SwiftPM took 23.297 s clean and 2.797 s unchanged. There was one sequential pair per builder on a shared Mac, with fresh output paths and no external build cache. These are build wall times, not module-edit, first-hello, or ready-worker latencies. No median or p95 is claimed for one sample.

**Local Reference rerun.** [Raw samples](../reference/core/measurements/2026-12-19-reference-worker-loop.json) use `aba76ec4` product sources and the [updated benchmark harness](https://github.com/TeaganRicardo/MacGamingTrainer/commit/9bd241afb8ffb6b8e4132fe646b97c23fcdadcda). The old probes no longer changed the Reference setter or the typed reply envelope after #1885. Each edit sample now verifies the running worker's changed result, not just a rebuild. The isolated checkout contained the Reference template, shared Swift sources and Linux native stub; no game, App or macOS native module was run. Debian 13 x86-64, Intel Xeon Platinum 8573C VM (9 visible CPUs, 9.7 GiB), Swift 6.2.3, Python 3.12.16, four development compiler jobs, no external worker cache. `--clean` cleared development objects, not OS or toolchain caches. This shared VM is not the earlier AMD machine.

Seconds, median / nearest-rank p95. There were only **three** clean samples, so their p95 is the maximum, not a tail estimate.

| Local workload | n | Swift inputs compiled | Through compile | Link only | Through publication | CLI wall |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clean development | 3 | 38 | 4.266 / 6.042 | 0.399 / 0.469 | 4.709 / 6.585 | 4.825 / 6.732 |
| No change | 20 | 0 | 0.178 / 0.199 | 0.000 / 0.000 | 0.254 / 0.332 | 0.363 / 0.453 |
| Module body | 20 | 1 | 0.527 / 0.610 | 0.320 / 0.420 | 0.930 / 1.035 | 1.042 / 1.147 |
| Shared interface | 20 | 7 | 1.687 / 1.981 | 0.340 / 0.546 | 2.115 / 2.687 | 2.224 / 2.822 |
| Clean optimized | 3 | whole module | — | — | — | 34.920 / 35.135 |

First development and optimized CLI builds took 6.732 and 34.920 s, respectively. The first module edit compiled in 0.554 s and was runnable in 1.016 s; its p95 stayed below the 3 s / 5 s targets. Every module edit compiled only `ReferenceWorker.swift`; the shared edit compiled seven inputs, including `BackendWire.swift` and its callers. The Host and sibling sentinels never compiled. Link time is not cumulative; publication and CLI wall are. No signing was performed.

| Offline phase (ms, 20 fresh workers) | First | Median | p95 |
| --- | ---: | ---: | ---: |
| Start through verified hello | 28.17 | 16.40 | 28.17 |
| Of which: hello exchange | 26.31 | 15.28 | 26.31 |
| Ready-worker case | 1.30 | 1.66 | 2.08 |

The ready-worker case remains below 1 s; it is not an App restart or a live-game measurement.

**Hosted checks:** these are successful main-push jobs. “Queue” is job creation to job start, “job” includes setup/teardown, and “test” is the test step alone. Entrypoints are counted from individual PASS lines; parallel jobs must not be added into a wall time.

| Revision / lane | Entrypoints passed | Queue / job / test (s) |
| --- | ---: | ---: |
| `aba76ec4` · [Linux Core](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000748/job/155672073834) | 25 | 7 / 190 / 153 |
| `aba76ec4` · [Linux modules](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000748/job/155672073874) | 90 | 5 / 103 / 65 |
| `aba76ec4` · [macOS Core + Hades II](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000801/job/155673111226) | 22 | 3 / 611 / 582 |
| `aba76ec4` · [macOS Dead Cells + Hades](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50452000801/job/155673111204) | 14 | 2 / 520 / 489 |

Discovery at `aba76ec4` lists 115 Linux and 36 macOS entries, all accounted for above. These counts are per platform, not distinct tests across both platforms.

**Updated scheduling estimates (Core Save only).** Three successful macOS ARM64 `core+hades2` shards used the same test entrypoints and timing script, runner family and a Swift test-cache prefix restore: [`2f40b113`](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50435106753/job/155617771344), [`e95cb824`](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50447238829/job/155660267093) and [`0b69c32a`](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50450657229/job/155669528158). In that order, Generic Save Editor took 24/16/11 s (median **16 s**, previously 8), and Save Manager took 34/31/26 s (median **31 s**, previously 23). These are entrypoint wall times, not queue times or assertion timeouts. The newer `aba76ec4` shard had a different cache namespace and no Swift cache restore (14 s / 26 s); it is not part of either median. No other weight was re-estimated on these two workloads.

After #1728, repeat the clean, no-op, module-edit, shared-edit and ready-worker distributions on one revision, and refresh changed test weights from comparable successful jobs. Failed, skipped, cancelled and queued time are not successful test durations.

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
measurements below describe the historical revision, not the December checkpoint above.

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
