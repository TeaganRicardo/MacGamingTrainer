# CI verification and runner time

[Verify](../../.github/workflows/build2-macos.yml) produces one plan for both
required checks. `backend-contracts` collects portable results and `build`
collects native tests, signed products, compatibility and the bilingual AppKit
preview. Each requires successful discovery and completion of the selected work.
Routine main pushes use their own before-to-head diff. A PR result cannot
establish the eventual main revision or its release artifact.

## Select checks

Run the planner from a committed checkout. It reads Git trees, so an edit
that exists only in the working directory will be absent from the diff.
The Linux planning step uses the runner's Python standard library and the
compiled Swift discovery tool to check the full checkout before emitting a
plan. It compares tracked Python sources, platform declarations, numeric
completion markers and owner assignments against the index. Test additions
and deletions therefore run their owning suites without also selecting the
portable tooling suite for an inventory check.

```sh
bash Tools/ci_scope.sh --check-inventory --base "$(git merge-base origin/main HEAD)" --verify-plan
bash Tools/run_linux_checks.sh --scope @sdk
bash Tools/run_macos_checks.sh --scope core --overlap-offline
```

Both runners accept `all` or one owner. Keep a shared assertion with its
owner and exercise the game-specific behavior through the Pack.

Linux starts up to two scopes in one job. Each free slot picks up the
next scope in plan order. A failed lint skips its scope and fails the job.
Other scopes still run and report their own results. Missing or mismatched
lint receipts fail verification before tests start.

A Linux job with one scope uses its second slot for tests whose first line
is `# mgt-portable: isolated`. These tests must read the checkout without
modifying it, use no shared build products, and work in a fresh `HOME` and
`TMPDIR`. The runner checks the same full plan and reports failures from
both slots. Local runs remain serial unless passed `--overlap-offline`.

Each Mac job for Packs covers up to five owners. When a partial batch has
room for tests from other Packs and grouping them saves a runner, CI runs
those tests on the same Mac. Only the selected products are built and
mounted. Core and shared checks keep their own job.

The macOS runner runs tests serially by default. CI uses `--overlap-offline`
to run one [listed headless test](../../Tools/run_macos_checks.sh) at a time
alongside the foreground tests. Each background test gets a private `HOME`
and `TMPDIR`. Required native numeric journeys stay in the foreground and
must report their completion marker. A failure in either slot fails the scope.

Both runners use [the same slot lifecycle](../../Tools/verification_slots.sh).
Each scheduled test needs one matching result. On cancellation the runner
stops both process groups, including children of a lost coordinator.

| Scope | Behavior and inputs |
| --- | --- |
| `core` | The real macOS TrainerCore target, Host lifecycle, AppKit, installation, recovery and saves. The macOS probes link the package object list. Instrumented builds stay separate. |
| `@sdk` | Shared Worker, wire and Save contracts in `tests/test_sdk_*.py`. |
| `@native` | Native transport, physical ownership and recovery in `tests/test_native_*.py`. |
| `@tool` | Build inputs, routing, cache and publication in `tests/test_tool_*.py`. |
| Game ID | `Modules/<id>/tests` owns that Pack's behavior. A producer change also builds its signed candidate and mounts those bytes for its owner journey. |

[Test discovery](../../Tools/test_platform.swift) reads each test's platform
declaration. A shared input can select multiple owners, including tests
imported by other tests. Use [the product recipes](../../Tools/CIRouting/ProductInputs.swift)
to trace which signed products need rebuilding. Ordinary private Core edits
exercise published consumers without building unchanged Packs. Presentation
changes use a representative set. Changes to the consumer contract, migration
or lifecycle use the full pinned corpus.

Changed Packs must prove compatibility or a precise developmental refusal
against the shipped Core. Only admitted candidates can be published.
Use Verify's `core-release` dispatch for a Core artifact and all supported
consumer checks, or `full` for the whole repository.

When a change needs the bilingual preview, the plan assigns it to exactly
one Mac job. It can run beside Core compatibility or Pack verification.
The final gate checks both the plan and the result of the preview step.
A single Mac job may also mount two signed candidates concurrently.
Each candidate keeps its own temporary directories and completion check.
The combined install and released-data upgrade have separate checks.

When both the Pack model and signed mount need the same test-only session
constructor, the Pack job compiles that Core once in a private runner
directory. Its source, compiler, SDK, flags and outputs must still match at
reuse. The directory is never part of an Actions cache, product or release.
Development probes and released compatibility checks use separate builds.
Run the mount script with Python assertions enabled, including in local runs.

A shared fixture can be imported by tests on a different platform. The
router follows those imports before choosing platform-specific owners.
Uncertain dependencies still expand coverage. To reproduce a CI discovery
failure locally, compile the tool once in a private temporary directory
and set `MGT_TEST_PLATFORM_TOOL` to the resulting absolute path.

```sh
directory="$(mktemp -d)"
bash Tools/test_platform.sh --compile "$directory/test-platform"
MGT_TEST_PLATFORM_TOOL="$directory/test-platform" python3 tests/test_tool_ci_scope.py
```

Follow the [release checklist](release-checklist.md) for the exact candidate handoff
to Publish.

## Measure occupied time

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770)
requires no more than a quarter of the historical runner occupancy:
3,869.75 runner-minutes for 30 main pushes and 54 PR runs, with a
967.4375-minute target. [#2332](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2332)
changes what a full Core verification needs; a full-repository run is a
separate route.

The read-only ledger uses the GitHub CLI.

```sh
# Existing exact run IDs, including failed/cancelled attempts when applicable.
python3 Tools/ci_occupancy.py --runs 52341518566 52341518595 52341518688
# A closed UTC event window, saved once so the calculation can be replayed.
python3 Tools/ci_occupancy.py --window 'START..END' --capture cohort.json
python3 Tools/ci_occupancy.py --input cohort.json
```

Use an authenticated, read-only GitHub CLI session. New captures retain
the run IDs and each attempt's job count to detect dropped runs and jobs.
Older captures without these fields can still be replayed, with no independent
check for missing entries. Replay checks run and attempt IDs and counts
carried-forward jobs once by name, runner, start and end. It includes executed portions of failures, cancellations and
reruns. `occupiedSeconds` includes product work, planning, runner selection
and aggregate gates. Use `substantiveSeconds` for the historical comparison.
When step timings are missing, the job still counts in full and reports
`stepTimingComplete: false`.

Each assigned job reports `pickupSeconds` from job creation to runner start.
Missing or out-of-order timestamps yield `null`. Filter out those entries
when measuring pickup. Time spent waiting for a dependent job to be created
is separate. Workflow wall time includes both waits and can still be shorter
than the sum of concurrent jobs.

Compare private Core, a single expensive Pack and full verification separately.
Record the exact source, tree, runner and toolchain, cache hits and setup,
build and test durations. Compare several cold and warm samples where possible.
Count concurrent steps on a runner once. A routing replay shows the jobs selected.
Use completed job timings to measure savings.

For the historical mix, capture a closed window with both pushes and PRs.
The ledger normalizes the mean substantive time for each event to 30 main
pushes and 54 PRs. Legacy workflows must cover the same commits the same
number of times per event. Select a window entirely before or after the Verify cutover.
The ledger omits this estimate for mixed generations, partial cohorts and
explicit run IDs. Record manual runs separately.
