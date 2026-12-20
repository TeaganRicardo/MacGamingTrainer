# CI occupancy ledger · 2026-12-20

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) has two targets. At [`c9bbc05b`](https://github.com/TeaganRicardo/MacGamingTrainer/commit/c9bbc05bab74687e85608b1f240327cf54a3af95), CI discovery selected **148 unique entries**: 111 Linux, 43 macOS, six shared. Scheduled macOS runs use the same discovered entries. The entrypoint target (≤150) is met. **The runner-occupancy target is not met in this sample**: 25% of the published 3,869.75 runner-min baseline is **967.44 runner-min**.

[#1835](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1835) / [#1836](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1836) superseded #1770’s “Local Mac capacity” section. Routine CI is GitHub-hosted only. The current sample contains no self-hosted execution. Neither this ledger nor the existing-run queries alter coverage, routing or signing.

## Actual occupancy and event-mix normalization

Measure from runner start to completion. Sum concurrent jobs, not workflow wall time. This table counts actual test and packaging work, including executed portions of failed/cancelled jobs and reruns. Exclude scope/aggregate jobs and time spent waiting for a runner. Windows are by run creation time (UTC); each workflow has the stated push/PR run count.

| Window | Main / PR runs | macOS main / PR min | Linux main / PR min | Total min |
| --- | ---: | ---: | ---: | ---: |
| Historical, Dec 16 15:10–Dec 17 06:50 | 30 / 54 | 1,698.35 / 1,428.08 | 362.22 / 389.22 | 3,877.87 |
| Current, Dec 20 17:20:40–21:40:52 | 28 / 59 | 310.13 / 718.35 | 193.30 / 316.03 | 1,537.82 |

Reweight the current time per main/PR run to the baseline’s 30 / 54 counts, separately for each workflow: **1,486.12 min (38.40% of the published baseline, 518.68 min above target)**. This is an event-mix estimate, not matched-duration verification. In particular, 15 current macOS main runs never received a runner, and zero-work PR runs are included. Same-method historical replay differs from the issue's published total by 8.12 min (+0.21%); the original threshold is unchanged. These windows contain no scheduled runs, so the estimate does not project nightly demand.

Across both current workflows, **58.52 min** ran on jobs whose final result was cancelled. Jobs in cancelled workflows used **85.30 min**, including previously successful jobs. Retried attempts added **1.62 min**. These are overlapping indicators, not additions to the total.

## Comparable full routes

Pair successful Linux and macOS runs by exact head SHA, event, ref, and run creation within two minutes. Require the full test scopes and a successful unified App job; no App-skipped or diagnostics-only routes. Compare the sum of assigned test and packaging time per pair. The current full suite includes Dave the Diver; historical macOS tests use a different runner image, and no match is asserted for cache warmth. This is a route-level comparison, not an isolated performance claim for one PR.

| Fully green route | Historical median | Current median | Retained |
| --- | ---: | ---: | ---: |
| Main push | 69m 53s (21 pairs) | 35m 58s (9 pairs) | 51.47% |
| Pull request | 69m 49s (8 pairs) | 34m 41s (17 pairs) | 49.68% |

For example, [`77e60387` macOS](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50680681272) took 1,683 s and [Linux](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50680681265) 467 s: **35m 50s** runner time on the same green main SHA. Its [App job](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50680681272/job/156386900617) built all four optimized workers on cache misses, signed the App, and verified it from the extracted ZIP. These job start/end times include runner setup and cleanup, not just compiler or test output timestamps.

<details>
<summary>Exact full-route receipts (macOS / Linux run IDs)</summary>

The run IDs below resolve under [GitHub Actions](https://github.com/TeaganRicardo/MacGamingTrainer/actions). The reproduction commands also accept them directly.

**Baseline main:**
`49842485783/49842485940`, `49863359137/49863359207`, `49873117533/49873117630`, `49881311415/49881311383`, `49883356256/49883356059`,
`49884847312/49884847354`, `49887657531/49887657522`, `49891122841/49891122578`, `49897998308/49897998144`, `49908003772/49908003785`,
`49909582091/49909582077`, `49909969297/49909969273`, `49910012811/49910012911`, `49911962636/49911962466`, `49972988522/49972988572`,
`49977890161/49977890019`, `49979650594/49979650694`, `49979791740/49979791737`, `49982527121/49982526999`, `49987865253/49987865153`,
`49989155554/49989155620`.

**Baseline PR:**
`49831086844/49831085870`, `49832563789/49832564024`, `49863516136/49863516127`, `49873920351/49873920435`, `49874451946/49874451983`,
`49895203492/49895203330`, `49902347345/49902347378`, `49975964768/49975964817`.

**Current main:**
`50655982262/50655982261`, `50665970083/50665970033`, `50668163389/50668163493`, `50670099896/50670099893`, `50671218778/50671218777`,
`50672880871/50672880800`, `50675089144/50675089165`, `50676668582/50676668551`, `50680681272/50680681265`.

**Current PR:**
`50661643011/50661643019`, `50664420572/50664420588`, `50665269493/50665269466`, `50666185459/50666185376`, `50668575408/50668575495`,
`50668785524/50668785552`, `50668802218/50668802254`, `50671441761/50671441794`, `50671879925/50671879943`, `50672944026/50672943944`,
`50674112100/50674112104`, `50674818093/50674818026`, `50674871322/50674871321`, `50675484331/50675484330`, `50677801258/50677801222`,
`50678716760/50678716775`, `50681426591/50681426595`.

</details>

## Queue time is separate

For assigned **hosted macOS** test or packaging jobs, measure job creation to start. This is not elapsed workflow time and does not estimate waiting for jobs that never start.

| Hosted macOS lane | Historical p50 / p90 | Current p50 / p90 |
| --- | ---: | ---: |
| Main jobs | 3h 51m 51s / 7h 48m 18s | 3m 20s / 7m 12s |
| PR jobs | 22m 14s / 1h 37m 41s | 3m 54s / 10m 54s |

## Reproduce from existing runs

Use these read-only GitHub API calls for each window, each workflow (`build2-macos.yml` and `linux-contracts.yml`) and each event (`push` and `pull_request`). Add `-f branch=main` for `push`. Use seconds from the actual job records.

```sh
repo=repos/TeaganRicardo/MacGamingTrainer
# w=workflow filename; start/end=UTC window; event=push or pull_request
gh api --method GET --paginate "$repo/actions/workflows/$w/runs" \
  -f "created=$start..$end" -f "event=$event" -F per_page=100
# run=run ID; n=each attempt from 1 through run_attempt
gh api --method GET --paginate "$repo/actions/runs/$run/attempts/$n/jobs" -F per_page=100
```

1. Count assigned, completed jobs (`runner_id`, `started_at`, `completed_at`) named `app`, `diagnostics…`, `tests (…)` or `checks (…)`. Use `runner_name` starting with `GitHub Actions` to identify hosted jobs. Include unsuccessful executed jobs. Deduplicate carry-forward records within each run on job name, runner ID, start and end (a rerun can report a different job ID for the same execution). All 342 selected run records were complete; 360 attempts were queried.
2. Sum elapsed seconds per workflow and event. Normalize by dividing each subtotal by its workflow/event run count, then multiplying by 30 (main) or 54 (PR) before adding. Keep queue seconds and time in cancelled/retried attempts separate; p90 uses the nearest rank.
3. For the route comparison, match completed green runs as described above. Scope tokens come from test job names: Core, Dead Cells, Hades and Hades II historical; those four plus Dave the Diver current. Both sets still include the independently verified unified App path. Discovery counts can be reproduced with `python3 Tools/test_platform.py linux` and `python3 Tools/test_platform.py macos` at the pinned checkout.
