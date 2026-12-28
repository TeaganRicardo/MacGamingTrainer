# SwiftPM test entry points (#1744)

Release builds the Core App and independent game packs with the shared native BuildSupport path. The static root Swift package is the macOS development project; environment
variables do not select different products or test graphs. An integration
executable built with SwiftPM is still an integration test, not a unit test.

## Native contracts in this batch

The existing tracked `test_*.py` adapters still construct synthetic inputs and
independent expected data. CI discovers them by path with
`bash Tools/test_platform.sh`; a `# mgt-test:` header declares a non-default
platform and any required native journey, without executing Python. The Swift
CI router (`Tools/ci_scope.sh`) and discovery tool are the sole planning
implementations, and `tests/test_ci_scope.py` checks their literal output. The Swift
assertions run in a SwiftPM `.testTarget` under `swift test --filter`. The
fixture driver checks that
each requested XCTest case actually ran, not just the process exit status.
No production target or app package is added to these fixture graphs.

| Module | Existing adapter | XCTest cases |
| --- | --- | --- |
| Core | `test_backend_request_interaction.py` | Pure request-interaction admission rules, split out of the Host ownership and process journeys. |
| Hades I | `test_hades_cheats.py` | Catalog parity |
| Hades I | `test_hades_module_contracts.py` | Typed command flags |
| Hades I | `test_hades_save_value_wire.py` | Wire precision and prefill; five deep detail depths. Python still independently checks wire bytes and shape. |
| Hades II | `test_hades2_cheats.py` | Catalog parity |
| Hades II | `test_hades2_module_contracts.py` | Typed command flags and declared values |
| Hades II | `test_hades2_shortcut_semantics.py` | Shortcuts, migration and bilingual navigation |
| Hades II | `test_hades2_world_actions_not_durable.py` | One-shot route validation and retired commands; Lua source checks unchanged. |
| Hades II | `test_hades2_workbench_percent.py` | Percent behaviors, rejection and projection |
| Hades II | `test_hades2_worker_observation.py` | One Worker read suite: 29 scripted observation/page vectors, speed receipt delta, label cleanup, bilingual SJSON and structured refusals |
| Dead Cells | `test_deadcells_offline_catalog.py` | Decoded table projection and blueprint eligibility; original PAK reads and Python picker oracle remain independent. |
| Dead Cells | `test_deadcells_live_observation.py` | In-memory receipt projection/rejection and affix deduplication; original formatted reply oracle and macOS PAK subprocess remain. |
| Dave the Diver | `test_dave_the_diver_settings.py` | Versioned preferences, in-memory snapshots, and Swift decoding of receipts from the independently run C scene oracle. |
| Dave the Diver | `test_dave_the_diver_workbench.py` | Portable numeric matrix, including both malformed-matrix checks |

The listed adapters select once in each platform plan. The two Hades II Worker
read fixtures now share one entry and one XCTest graph. The original migration
added macOS execution for the previously Linux-only cases; the existing
both-platform Dave Workbench entry also runs its portable case on macOS before
the existing mounted journey. Dave's C scene oracle remains an independent
5-second watchdog subprocess. Its Swift decoder now runs as a named XCTest,
not as a second standalone executable.
These are coverage additions, not a like-for-like CI performance change.
Identical complete fixture graphs share SwiftPM build state; profile, module
dependencies, source identities and bytes, test sources, and compiler flags
separate different graphs. Identity and staging use the same immutable source
snapshot, and the staging lease is held through test execution. The existing
Core admission adapter also verifies graph identity/reuse, changes made at the lease
boundary,
a failure followed by a passing sentinel, and rejection of a zero-case filter.

## Shared fixture execution

The standalone fixture and XCTest adapters share `tests/swiftpm_fixture_builder.swift`
for planning cache identities, keeping the staging lease, writing the manifest,
invoking SwiftPM and publishing executables. Immutable snapshot behavior and
existing cache signatures stay unchanged. Adapters pass their fixture inputs
and expected methods rather than managing the build graph. The executor keeps
compiler children in the CI lane's process group; fixture runtime watchdogs
still belong to the original callers.

The native binding tool also derives the standard TrainerCore and selected
frontend source layout and declared resource paths. Fixture bindings continue
to inject their own clients; adapters still supply synthetic inputs and stage
the resources alongside the resulting executable.

## Standard fixture Workers

Disposable Workers use `Tools/BuildSupport/run.sh build-fixture-worker ROOT ID OUTPUT debug|release SCRATCH`.
The native compiler reads the caller's checkout and declarations, uses its
existing incremental object cache with separate debug/release products, and
publishes only after verifying its inputs and link. No root SwiftPM package
or build plugin is needed. Runtime staging uses the same native manifest and
resource rules as packaging.

## Shared offline fixture graphs

The offline game XCTests and Save provider probes live as plain Swift fixture
files under each module's `tests/fixtures/` directory and build through the
shared `tests/swiftpm_fixture_builder.swift` driver (`tests/offline_xctest.py`,
`tests/offline_save_provider_build.py`, and `tests/swift_fixture_layout.py`).
Shared `Core`/`Backend` support modules (`TrainerCore`, `TrainerSaveSupport`,
`TrainerWorkerState`) are staged from the real production files once per cache
key instead of per-module `Package.swift` symlink shells. Preference tests
generate `SelectedCommand.swift` via the cached `BindingGenerator` tool.
The existing CI adapters still own the Linux or macOS assignment, independent
expected data, extra mounted journeys and process watchdogs. The three mounted
Core Save probes share their own macOS-only package and use the real TrainerCore.

## Different test boundaries

- **Independent integration executables:** Host/Worker lifecycle, owned child
  process transport and recovery, mounted AppKit/AX, Save installation,
  C-to-Swift scene receipts, and independently generated on-disk artifacts.
  Their original launch, timeout, cleanup, isolation and oracle checks remain.
- **Not ordinary Swift test cases:** cross-module positive/negative compiler
  diagnostics, real toolchain probes, ZIP layout/signing, and product launch
  receipts. Keep the existing compilers or subprocess boundaries for the
  part of the contract actually under test.
- **Separate file and format gates:** Hades II installed-source authority and
  native Save replay; Hades I Save decoder-to-localization delivery; Dead Cells
  PAK versions/invalid archives and Workshop publish/collision. The two mixed
  Dead Cells adapters retain the original independent archive subprocesses
  (15 and 20 seconds respectively); the decoded vectors no longer launch
  those executables. Their independent Python report oracles remain exact.
- **Closure gate:** Check both required hosted lanes on the final PR head,
  confirm the new XCTest methods and retained external journeys actually ran,
  and reconcile the native test inventory with #1744's original acceptance.
  Offline fixtures are not evidence of live-game acceptance.


## Manual native-tool parity

The development-only scripts below are intentionally outside scoped CI discovery.
They compare generated Swift and fixture layouts against independent reference
algorithms; run them when changing the corresponding tool, not as additional
routine macOS entries.

```sh
python3 tests/dev/test_native_binding_generator.py
python3 tests/dev/test_native_fixture_layout.py
```

Both run the actual native generator. The fixture-layout check also covers
indexed input ownership, generated resources, build-tool cache invalidation and
the compiler/checkout isolation controls.


## Foreground drag preview

The three scenario modules in `tests/native_speed_preview/fixture_scenarios.json`
also have a foreground AppKit/XCTest preview (six bilingual launches). It
posts local pointer events through the real window and verifies the native
field/AX preview returns to its original speed without sending a write, then
checks a passive refresh. The scoped model journeys intentionally test different
invariants such as stale binding release after a profile or target transition.

The native router selects this preview once in the independent
`Native speed previews` workflow when its Core/frontend, scripted peers,
shared fixture, generation, staging or declared resource inputs change, and on
full runs. Unrelated games and tests do not select it. Preview-only inputs
do not require a regular macOS test lane or App build. Ordinary test lanes
use the trusted Bitrise pool, as does the single independent foreground preview.
Its independent `preview-check` reports failure when a selected preview fails,
is cancelled or is missing. It is not a dependency of the required Build 2 gate.
This pool is not a fork sandbox: the ordinary required build check still fails
closed for fork changes requiring ordinary macOS work; a fork requiring only the
foreground preview fails its independent check until a maintainer reviews and
tests it on a same-repository branch. Same-repository PRs, main pushes, nightly
and manual runs use the same script and XCTest case. The preview's actual runner time remains part
of CI occupancy, not free time within another lane.

The generated preview App, SwiftPM graph, and all XCTest project deployment
settings share the selected product/module manifest's minimum macOS version.
The hosted SDK and Xcode version are independent of that minimum.
The shared offline fixture graphs use the formal unified product minimum,
including it in macOS graph identities; Linux has no deployment setting and
keeps its existing graph keys.
