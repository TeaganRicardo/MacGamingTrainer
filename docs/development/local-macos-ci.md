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

The offline contract in `Tools/ci_macos_overflow.py` models `offer`, `assign` and `require`. No production workflow calls it yet. The manual pilot does not dispatch overflow jobs or replace required checks.

### First lane in normal routing: one test shard per owner PR

Build 2's `claim_tests` job offers one planned macOS test shard of an eligible owner PR (the same owner-PR eligibility as the Hades diagnostic route, without its Hades-only plan; any size, `.github` and workflow changes included) to the Mac for 60 seconds through `.github/workflows/macos-local-tests.yml`, which only runs from `main`. It prefers a module shard over core. A claimed shard runs `Tools/run_macos_checks.sh --scope … --shard …` locally and leaves the hosted `tests` matrix; `build` requires the local outcome and checks that every planned shard ran exactly once. An unclaimed shard runs hosted. After a GO, a local failure stays failed: use **Re-run all jobs** (attempt 2 is never offered) to send everything hosted, because re-running only failed jobs re-reads the same local result. App and diagnostic builds stay hosted.

Preserve **whole planned job coverage** (exact SHA, kind, scope/shard or package selection). Only a confirmed GO may split a mixed shard into an approved local slice and its disjoint hosted remainder. Each uses `Tools/run_macos_checks.sh --exact MANIFEST` after normal scope and shard selection. Both exact results are mandatory; without GO the original hosted inventory stays intact. Keep specific native fixtures hosted until their runner assumptions are understood; a 27.3 success is accepted for routine work without a duplicate hosted macOS 26 run. This does not change the shipped minimum or compensate for a release check missing on macOS 26.

Keep job authorization and result acceptance in trusted code outside the PR. Same-repo owner PRs flow automatically, including PRs over GitHub's 300-file listing limit and PRs that change workflows or composite actions: that code runs on the Mac as the owner's own. Forks, other authors, `main` pushes, re-run attempts and ambiguous inputs stay hosted. The children still run only from `main`, so a PR's edits to them take effect only after merge. A runner label is not an access boundary in a public repository: before expanding automatic routing, verify access is restricted to the trusted workflow or use an isolated host/broker that cannot receive arbitrary PR workflow jobs. See [GitHub's self-hosted runner guidance](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners). Use a dedicated build account and never put release signing credentials on this executor.

Reuse the claim-then-GO handshake for each exact job; do not let an ordinary PR enqueue self-hosted work directly. Reserve a bounded pickup window on an idle slot. If the Mac has not claimed, cancel the offer and execute that job hosted. After a claim but before authorization, no checkout or build may start; ambiguous authorization must not start two copies. After a confirmed GO, a local failure, cancellation or missing receipt stays a failed required check, not a hidden hosted retry. A manual rerun may explicitly send failed jobs to hosted, just as the existing attempt-1 route does. Reject stale attempts, mismatched job inventories, skipped planned jobs and unverifiable artifacts; surface actual execution on the final gate.

Promote one lane only after successful measured local and hosted controls plus dry comparisons of busy/missing runner, wrong SHA, superseded attempt, and failed build/test. Do not change the required job names. Track capacity savings and semantic coverage separately from the reduced test-entry count.

### Optional second runner for shards that open no windows

Tests that open windows or need focus clash when two run on one Mac, so a second runner instance on the same Mac takes only shards that open none. A test declares that with a top-level literal `MGT_MACOS_WINDOWS = 'none'`: the test and every process it starts open no window, panel or menu, activate no app and need no focus. An undeclared test may use windows. `Tools/test_platform.py --windowless-jobs` returns the planned shards whose every test (same discovery and sharding as `run_macos_checks.sh`) declares it; an empty shard or any undeclared test makes the shard ineligible. **No current shard qualifies**: every scope has AppKit/window tests and no test declares the marker yet, so today the second runner receives nothing until tests are declared (or split into their own shard).

When the repository variable `MGT_LOCAL_RUNNER_2_ID` holds the second runner's id, `claim_tests` offers, in the same 60-second window, one windowless shard to `mgt-mac-ci-2` (label `mgt-local-xcode-27-3-nowindow`) and the preferred remaining shard to `mgt-mac-ci` as before. Each offer has its own child run, nonce, GO artifact and result job (`local_tests_result_2`). The child on slot 2 checks the runner name and rechecks the shard at the exact commit before running anything. `build` requires each claimed shard's real outcome, proves the second runner's shard was windowless, and checks that local and hosted shards together are the plan, each exactly once. A local failure stays failed; attempt 2 is never offered. With the variable unset or empty, nothing changes: one offer to `mgt-mac-ci`.

Register the second runner on the Mac, under the same dedicated build account as `mgt-mac-ci`:

1. In **Settings > Actions > Runners > New self-hosted runner**, choose macOS ARM64 and copy the download commands and the registration token (valid for one hour).
2. In a new folder, separate from the first runner's:
   ```sh
   mkdir ~/actions-runner-2 && cd ~/actions-runner-2
   # download and verify the runner archive exactly as the page shows, then:
   ./config.sh --url https://github.com/TeaganRicardo/MacGamingTrainer --token <TOKEN> \
     --name mgt-mac-ci-2 --labels mgt-local-xcode-27-3-nowindow --no-default-labels \
     --work _work --unattended
   ./svc.sh install && ./svc.sh start
   ```
   `--no-default-labels` leaves out `self-hosted`, `macOS` and `ARM64`, so a job asking for those generic labels never lands on it. Its exact label means a job for `mgt-local-xcode-27-3` (which may open windows) never lands on it either.
3. Find its id: `gh api repos/TeaganRicardo/MacGamingTrainer/actions/runners --jq '.runners[] | [.id, .name, .status, ([.labels[].name] | join(","))] | @tsv'`. Check that `mgt-mac-ci-2` shows only `mgt-local-xcode-27-3-nowindow`.
4. Set the variable: `gh variable set MGT_LOCAL_RUNNER_2_ID --repo TeaganRicardo/MacGamingTrainer --body <ID>` (or **Settings > Secrets and variables > Actions > Variables**). To turn the second runner off, delete the variable; routing is then exactly the one-runner flow.

Runner groups, and restricting a group to selected workflows, exist only for organizations and enterprises ([manage access](https://github.com/github/docs/blob/main/content/actions/how-tos/manage-runners/self-hosted-runners/manage-access.md)). A runner registered to a personal account's repository has no such setting, so its label remains the only routing control; see the security note above. For a personal repository, any collaborator can create variables ([variables](https://github.com/github/docs/blob/main/data/reusables/actions/permissions-statement-secrets-variables-repository.md)); a wrong id only makes the second runner's claims fail into hosted.
