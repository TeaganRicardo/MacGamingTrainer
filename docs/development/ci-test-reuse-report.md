# Historical PR/main test equivalence report

This local report for [#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) measures duplicated test executions. It does **not** publish check statuses, skip jobs, validate a release, or reuse a signed package. Both required checks and all App signing, extraction, and archive validation stay as they are.

## Reproduce

Use a read-authorized GitHub CLI to retrieve existing Git objects, workflow/job metadata and job logs. No new workflow is run. To keep receipts for subsequent offline replay, first use an empty directory for `--cache` and then add `--offline` to the same command.

~~~sh
python3 Tools/ci_test_reuse_report.py \
  --pairs docs/development/ci-test-reuse-receipts-2026-12-21.json
python3 Tools/ci_test_reuse_report.py mac 2048 50790173293 50794706954
python3 tests/dev/test_ci_test_reuse_report.py
~~~

The ledger totals assigned main **test-job** seconds once per job, not elapsed workflow time or queue time. It prints a reason for each rejected pair. Missing, expired, or unparsable evidence is **incomplete**, not equivalent (exit 2); a rejected single-pair report exits 1. A batch with decisive matches and rejections still reports successfully. The manual controls are outside CI test discovery.

## Dec 21 observed receipts

| PR | macOS PR / main | Equivalent receipts | Assigned main test time |
| --- | --- | ---: | ---: |
| #2044 | [50747279546](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50747279546) / [50749368711](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50749368711) | 46 entries, 370 watchdog receipts | 27m48s |
| #1966 | [50762964617](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50762964617) / [50766178611](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50766178611) | 46 entries, 370 watchdog receipts | 31m34s |
| #2048 | [50790173293](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50790173293) / [50794706954](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50794706954) | 61 entries, 371 watchdog receipts | 42m00s |
| #2049 | [50784751933](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50784751933) / [50789776035](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50789776035) | 61 entries, 371 watchdog receipts | 41m24s |

These are **142m46s of actual duplicated macOS test runner use**, not measured savings. #2047 has the same named macOS test lanes, but its PR checkout was based on `fcc7adf8` while the eventual squash was based on `61557533`; their trees differ. The four Linux pairs are rejected because main actually ran in full mode (`MGT_CI_FULL=1`), unlike the PR runs. No Linux, App or diagnostic time is credited.

Only #2044 and #1966 belong to the separate 05:50–09:55 UTC event-weighted sample: 59m22s × 30/8 = **222.625 runner-minutes** of matched macOS work. Deducting all of that on paper would take the sample from 2,898.025 to 2,675.40 minutes (69.14% of the published 3,869.75-minute baseline, still above the 967.44-minute goal). This is a bounded hypothetical, not a change to measured CI cost, and the later pairs do not enter that calculation.

## What the report checks

- The same repository and workflow, completed green original attempts, an actual merged PR targeting main, and a green prior required check **before** GitHub's recorded merge time, not later workflow creation. The API must not associate the run with a different PR; the scope and each lane must show the requested PR's Actions checkout merge ref and actual SHA. The checked PR merge commit must use the eventual squash's prior main base, and both checked trees must match.
- Matching executed matrix lanes from the job API, hosted runner image/toolchain/mode from the logs, and each scope's complete start/pass set and planned count. Scopes seen in test output must exhaust the actual scheduled matrix environment, so the same omission on both sides does not qualify. Native watchdog starts and terminal receipts must match by identity and count in each lane. The resulting receipts are compared with only elapsed durations omitted; identities, budgets, wrapper steps, native completion markers and return codes (including expected nonzero exits) remain.
- Only test matrix jobs are counted. Signing, package checks, upload, gate aggregates, and diagnostics cannot gain credit. A rejected pair provides no estimate.

The report compares **two completed runs**. It does not attest or forecast the intended plan of a not-yet-run main checkout. Before any scheduling change, an independent trusted workflow would need to reconstruct that planned work and obtain verifiable prior results, with invalid, missing, canceled, or stale work still executing normally. This report isn't that authority.
