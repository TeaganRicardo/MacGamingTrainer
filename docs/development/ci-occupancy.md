# CI verification and runner time

## Select checks

[Verify](../../.github/workflows/build2-macos.yml) uses [one planner](../../Tools/ci_scope.sh). `backend-contracts` aggregates portable contracts; `build` aggregates native checks, signed products, compatibility and bilingual preview. Both checks require successful discovery and a matching successful result for every selected job; missing or cancelled work cannot pass. A PR plan compares committed Git trees, not working-tree edits. A main push verifies its own before-to-head diff.

```sh
bash Tools/ci_scope.sh --check-inventory --base "$(git merge-base origin/main HEAD)" --verify-plan
bash Tools/run_linux_checks.sh --scope @sdk
bash Tools/run_macos_checks.sh --scope core
```

Both test runners accept `all` or one owner. [Discovery](../../Tools/test_platform.swift) reads tracked tests. Linux is the default; put `# mgt-test: macos` or `# mgt-test: both` immediately after the optional shebang only when needed. Use temporary fixture data.

| Scope | Owns |
| --- | --- |
| `core` | TrainerCore, AppKit, install, recovery and Save |
| `@sdk` | Shared Worker, wire and Save contracts |
| `@native` | Shared native transport, ownership and recovery |
| `@tool` | Build, routing, cache and publication |
| Game ID | Game-specific behavior under `Modules/<id>/tests/` and the signed pack's mounted journey |

For a new control, extend its owner's existing journey. For a new pack, test its specific behavior, not each shared guarantee again. Put a shared assertion once under `tests/`. Prefer portable tests; add macOS work or a matrix only for a failure the existing route cannot catch. Compare runner cost on similar changes before adding a route.

[Product recipes](../../Tools/CIRouting/ProductInputs.swift) select signed builds; imported helpers can select another test owner or platform. Keep conservative coverage for uncertain dependencies. Private Core changes exercise published consumers without rebuilding unchanged packs. Presentation uses representative consumers; consumer contracts, migration and lifecycle use the full pinned corpus. A pack producer change builds and mounts its exact signed candidate and proves admission or precise developmental refusal against published Core. Only admitted candidates can [ship](release-checklist.md).

CI can overlap isolated tests and batch selected packs. Local tests run serially unless `--overlap-offline` is set. The first-line `# mgt-portable: isolated` marker and the macOS headless list require private `HOME`/`TMPDIR`, no checkout mutation or shared mutable build products. Reuse builds only with matching inputs. Run mounted journeys with Python assertions enabled; retain required numeric completion markers and one result per selected test. To reproduce discovery failures:

```sh
directory="$(mktemp -d)"
bash Tools/test_platform.sh --compile "$directory/test-platform"
MGT_TEST_PLATFORM_TOOL="$directory/test-platform" python3 tests/test_tool_ci_scope.py
```

## Measure occupied time

Use the read-only ledger with an authenticated GitHub CLI:

```sh
python3 Tools/ci_occupancy.py --runs RUN_ID1 RUN_ID2
python3 Tools/ci_occupancy.py --window 'START..END' --capture cohort.json
python3 Tools/ci_occupancy.py --input cohort.json
```

Compare private Core, single-pack and full verification separately. Match tree, runner, toolchain and cache conditions; separate cold and warm samples. Use completed timings, not simulated routing, to claim savings. Count concurrent steps on a runner once and include executed failures, cancellations and retries. Occupancy, substantive step time, pickup and workflow wall time answer different questions. Unmeasured steps still count toward occupancy; exclude unknown pickup from pickup statistics. Compare complete event windows from one workflow generation; separate manual runs. Put targets and results in the issue or PR.
