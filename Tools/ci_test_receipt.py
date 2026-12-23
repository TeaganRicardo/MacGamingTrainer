#!/usr/bin/env python3
"""Publish report-only evidence from the existing CI test lanes."""

from __future__ import annotations

import argparse
from collections import Counter
from collections.abc import Mapping
import json
import os
from pathlib import Path
import platform
import re
import subprocess

SHA = re.compile(r"[0-9a-f]{40}")
SCOPE = re.compile(r"[A-Za-z0-9_-]+")
SHARD = re.compile(r"[1-9][0-9]*/[1-9][0-9]*")
TEST = re.compile(r"(?:Modules/[A-Za-z0-9_-]+/)?tests/test_[A-Za-z0-9_.-]+\.py")
ATOM = re.compile(r"[A-Za-z0-9_.-]+")
WRAPPER = re.compile(r"[A-Za-z0-9_./-]+")
SECONDS = re.compile(r"[0-9]+(?:\.[0-9]+)?s")
LIMIT = 256 * 1024


def git(*args: str, root: Path) -> str:
    return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()


def checkout(root: Path = Path(".")) -> str:
    if git("status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none", root=root):
        raise ValueError("tracked checkout is dirty")
    commit, tree = git("rev-parse", "HEAD", "HEAD^{tree}", root=root).splitlines()
    if not SHA.fullmatch(commit) or not SHA.fullmatch(tree):
        raise ValueError("invalid Git checkout identity")
    return f"{commit}:{tree}"


def checkout_fields(identity: str, root: Path) -> dict:
    if identity != checkout(root):
        raise ValueError("checkout changed while tests ran")
    commit, tree = identity.split(":")
    return {"commit": commit, "tree": tree, "tracked_clean_before": True, "tracked_clean_after": True}


def bounded_text(path: Path) -> str:
    with path.open("rb") as file:
        raw = file.read(LIMIT + 1)
    if len(raw) > LIMIT:
        raise ValueError("test evidence exceeds its size limit")
    return raw.decode("utf-8")


def save(path: Path, value: dict) -> None:
    payload = json.dumps(value, ensure_ascii=True, sort_keys=True, separators=(",", ":")) + "\n"
    if len(payload.encode()) > LIMIT:
        raise ValueError("test receipt exceeds its size limit")
    with path.open("x", encoding="utf-8") as output:
        output.write(payload)


def metadata_value(value: str, field: str) -> str:
    if not value or len(value) > 1024 or any(ord(char) < 32 and char != "\n" for char in value):
        raise ValueError(f"missing or invalid CI {field}")
    return value


def watchdog_records(path: Path) -> list[dict]:
    """Retain selected public watchdog fields, never child output or raw logs."""
    if not path.is_file():
        raise ValueError("missing watchdog capture")
    records = []
    required = {"journey", "profile", "budget"}
    optional = {"provisional", "wrapper_step"}
    prefixes = {"macos_fixture_watchdog_start": "start", "macos_fixture_watchdog_done": "done"}
    for line in bounded_text(path).splitlines():
        phase, _, values = line.partition(" ")
        if phase not in prefixes:
            continue
        phase = prefixes[phase]
        fields = {}
        for word in values.split():
            key, sep, value = word.partition("=")
            if not sep or key in fields:
                raise ValueError("invalid watchdog record")
            fields[key] = value
        names = set(fields)
        accepted = required | optional
        mandatory = required
        if phase == "done":
            mandatory = required | {"returncode", "elapsed"}
            accepted |= {"returncode", "elapsed", "native_completion"}
        if not mandatory <= names <= accepted:
            raise ValueError("unexpected watchdog fields")
        for key in names & {"journey", "profile", "wrapper_step", "native_completion"}:
            pattern = WRAPPER if key == "wrapper_step" else ATOM
            if not pattern.fullmatch(fields[key]) or len(fields[key]) > 160:
                raise ValueError("invalid watchdog label")
        for key in names & {"budget", "elapsed"}:
            if not SECONDS.fullmatch(fields[key]):
                raise ValueError("invalid watchdog duration")
        if fields.get("provisional", "false") not in {"true", "false"}:
            raise ValueError("invalid watchdog provisional status")
        if phase == "done" and not re.fullmatch(r"-?[0-9]{1,10}", fields["returncode"]):
            raise ValueError("invalid watchdog return code")
        records.append({
            "phase": phase, "journey": fields["journey"], "profile": fields["profile"], "budget": fields["budget"],
            "provisional": fields.get("provisional") == "true",
            **{k: fields[k] for k in ("wrapper_step", "elapsed", "native_completion") if k in fields},
            **({"returncode": int(fields["returncode"])} if phase == "done" else {}),
        })
    return records


def validate_watchdogs(records: list[dict]) -> None:
    pending: Counter[tuple] = Counter()
    for row in records:
        phase = row.get("phase")
        fields = {"phase", "journey", "profile", "budget", "provisional"}
        optional = {"wrapper_step"}
        if phase == "done":
            fields |= {"returncode", "elapsed"}
            optional.add("native_completion")
        if not fields <= row.keys() <= fields | optional or phase not in ("start", "done"):
            raise ValueError("invalid watchdog evidence schema")
        for name in row.keys() & {"journey", "profile", "wrapper_step", "native_completion"}:
            pattern = WRAPPER if name == "wrapper_step" else ATOM
            if not isinstance(row[name], str) or not pattern.fullmatch(row[name]) or len(row[name]) > 160:
                raise ValueError("invalid watchdog label")
        if (type(row["provisional"]) is not bool or not SECONDS.fullmatch(row["budget"])
                or phase == "done" and (not SECONDS.fullmatch(row["elapsed"]) or type(row["returncode"]) is not int)):
            raise ValueError("invalid watchdog result")
        identity = (row["journey"], row["profile"], row["budget"], row["provisional"], row.get("wrapper_step"))
        if phase == "start":
            pending[identity] += 1
        elif pending[identity] > 0:
            pending[identity] -= 1
        else:
            raise ValueError("watchdog result without a matching start")
    if any(pending.values()):
        raise ValueError("watchdog evidence has a missing terminal result")


def scope_receipt(
    platform_name: str, scope: str, shard: str, before: str, lane: Path, output: Path, root: Path = Path(".")
) -> dict:
    if not SCOPE.fullmatch(scope) or not SHARD.fullmatch(shard):
        raise ValueError("invalid scope or shard")
    planned = bounded_text(lane / "scheduled-tests").splitlines()
    started = bounded_text(lane / "receipt-started").splitlines()
    results = bounded_text(lane / "test-results").splitlines()
    if (not planned or not all(TEST.fullmatch(path) for path in planned) or len(planned) != len(set(planned))
            or sorted(started) != sorted(planned)
            or sorted(results) != sorted(f"pass\t{path}" for path in planned)):
        raise ValueError("planned tests did not all start and pass exactly once")
    required = {}
    if platform_name == "macos":
        for line in bounded_text(lane / "numeric-contracts").splitlines():
            test, journey, marker = line.split("\t")
            if test in required or not TEST.fullmatch(test) or not ATOM.fullmatch(journey) or not ATOM.fullmatch(marker):
                raise ValueError("invalid native coverage declaration")
            required[test] = {"journey": journey, "completion": marker}
    receipt = {
        "platform": platform_name, "scope": scope, "shard": shard, "checkout": checkout_fields(before, root),
        "plan": planned, "native_requirements": {test: required[test] for test in planned if test in required},
        "observe": [
            {"test": path, "started": True, "result": "pass", "watchdog": watchdog_records(lane / "markers" / path)}
            for path in planned
        ],
    }
    validate_scope_tests(receipt)
    output.mkdir(parents=True, exist_ok=True)
    save(output / f"{scope}.json", receipt)
    return receipt


def validate_scope_tests(lane: dict) -> None:
    if set(lane) != {"platform", "scope", "shard", "checkout", "plan", "native_requirements", "observe"}:
        raise ValueError("unexpected per-scope receipt fields")
    planned = lane["plan"]
    observed = lane["observe"]
    if (not isinstance(planned, list) or not planned
            or not all(isinstance(path, str) and TEST.fullmatch(path) for path in planned)
            or len(planned) != len(set(planned)) or not isinstance(observed, list) or len(planned) != len(observed)):
        raise ValueError("invalid scope test sequence")
    requirements = lane["native_requirements"]
    if not isinstance(requirements, dict) or not requirements.keys() <= set(planned):
        raise ValueError("unexpected native coverage requirements")
    for test, entry in zip(planned, observed, strict=True):
        if (set(entry) != {"test", "started", "result", "watchdog"} or entry["test"] != test
                or entry["started"] is not True or entry["result"] != "pass" or not isinstance(entry["watchdog"], list)):
            raise ValueError("scope does not record an executed, passing test")
        watchdog = entry["watchdog"]
        validate_watchdogs(watchdog)
        if test in requirements:
            required = requirements[test]
            if (set(required) != {"journey", "completion"} or not ATOM.fullmatch(required["journey"])
                    or not ATOM.fullmatch(required["completion"])
                    or not any(row["phase"] == "done" and row["returncode"] == 0
                               and row["journey"] == required["journey"]
                               and row.get("native_completion") == required["completion"] for row in watchdog)):
                raise ValueError("required native coverage receipt missing")


def matrix_scopes(scopes: object) -> bool:
    return (isinstance(scopes, list) and bool(scopes)
            and all(isinstance(scope, str) and SCOPE.fullmatch(scope) for scope in scopes)
            and len(scopes) == len(set(scopes)))


def check_matrix(matrix: object, platform_name: str) -> None:
    required = {"name", "key", "scopes"} if platform_name == "linux" else {"name", "scopes", "shard"}
    if not isinstance(matrix, list) or not matrix:
        raise ValueError("invalid test job matrix")
    known = set()
    for entry in matrix:
        if not isinstance(entry, dict) or set(entry) != required or not matrix_scopes(entry["scopes"]):
            raise ValueError("invalid matrix entry")
        name = entry["name"]
        identifier = (name, entry.get("shard", "1/1"))
        if (not re.fullmatch(r"[A-Za-z0-9_+: -]{1,128}", name)
                or not SHARD.fullmatch(identifier[1]) or identifier in known
                or ("key" in entry and not re.fullmatch(r"[A-Za-z0-9_+-]{1,128}", entry["key"]))):
            raise ValueError("invalid test matrix job name or shard")
        known.add(identifier)


def job_receipt(
    platform_name: str, folder: Path, output: Path, env: Mapping[str, str], root: Path = Path(".")
) -> dict:
    def ci(key: str, pattern: str | None = None) -> str:
        result = metadata_value(env.get(key, ""), key)
        if pattern is not None and not re.fullmatch(pattern, result):
            raise ValueError(f"invalid CI {key}")
        return result

    workflow = {"linux": ".github/workflows/linux-contracts.yml", "macos": ".github/workflows/build2-macos.yml"}[
        platform_name
    ]
    repository = ci("GITHUB_REPOSITORY", r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
    workflow_ref = ci("GITHUB_WORKFLOW_REF")
    runner = ci("RUNNER_ENVIRONMENT")
    bitrise = (platform_name == "macos" and runner == "self-hosted"
               and env.get("MGT_MACOS_RUNNER_LABEL") == "mgt-bitrise-mac" and env.get("RUNNER_ARCH") == "ARM64")
    if not workflow_ref.startswith(f"{repository}/{workflow}@") or not (runner == "github-hosted" or bitrise):
        raise ValueError("unexpected workflow or runner")
    expected_commit = ci("GITHUB_SHA", SHA.pattern)
    if env.get("RUNNER_OS") != {"linux": "Linux", "macos": "macOS"}[platform_name]:
        raise ValueError("unexpected runner platform")
    sources = json.loads(ci("LANE_SCOPES"))
    matrix = json.loads(ci("MGT_RECEIPT_MATRIX"))
    name = ci("MGT_RECEIPT_LANE_NAME")
    shard = env.get("LANE_SHARD", "1/1")
    if not matrix_scopes(sources) or not SHARD.fullmatch(shard):
        raise ValueError("invalid test selection")
    check_matrix(matrix, platform_name)
    selected = [entry for entry in matrix if isinstance(entry, dict) and entry.get("name") == name
                and entry.get("scopes") == sources and entry.get("shard", "1/1") == shard]
    if len(selected) != 1 or {path.name for path in folder.glob("*.json")} != {f"{scope}.json" for scope in sources}:
        raise ValueError("missing, extra, or unplanned scope evidence")
    physical = checkout(root)
    commit, tree = physical.split(":")
    actual = {"commit": commit, "tree": tree, "tracked_clean_before": True, "tracked_clean_after": True}
    scopes = [json.loads(bounded_text(folder / f"{scope}.json")) for scope in sources]
    for name_of_scope, lane in zip(sources, scopes, strict=True):
        if (lane.get("platform"), lane.get("scope"), lane.get("shard"), lane.get("checkout")) != (
            platform_name, name_of_scope, shard, actual
        ):
            raise ValueError("test scope checkout or selection differs from job")
        validate_scope_tests(lane)
    if commit != expected_commit:
        raise ValueError("test checkout differs from the event checkout")
    receipt = {
        "schema": 1,
        "github": {
            "repository": repository, "repository_id": ci("GITHUB_REPOSITORY_ID", r"[1-9][0-9]*"),
            "workflow_path": workflow, "workflow_ref": workflow_ref, "workflow_sha": ci("GITHUB_WORKFLOW_SHA", SHA.pattern),
            "ref": ci("GITHUB_REF"), "run_id": ci("GITHUB_RUN_ID", r"[1-9][0-9]*"),
            "run_attempt": ci("GITHUB_RUN_ATTEMPT", r"[1-9][0-9]*"), "job": ci("GITHUB_JOB"),
            "check_run_id": ci("MGT_RECEIPT_CHECK_RUN_ID", r"[1-9][0-9]*"),
            "event": ci("GITHUB_EVENT_NAME", r"push|pull_request|schedule|workflow_dispatch"),
        },
        "runner": {
            "platform": platform_name, "environment": runner, "arch": ci("RUNNER_ARCH"),
            "image_os": ci("ImageOS") if env.get("ImageOS") else None,
            "image_version": ci("ImageVersion") if env.get("ImageVersion") else None, "lang": ci("LANG"),
            "locale": ci("LC_ALL"), "language": ci("LANGUAGE"), "python": platform.python_version(),
            "test_full": ci("MGT_CI_FULL", r"[01]") == "1",
        },
        "plan": {
            "base": ci("MGT_RECEIPT_PLAN_BASE", SHA.pattern), "full": ci("MGT_RECEIPT_PLAN_FULL", r"[01]") == "1",
            "matrix": matrix, "selected": selected[0],
        },
        "scopes": scopes,
    }
    identity = json.loads(env.get("MGT_SWIFT_TEST_JOB_TOOLCHAIN", "{}")).get("identity", {})
    receipt["runner"]["swift"] = metadata_value(identity.get("swiftc_version", ""), "Swift version")
    if bitrise:
        receipt["runner"]["pool_label"] = env["MGT_MACOS_RUNNER_LABEL"]
    if platform_name == "macos":
        receipt["runner"]["sdk"] = metadata_value(identity.get("sdk_version", ""), "SDK version")
        receipt["runner"]["sdk_build"] = ci("MGT_RECEIPT_SDK_BUILD")
        receipt["runner"]["xcode"] = ci("MGT_RECEIPT_XCODE")
    save(output, receipt)
    return receipt


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="command", required=True)
    actions.add_parser("checkout")
    scoped = actions.add_parser("scope")
    grouped = actions.add_parser("job")
    for action in (scoped, grouped):
        action.add_argument("platform", choices=("linux", "macos"))
    scoped.add_argument("scope")
    scoped.add_argument("shard")
    scoped.add_argument("before")
    scoped.add_argument("lane", type=Path)
    scoped.add_argument("output", type=Path)
    grouped.add_argument("folder", type=Path)
    grouped.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "checkout":
            print(checkout())
        elif args.command == "scope":
            scope_receipt(args.platform, args.scope, args.shard, args.before, args.lane, args.output)
        else:
            job_receipt(args.platform, args.folder, args.output, os.environ)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.CalledProcessError):
        parser.exit(2, "CI test receipt unavailable: incomplete or inconsistent evidence\n")


if __name__ == "__main__":
    main()
