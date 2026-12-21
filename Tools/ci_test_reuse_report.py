#!/usr/bin/env python3
"""Compare actually executed PR/main test receipts and report duplicate runner time.

Read-only historical evidence, not an input to a required check or merge decision.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from dataclasses import dataclass
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

REPO = "TeaganRicardo/MacGamingTrainer"
PLATFORMS = {
    "mac": (".github/workflows/build2-macos.yml", "build", "tests (", "Run macOS tests (", "Require every macOS job"),
    "linux": (
        ".github/workflows/linux-contracts.yml",
        "backend-contracts",
        "checks (",
        "Run portable tests",
        "Require planned checks",
    ),
}
SHA = r"[0-9a-f]{40}"
REPORT_MODE = "report-only; no changes to artifacts, required checks, or routing"
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
ENTRY = r"(?:tests|Modules/[a-z0-9_]+/tests)/test_[\w]+\.py"
RECEIPT = re.compile(rf"(?:\[(?P<linux_scope>[\w]+)\] )?(?P<kind>==>|PASS:|FAIL:) (?P<path>{ENTRY})(?: \(\d+s\))?")
MAC_SUMMARY = re.compile(
    r"macOS checks \(([\w]+), shard (\d+/\d+)\): executed (\d+) of (\d+) scheduled \((\d+) passed, (\d+) failed; scope total (\d+)\)\."
)
LINUX_SUMMARY = re.compile(
    r"\[([\w]+)\] Portable checks \(([\w]+)\): executed (\d+) of (\d+) scheduled \((\d+) passed, (\d+) failed\)\."
)


class NotEquivalent(ValueError):
    """The supplied runs do not prove equivalent test work."""


def require(ok, reason):
    if not ok:
        raise NotEquivalent(reason)


def completed(obj):
    return obj["status"] == "completed" and obj["conclusion"] == "success"


def instant(value, field):
    require(isinstance(value, str) and value, f"missing {field} timestamp")
    try:
        timestamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as error:
        raise NotEquivalent(f"invalid {field} timestamp") from error
    require(timestamp.tzinfo is not None, f"missing timezone in {field} timestamp")
    return timestamp


def body(log):
    return [
        ANSI.sub("", line).split(" ", 1)[1] for line in log.splitlines() if re.match(r"^\d{4}-\d\d-\d\dT\S+ ", line)
    ]


def checkout_receipt(lines, pr_number=None):
    # Only the pinned checkout action's commands, before the first Git SHA
    # receipt, are used to identify a PR. Raw REST can lose pull_requests
    # associations after a branch is deleted; it cannot override this ref.
    index = next(
        (i for i, line in enumerate(lines) if re.fullmatch(r"\[command\]\S+/git log -1 --format=%H", line)), -1
    )
    require(
        index >= 0 and index + 1 < len(lines) and re.fullmatch(SHA, lines[index + 1]), "missing checkout SHA receipt"
    )
    if pr_number is not None:
        refs = [
            m[1]
            for line in lines[:index]
            if (m := re.fullmatch(r"\[command\]\S+/git checkout(?: \S+)* refs/remotes/pull/(\d+)/merge", line))
        ]
        require(refs == [str(pr_number)], "checkout merge ref does not identify the requested PR")
    return index, lines[index + 1]


def watchdog_receipts(lines):
    # Launch records bind identity and wrapper step; result records also
    # contain elapsed time (not a coverage claim) and the actual outcome.
    identity = r"journey=\S+ profile=\S+ budget=\d+(?:\.\d+)?s(?: provisional=true)?"
    launch = re.compile(rf"({identity})( wrapper_step=\S+)?")
    result = re.compile(
        rf"({identity}) elapsed=\d+(?:\.\d+)?s returncode=(-?\d+)( wrapper_step=\S+)?( native_completion=\S+)?"
    )
    marker = re.compile(r"(?:\[(?P<scope>[\w-]+)\] )?macos_fixture_watchdog_(?P<phase>start|done) (?P<record>.*)")
    pending, receipts = Counter(), []
    for line in lines:
        m = marker.fullmatch(line)
        if not m:
            continue
        scope = m["scope"] or ""
        if m["phase"] == "start":
            start = launch.fullmatch(m["record"])
            require(start is not None, "malformed watchdog start receipt")
            pending[scope, start[1], start[2] or ""] += 1
            continue
        done = result.fullmatch(m["record"])
        require(done is not None, "malformed watchdog done receipt")
        ident = (scope, done[1], done[3] or "")
        require(pending[ident] > 0, "watchdog done has no matching prior start")
        pending[ident] -= 1
        # A fixture may intentionally verify a nonzero exit; retain it.
        receipts.append((*ident, done[2], done[4] or ""))
    require(not any(pending.values()), "watchdog start is missing a matching done")
    return sorted(receipts)


def declared_lane_scopes(log):
    # GitHub emits this matrix environment at the checkout step, before test
    # output. Multi-scope arrays span unprefixed continuation lines in raw logs.
    clean = ANSI.sub("", log)
    checkout = re.search(r"(?m)^\S+ \[command\]\S+/git log -1 --format=%H$", clean)
    require(checkout is not None, "missing checkout boundary for the scheduled scope plan")
    initial = clean[: checkout.start()]
    declarations = []
    for match in re.finditer(r"(?m)^\S+[ \t]+LANE_SCOPES:[ \t]*", initial):
        value, _ = json.JSONDecoder().raw_decode(initial, match.end())
        require(
            isinstance(value, list)
            and value
            and all(isinstance(scope, str) and re.fullmatch(r"[\w-]+", scope) for scope in value)
            and len(set(value)) == len(value),
            "invalid scheduled lane scopes",
        )
        declarations.append(value)
    require(
        declarations and all(row == declarations[0] for row in declarations),
        "missing or conflicting scheduled lane scopes",
    )
    return declarations[0]


def parse_log(platform, log, checkout, pr_number=None):
    lines = body(log)
    i, sha = checkout_receipt(lines, pr_number)
    require(sha == checkout, "job checkout differs")
    imgs = [i for i, s in enumerate(lines[:i]) if s.startswith("Image: ")]
    require(len(imgs) == 1 and lines[imgs[0] + 1].startswith("Version: "), "no unique hosted image/version")
    image = lines[imgs[0]][7:], lines[imgs[0] + 1][9:]
    require(image[0].startswith("xcode-" if platform == "mac" else "ubuntu-"), "unexpected hosted image")
    toolchains = []
    for line in lines:
        if line.lstrip().startswith("MGT_SWIFT_TEST_JOB_TOOLCHAIN: {"):
            toolchains.append(json.loads(line.split(": ", 1)[1])["identity"])
    # Under the pinned workflow generation an actual test lane must emit its
    # Swift/SDK/architecture snapshot. Require all repeats to match.
    require(toolchains and all(s == toolchains[0] for s in toolchains), "missing/conflicting test toolchain")
    records = defaultdict(lambda: {"==>": Counter(), "PASS:": Counter(), "FAIL:": Counter()})
    scopes = {}
    for line in lines:
        m = RECEIPT.fullmatch(line)
        if m:
            k = m["linux_scope"] or "<mac>"
            require((platform == "linux") == bool(m["linux_scope"]), "entry receipt from wrong platform")
            records[k][m["kind"]][m["path"]] += 1
        match = (MAC_SUMMARY if platform == "mac" else LINUX_SUMMARY).fullmatch(line)
        if not match:
            continue
        if platform == "mac":
            scope, shard, started, planned, passed, failed, total = match.groups()
            require(shard == "1/1" and planned == total, "incomplete macOS test shard")
            key = "<mac>"
        else:
            scope, repeated, started, planned, passed, failed = match.groups()
            require(scope == repeated, "Linux scope mismatch")
            shard, key = "1/1", scope
        require(scope not in scopes, "duplicate scope completion")
        entries = records.pop(key, None)
        require(entries is not None and not entries["FAIL:"], "empty or failing test scope")
        require(
            entries["==>"] == entries["PASS:"] and all(n == 1 for n in entries["==>"].values()),
            "missing, duplicate or unmatched test execution",
        )
        require(
            int(started) == int(planned) == int(passed) == len(entries["PASS:"]) > 0 and failed == "0",
            "execution count differs from planned scope",
        )
        scopes[scope] = {"shard": shard, "entries": sorted(entries["PASS:"])}
    require(scopes and not records, "missing scope completion or dangling test receipt")
    declared = declared_lane_scopes(log)
    require(
        scopes.keys() == set(declared),
        f"executed scopes differ from scheduled lane: expected {declared}, saw {sorted(scopes)}",
    )

    env = {}
    keys = ("MGT_CI_FULL", "LANG", "LC_ALL", "LANGUAGE")
    if platform == "mac":
        keys += ("LANE_SHARD", "MGT_MACOS_RUNNER_LABEL")
    for key in keys:
        values = {line.lstrip().removeprefix(key + ": ") for line in lines if line.lstrip().startswith(key + ": ")}
        require(len(values) == 1, f"missing/conflicting {key} test-mode evidence")
        env[key] = values.pop()
    watchdogs = watchdog_receipts(lines)
    require(platform != "mac" or watchdogs, "no macOS native watchdog receipts")
    return {
        "image": image,
        "toolchain": toolchains[0],
        "environment": env,
        "scheduled_scopes": declared,
        "plan": scopes,
        "watchdogs": watchdogs,
    }


def workflow_pair(platform, pr, prior, main, pr_sha, main_sha, git_pr, git_main):
    path = PLATFORMS[platform][0]
    require(pr["merged"] and pr["base"]["ref"] == "main", "not a merged main PR")
    repo_id = pr["base"]["repo"]["id"]
    require(pr["head"]["repo"]["id"] == repo_id, "forked PR")
    require(
        pr["head"]["sha"] == prior["head_sha"] and pr["merge_commit_sha"] == main["head_sha"],
        "run metadata is not the PR's merged head and resulting main commit",
    )
    require(
        prior["event"] == "pull_request" and main["event"] == "push" and main["head_branch"] == "main",
        "wrong run events or target branch",
    )
    require(prior["workflow_id"] == main["workflow_id"], "different workflow identity")
    for run in (prior, main):
        require(
            run["path"] == path and run["repository"]["id"] == run["head_repository"]["id"] == repo_id,
            "different workflow path or untrusted repository",
        )
        require(completed(run) and run["run_attempt"] == 1, "non-green, incomplete, or retried workflow")
    require(
        main_sha == main["head_sha"] and git_main["sha"] == main_sha and git_pr["sha"] == pr_sha,
        "unexpected checked-out commit",
    )
    pparents = [p["sha"] for p in git_pr["parents"]]
    mparents = [p["sha"] for p in git_main["parents"]]
    require(len(mparents) == 1 and pparents == mparents + [prior["head_sha"]], "PR was tested on a different main base")
    require(git_pr["tree"]["sha"] == git_main["tree"]["sha"], "candidate and main Git trees differ")
    return git_main["tree"]["sha"]


def steps_ok(job, step, prefix=False):
    matches = (lambda s: s.startswith(step)) if prefix else (lambda s: s == step)
    steps = [s for s in job["steps"] if matches(s["name"])]
    require(len(steps) == 1 and completed(steps[0]), f"{job['name']}: required step not recorded successful")


def inventory(platform, run, jobs):
    _, gate, prefix, check, require_step = PLATFORMS[platform]
    g = [j for j in jobs if j["name"] == gate]
    s = [j for j in jobs if j["name"] == "scope"]
    require(
        len(g) == len(s) == 1 and all(completed(j) and j["run_id"] == run["id"] for j in g + s),
        "missing or unsuccessful scope/gate",
    )
    steps_ok(g[0], require_step)
    out = {}
    for job in jobs:
        if not job["name"].startswith(prefix):
            require(
                job["name"] in ("scope", gate, "app", "diagnostics")
                or re.fullmatch(r"diagnostics \([\w-]+\)", job["name"]),
                "unclassified job in workflow",
            )
            continue
        require(
            job["name"] not in out and completed(job) and job["run_id"] == run["id"],
            "duplicated, missing, or non-green test lane",
        )
        require(
            job["runner_group_name"] == "GitHub Actions"
            and job["runner_id"]
            and isinstance(job["runner_name"], str)
            and job["runner_name"].startswith("GitHub Actions "),
            "not a GitHub-hosted test lane",
        )
        steps_ok(job, check, prefix=(platform == "mac"))
        out[job["name"]] = job
    require(out, "no executed test lanes")
    return g[0], s[0], out


def compare_lane(name, prior_job, main_job, prior_receipt, main_receipt):
    require(prior_job["labels"] == main_job["labels"], f"{name}: hosted labels differ")
    for k in ("image", "toolchain", "environment", "scheduled_scopes", "plan", "watchdogs"):
        if prior_receipt[k] == main_receipt[k]:
            continue
        details = ""
        if k == "environment":
            changes = [
                f"{field}: {value} → {main_receipt[k][field]}"
                for field, value in prior_receipt[k].items()
                if value != main_receipt[k][field]
            ]
            details = "; " + ", ".join(changes)
        raise NotEquivalent(f"{name}: actual {k} differs{details}")
    return sum(len(s["entries"]) for s in main_receipt["plan"].values())


def verify(platform, pnum, prior_id, main_id, gh):
    prior = gh.data(f"actions/runs/{prior_id}")
    main = gh.data(f"actions/runs/{main_id}")
    pr = gh.data(f"pulls/{pnum}")
    require((pr["number"], prior["id"], main["id"]) == (pnum, prior_id, main_id), "unexpected GitHub object identity")
    require(pr["merged"] and pr["base"]["ref"] == "main", "not a merged main PR")
    pjobs = gh.data(f"actions/runs/{prior_id}/attempts/1/jobs?per_page=100")
    mjobs = gh.data(f"actions/runs/{main_id}/attempts/1/jobs?per_page=100")
    require(all(d["total_count"] == len(d["jobs"]) for d in (pjobs, mjobs)), "truncated workflow jobs list")
    pg, ps, pi = inventory(platform, prior, pjobs["jobs"])
    mg, ms, mi = inventory(platform, main, mjobs["jobs"])
    # GitHub may create the main workflow run after the merge. A PR result
    # arriving during that gap was not available when the tree landed.
    gate_at = instant(pg["completed_at"], "prior gate completion")
    merged_at = instant(pr["merged_at"], "PR merge")
    workflow_at = instant(main["created_at"], "main workflow creation")
    require(gate_at < merged_at <= workflow_at, "prior check did not pass before the recorded PR merge")
    require(pi.keys() == mi.keys(), "planned test lane sets differ")
    linked = prior["pull_requests"]
    require(
        isinstance(linked, list) and all(item["number"] == pnum for item in linked),
        "Actions API associates the producer with a different PR",
    )
    _, lhs = checkout_receipt(body(gh.log(ps["id"])), pnum)
    _, rhs = checkout_receipt(body(gh.log(ms["id"])))
    tree = workflow_pair(
        platform, pr, prior, main, lhs, rhs, gh.data(f"git/commits/{lhs}"), gh.data(f"git/commits/{rhs}")
    )

    def check_lane(name):
        p, m = pi[name], mi[name]
        pr_receipt = parse_log(platform, gh.log(p["id"]), lhs, pnum)
        mr = parse_log(platform, gh.log(m["id"]), rhs)
        entries = compare_lane(name, p, m, pr_receipt, mr)
        start, end = (instant(m[k], f"{name} {k}") for k in ("started_at", "completed_at"))
        active = int((end - start).total_seconds())
        require(active > 0, f"{name}: invalid assigned runner time")
        return name, entries, p["id"], m["id"], active, len(mr["watchdogs"])

    with ThreadPoolExecutor(max_workers=5) as pool:
        lanes = list(pool.map(check_lane, sorted(pi)))
    return {
        "equivalent_test_receipts": True,
        "mode": REPORT_MODE,
        "platform": platform,
        "pr": pnum,
        "prior_run": prior_id,
        "main_run": main_id,
        "tree": tree,
        "main_test_runner_seconds": sum(row[4] for row in lanes),
        "test_lanes": [
            {"name": n, "entries": c, "prior_job": p, "main_job": m, "main_runner_seconds": a, "watchdog_receipts": w}
            for n, c, p, m, a, w in lanes
        ],
    }


class GitHub:
    def __init__(self, cache: Path, offline: bool = False) -> None:
        self.cache = cache
        self.offline = offline
        if not offline:
            cache.mkdir(parents=True, exist_ok=True)

    def get(self, suffix, name):
        receipt = self.cache / name
        if not self.offline and (not name.endswith(".log") or not receipt.exists()):
            out = subprocess.run(
                ["gh", "api", "--allow-escape-sequences", f"repos/{REPO}/{suffix}"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                check=True,
            ).stdout
            with tempfile.NamedTemporaryFile(dir=self.cache, delete=False) as staged:
                staged.write(out)
            Path(staged.name).replace(receipt)
        return receipt.read_text(encoding="utf-8-sig")

    def data(self, suffix):
        return json.loads(self.get(suffix, re.sub(r"[^a-zA-Z0-9]+", "-", suffix) + ".json"))

    def log(self, id):
        return self.get(f"actions/jobs/{id}/logs", f"job-{id}.log")


@dataclass(frozen=True)
class Pair:
    platform: str
    pr: int
    prior_run: int
    main_run: int

    def __post_init__(self):
        if self.platform not in PLATFORMS or any(
            type(n) is not int or n <= 0 for n in (self.pr, self.prior_run, self.main_run)
        ):
            raise ValueError("expected mac/linux and positive PR and run IDs")


def evaluate(pair, gh):
    try:
        return verify(pair.platform, pair.pr, pair.prior_run, pair.main_run, gh)
    except NotEquivalent as error:
        outcome, reason = False, str(error)
    except (OSError, KeyError, IndexError, TypeError, ValueError, subprocess.CalledProcessError) as error:
        outcome, reason = None, f"incomplete report: {type(error).__name__}"
    return {
        "equivalent_test_receipts": outcome,
        "mode": REPORT_MODE,
        "platform": pair.platform,
        "pr": pair.pr,
        "prior_run": pair.prior_run,
        "main_run": pair.main_run,
        "reason": reason,
    }


def ledger(results):
    # Count each executed main job once, even if multiple equivalent PR runs are
    # presented. These seconds were spent; they are not realized savings.
    matched = defaultdict(dict)
    for result in results:
        if result["equivalent_test_receipts"] is True:
            for lane in result["test_lanes"]:
                matched[result["platform"]][lane["main_job"]] = lane["main_runner_seconds"]
    return {
        "mode": REPORT_MODE,
        "potential_duplicated_main_test_runner_seconds": {
            platform: sum(matched[platform].values()) for platform in PLATFORMS
        },
        "matched_pairs": sum(r["equivalent_test_receipts"] is True for r in results),
        "rejected_pairs": sum(r["equivalent_test_receipts"] is False for r in results),
        "incomplete_pairs": sum(r["equivalent_test_receipts"] is None for r in results),
        "pairs": results,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pair", nargs="*", metavar="PLATFORM PR PRIOR_RUN MAIN_RUN")
    parser.add_argument("--pairs", type=Path, help="JSON array of {platform, pr, prior_run, main_run} objects")
    parser.add_argument("--cache", type=Path, help="optional directory to keep GitHub receipts")
    parser.add_argument("--offline", action="store_true", help="replay --cache without API requests")
    args = parser.parse_args()
    if args.offline and args.cache is None:
        parser.error("--offline requires --cache")
    if (args.pairs is not None and args.pair) or (args.pairs is None and len(args.pair) != 4):
        parser.error("use --pairs FILE or PLATFORM PR PRIOR_RUN MAIN_RUN")
    try:
        if args.pairs is not None:
            manifest = json.loads(args.pairs.read_text(encoding="utf-8"))
            pairs = [Pair(**item) for item in manifest]
            if not pairs:
                raise ValueError("empty pair manifest")
        else:
            platform, pr, prior, main_run = args.pair
            pairs = [Pair(platform, int(pr), int(prior), int(main_run))]
    except (OSError, TypeError, ValueError) as error:
        parser.error(str(error))

    with tempfile.TemporaryDirectory(prefix="mgt-ci-test-reuse-") as temporary:
        gh = GitHub(args.cache or Path(temporary), args.offline)
        results = [evaluate(pair, gh) for pair in pairs]
    print(json.dumps(ledger(results) if args.pairs else results[0], indent=2))
    if any(result["equivalent_test_receipts"] is None for result in results):
        return 2
    if not args.pairs and results[0]["equivalent_test_receipts"] is False:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
