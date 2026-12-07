#!/usr/bin/env python3
"""Plan CI: scoped tests for a single-module change, and App builds from build inputs."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess

from module_inventory import ModuleInventoryError, discover_module_ids

ROOT = Path(__file__).resolve().parents[1]


def git(root: Path, *arguments: str) -> str:
    return subprocess.check_output(["git", "-C", root, *arguments], encoding="utf-8")


def path_owner(path: str, modules: set[str]) -> str | None:
    """A path under Modules/<id>/ belongs to that module; anything else is shared."""
    parts = path.split("/")
    if len(parts) > 2 and parts[0] == "Modules" and parts[1] in modules:
        return parts[1]
    return None


def changed_paths(base: str, root: Path) -> list[str]:
    base_sha = git(root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").strip()
    # Without rename detection a move lists both paths, so each end is classified.
    changes = git(root, "diff", "--no-ext-diff", "--no-renames", "--name-only", "-z", base_sha, "HEAD", "--")
    return list(filter(None, changes.split("\0")))


def isolated_module(paths: list[str], modules: set[str]) -> tuple[str | None, str]:
    """Return the one module that owns every path, or None for shared, mixed or no paths."""
    owners: set[str] = set()
    for path in paths:
        owner = path_owner(path, modules)
        if owner is None:
            return None, f"shared or unknown ownership in {path}"
        owners.add(owner)
    if len(owners) != 1:
        return None, "mixed modules or an empty diff"
    return owners.pop(), ""


def non_build_documentation(path: str) -> bool:
    return path in {"README.md", "AGENTS.md"} or (path.startswith("docs/") and path.endswith(".md"))


def build_input(path: str, modules: set[str]) -> bool:
    """Tests, their helpers and non-build documentation never enter an App."""
    parts = path.split("/")
    test_only = parts[0] == "tests" or (
        len(parts) > 3 and path_owner(path, modules) is not None and parts[2] == "tests"
    )
    return not (test_only or non_build_documentation(path))


_SCOPE_ERRORS = (OSError, ValueError, subprocess.CalledProcessError, ModuleInventoryError)


def documentation_only(base: str, root: Path = ROOT) -> bool:
    """Skip only known documentation paths, never module or build inputs."""
    try:
        paths = changed_paths(base, root)
    except _SCOPE_ERRORS:
        return False
    return bool(paths) and all(non_build_documentation(path) for path in paths)


def proposed_tests(base: str, full: list[str], root: Path = ROOT) -> tuple[list[str], str]:
    """Return the full list for any shared, mixed-module or uncertain change."""
    try:
        modules = set(discover_module_ids(root))
        owner, reason = isolated_module(changed_paths(base, root), modules)
        if owner is None:
            return full, f"full suite for {reason}"
        proposed = [test for test in full if path_owner(test, modules) in (owner, None)]
    except _SCOPE_ERRORS as error:
        return full, f"full suite because scope could not be determined ({error})"
    return proposed, f"{owner} and shared tests"


def artifact_plan(base: str, root: Path = ROOT) -> dict:
    """Decide App builds from build inputs only; test ownership never selects an App.

    Build inputs inside one module build the unified App and that module's
    diagnostic App. Shared, mixed or uncertain build inputs, an empty diff and a
    full run build the unified App and every product module.
    """
    modules = set(discover_module_ids(root))
    product = json.loads((root / "app.json").read_text(encoding="utf-8"))
    selected = product.get("modules") if isinstance(product, dict) else None
    if (
        not isinstance(selected, list) or not selected
        or any(not isinstance(module, str) or module not in modules for module in selected)
        or len(set(selected)) != len(selected)
    ):
        raise ValueError("app.json must declare unique, discoverable product modules")
    full = {"app": True, "diagnostics": selected}
    if os.environ.get("MGT_CI_FULL") == "1":
        return {**full, "reason": "full run"}
    try:
        paths = changed_paths(base, root)
    except _SCOPE_ERRORS as error:
        return {**full, "reason": f"build inputs could not be determined ({error})"}
    inputs = [path for path in paths if build_input(path, modules)]
    if paths and not inputs:
        return {"app": False, "diagnostics": [], "reason": "only tests or non-build documentation changed"}
    owner, reason = isolated_module(inputs, modules)
    if owner is None or owner not in selected:
        return {**full, "reason": reason or f"{owner} is not a product module"}
    return {"app": True, "diagnostics": [owner], "reason": f"build inputs only in {owner}"}


def scheduled_tests(base: str, full: list[str], root: Path = ROOT) -> list[str]:
    if os.environ.get("MGT_CI_FULL") == "1":
        return full
    return proposed_tests(base, full, root)[0]


def compare_test_run(
    full: list[str], proposed: list[str], outcomes: dict[str, str], expected: list[str] | None = None
) -> dict:
    planned = full if expected is None else expected
    return {
        "full": full,
        "proposed": proposed,
        "planned": planned,
        "missing_from_plan": sorted(set(planned) - outcomes.keys()),
        "unexpected_in_run": sorted(outcomes.keys() - set(planned)),
        "failed_outside_proposal": sorted(
            path for path in set(full) - set(proposed) if outcomes.get(path) == "fail"
        ),
    }


def report(base: str, lane: str, full: list[str], outcomes: dict[str, str], expected: list[str]) -> None:
    proposed, reason = proposed_tests(base, full)
    evidence = compare_test_run(full, proposed, outcomes, expected)
    print(json.dumps({"lane": lane, "reason": reason, **evidence}))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with Path(summary).open("a", encoding="utf-8") as stream:
            stream.write(f"### Test selection ({lane})\n\n")
            stream.write(f"Proposed scope: {reason}. ")
            stream.write(f"Ran {len(outcomes)} of {len(expected)} scheduled tests. The full plan contains {len(full)}.\n\n")
            for key, label in (
                ("missing_from_plan", "Scheduled tests missing from the run"),
                ("unexpected_in_run", "Tests outside the schedule"),
                ("failed_outside_proposal", "Failures that scoped CI would have skipped"),
                ("full", "Full plan"),
                ("proposed", "Proposed plan"),
                ("planned", "Scheduled tests"),
            ):
                paths = evidence[key]
                stream.write(f"<details><summary>{label} ({len(paths)})</summary>\n\n")
                stream.writelines(f"- `{path}`\n" for path in paths)
                stream.write("\n</details>\n\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    parser.add_argument("--lane", default="tests")
    parser.add_argument("--full", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--select", action="store_true")
    mode.add_argument("--artifacts", action="store_true")
    mode.add_argument("--documentation-only", action="store_true")
    parser.add_argument("--results", type=Path)
    parser.add_argument("--scheduled", type=Path)
    args = parser.parse_args()
    if args.documentation_only:
        raise SystemExit(0 if documentation_only(args.base) else 1)
    if args.artifacts:
        print(json.dumps(artifact_plan(args.base)))
        return
    if args.full is None:
        parser.error("test selection and reporting require --full")
    full = args.full.read_text(encoding="utf-8").splitlines()
    if args.select:
        tests = scheduled_tests(args.base, full)
        for test in tests:
            print(test)
        return
    if args.results is None or args.scheduled is None:
        parser.error("reporting requires both --results and --scheduled")
    expected = args.scheduled.read_text(encoding="utf-8").splitlines()
    outcomes = {}
    for line in args.results.read_text(encoding="utf-8").splitlines():
        status, path = line.split("\t", 1)
        if status not in {"pass", "fail"} or path in outcomes:
            raise ValueError(f"Invalid or repeated test result for {path}")
        outcomes[path] = status
    report(args.base, args.lane, full, outcomes, expected)


if __name__ == "__main__":
    main()
