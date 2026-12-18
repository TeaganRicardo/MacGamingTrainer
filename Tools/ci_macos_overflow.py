#!/usr/bin/env python3
"""Exact-work routing contract for the dedicated Mac and hosted fallback.

A trusted caller verifies actor, repository, checkout and GO authorization.
Actions adapters may call the CLI with a JSON request on stdin: `offer` before
pickup, `assign` after the GO decision, and `require` with audited results.
Result evidence is normalized from GitHub job/step metadata and the actual
verified ZIP bytes; a candidate checkout cannot attest its own completion.
This module neither authorizes a runner nor starts a job.
"""

from dataclasses import asdict, dataclass
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

from test_platform import select_tests, shard, shard_argument, tracked_tests


REFERENCE_FIXTURES = frozenset({"tests/test_reference_swift_worker.py"})
ROUTINE_FIXTURES = REFERENCE_FIXTURES | frozenset({
    "Modules/hades/tests/test_hades_worker_save_replay.py",
    "Modules/hades/tests/test_hades_worker_save_provider.py",
    "Modules/hades2/tests/test_hades2_worker_save_replay.py",
    "Modules/hades2/tests/test_hades2_worker_save_selection.py",
    "Modules/deadcells/tests/test_deadcells_worker_save_provider.py",
})


@dataclass(frozen=True)
class Job:
    key: str
    kind: str
    diagnostics: tuple[str, ...] = ()
    tests: tuple[str, ...] = ()
    upload_archive: bool = False


def planned_jobs(plan: dict, test_inventory: dict[str, list[str]], upload_archive: bool) -> tuple[Job, ...]:
    """Translate the existing plan; require the full test list for each actual shard."""
    if not plan["run"]:
        if plan["app"] or plan["diagnostics"] or plan["macos_jobs"]:
            raise ValueError("Skipped plan includes mandatory work")
        return ()
    diagnostics = tuple(plan["diagnostics"])
    if len(diagnostics) != len(set(diagnostics)):
        raise ValueError("Repeated diagnostic App in the plan")
    tests = tuple(
        Job(key, "test", tests=tuple(test_inventory[key]))
        for row in plan["macos_jobs"]
        for key in (f"test:{row['scope']}:{row['shard']}",)
    )
    if len({job.key for job in tests}) != len(tests):
        raise ValueError("Repeated test shard in the plan")
    if any(not job.tests or len(job.tests) != len(set(job.tests)) for job in tests):
        raise ValueError("A planned shard must have a nonempty, unique test inventory")
    if set(test_inventory) != {job.key for job in tests}:
        raise ValueError("Test inventory differs from the planned shards")
    all_tests = [path for job in tests for path in job.tests]
    if len(all_tests) != len(set(all_tests)):
        raise ValueError("A test belongs to multiple planned shards")
    if plan["app"]:
        return (Job("package", "package", diagnostics, upload_archive=upload_archive), *tests)
    return (*tests, *(Job(f"diagnostic:{name}", "diagnostic", (name,)) for name in diagnostics))


def routine_slice(job: Job, routine_fixtures: frozenset[str] = ROUTINE_FIXTURES) -> Job | None:
    """Pin the approved, ordered portion of one test shard."""
    if job.kind != "test":
        return None
    tests = tuple(path for path in job.tests if path in routine_fixtures)
    if not tests:
        return None
    return job if tests == job.tests else Job(f"{job.key}:offline", "test", tests=tests)


def offer(
    jobs: tuple[Job, ...], *,
    trusted: bool,
    qualified_kinds: set[str],
    routine_fixtures: frozenset[str] = ROUTINE_FIXTURES,
    diagnostic_modules: frozenset[str] = frozenset({"hades"}),
) -> Job | None:
    """Offer a package, approved routine slice, or eligible diagnostic to one Mac."""
    if not trusted:
        return None
    for job in jobs:  # The package replaces the largest grouped hosted job.
        if job.kind not in qualified_kinds:
            continue
        if job.kind == "test":
            if (slice_job := routine_slice(job, routine_fixtures)) is not None:
                return slice_job
            continue
        if job.kind == "diagnostic" and job.diagnostics[0] not in diagnostic_modules:
            continue
        return job
    return None


def assignments(
    jobs: tuple[Job, ...], offered: Job | None, state: str, *,
    routine_fixtures: frozenset[str] = ROUTINE_FIXTURES,
) -> tuple[tuple[Job, ...], Job | None]:
    """Only a confirmed GO moves a row. An uncertain GO blocks rather than duplicating."""
    if state == "not_started":
        return jobs, None
    if state == "committed" and offered is not None:
        for i, job in enumerate(jobs):
            if job == offered:
                return jobs[:i] + jobs[i + 1:], offered
            if routine_slice(job, routine_fixtures) == offered:
                # Only after confirmed GO does this hosted row change. Its
                # supplement and the local slice are jointly mandatory.
                local_paths = set(offered.tests)
                remaining = tuple(path for path in job.tests if path not in local_paths)
                remainder = Job(f"{job.key}:hosted", "test", tests=remaining)
                return jobs[:i] + (remainder,) + jobs[i + 1:], offered
    raise ValueError("Local work authorization is unknown or does not match the plan")


def require_results(
    hosted: tuple[Job, ...],
    local: Job | None,
    *,
    sha: str,
    parent_run: int,
    attempt: int,
    local_child: int | None,
    results: list[dict],
) -> None:
    """Require exact job evidence. Artifact digest means the contained ZIP bytes, not its wrapper."""
    expected = {job.key: (job, "hosted") for job in hosted}
    if local is not None:
        if attempt != 1 or not local_child or local_child == parent_run:
            raise ValueError("Local child is missing or does not belong to an eligible attempt")
        expected[local.key] = (local, "local")
    elif local_child is not None:
        raise ValueError("No local work was assigned to the claimed child")
    if len(results) != len(expected) or {result.get("job") for result in results} != set(expected):
        raise ValueError("Missing, duplicate or unexpected macOS job result")
    for result in results:
        job, executor = expected[result["job"]]
        if (
            result.get("sha") != sha
            or result.get("executor") != executor
            or result.get("run_id") != (parent_run if executor == "hosted" else local_child)
            or result.get("attempt") != attempt
            or result.get("conclusion") != "success"
        ):
            raise ValueError(f"Required result for {job.key} did not succeed at the planned SHA")
        if executor == "local" and (result.get("runner_id"), result.get("sdk")) != (22, "27.3"):
            raise ValueError(f"Unqualified local runner or SDK for {job.key}")
        if job.kind == "test" and result.get("tests") != list(job.tests):
            raise ValueError(f"Executed tests do not match {job.key}")
        if list(job.diagnostics) != result.get("verified_diagnostics", []):
            raise ValueError(f"Verified diagnostics do not match {job.key}")
        if job.kind == "package":
            digest = result.get("verified_archive_sha256", "")
            if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise ValueError("No verified extracted package digest")
            if job.upload_archive and result.get("artifact_sha256") != digest:
                raise ValueError("Published artifact does not match the verified package")


def canonical_inventory(plan: dict, root: Path, sha: str) -> dict[str, list[str]]:
    """Read indexes and platform declarations only from the exact clean candidate."""
    git = ["git", "-C", str(root)]
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or subprocess.check_output(
        [*git, "rev-parse", "HEAD"], text=True
    ).strip() != sha:
        raise ValueError("Candidate checkout is not the requested SHA")
    if subprocess.run([*git, "diff", "--quiet", "HEAD", "--"]).returncode:
        raise ValueError("Candidate tracked files differ from the requested SHA")
    inventory = {}
    for row in plan["macos_jobs"]:
        scope, fraction = row["scope"], row["shard"]
        part, parts = shard_argument(fraction)
        if any((root / path).is_symlink() for path in tracked_tests(root, scope=scope)):
            raise ValueError("Symlinked tests cannot produce an exact local offer")
        files = select_tests("macos", root, scope=scope)
        inventory[f"test:{scope}:{fraction}"] = shard(files, part, parts)
    return inventory


def bound_offer(
    job: Job | None, jobs: tuple[Job, ...], sha: str, parent_run: int, attempt: int,
) -> dict | None:
    if job is None:
        return None
    # Pin sibling work too: a valid local receipt cannot clear a different
    # hosted complement or eliminate another row from the remaining plan.
    encoded_plan = json.dumps([asdict(row) for row in jobs], sort_keys=True, separators=(",", ":")).encode()
    # Round-trip tuples to the same JSON lists the authenticated GO carries.
    return {
        "sha": sha, "parent_run": parent_run, "attempt": attempt,
        "plan_sha256": hashlib.sha256(encoded_plan).hexdigest(),
        "job": json.loads(json.dumps(asdict(job))),
    }


def accepted_child(state: str, go: dict | None, offered: dict | None) -> int | None:
    if state == "not_started" and go is None:
        return None
    if state == "committed" and offered is not None and offered["attempt"] == 1 and go:
        child = go["child_run"]
        if type(child) is int and child > 0 and child != offered["parent_run"] and go == {
            "offer": offered, "child_run": child,
        }:
            return child
    raise ValueError("Local GO is ambiguous or not bound to the exact offer")



def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("offer", "assign", "require"))
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--profile", choices=("shadow", "reference-worker"), default="shadow",
                        help="Restrict the offer to one separately measured lane")
    args = parser.parse_args(argv)
    request = json.load(sys.stdin)
    sha, parent_run, attempt = request["sha"], request["parent_run"], request["attempt"]
    plan = request["plan"]
    inventory = canonical_inventory(plan, args.candidate, sha)
    jobs = planned_jobs(plan, inventory, request["upload_archive"])
    qualified = set(request["qualified_kinds"])
    fixtures = ROUTINE_FIXTURES
    if args.profile == "reference-worker":
        qualified &= {"test"}
        fixtures = REFERENCE_FIXTURES
    proposed = offer(jobs, trusted=request["trusted"] is True and attempt == 1,
                     qualified_kinds=qualified, routine_fixtures=fixtures)
    exact_offer = bound_offer(proposed, jobs, sha, parent_run, attempt)
    if args.operation == "offer":
        response = exact_offer
    else:
        child = accepted_child(request["go_state"], request.get("go"), exact_offer)
        hosted, local = assignments(jobs, proposed, request["go_state"], routine_fixtures=fixtures)
        if args.operation == "require":
            require_results(
                hosted, local, sha=sha, parent_run=parent_run,
                attempt=attempt, local_child=child, results=request["results"],
            )
        response = {
            "hosted": [asdict(job) for job in hosted],
            "local": asdict(local) if local else None,
        }
    print(json.dumps(response, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (argparse.ArgumentTypeError, KeyError, OSError, subprocess.CalledProcessError, TypeError, ValueError) as error:
        raise SystemExit(f"macOS overflow: {error}") from error
