# Native worker development loop

[Tracking issue #1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) · [migration #1360](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1360)

**Historical #1393 result:** the Reference module fit the local edit and offline case targets at the measured revision. The hosted Core job took longer with the extra coverage. This is not a post-cleanup baseline or a CI deadline. See the [migration inventory and hosted receipts](../reference/core/backend-test-inventory.md#phase-53-closeout-1729) for the historical cleanup evidence and [the repository guide](../../README.md#repository-guide) for the current layout.

## Current native build entries (#2132)

From a source checkout:

```sh
bash Tools/build_swift_worker.sh <id> --output /tmp/worker
bash Tools/build_swift_worker.sh <id> --direct --output /tmp/direct-worker
bash Tools/build_swift_worker.sh <id> --typecheck --output /tmp/unused
bash Tools/build_swift_worker.sh <id> --development --output /tmp/dev-worker
```

The standalone command selects SwiftPM by default in a full checkout, the direct compiler for module-only exports or explicit direct/typecheck/compiler flags, and the incremental compiler for `--development`. These are separate compilation routes over shared native manifests and binding generation. Development builds publish per-module objects under `.build/swift-worker/<id>`; a stable output can skip both compilation and linking. `--clean` resets Worker objects, while the shared BuildSupport executable is content- and toolchain-keyed under `.build/build-support-tool`. Its cached bootstrap also serves `build.sh`.

On macOS, build the opt-in Host with `./build.sh --development-worker <id>`. Start its executable with `MGT_DEVELOPMENT_CHECKOUT` pointing to the absolute checkout. **Rebuild Selected Worker** uses the same standalone native command with `--snapshot-runtime`, generating a private executable and manifest/resources for each candidate rather than overwriting the current or rollback artifact. The menu is absent from the ordinary Host.

No App or Worker build invokes Python. The legacy incremental builder was removed. The remaining Python tools are intentionally outside the supported build entry points:

- Independent direct source/manifest/binding and archive oracles (`build_inputs.py`, `product_support.py`, `generate_game_binding.py`, `package_app.py`, `verify_module_build.py`, and their helper modules).
- Test-specific compiler instrumentation and parity (`build_swift_worker.py`, `swift_worker_sources.py`); `swiftpm_worker_build.py` is a thin adapter to the native FixtureWorkerCLI.
- Offline scenario/measurement drivers, supported-build metadata maintenance, and the CI/contract test suite.

Run the opt-in restart/rollback fixture with `python3 tests/dev/check_development_worker_restart.py`. It starts the actual DevelopmentWorker/Host session against disposable Reference workers, including the independent peer and runtime snapshot; the Worker build subprocesses run with Python command execution denied. This is not an additional routine CI entry.


## December 19 checkpoint (before source deletion)

The original [#1393](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1393) closed against its dated Reference measurements below. Keep these newer observations separate: the 123 legacy Python sources still existed at [`aba76ec4`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/aba76ec42acd8b30ea9febc84fd8551d6a7c6223). This is not the final post-cleanup baseline.

**Reference build:** [#1884](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1884) compared the same optimized Reference worker on `752ac262` (Apple silicon, macOS 27.3, Swift 6.4.4). The direct builder took 16.771 s clean and 16.503 s unchanged; SwiftPM took 23.297 s clean and 2.797 s unchanged. There was one sequential pair per builder on a shared Mac, with fresh output paths and no external build cache. These are build wall times, not module-edit, first-hello, or ready-worker latencies. No median or p95 is claimed for one sample.

**Historical local Reference rerun.** [Raw samples](https://github.com/TeaganRicardo/MacGamingTrainer/blob/11079ce8cfa8e7b3d1c2f0c2c34a159752642fec/docs/reference/core/measurements/2026-12-19-reference-worker-loop.json) use `aba76ec4` product sources and the [updated benchmark harness](https://github.com/TeaganRicardo/MacGamingTrainer/commit/9bd241afb8ffb6b8e4132fe646b97c23fcdadcda). The old probes no longer changed the Reference setter or the typed reply envelope after #1885. Each edit sample now verifies the running worker's changed result, not just a rebuild. The isolated checkout contained the Reference template, shared Swift sources and Linux native stub; no game, App or macOS native module was run. Debian 13 x86-64, Intel Xeon Platinum 8573C VM (9 visible CPUs, 9.7 GiB), Swift 6.2.3, Python 3.12.16, four development compiler jobs, no external worker cache. `--clean` cleared development objects, not OS or toolchain caches. This shared VM is not the earlier AMD machine.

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

The table above is an offline Linux measurement, not macOS lane timing.
The historical scheduling estimates for two Core Save entries in the [earlier candidate](https://github.com/TeaganRicardo/MacGamingTrainer/blob/11079ce8cfa8e7b3d1c2f0c2c34a159752642fec/docs/development/worker-loop.md#december-19-checkpoint-before-source-deletion)
are pre-deletion estimates; this update does not change any CI weights.

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) tracks two
different targets. [#1887](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1887)
found 150 unique entrypoints at its revision (115 Linux and 35 macOS); this is
not the latest [discovery count](../reference/core/backend-test-inventory.md#phase-53-closeout-1729).
Its 55.9% runner-minutes figure was a projection from **before** that change,
not a matched end-to-end saving or proof of the ≤25% target.
[#1890](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1890) makes no
end-to-end occupancy claim. [#1836](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1836)
superseded #1770’s local Mac routing: routine CI is GitHub-hosted only.
See the [December 20 occupancy ledger](ci-occupancy-ledger-2026-12-20.md) for
assigned runner time, matched full routes and queue time.

The December 19 measurement plan called for the same clean, no-change,
module-edit, shared-edit and ready-worker workloads on one post-#1728 revision.
#1729 and #1728 have since closed. Keep successful equivalent lanes separate;
queue time, skipped jobs and cancelled attempts are not successful test durations.

## Product archive comparison (#1744)

On 2026-12-21 (UTC), both build paths used the same clean detached source revision:
[`13f1a13cd39023a363745f539f8f2d42fa63628f`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/13f1a13cd39023a363745f539f8f2d42fa63628f).
The comparison used one Apple-silicon Mac, Xcode 27.3 (27C47), macOS SDK 27.3 and separate output directories. At the measured revision, the commands were `./build.sh <selection>` (direct) and `./build.sh --swiftpm <selection>`. To repeat after the switch, use `./build.sh --direct <selection>` and `./build.sh <selection>` with distinct `MGT_BUILD_OUTPUT_DIR` values. Use `all`, `hades2`, `hades`, `deadcells` or `dave_the_diver` as the selection.

Each ZIP was created and checked from a fresh extraction by
[`Tools/verify_module_build.py`](../../Tools/verify_module_build.py), using
`--dist-dir`, `--archive`, `--linked-sdk 27.3`, `--require-python-free` and
`--require-lldb-free`. Each archive was then independently extracted and verified with
`codesign --verify --deep --strict --all-architectures`. These are ad-hoc signatures;
neither Developer ID nor notarization was tested. This static pass launched no
executables; see the separate offline run below.

| Selection | Direct ZIP | SwiftPM ZIP | Byte-matched non-Mach-O files per ZIP | Mach-O files per ZIP |
| --- | --- | --- | ---: | ---: |
| Unified (four modules) | Pass | Pass | 43 | 11 |
| Hades II diagnostic | Pass | Pass | 17 | 5 |
| Hades I diagnostic | Pass | Pass | 17 | 3 |
| Dead Cells diagnostic | Pass | Pass | 17 | 3 |
| Dave the Diver diagnostic | Pass | Pass | 13 | 3 |

Archive layout, file modes, bundle names, Info.plist and resource bytes,
architecture slices, linked SDK and minimum macOS matched. The resource byte
comparison excludes generated signature envelopes. App and Worker signing
identities and entitlements matched; so did dylib entitlements and the set of
linked dependencies. **The archives and the complete linker metadata are not
identical:**

- The 13 App/Worker executable slices add a relative `@loader_path` rpath under
  SwiftPM and record the same dependencies in a different load order. No linked
  dependency in those slices used `@rpath`. This is a static observation, not
  evidence of runtime equivalence.
- The 16 dylib slices had the same filename component but different temporary
  build roots in their own `LC_ID_DYLIB` and different automatically generated
  ad-hoc signing identifier suffixes. A dylib's own ID is not a load dependency;
  both build paths show this temporary-path variation.

SHA-256 receipts for this run (not expected to repeat on rebuild):

```text
all-direct.zip             1d3e877e55f51d7d69ba97ed015909c89412f86dbd270d73d83c29b5f8a73e90
all-swiftpm.zip            ad5aa79a72e153756c1c2961085dc5de79dc68568cefbf01dedc20894d9ecd97
hades2-direct.zip          45435e496aa5ea3c7ef05c588ee55c8f481696f75e3652d40a08205e11c0b1c5
hades2-swiftpm.zip         c270278c4e3b9ea540c6a3e1f8f81a773924425a952c6123308d228bd91cd5ef
hades-direct.zip           6c3137d6e20d7aa22da04c21f8bfa4d3b71670db9a44a1d3de4f617595ebca95
hades-swiftpm.zip          c32b74b6e1fae6bf89eb4252ed3e7859c7f8ea413d97d4fc7d7bf861039c5f3c
deadcells-direct.zip       61d45f8d6f8fed5350de727629311501db77bdcf1b57fb4fd372406c0b6562bc
deadcells-swiftpm.zip      0b947798f433455370f22c185771a1e41adae16bcbbd7535f925bd174f070c30
dave_the_diver-direct.zip  d8a78b7118b434a417c1abddbaf50f749abbf11f10b2a8f118791da99859a729
dave_the_diver-swiftpm.zip 3ab48bd1f6f92a41704c1425cdb7978a138d285280424a0579839b7d465d3412
```

### Offline startup of the original ten ZIPs

A separate local run on Apple silicon (macOS 27.3) matched every original ZIP to
the SHA-256 above before each check and did not rewrite the archives. The existing
`verify_archive(..., probe_local_swift_workers=True)` freshly extracted and
verified each ZIP, then started **16 packaged Worker instances** (four in each
unified archive and one in each diagnostic archive). Each returned the selected
module and supported protocol in `hello` and exited successfully within the
2-second wait after stdin closed. It received no other request.

For the Host check, all **10 signed Apps** opened a main window from a separate
fresh extraction in a disposable home. Each kept its expected initially selected
Worker running (Hades II for the unified App; the selected module for each
diagnostic App) and returned exit code 0 after a normal macOS quit. No selected
Worker remained after quit; all temporary case homes were removed. No game
was running during the checks. The recorded load metadata differences did not
prevent these offline starts and exits. They remain differences, not evidence
of live-game, Developer ID, notarization or byte-for-byte equivalence.

The separate [historical hosted App receipt](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50695905811/job/156433714030)
verified only a four-module **direct** ZIP on SDK 27.2. The macOS CI App job now
requires the SwiftPM build phase and strictly verifies fresh extractions with a
Worker hello/exit check for the unified App and every planned diagnostic. A
`build.sh` pull request plans all four diagnostics with the unified App.
[Issue #1744](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1744)
has closed. The remaining duplicate development-build paths are tracked in
[#2132](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2132).
This comparison does not establish CI time savings.

## Reproduce the offline run

Use the [Reference prerequisites](../../ContractFixtures/reference_module/README.md) and a clean checkout. The benchmark is opt-in, not a discovered test. It installs the Swift Reference template in a disposable copy, edits only the copy, checks actual Swift driver inputs and verifies readbacks. No App, game, live process or user data is required.

```sh
git status --short
python3 -B tests/measure_worker_loop.py --samples 20 --clean-samples 3 > loop.json
bash Tools/ci_scope.sh --base HEAD^           # plan for the current commit
bash Tools/test_platform.sh linux             # declared portable entrypoints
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

For the current inventory use [`Tools/test_platform.sh`](../../Tools/test_platform.sh),
not the historical totals below: `bash Tools/test_platform.sh linux --scope core`
and `bash Tools/test_platform.sh macos --scope core` list the Reference/Core
entries. The [CI planner](../../Tools/ci_scope.sh) assigns scopes and uses the
hosted estimates to balance macOS lanes, not to select or skip individual tests.
The [Dead Cells Save provider](../../Modules/deadcells/tests/test_deadcells_worker_save_provider.py)
is now portable; the product archive and AppKit checks remain on macOS. The
measurements below were not rerun, and the hosted weights were not refreshed.

The [Linux contracts push on the benchmark base](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/49080967138) executed and passed **327/327** declared portable entrypoints (Core 84, Dead Cells 26, Hades 56, Hades II 161). Six are shared with macOS, not counted twice. This is runnable behavior, not line coverage. There were 56 additional macOS-only entrypoints (23 / 6 / 12 / 15 respectively), including AppKit/Host lifecycle, Darwin metadata and process probes, LLDB, signing/packaging and native module tests. Some shared entrypoints also have platform-specific branches. To list the exclusions exactly at the measured revision:

```sh
comm -23 <(bash Tools/test_platform.sh macos | LC_ALL=C sort) <(bash Tools/test_platform.sh linux | LC_ALL=C sort)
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

For a repeat comparison, use `gh api repos/TeaganRicardo/MacGamingTrainer/actions/runs/RUN_ID/jobs` for job and step timestamps; check the runner logs for the executed counts and the cache restore steps. Match event, scope, cache state and test set. Use a representative product port when comparing product behavior. Do not extrapolate Reference measurements to product startup or packaging, or compare a queued job that never ran with a completed test duration.
