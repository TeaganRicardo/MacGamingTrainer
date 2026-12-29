"""Use the historical and unified event denominators only with whole cohorts."""

from copy import deepcopy
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_occupancy import summarize, VERIFY  # noqa: E402


def sample(number, event, workflow=VERIFY, name="Verify"):
    start, end = "2026-01-01T00:00:00Z", "2026-01-01T00:00:05Z"
    run = dict(id=number, path=f".github/workflows/{workflow}", name=name, event=event, status="completed",
               head_sha="a" * 40, conclusion="success", run_attempt=2, created_at=start, updated_at=end)
    failed = dict(id=7, name="Portable contracts", runner_id=3, started_at=start, completed_at=end,
                  conclusion="cancelled", labels=["ubuntu-latest"])
    scope = dict(failed, name="scope", id=6, conclusion="success")
    retry = dict(failed, id=9, runner_id=5, conclusion="success",
                 steps=[dict(name="Run portable tests", started_at=start, completed_at=end, conclusion="success")])
    return dict(run=run, attempts=[[scope, failed, dict(failed, id=8, runner_id=None)], [scope, retry]])


push, pr = sample(1, "push"), sample(2, "pull_request")
cohort = [push, pr]
result = summarize(cohort, "closed")
assert result["eventMixEstimateMinutes"] == (30 + 54) * 10 / 60
row = result["observations"][0]
assert row["occupiedSeconds"] == 15 and row["coordinationSeconds"] == 5 and row["wallSeconds"] == 5
assert row["cancelledJobSeconds"] == row["retriedSeconds"] == 5
assert [j["id"] for j in row["jobs"]] == [6, 7, 9]
assert row["jobs"][-1]["steps"] == {"Run portable tests": 5}
assert summarize(cohort)["eventMixEstimateMinutes"] is None
assert summarize([push], "closed")["eventMixEstimateMinutes"] is None
old = [sample(i, event, path, "legacy") for i, (event, path) in enumerate(
    ((event, path) for event in ("push", "pull_request") for path in (VERIFY, "linux-contracts.yml")), 3)]
assert summarize(old, "closed")["eventMixEstimateMinutes"] == result["eventMixEstimateMinutes"] * 2
assert summarize(old[:-1], "closed")["eventMixEstimateMinutes"] is None
assert summarize(old + cohort, "closed")["eventMixEstimateMinutes"] is None
missing = deepcopy(push)
missing["attempts"][0][0].pop("completed_at")
for invalid in ([missing], [pr, pr], [dict(push, attempts=[])]):
    try:
        summarize(invalid, "closed")
    except ValueError:
        continue
    raise AssertionError("Accepted invalid timing or attempt data")
print("ci_occupancy_ok")
