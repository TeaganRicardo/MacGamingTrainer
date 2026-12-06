#!/usr/bin/env python3
"""Select and report CI tests for a verifiably single-module change."""

from __future__ import annotations

import argparse
import ast
import json
import os
from pathlib import Path
import re
import subprocess

from module_inventory import ModuleInventoryError, discover_module_ids

ROOT = Path(__file__).resolve().parents[1]
ROOT_TEST = re.compile(r"tests/test_[^/]+\.py")
LOCAL_TEST = re.compile(r"Modules/([^/]+)/tests/test_[^/]+\.py")


def git(root: Path, *arguments: str) -> str:
    return subprocess.check_output(["git", "-C", root, *arguments], encoding="utf-8")


def declared_owner(source: str) -> str | None:
    """An absent declaration returns None. An invalid declaration returns an empty string."""
    owners = []
    for statement in ast.parse(source).body:
        if isinstance(statement, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == "MGT_TEST_OWNER" for target in statement.targets
        ):
            owners.append(statement.value)
        elif (isinstance(statement, ast.AnnAssign) and isinstance(statement.target, ast.Name)
              and statement.target.id == "MGT_TEST_OWNER"):
            owners.append(statement.value)
    if len(owners) == 1 and isinstance(owners[0], ast.Constant) and isinstance(owners[0].value, str):
        return owners[0].value
    return "" if owners else None


def test_owner(path: str, source: str, modules: set[str]) -> str | None:
    declared = declared_owner(source)
    local = LOCAL_TEST.fullmatch(path)
    if local:
        owner = local[1]
        if owner in modules and declared in (None, owner):
            return owner
    elif ROOT_TEST.fullmatch(path) and declared in modules:
        return declared
    return None


def path_owner(path: str, modules: set[str]) -> str | None:
    parts = path.split("/")
    if len(parts) > 2 and parts[0] == "Modules" and parts[1] in modules:
        return parts[1]
    return None


def changed_owner(path: str, status: str, base: str, modules: set[str], root: Path) -> str | None:
    if status not in {"A", "D", "M"}:
        return None
    if not (ROOT_TEST.fullmatch(path) or LOCAL_TEST.fullmatch(path)):
        return path_owner(path, modules)
    before = test_owner(path, git(root, "show", f"{base}:{path}"), modules) if status != "A" else None
    after = test_owner(path, (root / path).read_text(encoding="utf-8"), modules) if status != "D" else None
    if status == "M" and before != after:
        return None
    return before if status == "D" else after


def isolated_module(base: str, modules: set[str], root: Path) -> tuple[str | None, str]:
    """Classify a change once for test selection and diagnostic App builds."""
    base_sha = git(root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").strip()
    changes = git(root, "diff", "--no-ext-diff", "--no-renames", "--name-status", "-z", base_sha, "HEAD", "--")
    fields = changes.removesuffix("\0").split("\0") if changes else []
    if len(fields) % 2:
        raise ValueError("Git returned an incomplete change record")
    owners: set[str] = set()
    # Disabling rename detection gives us both the deletion and the addition,
    # so each path supplies its ownership, including a deleted test's base copy.
    for status, path in zip(fields[::2], fields[1::2]):
        owner = changed_owner(path, status, base_sha, modules, root)
        if owner not in modules:
            return None, f"full suite for shared or unknown ownership in {path}"
        owners.add(owner)
    if len(owners) != 1:
        return None, "full suite for mixed modules or an empty diff"
    owner = owners.pop()
    return owner, f"{owner} and shared tests"


_SCOPE_ERRORS = (OSError, SyntaxError, ValueError, subprocess.CalledProcessError, ModuleInventoryError)


def proposed_tests(base: str, full: list[str], root: Path = ROOT) -> tuple[list[str], str]:
    """Return the full list for any shared, mixed-module or uncertain change."""
    try:
        modules = set(discover_module_ids(root))
        owner, reason = isolated_module(base, modules, root)
        if owner is None:
            return full, reason
        proposed = [
            test for test in full
            if test_owner(test, (root / test).read_text(encoding="utf-8"), modules) in (owner, None)
        ]
    except _SCOPE_ERRORS as error:
        return full, f"full suite because scope could not be determined ({error})"
    return proposed, reason


def diagnostic_modules(base: str, root: Path = ROOT) -> list[str]:
    """Build the isolated module, or all declared product modules on a full run."""
    modules = set(discover_module_ids(root))
    product = json.loads((root / "app.json").read_text(encoding="utf-8"))
    selected = product.get("modules") if isinstance(product, dict) else None
    if (
        not isinstance(selected, list) or not selected
        or any(not isinstance(module, str) or module not in modules for module in selected)
        or len(set(selected)) != len(selected)
    ):
        raise ValueError("app.json must declare unique, discoverable product modules")
    if os.environ.get("MGT_CI_FULL") == "1":
        return selected
    try:
        owner, _ = isolated_module(base, modules, root)
    except _SCOPE_ERRORS:
        return selected
    return [owner] if owner is not None else selected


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
    mode.add_argument("--diagnostics", action="store_true")
    parser.add_argument("--results", type=Path)
    parser.add_argument("--scheduled", type=Path)
    args = parser.parse_args()
    if args.diagnostics:
        print(json.dumps(diagnostic_modules(args.base)))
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
