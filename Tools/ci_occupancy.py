#!/usr/bin/env python3
"""Read-only Actions occupancy ledger for #1770/#2332 (not a CI gate)."""

import argparse
from collections import defaultdict
from datetime import datetime
import json
import subprocess

BASELINE_MINUTES = 3869.75
BASELINE_EVENTS = {"push": 30, "pull_request": 54}
WORKFLOWS = {
    "build2-macos.yml": "macos",
    "linux-contracts.yml": "linux",
    "native-speed-preview.yml": "macos",
}
# Keep the historical ledger's substantive jobs, plus independent Packs and
# compatibility. Scope and aggregate checks are separate rather than hidden.
COORDINATION = {"scope", "build", "backend-contracts", "preview-check"}


def instant(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def api(repo, path, **params):
    command = ["gh", "api", "--method", "GET", f"repos/{repo}/{path}"]
    for key, value in params.items():
        command.extend(["-f", f"{key}={value}"])
    if "per_page" in params:
        command.extend(["--paginate", "--slurp"])
    return json.loads(subprocess.check_output(command, text=True))


def collect(repo, window, run_ids):
    if run_ids:
        runs = [api(repo, f"actions/runs/{run}") for run in run_ids]
    else:
        runs = []
        for workflow in WORKFLOWS:
            for event in BASELINE_EVENTS:
                params = {"created": window, "event": event, "per_page": 100}
                if event == "push":
                    params["branch"] = "main"
                for page in api(repo, f"actions/workflows/{workflow}/runs", **params):
                    runs.extend(page["workflow_runs"])
    records = []
    for run in runs:
        if run["status"] != "completed":
            raise ValueError(f"run {run['id']} has not completed")
        attempts = []
        for number in range(1, run["run_attempt"] + 1):
            path = f"actions/runs/{run['id']}/attempts/{number}/jobs"
            jobs = [job for page in api(repo, path, per_page=100) for job in page["jobs"]]
            attempts.append(jobs)
        records.append({"run": run, "attempts": attempts})
    return records


def summarize(records, window=None):
    buckets = defaultdict(lambda: defaultdict(float))
    observations = []
    for record in records:
        run = record["run"]
        if run["status"] != "completed" or len(record["attempts"]) != run["run_attempt"]:
            raise ValueError(f"run {run['id']} is incomplete")
        workflow = run["path"].split("@", 1)[0].rsplit("/", 1)[-1]
        platform = WORKFLOWS[workflow]
        event = run["event"]
        bucket = buckets[(workflow, event)]
        bucket["runs"] += 1
        seen = set()
        used = coordination = cancelled = retried = 0
        for attempt_number, jobs in enumerate(record["attempts"], start=1):
            for job in jobs:
                # An unassigned/cancelled-before-start job did no runner work.
                if not job.get("runner_id"):
                    continue
                if not job.get("started_at") or not job.get("completed_at"):
                    raise ValueError(f"assigned job {job['id']} has incomplete timing")
                key = (job["name"], job["runner_id"], job["started_at"], job["completed_at"])
                if key in seen:
                    continue
                seen.add(key)
                duration = (instant(job["completed_at"]) - instant(job["started_at"])).total_seconds()
                if duration < 0:
                    raise ValueError(f"job {job['id']} has invalid timing")
                if job["name"] in COORDINATION:
                    coordination += duration
                    continue
                used += duration
                if job["conclusion"] == "cancelled":
                    cancelled += duration
                if attempt_number > 1:
                    retried += duration
        bucket["substantiveSeconds"] += used
        bucket["coordinationSeconds"] += coordination
        bucket["cancelledJobSeconds"] += cancelled
        bucket["retriedSeconds"] += retried
        bucket["cancelledRunSeconds"] += used if run["conclusion"] == "cancelled" else 0
        observations.append({"id": run["id"], "workflow": workflow, "platform": platform,
                             "event": event, "head": run["head_sha"], "conclusion": run["conclusion"],
                             "attempts": len(record["attempts"]), "substantiveSeconds": used,
                             "coordinationSeconds": coordination,
                             "wallSeconds": (instant(run["updated_at"]) - instant(run["run_started_at"])).total_seconds()})
    # A partial cohort cannot establish a matched event mix. Explicit run IDs
    # are useful for matched routes; only windows with both baseline event types
    # for all active workflows get a normalized estimate.
    active = {workflow for workflow, event in buckets if event in BASELINE_EVENTS}
    complete = bool(window) and {"build2-macos.yml", "linux-contracts.yml"} <= active and all(
        (workflow, event) in buckets for workflow in active for event in BASELINE_EVENTS
    )
    normalized = sum(bucket["substantiveSeconds"] / bucket["runs"] * BASELINE_EVENTS[event] / 60
                     for (workflow, event), bucket in buckets.items() if event in BASELINE_EVENTS) if complete else None
    return {
        "window": window,
        "baselineMinutes": BASELINE_MINUTES,
        "quarterTargetMinutes": BASELINE_MINUTES / 4,
        "eventMixEstimateMinutes": normalized,
        "eventMixPercentOfBaseline": normalized / BASELINE_MINUTES * 100 if normalized is not None else None,
        "groups": [{"workflow": workflow, "event": event, **bucket}
                   for (workflow, event), bucket in sorted(buckets.items())],
        "observations": observations,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default="TeaganRicardo/MacGamingTrainer")
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument("--window", help="UTC start..end, selects completed main and PR runs")
    sources.add_argument("--runs", nargs="+", type=int, help="explicit completed Actions run IDs")
    sources.add_argument("--input", help="replay saved raw cohort JSON without API calls")
    parser.add_argument("--capture", help="save raw cohort JSON for replay")
    args = parser.parse_args()
    if args.input:
        with open(args.input) as file:
            cohort = json.load(file)
    else:
        cohort = {"window": args.window, "records": collect(args.repo, args.window, args.runs)}
    if args.capture:
        with open(args.capture, "w") as file:
            json.dump(cohort, file, indent=2)
    print(json.dumps(summarize(cohort["records"], cohort["window"]), indent=2))


if __name__ == "__main__":
    main()
