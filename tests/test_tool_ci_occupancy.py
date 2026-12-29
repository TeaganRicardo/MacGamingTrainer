"""Use the historical and unified event denominators only with whole cohorts."""

from copy import deepcopy
from pathlib import Path
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_occupancy import collect, summarize, summarize_capture, VERIFY  # noqa: E402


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
# Both workflows can have both events and still lack a matching build.
partial = deepcopy(old)
partial[-1]["run"]["head_sha"] = "b" * 40
assert summarize(partial, "closed")["eventMixEstimateMinutes"] is None
extra = [sample(10, "push", VERIFY, "legacy"), sample(11, "push", "linux-contracts.yml", "legacy")]
assert summarize(old + extra[:1], "closed")["eventMixEstimateMinutes"] is None
assert summarize(old + extra, "closed")["eventMixEstimateMinutes"] == result["eventMixEstimateMinutes"] * 2
topic = deepcopy(cohort)
topic[0]["run"]["head_branch"] = "topic"
assert summarize(topic, "closed")["eventMixEstimateMinutes"] is None
missing = deepcopy(push)
missing["attempts"][0][0].pop("completed_at")
for invalid in ([missing], [pr, pr], [dict(push, attempts=[])]):
    try:
        summarize(invalid, "closed")
    except ValueError:
        continue
    raise AssertionError("Accepted invalid timing or attempt data")
# The legacy Mac routing job selected a runner. It produced no App or tests.
routed = deepcopy(old[0])
routed["run"]["created_at"] = "2025-12-31T23:59:56Z"
routed["attempts"][0][0]["name"] = "route"
routed["attempts"][0][1]["created_at"] = "2025-12-31T23:59:57Z"
routed["attempts"][1][1]["created_at"] = "2026-01-01T00:00:01Z"
historical = summarize([routed])["observations"][0]
assert historical["substantiveSeconds"] == 10 and historical["coordinationSeconds"] == 5
assert historical["jobs"][1]["pickupSeconds"] == 3
assert historical["jobs"][0]["pickupSeconds"] is None
assert historical["jobs"][1]["seconds"] == 5
assert historical["jobs"][2]["pickupSeconds"] is None

# A repeated, carried-forward job can have a new creation time later than
# its original start. Do not count that placeholder as a second pickup.
duplicate = deepcopy(push)
duplicate["attempts"][1][0] = dict(duplicate["attempts"][0][0], id=12, created_at="2026-01-01T00:01:00Z")
assert summarize([duplicate])["observations"] == summarize([push])["observations"]

# Preserve the validated page counts in the raw capture. A missing job, a
# swapped attempt or a job from another run must not make retries look cheap.
pages = []
for number, jobs in enumerate(push["attempts"], start=1):
    entries = [dict(job, run_id=1, run_attempt=number, status="completed") for job in jobs]
    pages.append([dict(total_count=len(jobs), jobs=entries)])
with patch("ci_occupancy.api", side_effect=[push["run"], *pages]):
    captured, = collect("test/repo", None, [1])
assert summarize([captured])["observations"] == [row]
first, second = captured["attempts"]
for attempts in ([first[:-1], second], [first, first[:2]], [first, [second[0], second[0]]],
                 [first, [second[0], dict(second[1], run_id=2)]],
                 [first, [second[0], dict(second[1], status="in_progress")]],
                 [first, [second[0], dict(second[1], runner_id=None)]],
                 [first, [second[0], dict(second[1], runner_id=None, steps=[])]]):
    try:
        summarize([dict(captured, attempts=attempts)])
    except ValueError:
        continue
    raise AssertionError("Accepted inconsistent captured jobs")

# Cancelled queued jobs can have timestamps spanning the entire workflow.
# An assigned gate on the same run still occupies the runner.
cancelled = deepcopy(captured)
cancelled["run"]["conclusion"] = "cancelled"
cancelled["attempts"][0][2].update(runner_id=0, runner_name="", steps=[])
cancelled["attempts"][1][1].update(name="build", conclusion="cancelled")
group = summarize([cancelled])["groups"][0]
assert group["occupiedSeconds"] == 15 and group["coordinationSeconds"] == 10
assert group["cancelledRunSeconds"] == group["cancelledJobSeconds"] == 5

# Lost step timings limit attribution, but all assigned runner time counts.
for steps in (None, [], [dict(second[1]["steps"][0], completed_at=None)]):
    incomplete = deepcopy(captured)
    incomplete["attempts"][1][1]["steps"] = steps
    replay = summarize([incomplete])["observations"][0]
    assert replay["occupiedSeconds"] == row["occupiedSeconds"]
    assert replay["jobs"][-1]["steps"] == {} and replay["jobs"][-1]["stepTimingComplete"] is False

# Dropping an entire run can leave both event kinds in a unified cohort.
runs = [*cohort, sample(3, "push")]
capture = dict(records=runs, window="closed", runIds=[1, 2, 3])
assert summarize_capture(capture) == summarize(runs, "closed")
assert summarize_capture(dict(records=cohort, window="closed")) == result
try:
    summarize_capture(dict(capture, records=cohort))
except ValueError:
    pass
else:
    raise AssertionError("Accepted missing run in saved capture")

# Pagination must not hide work if a page is missing or repeated.
for page in ({"total_count": 2, "jobs": [{"id": 1}]},
             {"total_count": 2, "jobs": [{"id": 1}, {"id": 1}]}):
    with patch("ci_occupancy.api", side_effect=[dict(push["run"], run_attempt=1), [page]]):
        try:
            collect("test/repo", None, [1])
        except ValueError as error:
            assert "incomplete" in str(error)
        else:
            raise AssertionError("Accepted incomplete runner history")

# Validate the entire page sequence before filtering out unrelated workflows.
unrelated = dict(push["run"], path=".github/workflows/other.yml")
for pages in ([], [{"total_count": 2, "workflow_runs": [unrelated]}] * 2,
              [{"total_count": 2, "workflow_runs": [unrelated]},
               {"total_count": 1, "workflow_runs": [dict(unrelated, id=9)]}]):
    with patch("ci_occupancy.api", return_value=pages):
        try:
            collect("test/repo", "closed", None)
        except ValueError as error:
            assert "incomplete" in str(error)
        else:
            raise AssertionError("Accepted an inconsistent Actions window")
print("ci_occupancy_ok")
