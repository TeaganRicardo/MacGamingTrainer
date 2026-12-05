#!/usr/bin/env python3
"""Compare proposed single-module tests with a completed full CI test run."""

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


def git(root: Path, *arguments: str) -> str:
    return subprocess.check_output(["git", "-C", root, *arguments], encoding="utf-8")


def declared_owner(source: str) -> str | None:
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
    return None


def changed_owner(path: str, status: str, base: str, modules: set[str], root: Path) -> str | None:
    if status not in {"A", "D", "M"}:
        return None
    parts = path.split("/")
    if len(parts) > 2 and parts[0] == "Modules" and parts[1] in modules:
        return parts[1]
    if not ROOT_TEST.fullmatch(path):
        return None
    before = declared_owner(git(root, "show", f"{base}:{path}")) if status != "A" else None
    after = declared_owner((root / path).read_text(encoding="utf-8")) if status != "D" else None
    if status == "M" and before != after:
        return None
    return before if status == "D" else after


def proposed_tests(base: str, full: list[str], root: Path = ROOT) -> tuple[list[str], str]:
    """Return the full list for any shared, mixed-module or uncertain change."""
    try:
        base_sha = git(root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").strip()
        modules = set(discover_module_ids(root))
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
                return full, f"full suite for shared or unknown ownership in {path}"
            owners.add(owner)
        if len(owners) != 1:
            return full, "full suite for mixed modules or an empty diff"
        owner = owners.pop()
        proposed = []
        for test in full:
            test_owner = declared_owner((root / test).read_text(encoding="utf-8"))
            if test_owner == owner or test_owner not in modules:
                proposed.append(test)
    except (OSError, SyntaxError, ValueError, subprocess.CalledProcessError, ModuleInventoryError) as error:
        return full, f"full suite because scope could not be determined ({error})"
    return proposed, f"{owner} and shared tests"


def compare_test_run(full: list[str], proposed: list[str], outcomes: dict[str, str]) -> dict:
    return {
        "full": full,
        "proposed": proposed,
        "missing_from_full_run": sorted(set(full) - outcomes.keys()),
        "unexpected_in_full_run": sorted(outcomes.keys() - set(full)),
        "failed_outside_proposal": sorted(
            path for path in set(full) - set(proposed) if outcomes.get(path) == "fail"
        ),
    }


def report(base: str, lane: str, full: list[str], outcomes: dict[str, str]) -> None:
    proposed, reason = proposed_tests(base, full)
    evidence = compare_test_run(full, proposed, outcomes)
    print(json.dumps({"lane": lane, "reason": reason, **evidence}))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with Path(summary).open("a", encoding="utf-8") as stream:
            stream.write(f"### Test selection in shadow mode ({lane})\n\n")
            stream.write(f"{reason}. Ran {len(outcomes)} tests from a full plan of {len(full)}. ")
            stream.write(f"The proposed plan contains {len(proposed)} tests.\n\n")
            for key, label in (
                ("missing_from_full_run", "Missing from the full run"),
                ("unexpected_in_full_run", "Unexpected in the full run"),
                ("failed_outside_proposal", "Failures that scoped CI would have skipped"),
                ("full", "Full plan"),
                ("proposed", "Proposed plan"),
            ):
                paths = evidence[key]
                stream.write(f"<details><summary>{label} ({len(paths)})</summary>\n\n")
                stream.writelines(f"- `{path}`\n" for path in paths)
                stream.write("\n</details>\n\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    parser.add_argument("--lane", required=True)
    parser.add_argument("--full", required=True, type=Path)
    parser.add_argument("--results", required=True, type=Path)
    args = parser.parse_args()
    full = args.full.read_text(encoding="utf-8").splitlines()
    outcomes = {}
    for line in args.results.read_text(encoding="utf-8").splitlines():
        status, path = line.split("\t", 1)
        if status not in {"pass", "fail"} or path in outcomes:
            raise ValueError(f"Invalid or repeated test result for {path}")
        outcomes[path] = status
    report(args.base, args.lane, full, outcomes)


if __name__ == "__main__":
    main()
