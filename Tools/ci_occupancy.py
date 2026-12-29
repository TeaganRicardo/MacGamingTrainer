#!/usr/bin/env python3
"""Read-only Actions occupancy ledger for #1770/#2334 (not a CI gate)."""

import argparse
from collections import defaultdict
from datetime import datetime
import json
import subprocess

BASELINE_MINUTES = 3869.75
BASELINE_EVENTS = {"push": 30, "pull_request": 54}
VERIFY = "build2-macos.yml"
WORKFLOWS = {VERIFY, "linux-contracts.yml", "native-speed-preview.yml"}
# Keep the historical ledger's substantive jobs, plus independent Packs and
# compatibility. Scope and aggregate checks are separate rather than hidden.
COORDINATION = {"route", "scope", "build", "backend-contracts", "preview-check"}


def instant(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def api(repo, path, **params):
    command = ["gh", "api", "--method", "GET", f"repos/{repo}/{path}"]
    for key, value in params.items():
        command.extend(["-f", f"{key}={value}"])
    if "per_page" in params:
        command.extend(["--paginate", "--slurp"])
    return json.loads(subprocess.check_output(command, text=True))


def workflow_file(run):
    return run["path"].split("@", 1)[0].rsplit("/", 1)[-1]


def complete_entries(pages, field, context):
    entries = [entry for page in pages for entry in page[field]]
    if (not pages or any(page["total_count"] != len(entries) for page in pages)
            or len({entry["id"] for entry in entries}) != len(entries)):
        raise ValueError(f"incomplete Actions {context}")
    return entries


def collect(repo, window, run_ids):
    if run_ids:
        runs = [api(repo, f"actions/runs/{run}") for run in run_ids]
    else:
        runs = []
        # A removed workflow file can no longer be resolved by name. The
        # repository endpoint retains its historical runs across the cutover.
        for event in BASELINE_EVENTS:
            params = {"created": window, "event": event, "per_page": 100}
            if event == "push":
                params["branch"] = "main"
            pages = api(repo, "actions/runs", **params)
            fetched = complete_entries(pages, "workflow_runs", "window, use a shorter interval")
            if len(fetched) >= 1000:
                raise ValueError("incomplete Actions window, use a shorter interval")
            runs.extend(run for run in fetched if workflow_file(run) in WORKFLOWS)
    records = []
    for run in runs:
        if run["status"] != "completed":
            raise ValueError(f"run {run['id']} has not completed")
        attempts = []
        for number in range(1, run["run_attempt"] + 1):
            path = f"actions/runs/{run['id']}/attempts/{number}/jobs"
            pages = api(repo, path, per_page=100)
            attempts.append(complete_entries(pages, "jobs", f"jobs for run {run['id']}, attempt {number}"))
        records.append({"run": run, "attempts": attempts})
    return records


def summarize(records, window=None):
    buckets = defaultdict(lambda: defaultdict(float))
    observations = []
    generations = set()
    ids = set()
    for record in records:
        run = record["run"]
        if run["status"] != "completed" or len(record["attempts"]) != run["run_attempt"]:
            raise ValueError(f"run {run['id']} is incomplete")
        workflow = workflow_file(run)
        if workflow not in WORKFLOWS or run["id"] in ids:
            raise ValueError(f"unknown workflow or duplicate run {run['id']}")
        ids.add(run["id"])
        unified = workflow == VERIFY and run.get("name") == "Verify"
        generations.add("verify" if unified else "legacy")
        platform = "mixed" if unified else "linux" if workflow == "linux-contracts.yml" else "macos"
        event = run["event"]
        bucket = buckets[(workflow, event)]
        bucket["runs"] += 1
        seen = set()
        occupied = []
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
                # A retry may list a prior job with a new creation time and
                # its original start. Deduplicate before measuring pickup.
                start = instant(job["started_at"])
                pickup = (start - instant(job["created_at"])).total_seconds() if job.get("created_at") else None
                duration = (instant(job["completed_at"]) - start).total_seconds()
                if duration < 0:
                    raise ValueError(f"job {job['id']} has invalid timing")
                steps = {}
                for step in job.get("steps", []):
                    if step["conclusion"] == "skipped" or not step.get("started_at") or not step.get("completed_at"):
                        continue
                    seconds = (instant(step["completed_at"]) - instant(step["started_at"])).total_seconds()
                    if seconds < 0:
                        raise ValueError(f"job {job['id']} has invalid step timing")
                    name = step["name"]
                    steps[name] = steps.get(name, 0) + seconds
                occupied.append({"id": job["id"], "name": job["name"], "attempt": attempt_number,
                                 "pickupSeconds": pickup if pickup is not None and pickup >= 0 else None,
                                 "runner": job.get("runner_name"), "labels": job.get("labels", []),
                                 "conclusion": job["conclusion"], "seconds": duration, "steps": steps,
                                 "coordination": job["name"] in COORDINATION})
                if job["name"] in COORDINATION:
                    coordination += duration
                    continue
                used += duration
                if job["conclusion"] == "cancelled":
                    cancelled += duration
                if attempt_number > 1:
                    retried += duration
        bucket["occupiedSeconds"] += used + coordination
        bucket["substantiveSeconds"] += used
        bucket["coordinationSeconds"] += coordination
        bucket["cancelledJobSeconds"] += cancelled
        bucket["retriedSeconds"] += retried
        bucket["cancelledRunSeconds"] += used if run["conclusion"] == "cancelled" else 0
        observations.append({"id": run["id"], "workflow": workflow, "platform": platform,
                             "event": event, "head": run["head_sha"], "conclusion": run["conclusion"],
                             "attempts": len(record["attempts"]), "substantiveSeconds": used,
                             "coordinationSeconds": coordination, "occupiedSeconds": used + coordination,
                             "cancelledJobSeconds": cancelled, "retriedSeconds": retried, "jobs": occupied,
                             "wallSeconds": (instant(run["updated_at"]) - instant(run["created_at"])).total_seconds()})
    # A partial cohort cannot establish a matched event mix. Explicit run IDs
    # are useful for matched routes; only windows with both baseline event types
    # for all active workflows get a normalized estimate.
    active = {workflow for workflow, event in buckets if event in BASELINE_EVENTS}
    # Never average partial old workflows into the new all-in-one denominator.
    required = {VERIFY} if generations == {"verify"} else {VERIFY, "linux-contracts.yml"}
    complete = bool(window) and len(generations) == 1 and required <= active and all(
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
