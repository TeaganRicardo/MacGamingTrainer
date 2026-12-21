# Test-lane evidence

The existing Linux and macOS test jobs publish one small, report-only JSON file
after all tests in that job pass. Check results, test discovery, the selected
runner, normal logs, app packaging and archive validation are unchanged.
Evidence is not published on a fork PR, or if the plan, actual checkout or test
results cannot be corroborated. Receipt generation or upload never changes the
existing test conclusion.

Artifacts named `mgt-test-receipt-<platform>-<run>-<attempt>-<check-run>` retain
the following for 14 days:

- GitHub repository ID, workflow path and SHA, event/ref, run/attempt and check
  run; runner environment, architecture and image identifiers when provided,
  public Swift/SDK/Xcode and Python versions, and the configured locale.
- The planner's actual base and full-mode setting, ordered test matrix and
  selected job, including the shard. The test job's own full-mode environment
  flag is recorded separately from the planner's decision.
- Each scope's actual Git commit and tree, and whether its tracked worktree was
  clean before and after. Untracked build outputs are not part of the tree.
  The nonempty scheduled paths are separate from actual starts and successful
  exits. A scheduled native numeric test must have the planned completion
  marker in its captured evidence. Public watchdog markers retain the journey, wrapper, budget and paired
  result without saving child output, inputs, environment dumps or credentials.

The payload is bounded at 256 KiB. A failed, canceled, missing or incomplete
test job cannot supply reusable evidence. Successful artifacts are still only
observations from the test job, not authorization to skip or replace checks.
A later read-only verifier must independently match the repository, workflow,
run attempt, check-run status, checkout/tree, test and toolchain plan with
GitHub and the protected source before treating two receipts as equivalent.
Missing image metadata cannot establish equivalent runners; corroborate it
from the GitHub job evidence. Do not infer coverage or time saved just from
matching artifacts.
