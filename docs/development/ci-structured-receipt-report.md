# Corroborate structured test receipts

This is a manually run reader for the v1 report-only test artifacts in [#2052](https://github.com/TeaganRicardo/MacGamingTrainer/pull/2052). It does not acknowledge a required check, change either workflow, or use a package artifact. A rejection or an incomplete report does not alter CI. [#1770](https://github.com/TeaganRicardo/MacGamingTrainer/issues/1770) remains open.

~~~sh
# These are completed existing runs, not a new dispatch.
python3 Tools/ci_structured_receipt_report.py linux 50843139650 --pr 2052
python3 Tools/ci_structured_receipt_report.py macos 50843139745 --pr 2052
python3 tests/dev/test_ci_structured_receipt_report.py
~~~

The first command verifies the three real Linux artifacts from checks `156920410014`, `156920410032`, and `156920410123`: **113 tests**, **26 paired watchdog terminal results**, **14 terminals also visible in the normal job log**. The `macos` command intentionally rejects the actual failed run. Its successful Dead Cells/Hades job's artifact ([17456738893](https://github.com/TeaganRicardo/MacGamingTrainer/actions/runs/50843139745/artifacts/17456738893)) independently corroborates **21 tests, 126 watchdog pairs, and four checked-source native declarations**; another lane was canceled and no complete-run credit is possible. No real structured PR→main pair is claimed from this set.

Use a GitHub CLI session authorized to read the public project. Add `--cache DIRECTORY` to save the raw public receipts, or `--cache DIRECTORY --offline` to replay them without network calls. A future **already executed** eligible pair can be compared using `PLATFORM PRIOR_RUN --pr PR --main MAIN_RUN`. Missing, expired, mismatched, failed, canceled or incomplete evidence is not equivalent. The test suite includes a synthetic matching pair and rejects a missing second artifact, different per-test structured outcomes, and the same wholly omitted job on both sides; it is not a scheduled test entry.

## Evidence boundary

- Read the existing run, first attempt, jobs and artifact records from GitHub. Bind the one expected artifact to the job, successful evidence steps, run event, repository, actual checkout ref/SHA and Git tree. Verify the artifact service digest and bounded, single regular ZIP member before parsing. The consumer never extracts or executes the artifact.
- Compare the matrix and configured runner mode against existing job metadata and the hosted log. Every scheduled job and scope must be present; compare each scheduled test to its logged start/pass and compare each artifact's watchdog completions independently, including genuine nonzero outcomes. The macOS Xcode build ID is producer-reported; the log independently corroborates the configured Xcode version, Swift and SDK build. Every terminal visible in the log must be present in the structured lane/scope evidence; sidecars can legitimately preserve additional otherwise-unprinted child observations.
- For macOS, inspect native requirement literals in the actually checked source via the GitHub API, without importing or executing it. A required journey and completion marker must be present in the test's own paired watchdog records. Clean-tree flags are produced observations, not a remote attestation that can replace running checks.
- A pair must first pass the historical same-tree and prior-required-check timing rules in [the historical report](ci-test-reuse-report.md), then agree on structured plan, runner and per-test results. Timing noise such as watchdog elapsed seconds is not used as identity. No signing, packaging, diagnostics, or queue time is credited. Successful observations do not authorize skipping any future job.
