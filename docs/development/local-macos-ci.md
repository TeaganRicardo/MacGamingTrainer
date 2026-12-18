# Local Mac CI capacity

[#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) treats the dedicated Mac as a normal CI executor, not a diagnostic-only path. The first pilot measures existing work on macOS/Xcode 27.3 without changing the required `build` check, hosted routing, or release delivery.

## Run the first comparison

Dispatch **Local Mac CI pilot** from `main` with the exact reviewed `main` SHA and lane `package`. An owner PR limited to the existing trusted Hades change class can be measured as well: use the PR number and its current synthetic merge SHA, not its branch tip. The authorizer checks the same-repository owner, base, exact merge SHA and both sides of any rename before assigning the Mac. It does not check out candidate code. The pilot consumes the existing `MGT_TRUSTED_MAC_RUNNER` opt-in for this public repository; it adds no runner settings or permanent PR input.

Run `reference-worker` separately for the first normal test sample. It uses the existing offline Reference Swift worker and synthetic Host peers; it does not connect to games or open real saves. `package` builds the unified App, verifies the extracted ZIP including strict signature and packaged offline worker hello, and records its SHA-256 without uploading a release. It uses the normal atomic App publication, including the [permission preservation in #1759](https://github.com/TeaganRicardo/MacGamingTrainer/pull/1759) (the fix identified in #1758). Do not modify the runner umask to make a comparison pass.

[The first Reference sample](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50045582874/job/154278684857) passed at `8b0866bdbda8d5773800eaccc876509440eb4584` on runner 22 (`mgt-mac-ci`, arm64, macOS 27.0.1, Xcode 27.3 build 27C47, SDK 27.3). Dispatch to Mac job start was 11 s; the Reference step took 31 s and emitted `reference_swift_worker_ok`. Lua and unified packaging were skipped. There is no same-SHA hosted sample, package result, or automatic routing result in this receipt.

Record exact SHA, runner, OS, Xcode, SDK, per-lane execution time and GitHub job pickup delay (job creation or eligibility to start). Compare with the same job on hosted at the same SHA during the pilot, with cache state identified. A repeatable local pass must actually run the test or extraction, not merely validate Xcode. Report observed outcomes separately from estimated queue savings. A missing sample keeps the existing hosted gate in charge.

## Extend to normal routing

| Planned job | Local equivalent | Hosted behavior |
| --- | --- | --- |
| Routine macOS test scope and shard | Exact same tracked test list and fixture watchdog on local 27.3; emit actual platform and each result | Execute the existing job only if not claimed or unsuitable for the local environment |
| Unified build and per-module diagnostic builds | Existing build and verification recipe, with the actual linked SDK; preserve each planned output | Keep normal host recipes as capacity fallback |
| PR package | Verify strict signature, layout and worker hello on a fresh extraction; attach the same verified ZIP bytes when the workflow requires an artifact | Keep package verification and artifact obligation identical |
| Release and explicit minimum-OS check | Not eligible | Preserve existing release and minimum-OS verification |

The offline contract in `Tools/ci_macos_overflow.py` models `offer`, `assign` and `require`. The `--profile reference-worker` option restricts local offers to `tests/test_reference_swift_worker.py` even if other job kinds are enabled in the request. A trusted wrapper applies the same profile to all three operations. Before GO, send the original hosted inventory if the local worker does not claim. After GO, run the Reference slice and the disjoint hosted remainder, and require both receipts. No production workflow calls this contract yet; the manual pilot does not dispatch overflow jobs or replace required checks. The whole-shard route below is separate from this contract.

### First lane in normal routing: one test shard per owner PR

Build 2's `claim_tests` job offers one planned macOS test shard of an eligible owner PR (an owner-authored same-repository PR to `main`, attempt 1, of any size, `.github` and workflow changes included) to the Mac for 60 seconds through `.github/workflows/macos-local-tests.yml`, which only runs from `main`. It prefers a module shard over core. A claimed shard runs `Tools/run_macos_checks.sh --scope … --shard …` locally and leaves the hosted `tests` matrix; `build` requires the local outcome and checks that every planned shard ran exactly once. An unclaimed shard runs hosted. After a GO, a local failure stays failed: use **Re-run all jobs** (attempt 2 is never offered) to send everything hosted, because re-running only failed jobs re-reads the same local result.

#### Re-runs

Claims happen only in attempt 1; no re-run ever dispatches Mac work. **Re-run failed jobs** keeps attempt 1's successful jobs and their outputs, but GitHub reports a kept job to `needs` as `skipped` when its `if:` is false in the new attempt, which is true of `claim_local`, `claim_tests` (both require `github.run_attempt == 1`) and of the result jobs gated on them. So on attempt 2 or later `build` does not trust those results: for a unit the Mac claimed in attempt 1 it reads attempt 1's jobs from the API (the claim and result jobs must have concluded `success`) and the recorded child run (`workflow_dispatch` of the expected workflow on `main`, attempt 1, completed `success`, titled for this Build 2 run, its claim job on `mgt-mac-ci` with the required steps successful). Hosted units must pass in the current attempt as usual. Anything missing, failed or unreadable fails the gate; a failed local unit then needs **Re-run all jobs**, which runs the whole plan hosted. A hosted build that a failed-only re-run happens to start besides a verified local build must pass too.

### Build lane: the planned App or one diagnostic App per owner PR

With the same eligibility, and only when the run uploads nothing (no `full-ci` label, so `MGT_CI_FULL` is `0`), `claim_local` offers the PR's planned build to the Mac for 60 seconds through `.github/workflows/macos-native-diagnostic.yml` (workflow **Native build**, job **Claim native build**), which only runs from `main`. The planned build is either the unified App with every product diagnostic (`row` `app`) or one standalone diagnostic App for any product module in `app.json` (`row` = the module id, for example `deadcells`). The parent accepts the PR's scope plan only in that shape, with ids matching `^[a-z][a-z0-9_]{0,39}$`, and passes `row` and the comma-separated `diagnostics` list through the dispatch inputs and the GO artifact. Before claiming, the child independently re-verifies the parent run, the PR, the exact merge SHA, the merge base, and that `row`/`diagnostics` match the `app.json` modules of the merge commit, read as data through the API. It checks out nothing before the GO.

A claimed build runs the hosted recipe on the Mac: `./build.sh --all` and `verify_module_build.py all --archive … --linked-sdk 27.3 --probe-local-swift-workers` for an App build, then `./build.sh <id>` and `verify_module_build.py <id> --linked-sdk 27.3` for each planned diagnostic. The child requires Xcode 27.3 and records `xcodebuild -version`, the SDK and the required linked SDK in its step summary; the `build` gate log states whether the build ran locally with Xcode 27.3 or hosted with Xcode 27.2. The verified ZIP stays on the Mac: the child uploads no build output, and the uploaded `MacGamingTrainer-<sha>` artifact, `main` pushes, `workflow_dispatch` and releases are always built hosted with Xcode 27.2.

The build has priority on the runner: `claim_tests` waits for `claim_local` and offers a test shard only when no build was claimed, so the Mac is never offered a shard it cannot pick up. `build` requires the claimed build's real outcome and that the hosted `app` and `diagnostics` jobs were skipped; an unclaimed build runs hosted. After a GO a local failure stays failed (no hidden hosted retry); **Re-run all jobs** (attempt 2) builds everything hosted.

Preserve **whole planned job coverage** (exact SHA, kind, scope/shard or package selection). Only a confirmed GO may split a mixed shard into an approved local slice and its disjoint hosted remainder. Each uses `Tools/run_macos_checks.sh --exact MANIFEST` after normal scope and shard selection. Both exact results are mandatory; without GO the original hosted inventory stays intact. Keep specific native fixtures hosted until their runner assumptions are understood; a 27.3 success is accepted for routine work without a duplicate hosted macOS 26 run. This does not change the shipped minimum or compensate for a release check missing on macOS 26.

Keep job authorization and result acceptance in trusted code outside the PR. Same-repo owner PRs flow automatically, including PRs over GitHub's 300-file listing limit and PRs that change workflows or composite actions: that code runs on the Mac as the owner's own. Forks, other authors, `main` pushes, re-run attempts and ambiguous inputs stay hosted. The children still run only from `main`, so a PR's edits to them take effect only after merge. A runner label is not an access boundary in a public repository: before expanding automatic routing, verify access is restricted to the trusted workflow or use an isolated host/broker that cannot receive arbitrary PR workflow jobs. See [GitHub's self-hosted runner guidance](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners). Use a dedicated build account and never put release signing credentials on this executor.

Reuse the claim-then-GO handshake for each exact job; do not let an ordinary PR enqueue self-hosted work directly. Reserve a bounded pickup window on an idle slot. If the Mac has not claimed, cancel the offer and execute that job hosted. After a claim but before authorization, no checkout or build may start; ambiguous authorization must not start two copies. After a confirmed GO, a local failure, cancellation or missing receipt stays a failed required check, not a hidden hosted retry. A manual rerun may explicitly send failed jobs to hosted, just as the existing attempt-1 route does. Reject stale attempts, mismatched job inventories, skipped planned jobs and unverifiable artifacts; surface actual execution on the final gate.

Promote one lane only after successful measured local and hosted controls plus dry comparisons of busy/missing runner, wrong SHA, superseded attempt, and failed build/test. Do not change the required job names. Track capacity savings and semantic coverage separately from the reduced test-entry count.

## More runners on the same Mac

The Mac can run up to three runner instances: `mgt-mac-ci` (id 22, label `mgt-local-xcode-27-3`) plus `mgt-mac-ci-2` and `mgt-mac-ci-3`, each with a single label of its own, `mgt-local-mac-2` / `mgt-local-mac-3`, and no default labels. Only Build 2's race targets those labels: a worker's slot fixes its label and the one runner it accepts, and slot 2 or 3 is used only when the repository variable `MGT_LOCAL_RUNNER_N_ID` holds that runner's id and the merge commit has the window lock below (see **Runner slots** in the race design). Every other workflow targets `mgt-local-xcode-27-3` or hosted labels, so an extra instance never takes a job before the window lock exists. This section covers the Mac side.

### What the instances share, and the window lock

All instances run as the hidden user `_mgtci` from LaunchDaemons in the system domain, with no login (Aqua) session: windows that tests create never appear on the owner's screen. They share one window server connection policy, accessibility and focus state, and one process table, in which the Host finds game processes system-wide by name (`Sources/Backend/State/BackendTargetProbe.swift`), so two fixture "games" with the same name at once would make discovery ambiguous. Builds and caches are safe to share: `Tools/run_macos_checks.sh` gives every lane a private `HOME` and `TMPDIR`, the Swift library cache lives under each runner's `RUNNER_TEMP` and locks entries with `flock`, the pinned Python runtime download is written atomically, and nothing uses Xcode DerivedData or simulators.

So `Tools/run_macos_checks.sh` runs each macOS test that may open windows under a machine-wide lock, `Tools/ci_runner/window_lock.py`, one test at a time across all instances; checkout, setup, builds and tests that declare `MGT_MACOS_WINDOWS = 'none'` run in parallel. A test may declare that only if it, and everything it starts, opens no window, panel or menu, activates no app, needs no focus and starts no fixture game process that the Host discovers by name. Undeclared tests take the lock, so today every test does; declaring tests is how parallel test time is gained.

- Lock file: `/private/var/mgt-ci/locks/macos-window.lock` (directory mode 700, owned by `_mgtci`; every instance runs as that user). Override with `MGT_MAC_LOCK_DIR`; `MGT_MAC_WINDOW_LOCK=0` turns it off. It is active only on a self-hosted macOS runner (or when `MGT_MAC_LOCK_DIR` is set); hosted runners and developer machines skip it.
- It is a kernel `flock`: a holder that exits or is killed (job cancelled, runner restarted) releases it at once, so it never goes stale. A holder that is alive but stuck stops its own test after `MGT_MAC_LOCK_MAX_HOLD_SECONDS` (default 2400, below the 45-minute job timeout) and fails it.
- A waiter logs who holds it every minute and gives up after `MGT_MAC_LOCK_WAIT_SECONDS` (default 1800), failing that test with exit 75. If the lock cannot be opened, the window test does not run and the job reports exit 73.
- `python3 Tools/ci_runner/window_lock.py status` (as `_mgtci`) shows the holder.

### Add or remove instances (owner, with sudo)

`Tools/ci_runner/add_mac_runner.sh` reads no other repository file, so it can run from a checkout or from a copy fetched at a pinned commit. With a registration token (from **Settings > Actions > Runners > New self-hosted runner**, or `gh api -X POST repos/TeaganRicardo/MacGamingTrainer/actions/runners/registration-token --jq .token`; valid one hour):

```sh
gh api -X POST repos/TeaganRicardo/MacGamingTrainer/actions/runners/registration-token --jq .token |
  sudo bash Tools/ci_runner/add_mac_runner.sh 2 --allow-debugging
gh variable set MGT_LOCAL_RUNNER_2_ID -R TeaganRicardo/MacGamingTrainer --body \
  "$(gh api repos/TeaganRicardo/MacGamingTrainer/actions/runners --jq '.runners[] | select(.name == "mgt-mac-ci-2") | .id')"
```

The token comes from `MGT_RUNNER_TOKEN` if exported, else one line of standard input when that is not a terminal (as above), else a hidden prompt. It is never a command-line argument and never written to disk; anything that does not look like a token stops the script before it changes anything. For each instance N the script refuses if `/private/var/mgt-ci/runner-N`, `/Library/LaunchDaemons/com.mgt.actions.macos.N.plist` or `/private/var/log/mgt-ci-service-N` exists or the job is loaded (checked for every N before any change); creates the shared lock directory `/private/var/mgt-ci/locks` if missing; copies the runner binaries from `runner-live` (no credentials, `_work`, `_diag`, logs or self-update backups `bin.*`/`externals.*` unless `bin` links to one); registers `mgt-mac-ci-N` with `--labels mgt-local-mac-N --no-default-labels`; writes the LaunchDaemon from the existing `com.mgt.actions.macos.plist`, changing only its label, paths and `TMPDIR`; and **starts** it (`--no-start` leaves it installed but disabled). It idles until the variable and the window lock let Build 2 use it. It never changes `runner-live` or `com.mgt.actions.macos`. Stop and start again with:

```sh
sudo bash Tools/ci_runner/add_mac_runner.sh --stop 2
sudo bash Tools/ci_runner/add_mac_runner.sh --start 2
```

Undo:

```sh
sudo bash Tools/ci_runner/add_mac_runner.sh --remove 2
gh variable delete MGT_LOCAL_RUNNER_2_ID -R TeaganRicardo/MacGamingTrainer
```

`--remove` stops and deletes the LaunchDaemon, unregisters the runner with a removal token read the same way as the registration token (`gh api -X POST repos/TeaganRicardo/MacGamingTrainer/actions/runners/remove-token --jq .token | sudo bash ... --remove 2`; an empty token skips this, then delete it on the runner's page on GitHub), and deletes `runner-N` and its log folder. Without the variable, Build 2 stops using slot N at once, even while the instance still runs.

### Debugging permission for LLDB tests

The Hades II tests run LLDB against their own fixture processes. A LaunchDaemon job has no login session in which macOS could ask for permission, so they fail with "non-interactive debug session, cannot get permission to debug processes" unless developer mode is on and the runner user is in the `_developer` group (DevToolsSecurity(8)). `--allow-debugging` (alone, or with the runners to add) does both, idempotently, and prints what it changed:

- `DevToolsSecurity -enable` if `DevToolsSecurity -status` is not already enabled. Undo: `sudo DevToolsSecurity -disable` (only if the script turned it on).
- `dseditgroup -o edit -a _mgtci -t user _developer` if `_mgtci` is not already a member. Undo: `sudo dseditgroup -o edit -d _mgtci -t user _developer`.

A daemon gets the group when it starts, so instances added in the same run have it. A runner that is already running gets it at its next restart; the script never restarts one mid-job. `sudo bash Tools/ci_runner/add_mac_runner.sh --restart-idle 1` restarts `mgt-mac-ci` (or `2`, `3`) only if no `Runner.Worker` runs under its daemon, and otherwise says to try again later.

### How many

The Mac is an M1 Max with 10 cores (8 performance, 2 efficiency), 32 GB of memory and about 1.2 TB free. Swift builds use most performance cores, and today every test takes the window lock, so a second instance mostly overlaps one job's build and setup with another's tests. Start with two (`mgt-mac-ci` and `mgt-mac-ci-2`); add a third once tests declare `MGT_MACOS_WINDOWS = 'none'` and the measured wait on the lock is low.
