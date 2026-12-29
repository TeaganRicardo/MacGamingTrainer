# CI occupancy verification

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770)
requires no more than a quarter of the historical runner occupancy:
3,869.75 runner-minutes for 30 main pushes and 54 PR runs, with a
967.4375-minute target. [#2332](https://github.com/TeaganRicardo/MacGamingTrainer/issues/2332)
changes what a full Core verification needs; a full-repository run is a
separate route.

Use the opt-in reader; it does not start or change CI.

```sh
# Existing exact run IDs, including failed/cancelled attempts when applicable.
python3 Tools/ci_occupancy.py --runs 52341518566 52341518595 52341518688
# A closed UTC event window, saved once so the calculation can be replayed.
python3 Tools/ci_occupancy.py --window 'START..END' --capture cohort.json
python3 Tools/ci_occupancy.py --input cohort.json
```

Use an authenticated, read-only GitHub CLI session. A cohort includes every
attempt of a completed workflow; the ledger deduplicates carry-forward jobs
by name, runner, start and end. It sums elapsed time on assigned runners,
including executed portions of failed and cancelled jobs and reruns. Scope and
aggregate check jobs are reported separately, not silently included in the
historical substantive denominator. The workflow wall interval is not runner
occupancy and includes waiting between jobs; compare wall time only on
matching routes and distinguish reruns. Explicit run samples never establish
a normalized event-mix result. A closed window with both main and PR
observations normalizes each workflow separately to 30 and 54 runs, including
Preview as additional real work where present; manual/scheduled work is
reported separately by explicit ID. The denominator and target remain fixed.

## Retained baseline

These are actual completed, assigned jobs from the old route on
`65a5e5e98ac3107d5bb37b9656e95b7bcad9ed52` and its matching PR.
The reader was executed against all six runs, including all recorded attempts
(all had a single attempt).

| Run | Substantive seconds | Coordination seconds | Workflow wall seconds |
| --- | ---: | ---: | ---: |
| [Main macOS 52341518566](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52341518566) | 1,478 | 91 | 658 |
| [Main portable 52341518595](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52341518595) | 1,343 | 137 | 750 |
| [Main Preview 52341518688](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52341518688) | 84 | 29 | 151 |
| [PR macOS 52338685722](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52338685722) | 1,491 | 129 | 693 |
| [Scheduled macOS 52505202345](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52505202345) | 1,555 | 37 | 725 |
| [Scheduled Preview 52504580108](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/52504580108) | 73 | 25 | 131 |

The main trio used **2,905s (48m25s)** of substantive time and 257s
coordination. Scheduled Mac plus Preview used **1,628s (27m08s)** on the
unchanged main SHA. Neither is a new-route saving estimate.

For a #2332 comparison, group private Core, one Pack and genuine shared SDK
changes separately. Pair matching source trees, runner/toolchain and cache
conditions when possible; retain at least three observations per route where
practical, and record cold and warm compile counts alongside each job's
occupancy. A Core scope's serial foreground and concurrent offline slot
durations cannot be blindly added. Removing an offline check behind longer
foreground work may not save runner time at all.

An excluded Pack's old full build/mount/owner work is a **gross** removed
work estimate. Deduct the replacement compatibility cost before calling it
net savings. A route replay shows which tests and artifacts would be selected,
not how much actual runner work they will consume. Moving or parallelizing
the same work is not a reduction. Keep #1770 open until the matched event
window, not just a green full run or discovery count, meets the historical
target.

## Local fixture consolidation check

A controlled portable check on the same Linux executor and Swift 6.2.3
used independent checkouts of `65a5e5e` and the consolidation change.
The source build recipes retained both real platform-specific fixture runner
paths; no macOS result is inferred from these timings.

| Entry | Baseline | Consolidated |
| --- | ---: | ---: |
| Existing Core SwiftPM suite | 70.758s (112 cases, one skipped) | 70.092s (113 cases, one skipped) |
| Separate request-interaction + runner regression | 74.024s | 45.070s (runner regression only) |
| Combined | 144.782s | 115.162s |

Both runs passed; the request-admission case produced
`backend_request_interaction_ok` in the existing Core suite. The exact
runner's graph identity, process group, deployment floor, source snapshot,
failure sentinel and no-cache artifact receipts still pass. The old isolated
Swift 6 strict compilation graph is also exercised by the unchanged
portable Host lifecycle entry. The portable numeric editor uses synthetic
SwiftUI and therefore runs once on Linux; its missing-declaration failures
still reject both call forms. Native AppKit numeric journeys remain
scheduled on macOS.

This is one local comparison (~29.6s, 20.5% reduction for these two entries),
not a hosted runner occupancy result. The candidate hosted routes still
need actual cold/warm comparisons before making an overall savings claim.

### Independent verification and actual merged trees

Core-full runs exercise the Core contracts and actual Core product once.
Presentation-only changes add a fixed representative corpus of published Packs;
the consumer interface, installer, lifecycle and migration surfaces require the
whole pinned supported corpus (bounded co-install cohorts). They do not build
unchanged Pack producers. A changed Pack still builds its exact signed
candidate, runs its owner journey, and proves admission by the pinned shipped
Core. Core release can use the existing Build 2 workflow's `core-release`
dispatch to produce an exact Core artifact and the broad compatibility receipt
without compiling every unchanged Pack. Explicit full/manual repository
verification remains available.

Routine main pushes retain independent scoped verification. A PR head or its
successful required checks alone are not proof of its eventual merged tree:
the earlier #2203 sample found five of thirteen prospective and merged trees
differed. Even an identical tree does not prove the new source revision has
an accepted exact release artifact. There is no cross-SHA result-reuse ledger
in this change. Only a future direct, exact-tree/scope/environment proof could
justify removing repeated tests; forced and otherwise unverified merges must
still execute the scoped main checks. Do not count hypothetical same-tree
reuse or avoided scheduled work as an observed runner-time saving.
