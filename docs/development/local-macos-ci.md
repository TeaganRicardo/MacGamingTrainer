# Local Mac CI capacity

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) treats the dedicated Mac as a normal CI executor, not a diagnostic-only path. The first pilot measures existing work on macOS/Xcode 27.3 without changing the required `build` check, hosted routing, or release delivery.

## Run the first comparison

Dispatch **Local Mac CI pilot** from `main` with the exact reviewed `main` SHA and lane `package`. An owner PR limited to the existing trusted Hades change class can be measured as well: use the PR number and its current synthetic merge SHA, not its branch tip. The authorizer checks the same-repository owner, base, exact merge SHA and both sides of any rename before assigning the Mac. It does not check out candidate code. The pilot consumes the existing `MGT_TRUSTED_MAC_RUNNER` opt-in for this public repository; it adds no runner settings or permanent PR input.

Run `reference-worker` separately for the first normal test sample. It uses the existing offline Reference Swift worker and synthetic Host peers; it does not connect to games or open real saves. `package` builds the unified App, verifies the extracted ZIP including strict signature and packaged offline worker hello, and records its SHA-256 without uploading a release. It uses the normal atomic App publication, including the [permission preservation in #1759](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1759) (the fix identified in #1758). Do not modify the runner umask to make a comparison pass.

Record exact SHA, runner, OS, Xcode, SDK, per-lane execution time and GitHub job pickup delay (job creation or eligibility to start). Compare with the same job on hosted at the same SHA during the pilot, with cache state identified. A repeatable local pass must actually run the test or extraction, not merely validate Xcode. Report observed outcomes separately from estimated queue savings. A missing sample keeps the existing hosted gate in charge.

## Extend to normal routing

| Planned job | Local equivalent | Hosted behavior |
| --- | --- | --- |
| Routine macOS test scope and shard | Exact same tracked test list and fixture watchdog on local 27.3; emit actual platform and each result | Execute the existing job only if not claimed or unsuitable for the local environment |
| Unified build and per-module diagnostic builds | Existing build and verification recipe, with the actual linked SDK; preserve each planned output | Keep normal host recipes as capacity fallback |
| PR package | Verify strict signature, layout and worker hello on a fresh extraction; attach the same verified ZIP bytes when the workflow requires an artifact | Keep package verification and artifact obligation identical |
| Release and explicit minimum-OS check | Not eligible | Preserve existing release and minimum-OS verification |

The offline contract in `Tools/ci_macos_overflow.py` models `offer`, `assign` and `require`. Build 2 uses its exact partition only for the three approved offline Hades II Save fixtures in a single planned shard; the existing hosted job keeps the disjoint remainder. A missing or unaccepted local offer keeps the full hosted shard. The manual pilot does not dispatch overflow jobs or replace required checks.

### First lane in normal routing: one test shard per owner PR

Build 2's `claim_tests` job offers one planned macOS test shard of an eligible owner PR (the same owner-PR eligibility as the Hades diagnostic route, without its Hades-only plan; any size, `.github` and workflow changes included) to the Mac for 60 seconds through `.github/workflows/macos-local-tests.yml`, which only runs from `main`. It prefers a module shard over core. A claimed shard runs `Tools/run_macos_checks.sh --scope … --shard …` locally and leaves the hosted `tests` matrix; `build` requires the local outcome and checks that every planned shard ran exactly once. An unclaimed shard runs hosted. After a GO, a local failure stays failed: use **Re-run all jobs** (attempt 2 is never offered) to send everything hosted, because re-running only failed jobs re-reads the same local result. App and diagnostic builds stay hosted.

Preserve **whole planned job coverage** (exact SHA, kind, scope/shard or package selection). Only a confirmed GO may split a mixed shard into an approved local slice and its disjoint hosted remainder. Each uses `Tools/run_macos_checks.sh --exact MANIFEST` after normal scope and shard selection. Both exact results are mandatory; without GO the original hosted inventory stays intact. Keep specific native fixtures hosted until their runner assumptions are understood; a 27.3 success is accepted for routine work without a duplicate hosted macOS 26 run. This does not change the shipped minimum or compensate for a release check missing on macOS 26.

Keep job authorization and result acceptance in trusted code outside the PR. Same-repo owner PRs flow automatically, including PRs over GitHub's 300-file listing limit and PRs that change workflows or composite actions: that code runs on the Mac as the owner's own. Forks, other authors, `main` pushes, re-run attempts and ambiguous inputs stay hosted. The children still run only from `main`, so a PR's edits to them take effect only after merge. A runner label is not an access boundary in a public repository: before expanding automatic routing, verify access is restricted to the trusted workflow or use an isolated host/broker that cannot receive arbitrary PR workflow jobs. See [GitHub's self-hosted runner guidance](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners). Use a dedicated build account and never put release signing credentials on this executor.

Reuse the claim-then-GO handshake for each exact job; do not let an ordinary PR enqueue self-hosted work directly. Reserve a bounded pickup window on an idle slot. If the Mac has not claimed, cancel the offer and execute that job hosted. After a claim but before authorization, no checkout or build may start; ambiguous authorization must not start two copies. After a confirmed GO, a local failure, cancellation or missing receipt stays a failed required check, not a hidden hosted retry. A manual rerun may explicitly send failed jobs to hosted, just as the existing attempt-1 route does. Reject stale attempts, mismatched job inventories, skipped planned jobs and unverifiable artifacts; surface actual execution on the final gate.

Promote one lane only after successful measured local and hosted controls plus dry comparisons of busy/missing runner, wrong SHA, superseded attempt, and failed build/test. Do not change the required job names. Track capacity savings and semantic coverage separately from the reduced test-entry count.
