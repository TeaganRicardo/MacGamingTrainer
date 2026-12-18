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

### Normal routing: the Mac races the hosted runners for every unit

Each macOS unit of an eligible owner PR (an owner-authored same-repository PR to `main`, attempt 1, of any size, `.github` and workflow changes included, without the `full-ci` label) runs exactly once, on whichever side claims it first. A unit is the unified App with every product diagnostic (`app`), one standalone diagnostic App (`diagnostic-<module>`), or one planned test shard (`tests-<scope>-<k>of<n>`). The `race` job lists the units from the scope plan; ids match `^[a-z][a-z0-9_-]{0,59}$`.

**Claim.** A claim is a git ref, `refs/ci-claims/build2/<run id>-<attempt>/<unit>`, created with `POST /git/refs`. GitHub creates a ref atomically and answers 422 when it already exists, so exactly one side wins. The ref points at a parentless commit (with the merge commit's tree) whose message records the side, run and job that claimed it; the claimant reads the ref back when the answer is unclear, and a claim it cannot confirm either way fails closed. Claims are never pushed branches or tags, so they trigger no workflow.

**Hosted twins.** For every unit, `race_app`, `race_diagnostics` or `race_tests` starts the normal hosted job (same runner image, Xcode 27.2, same steps). Its first step claims the unit before checkout. A twin that loses does no work and ends green within seconds of getting a runner; the twin that wins runs the hosted recipe. The normal hosted `app`, `diagnostics` and `tests` jobs are skipped while racing.

**Mac workers.** `offer_mac` dispatches one worker per trusted runner slot (up to three, and no more than the units; see **Runner slots** below) through `.github/workflows/macos-local-tests.yml`, which only runs from `main`, and immediately uploads a GO artifact naming the dispatched worker runs, their nonces, the exact merge SHA, a two-hour deadline and the units. Each worker independently re-verifies the parent run, the PR, the exact merge SHA and the merge base; checks it is on exactly its slot's runner (id, name and label) through GitHub's record of its own job; accepts only the exact GO; and keeps only build units that match the `app.json` modules of the merge commit, read as data. It checks out nothing before all of that. If hosted twins already hold every unit, it stops without setup. Otherwise it requires Xcode 27.3, checks out the merge commit and claims units one at a time (builds first, then module shards, then core), running each with the hosted recipe on a clean checkout: `./build.sh --all` and `verify_module_build.py all --archive … --linked-sdk 27.3 --probe-local-swift-workers` plus each planned diagnostic for `app`; `./build.sh <id>` and `verify_module_build.py <id> --linked-sdk 27.3` for a diagnostic; `Tools/run_macos_checks.sh --scope … --shard …` for tests. After a failure it claims nothing more, so a broken Mac cannot take the remaining units; it also stops when the parent run ends. The verified ZIP stays on the Mac; the uploaded `MacGamingTrainer-<sha>` artifact, `main` pushes, `workflow_dispatch` and releases are always built hosted with Xcode 27.2.

**Runner slots.** A worker's number is its slot, and the slot fixes the runner label it targets and the one runner it accepts: slot 1 is `mgt-mac-ci` (id 22, label `mgt-local-xcode-27-3`); slot 2 or 3 is `mgt-mac-ci-N` with the single label `mgt-local-mac-N` and the id in the repository variable `MGT_LOCAL_RUNNER_N_ID` (`MGT_TRUSTED_RUNNERS_JQ`). An extra slot counts only when that variable is a plain id and the merge commit has the machine-wide window lock: `Tools/ci_runner/window_lock.py` holds a `flock` and `Tools/run_macos_checks.sh` calls it (`MGT_WINDOW_LOCK_JQ`, read through the contents API). `offer_mac` checks this before dispatching and reports it as its `window_lock` output, from which the gate and `rerun_plan` rebuild the same slots; the worker's `authorize` job checks it again. Without both, only slot 1 is used, exactly as with one runner. Nothing else targets an `mgt-local-mac-N` label, so an extra runner registered with `Tools/ci_runner/add_mac_runner.sh` idles until then and starts taking work with no further step once this workflow and the window lock are on `main`, in either order.

**Gate.** `build` never waits for a twin job (a losing twin may still sit in the hosted queue). It polls the claims and the winners' real jobs instead: a unit passes only when its claim record belongs to this run and unit and its winner succeeded, either the twin named `race <unit>` with its work step green, or a worker run that this run dispatched, from `main`, whose **Local macOS worker** job and **Run claimed units** step succeeded on a trusted runner with the Xcode 27.3 label. A unit nobody claimed, or claimed by a winner that failed, was cancelled or died, fails the gate with the unit named; `build` never passes with an unclaimed unit. The step summary lists every unit with where it ran. If the GitHub API cannot be read for about ten minutes, the gate fails rather than pass anything.

**Re-runs.** No re-run ever races or dispatches Mac work. **Re-run all jobs** re-runs `race` as skipped, without outputs, so every unit runs hosted without claims, as for a fork. **Re-run failed jobs** keeps the first attempt's successful jobs and their outputs; GitHub re-evaluates the rest, and a kept job whose `if:` is now false (every race job requires `github.run_attempt == 1`) reads as `skipped` in `needs`. So `rerun_plan` (attempt 2 or later, only while `race`'s kept outputs say the run raced) judges every unit from attempt 1's records with the same `MGT_RACE_GATE_JQ` the gate used: the claim refs if they still exist, otherwise the claim commits that attempt 1's gate logged as `MGT_RACE_CLAIMS {unit: sha}` (`race_cleanup` deletes the refs), read again by SHA, together with attempt 1's twin jobs and the dispatched Mac worker runs. A unit is kept only when its winner verifiably succeeded; every other unit (failed, cancelled, never claimed, still running, or with an unreadable record) runs hosted in the new attempt through the normal `app`, `diagnostics` and `tests` jobs, and with no record at all the whole plan runs hosted. `build` then requires that the kept units and the hosted remainder cover the plan exactly once and that the remainder passed. Unreadable attempt-1 jobs fail `rerun_plan` (re-run it); without a successful `rerun_plan` nothing runs hosted and `build` fails with a pointer to **Re-run all jobs**. This relies on GitHub re-evaluating jobs that were skipped in attempt 1 (as the job records of partial re-runs show); if it did not, the gate would still fail closed.

**Cleanup.** `race_cleanup` runs after the gate. It creates the marker ref `refs/ci-claims/build2/<run id>-<attempt>-closed` (workers check it before every claim), cancels worker runs that never started, deletes the run's claim refs and then the marker. It is best effort and never affects `build`; a cancelled run can leave a few refs behind, which hold no code and can be deleted at any time.

The hosted twins and the Mac workers hold a `contents: write` token to create claim refs. Only owner PRs from this repository race, and their code is the owner's own; forks, other authors and re-run attempts never get the race jobs.

Preserve **whole planned job coverage** (exact SHA, kind, scope/shard or package selection). Only a confirmed GO may split a mixed shard into an approved local slice and its disjoint hosted remainder. Each uses `Tools/run_macos_checks.sh --exact MANIFEST` after normal scope and shard selection. Both exact results are mandatory; without GO the original hosted inventory stays intact. Keep specific native fixtures hosted until their runner assumptions are understood; a 27.3 success is accepted for routine work without a duplicate hosted macOS 26 run. This does not change the shipped minimum or compensate for a release check missing on macOS 26.

Keep job authorization and result acceptance in trusted code outside the PR. Same-repo owner PRs flow automatically, including PRs over GitHub's 300-file listing limit and PRs that change workflows or composite actions: that code runs on the Mac as the owner's own. Forks, other authors, `main` pushes, `full-ci`, re-run attempts and ambiguous inputs stay hosted. The worker still runs only from `main`, so a PR's edits to it take effect only after merge. A runner label is not an access boundary in a public repository: before expanding automatic routing, verify access is restricted to the trusted workflow or use an isolated host/broker that cannot receive arbitrary PR workflow jobs. See [GitHub's self-hosted runner guidance](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners). Use a dedicated build account and never put release signing credentials on this executor.

Keep the claim-then-GO handshake for every unit; do not let an ordinary PR enqueue self-hosted work directly. After a claim, exactly one side runs the unit and its result is final for the attempt: a local failure, cancellation or missing receipt stays a failed required check, not a hidden hosted retry, and ambiguous claims must not start two copies. A manual **Re-run all jobs** sends every unit hosted; **Re-run failed jobs** keeps only units whose winner verifiably passed and runs the rest hosted. Reject stale attempts, mismatched unit inventories, skipped planned units and unverifiable winners; surface actual execution on the final gate.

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
