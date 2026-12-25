# CI test results and retired receipt analysis

CI results come from the required `backend-contracts` and `build` checks. Their
planned test lanes, native completion markers, App/archive verification, normal
logs and timing summaries remain authoritative. Compiled test caches reuse build
inputs only; they never replace execution of a required check.

Issue #2184 retires the separate report-only JSON receipt artifacts, per-test
capture, offline reuse reports and inactive single-lane reuse pilot. No workflow
uses a previous receipt to skip tests. The cache-only helper is
`Tools/CICache/compile.sh`; it preserves the existing toolchain and input keys.

Historical measurements remain evidence, not a claim that savings were realized:

- [Runner occupancy baseline](ci-occupancy-ledger-2026-12-20.md).
- [Archived PR/main comparison inputs](ci-test-reuse-receipts-2026-12-21.json).
- [Historical reuse report and bounded estimates](https://github.com/TeaganRicardo/MacGamingTrainer/blob/b030ff3eb703a1cba6b9b60437cb7baab129ada7/docs/development/ci-test-reuse-report.md).
- [Historical structured-receipt samples](https://github.com/TeaganRicardo/MacGamingTrainer/blob/b030ff3eb703a1cba6b9b60437cb7baab129ada7/docs/development/ci-structured-receipt-report.md).
- [Historical unactivated reuse pilot](https://github.com/TeaganRicardo/MacGamingTrainer/blob/b030ff3eb703a1cba6b9b60437cb7baab129ada7/docs/development/ci-macos-single-lane-reuse-pilot.md).

These archived inputs have no active CI consumer. Issue #1770's runner-occupancy
acceptance still requires a comparable measurement; this cleanup does not close it.
