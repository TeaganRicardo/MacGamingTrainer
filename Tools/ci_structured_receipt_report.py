#!/usr/bin/env python3
"""Corroborate v1 Actions test receipts with independent GitHub evidence.

Read-only. A corroborated report is never an input to job scheduling or a gate.
"""

from __future__ import annotations

import argparse
import ast
import base64
from collections import Counter
from contextlib import suppress
from functools import cache
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import re
import selectors
import signal
import stat
import subprocess
import tempfile
from time import monotonic
from zipfile import ZIP_DEFLATED, ZIP_STORED, BadZipFile, ZipFile
from zlib import error as DeflateError

import ci_test_reuse_report as history

REPO = history.REPO
LIMIT = 256 * 1024
ZIP_LIMIT = LIMIT + 4096
PAYLOAD = "mgt-test-receipt.json"
MODE = "report-only; no gate, job, or package is reused"
NAME = r"[A-Za-z0-9_.-]{1,160}"
SECONDS = r"[0-9]+(?:\.[0-9]+)?s"
TEST = r"(?:Modules/[A-Za-z0-9_-]+/)?tests/test_[A-Za-z0-9_.-]+\.py"
require = history.require


def fields(value, expected, label):
    require(isinstance(value, dict) and value.keys() == set(expected.split()), f"unexpected {label} schema")


def unique_fields(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate JSON field: {key}")
        result[key] = value
    return result


def artifact_envelope(artifact):
    size, digest = artifact["size_in_bytes"], artifact["digest"]
    require(
        artifact["expired"] is False
        and type(size) is int
        and 0 < size <= ZIP_LIMIT
        and isinstance(digest, str)
        and re.fullmatch(r"sha256:[0-9a-f]{64}", digest),
        "receipt archive size, expiry or service digest is invalid",
    )


def unpack(archive, artifact):
    artifact_envelope(artifact)
    require(
        len(archive) == artifact["size_in_bytes"] and artifact["digest"] == f"sha256:{sha256(archive).hexdigest()}",
        "receipt archive size or service digest differs",
    )
    with ZipFile(BytesIO(archive)) as container:
        entries = container.infolist()
        require(len(entries) == 1, "receipt archive must contain one file")
        item = entries[0]
        require(
            item.filename == PAYLOAD
            and not item.is_dir()
            and stat.S_IFMT(item.external_attr >> 16) in (0, stat.S_IFREG)
            and 0 < item.file_size <= LIMIT
            and not item.flag_bits & 1
            and item.compress_type in (ZIP_STORED, ZIP_DEFLATED),
            "unexpected archive member",
        )
        try:
            with container.open(item) as stream:
                data = stream.read(LIMIT + 1)
        except (BadZipFile, DeflateError) as error:
            raise history.NotEquivalent("malformed compressed receipt member") from error
        require(len(data) == item.file_size, "receipt payload length differs")
    return json.loads(data, object_pairs_hook=unique_fields)


def normalize_watchdog_lines(raw):
    # unittest's verbose runner can print its test name and "... " without
    # a newline immediately before the check's first watchdog start. Keep the
    # GitHub timestamp, scope prefix, and all watchdog fields verbatim.
    return re.sub(
        r"(?m)^(\S+ (?:\[[\w-]+\] )?)test_[\w]+ \([\w.]+\) \.\.\. "
        r"(?=macos_fixture_watchdog_(?:start|done) )",
        r"\1",
        raw,
    )


def one_env(lines, key):
    found = {line.lstrip().removeprefix(key + ": ") for line in lines if line.startswith("  " + key + ": ")}
    require(len(found) == 1 and next(iter(found), ""), f"missing or conflicting logged {key}")
    return next(iter(found))


def native_requirement(source):
    assigned = [
        n.value
        for n in ast.parse(source).body
        if isinstance(n, ast.Assign)
        and any(isinstance(t, ast.Name) and t.id == "MGT_NATIVE_NUMERIC_COVERAGE" for t in n.targets)
    ]
    require(len(assigned) <= 1, "ambiguous checked-source native coverage declaration")
    if not assigned:
        return None
    pair = ast.literal_eval(assigned[0])
    require(
        isinstance(pair, tuple) and len(pair) == 2 and all(isinstance(x, str) and re.fullmatch(NAME, x) for x in pair),
        "invalid checked-source native coverage declaration",
    )
    return {"journey": pair[0], "completion": pair[1]}


def watchdog(rows, scope):
    require(isinstance(rows, list), "missing watchdog capture list")
    pending = Counter()
    results = []
    for row in rows:
        require(isinstance(row, dict) and row.get("phase") in ("start", "done"), "invalid watchdog phase")
        phase = row["phase"]
        expected = {"phase", "journey", "profile", "budget", "provisional"}
        optional = {"wrapper_step"}
        if phase == "done":
            expected |= {"elapsed", "returncode"}
            optional.add("native_completion")
        require(
            expected <= row.keys() <= expected | optional and type(row["provisional"]) is bool,
            "unexpected watchdog fields",
        )
        for key in row.keys() & {"journey", "profile", "wrapper_step", "native_completion"}:
            pattern = r"[A-Za-z0-9_./-]{1,160}" if key == "wrapper_step" else NAME
            require(isinstance(row[key], str) and re.fullmatch(pattern, row[key]), "invalid watchdog label")
        require(isinstance(row["budget"], str) and re.fullmatch(SECONDS, row["budget"]), "invalid watchdog budget")
        desc = f"journey={row['journey']} profile={row['profile']} budget={row['budget']}"
        if row["provisional"]:
            desc += " provisional=true"
        wrapper = f" wrapper_step={row['wrapper_step']}" if "wrapper_step" in row else ""
        key = (scope, desc, wrapper)
        if phase == "start":
            pending[key] += 1
        else:
            require(
                pending[key] > 0
                and isinstance(row["elapsed"], str)
                and re.fullmatch(SECONDS, row["elapsed"])
                and type(row["returncode"]) is int,
                "unmatched or invalid watchdog terminal result",
            )
            pending[key] -= 1
            marker = f" native_completion={row['native_completion']}" if "native_completion" in row else ""
            results.append((*key, str(row["returncode"]), marker))
    require(not any(pending.values()), "structured watchdog start is missing a terminal result")
    return sorted(results)


def scope_proof(scope, platform, actual, sha, tree, gh):
    fields(scope, "platform scope shard checkout plan native_requirements observe", "scope")
    name = scope["scope"]
    require(
        scope["platform"] == platform
        and scope["shard"] == actual["shard"]
        and scope["checkout"]
        == {"commit": sha, "tree": tree, "tracked_clean_before": True, "tracked_clean_after": True}
        and all(scope["checkout"][key] is True for key in ("tracked_clean_before", "tracked_clean_after")),
        "scope checkout, shard or tracked cleanliness differs",
    )
    plan, observed = scope["plan"], scope["observe"]
    require(
        isinstance(plan, list)
        and all(isinstance(x, str) and re.fullmatch(TEST, x) for x in plan)
        and plan == actual["entries"]
        and isinstance(observed, list)
        and len(plan) == len(observed),
        "structured plan differs from the complete logged scope",
    )
    requirements = {}
    if platform == "macos":
        for path in plan:
            requirement = native_requirement(gh.source(sha, path))
            if requirement:
                requirements[path] = requirement
    require(scope["native_requirements"] == requirements, "native requirements differ from checked source")
    markers, signatures = [], []
    for path, result in zip(plan, observed, strict=True):
        fields(result, "test started result watchdog", "test")
        require(
            result["test"] == path and result["started"] is True and result["result"] == "pass",
            "test is missing its successful execution",
        )
        terminal = watchdog(result["watchdog"], name if platform == "linux" else "")
        if path in requirements:
            wanted = requirements[path]
            require(
                any(
                    row.get("phase") == "done"
                    and row.get("returncode") == 0
                    and row.get("journey") == wanted["journey"]
                    and row.get("native_completion") == wanted["completion"]
                    for row in result["watchdog"]
                ),
                "missing checked-source native completion",
            )
        markers.extend(terminal)
        signatures.append((path, terminal))
    return markers, (name, signatures, requirements)


def normalize_receipt(receipt, run, job, platform, ref, checkout, raw, gh, number):
    fields(receipt, "schema github runner plan scopes", "receipt")
    require(type(receipt["schema"]) is int and receipt["schema"] == 1, "unsupported structured receipt version")
    repo_id, sha, tree = run["repository"]["id"], checkout["sha"], checkout["tree"]["sha"]
    fields(
        receipt["github"],
        "repository repository_id workflow_path workflow_ref workflow_sha ref run_id "
        "run_attempt job check_run_id event",
        "GitHub",
    )
    linux = platform == "linux"
    workflow = history.PLATFORMS["linux" if linux else "mac"][0]
    wanted = {
        "repository": REPO,
        "repository_id": str(repo_id),
        "workflow_path": workflow,
        "workflow_ref": f"{REPO}/{workflow}@{ref}",
        "workflow_sha": sha,
        "ref": ref,
        "run_id": str(run["id"]),
        "run_attempt": str(run["run_attempt"]),
        "job": "checks" if linux else "tests",
        "check_run_id": str(job["id"]),
        "event": run["event"],
    }
    require(receipt["github"] == wanted, "structured GitHub identity does not match actual run/job/checkout")

    raw = normalize_watchdog_lines(raw)
    log = history.body(raw)
    logged = history.parse_log("linux" if linux else "mac", raw, sha, number)
    plan = receipt["plan"]
    fields(plan, "base full matrix selected", "planner")
    prefix = "checks (" if linux else "tests ("
    name = one_env(log, "MGT_RECEIPT_LANE_NAME")
    baseline = one_env(log, "MGT_RECEIPT_PLAN_BASE")
    matrix = json.loads(one_env(log, "MGT_RECEIPT_MATRIX"), object_pairs_hook=unique_fields)
    full = one_env(log, "MGT_RECEIPT_PLAN_FULL")
    require(
        re.fullmatch(history.SHA, baseline)
        and full in ("0", "1")
        and plan["base"] == baseline
        and plan["full"] is (full == "1")
        and plan["matrix"] == matrix,
        "structured planner fields differ from hosted job inputs",
    )
    if number is not None:
        require(checkout["parents"][0]["sha"] == baseline, "planner base differs from checked PR candidate base")
    found = [row for row in matrix if row["name"] == name and row["scopes"] == logged["scheduled_scopes"]]
    require(
        len(found) == 1
        and found[0] == plan["selected"]
        and job["name"] == f"{prefix}{name})"
        and one_env(log, "MGT_RECEIPT_CHECK_RUN_ID") == str(job["id"]),
        "different matrix job or selected scopes",
    )

    runner = receipt["runner"]
    common = "platform environment arch image_os image_version lang locale language python swift test_full" + (
        "" if linux else " sdk sdk_build xcode"
    )
    fields(runner, common, "runner")
    lang = logged["environment"]
    image, version = logged["image"]
    expected_arch = "X64" if linux else "ARM64"
    versions = {
        m[1]
        for line in log
        if (m := re.fullmatch(r"Successfully set up CPython \(([\d.]+)\)" if linux else r"Python ([\d.]+): /.+", line))
    }
    require(
        runner["platform"] == platform
        and runner["environment"] == "github-hosted"
        and runner["arch"] == expected_arch
        and logged["toolchain"]["arch"] == ("x86_64" if linux else "arm64")
        and runner["image_version"] in (None, version)
        and (
            runner["image_os"] is None or isinstance(runner["image_os"], str) and re.fullmatch(NAME, runner["image_os"])
        )
        and (runner["lang"], runner["locale"], runner["language"]) == (lang["LANG"], lang["LC_ALL"], lang["LANGUAGE"])
        and runner["test_full"] is (lang["MGT_CI_FULL"] == "1")
        and versions == {runner["python"]}
        and runner["swift"] == logged["toolchain"]["swiftc_version"],
        "structured toolchain or mode differs from hosted evidence",
    )
    if not linux:
        xcode = re.fullmatch(r"Xcode ([\d.]+)\nBuild version ([A-Za-z0-9]+)", runner["xcode"])
        require(
            xcode is not None
            and f"/Xcode_{xcode[1]}.app/" in logged["toolchain"]["developer_dir"]
            and runner["sdk"] == logged["toolchain"]["sdk_version"]
            and runner["sdk_build"] == one_env(log, "MGT_RECEIPT_SDK_BUILD"),
            "structured Xcode/SDK differs from hosted evidence",
        )

    scopes = receipt["scopes"]
    require(
        isinstance(scopes, list)
        and all(isinstance(s, dict) for s in scopes)
        and [s.get("scope") for s in scopes] == logged["scheduled_scopes"],
        "whole scheduled scope absent from artifact",
    )
    terminals, checked = [], []
    for scope in scopes:
        markers, sig = scope_proof(scope, platform, logged["plan"][scope["scope"]], sha, tree, gh)
        terminals.extend(markers)
        checked.append(sig)
    # Sidecars can retain hidden child output markers that the normal test
    # log intentionally does not print. Every visible terminal must still be
    # accounted for as an exact member of the structured result multiset.
    require(Counter(logged["watchdogs"]) <= Counter(terminals), "structured watchdog is missing a logged result")
    return {
        "plan": {"full": plan["full"], "matrix": matrix, "selected": plan["selected"]},
        "runner": runner,
        "image": [image, version],
        "scopes": checked,
        "observed_test_count": sum(len(e[1]) for e in checked),
        "watchdog_done": len(terminals),
        "logged_watchdog_done": len(logged["watchdogs"]),
    }


def read_download(command, *, limit=ZIP_LIMIT, timeout=60):
    """Bound downloaded bytes and time, including a child holding stdout."""
    proc = subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=0,
        start_new_session=True,
    )
    deadline = monotonic() + timeout
    data = bytearray()
    completed = False
    try:
        assert proc.stdout is not None
        with selectors.DefaultSelector() as ready:
            ready.register(proc.stdout, selectors.EVENT_READ)
            while len(data) <= limit:
                remaining = deadline - monotonic()
                require(remaining > 0 and ready.select(remaining), "receipt download timed out")
                chunk = os.read(proc.stdout.fileno(), min(65536, limit + 1 - len(data)))
                if not chunk:
                    break
                data.extend(chunk)
        require(len(data) <= limit, "receipt download exceeds its size limit")
        status = proc.wait(timeout=max(0, deadline - monotonic()))
        completed = True
        require(status == 0 and data, "receipt download failed")
        return bytes(data)
    except subprocess.TimeoutExpired as error:
        raise history.NotEquivalent("receipt download timed out") from error
    finally:
        if not completed:
            # Only this download owns the separate session/process group. Its
            # helpers cannot keep the inherited pipe or caller waiting.
            with suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            with suppress(subprocess.TimeoutExpired):
                proc.wait(timeout=1)
        if proc.stdout is not None:
            proc.stdout.close()


class GitHub(history.GitHub):
    @cache
    def data(self, path):
        return super().data(path)

    def log(self, id):
        return normalize_watchdog_lines(super().log(id))

    @cache
    def source(self, commit, path):
        data = self.data(f"contents/{path}?ref={commit}")
        require(
            data["type"] == "file" and data["path"] == path and data["encoding"] == "base64",
            "checked source not available",
        )
        return base64.b64decode(data["content"]).decode("utf-8")

    def archive(self, artifact_id):
        require(type(artifact_id) is int and artifact_id > 0, "invalid GitHub artifact ID")
        path = self.cache / f"artifact-{artifact_id}.zip"
        if not path.exists() and not self.offline:
            data = read_download(
                ["gh", "api", "--allow-escape-sequences", f"repos/{REPO}/actions/artifacts/{artifact_id}/zip"]
            )
            path.write_bytes(data)
        with path.open("rb") as stream:
            return stream.read(ZIP_LIMIT + 1)


def verify_run(platform, run_id, number, gh):
    label = "linux" if platform == "linux" else "mac"
    base = f"actions/runs/{run_id}"
    run = gh.data(base)
    repo_id = run["repository"]["id"]
    require(
        run["id"] == run_id
        and run["repository"]["full_name"] == REPO
        and run["head_repository"]["id"] == repo_id
        and run["run_attempt"] == 1
        and history.completed(run)
        and run["path"] == history.PLATFORMS[label][0],
        "incomplete or unexpected Actions run",
    )
    if number is None:
        require(run["event"] == "push" and run["head_branch"] == "main", "not a main push")
        ref = "refs/heads/main"
    else:
        pr = gh.data(f"pulls/{number}")
        require(
            run["event"] == "pull_request"
            and pr["number"] == number
            and pr["base"]["ref"] == "main"
            and pr["head"]["sha"] == run["head_sha"]
            and all(p["number"] == number for p in run["pull_requests"]),
            "not the nominated main PR run",
        )
        ref = f"refs/pull/{number}/merge"
    jobs = gh.data(base + "/attempts/1/jobs?per_page=100")
    require(jobs["total_count"] == len(jobs["jobs"]), "truncated workflow jobs list")
    _, scope, lanes = history.inventory(label, run, jobs["jobs"])
    _, sha = history.checkout_receipt(history.body(gh.log(scope["id"])), number)
    checkout = gh.data(f"git/commits/{sha}")
    require(checkout["sha"] == sha and re.fullmatch(history.SHA, checkout["tree"]["sha"]), "no exact checked Git tree")
    require(
        (number is None and sha == run["head_sha"])
        or (number is not None and len(checkout["parents"]) == 2 and checkout["parents"][1]["sha"] == run["head_sha"]),
        "job checkout differs from its run event",
    )

    artifacts = gh.data(base + "/artifacts?per_page=100")
    require(artifacts["total_count"] == len(artifacts["artifacts"]), "truncated artifact list")
    seen = []
    for name, job in lanes.items():
        for step in ("Assemble test evidence (report only)", "Upload test evidence (report only)"):
            history.steps_ok(job, step)
        expected = f"mgt-test-receipt-{platform}-{run_id}-1-{job['id']}"
        found = [a for a in artifacts["artifacts"] if a["name"] == expected]
        require(len(found) == 1, f"{name}: missing or duplicate named artifact")
        artifact = found[0]
        published = artifact["workflow_run"]
        require(
            published["id"] == run_id
            and published["repository_id"] == published["head_repository_id"] == repo_id
            and published["head_sha"] == run["head_sha"],
            "artifact API provenance differs",
        )
        at, start, end = (
            history.instant(value, name) for value in (artifact["created_at"], job["started_at"], job["completed_at"])
        )
        require(start <= at <= end, "artifact upload lies outside its job")
        artifact_envelope(artifact)
        receipt = unpack(gh.archive(artifact["id"]), artifact)
        proof = normalize_receipt(receipt, run, job, platform, ref, checkout, gh.log(job["id"]), gh, number)
        seen.append((name, job["id"], artifact["id"], proof))
    matrix = seen[0][3]["plan"]["matrix"]
    prefix = "checks" if platform == "linux" else "tests"
    scheduled = [f"{prefix} ({row['name']})" for row in matrix]
    require(
        all(proof["plan"]["matrix"] == matrix for _, _, _, proof in seen)
        and len(scheduled) == len(lanes)
        and set(scheduled) == set(lanes),
        "executed test jobs do not exhaust a common scheduled matrix",
    )
    return seen


def summarize(rows):
    return [
        {
            "lane": name,
            "job": job,
            "artifact": artifact,
            **{k: proof[k] for k in ("observed_test_count", "watchdog_done", "logged_watchdog_done")},
        }
        for name, job, artifact, proof in rows
    ]


def matchup(platform, pr, candidate_run, main_run, gh):
    label = "mac" if platform == "macos" else "linux"
    legacy = history.verify(label, pr, candidate_run, main_run, gh)
    prior = verify_run(platform, candidate_run, pr, gh)
    main = verify_run(platform, main_run, None, gh)
    lhs = {x[0]: x[3] for x in prior}
    rhs = {x[0]: x[3] for x in main}
    require(lhs == rhs, "structured test plans, toolchain, or per-test outcomes differ")
    return {
        "matched": True,
        "mode": MODE,
        "prior": summarize(prior),
        "main": summarize(main),
        "main_test_runner_seconds": legacy["main_test_runner_seconds"],
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("platform", choices=["linux", "macos"])
    p.add_argument("run", type=int)
    p.add_argument("--pr", type=int)
    p.add_argument("--main", type=int, help="optional real main push run for a directional PR→main comparison")
    p.add_argument("--cache", type=Path)
    p.add_argument("--offline", action="store_true")
    a = p.parse_args()
    if a.offline and not a.cache or a.main and not a.pr:
        p.error("--offline requires --cache; --main requires --pr")
    with tempfile.TemporaryDirectory(prefix="mgt-structured-receipts-") as temporary:
        gh = GitHub(a.cache or Path(temporary), a.offline)
        try:
            result = (
                matchup(a.platform, a.pr, a.run, a.main, gh)
                if a.main
                else {"verified_run": a.run, "mode": MODE, "lanes": summarize(verify_run(a.platform, a.run, a.pr, gh))}
            )
        except history.NotEquivalent as e:
            print(json.dumps({"matched": False, "mode": MODE, "reason": str(e)}))
            return 1
        except (
            BadZipFile,
            OSError,
            SyntaxError,
            KeyError,
            TypeError,
            ValueError,
            IndexError,
            subprocess.SubprocessError,
        ) as e:
            print(
                json.dumps(
                    {"matched": False, "mode": MODE, "reason": f"incomplete or invalid receipt ({type(e).__name__})"}
                )
            )
            return 2
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
