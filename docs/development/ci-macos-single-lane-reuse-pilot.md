# Default-off macOS receipt reuse pilot

This is an isolated candidate for the `tests (core+dave_the_diver+hades2)` test body only. The workflow adds only a report-only pre-test witness to the existing hosted target lane. Its original test command, required gates, test entrypoints, other lanes, packaging, signing and extracted-package checks are unchanged. No production step calls the admission wrapper or sets its opt-in.

## What can authorize the one test body

The wrapper defaults to the supplied existing test command. The hosted admission uses Python 3.15 on macOS for non-reaping process status and cleans its entire proof process group before returning; older macOS Python without waitid runs the original command. In an explicitly enabled hosted job, it requires a first, scoped `push` to `main`, a clean checkout of the sole new commit with the exact event parent, and one same-repository PR linked to that squash. Its uniquely identified original PR run must be green; both the aggregate gate and selected job must map to independent successful GitHub Actions check records. The gate must have completed before the recorded merge. The job's actual PR checkout ref and two parents must match, and its Git tree must be identical to the present checkout.

The verifier independently checks the prior test step, complete scheduled test evidence and native completion markers, bounded GitHub artifact bytes and service digest, and the selected job's exact receipt. It reconstructs the present matrix and ordered test discovery independently from the checkout, compares the actual Python/Swift/Xcode/SDK/locale and GitHub hosted image, and corroborates the Xcode build against the official runner-image Software manifest. The prior lane must also have logged both actual identities in its dedicated report-only step **before** its first test: the Xcode version/build and the Lua fingerprint (executable, linked static library, and headers). The current runner measures its own identities. If either observation fails, the normal tests still run. Observations from the present lane's future test outcomes are not evidence.

Missing, out-of-window or ambiguous proof, an unsuccessful/retried source, fork, retry/manual/full/current non-target job, live mismatch, or API failure/time limit runs the supplied original command and preserves its failure. A valid admission writes a distinct `MGT_MACOS_TEST_EXECUTION` record with `execution=reused` and the source IDs and digest; it emits no fabricated PASS or watchdog records. The ordinary lane runs `bash Tools/ci_macos_toolchain_witness.sh` before running any tests. It emits the same two markers as the historical Python emitter. The read-only verifier recognizes either exact GitHub Actions step group and rejects missing or ambiguous groups. A future activation will need the current parent available to the test job for independent plan recomputation (for example, a two-commit checkout). Give only the admission child the dedicated `MGT_MACOS_REUSE_READ_TOKEN` (with read-only GitHub evidence access); the fallback command never inherits that token. The original required job must remain authoritative, and a reused lane must not publish a fresh execution receipt or save a cache from work it did not run.

## Read-only replay

Use the Mac test branch's code files in a disposable checkout at the target main SHA (for the first sample, `45720b2681da98d1849507d78bbf3027b6374c39`). Copy only `Tools/ci_reuse_macos_lane.py` and its `Tools/dev/replay_ci_reuse_macos_lane.py` harness into that checkout. This replay reads existing GitHub metadata/logs/ZIP, using an authorized read-only GitHub CLI, and never starts or suppresses a test command:

```sh
python3 Tools/dev/test_ci_reuse_macos_lane.py
python3 Tools/dev/replay_ci_reuse_macos_lane.py 50881836728 --cache /path/to/local-evidence
# Add --offline to re-evaluate the same captured public evidence without network requests.
```

The first real replay on #2060 found PR run 50876820471, job 157037916517, artifact 17473215616: 40 entries in the selected lane. It correctly returns `fresh-required`: the historical source did not log independent Lua and Xcode identities in the pre-test witness step. Its genuine main test step took 1,318 seconds, excluding setup, packaging and artifact handling. The prototype has not skipped any production work or demonstrated savings. Archived negative controls also reject a damaged ZIP, a non-green GitHub check, a gate that finished after merge, and a different declared lane; the fallback command's exit status is unchanged.
