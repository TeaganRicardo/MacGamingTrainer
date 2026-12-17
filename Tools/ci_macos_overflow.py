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
import json
import re
import sys


NATIVE_DIAGNOSTICS = frozenset({("hades",)})

HADES2_OFFLINE_SAVES = frozenset({
    "Modules/hades2/tests/test_hades2_worker_save_document.py",
    "Modules/hades2/tests/test_hades2_worker_save_provider.py",
    "Modules/hades2/tests/test_hades2_worker_save_selection.py",
})

ROUTINE_FIXTURES = frozenset({
    "tests/test_reference_swift_worker.py",
    "Modules/hades/tests/test_hades_worker_save_progress.py",
    "Modules/hades/tests/test_hades_worker_save_provider.py",
    "Modules/hades/tests/test_hades_worker_save_reward.py",
    *HADES2_OFFLINE_SAVES,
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


def routine_slice(job: Job) -> Job | None:
    """Pin the approved, ordered portion of one test shard."""
    if job.kind != "test":
        return None
    tests = tuple(path for path in job.tests if path in ROUTINE_FIXTURES)
    if not tests:
        return None
    return job if tests == job.tests else Job(f"{job.key}:offline", "test", tests=tests)


def offer(jobs: tuple[Job, ...], *, trusted: bool, qualified_kinds: set[str]) -> Job | None:
    """Offer a package, approved routine slice, or eligible diagnostic to one Mac."""
    if not trusted:
        return None
    for job in jobs:  # The package replaces the largest grouped hosted job.
        if job.kind not in qualified_kinds:
            continue
        if job.kind == "test":
            if (slice_job := routine_slice(job)) is not None:
                return slice_job
            continue
        if job.kind == "diagnostic" and job.diagnostics not in NATIVE_DIAGNOSTICS:
            continue
        return job
    return None


def assignments(jobs: tuple[Job, ...], offered: Job | None, state: str) -> tuple[tuple[Job, ...], Job | None]:
    """Only a confirmed GO moves a row. An uncertain GO blocks rather than duplicating."""
    if state == "not_started":
        return jobs, None
    if state == "committed" and offered is not None:
        for i, job in enumerate(jobs):
            if job == offered:
                return jobs[:i] + jobs[i + 1:], offered
            if routine_slice(job) == offered:
                # Only after confirmed GO does this hosted row change. Its
                # supplement and the local slice are jointly mandatory.
                local_paths = set(offered.tests)
                remaining = tuple(path for path in job.tests if path not in local_paths)
                remainder = Job(f"{job.key}:hosted", "test", tests=remaining)
                return jobs[:i] + (remainder,) + jobs[i + 1:], offered
    raise ValueError("Local work authorization is unknown or does not match the plan")


def hades2_partition(tests: list[str]) -> dict | None:
    """Split only a complete, previously approved Hades II single shard."""
    full = Job("test:hades2:1/1", "test", tests=tuple(tests))
    if len(set(tests)) != len(tests) or not HADES2_OFFLINE_SAVES < set(tests):
        return None
    local = routine_slice(full)
    if local is None or set(local.tests) != HADES2_OFFLINE_SAVES:
        return None
    (hosted,), _ = assignments((full,), local, "committed")
    return {"full": tests, "local": list(local.tests), "hosted": list(hosted.tests)}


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


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("offer", "assign", "require"))
    operation = parser.parse_args(argv).operation
    request = json.load(sys.stdin)
    jobs = planned_jobs(request["plan"], request["test_inventory"], request["upload_archive"])
    proposed = offer(jobs, trusted=request["trusted"], qualified_kinds=set(request["qualified_kinds"]))
    if operation == "offer":
        response = asdict(proposed) if proposed else None
    else:
        hosted, local = assignments(jobs, proposed, request["go_state"])
        if operation == "require":
            require_results(
                hosted, local, sha=request["sha"], parent_run=request["parent_run"],
                attempt=request["attempt"], local_child=request["local_child"], results=request["results"],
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
    except (KeyError, TypeError, ValueError) as error:
        raise SystemExit(f"macOS overflow: {error}") from error
