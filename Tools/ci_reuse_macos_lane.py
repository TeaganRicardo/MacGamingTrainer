"""Default-off admission pilot for one macOS test lane; not wired into CI."""
from __future__ import annotations

import argparse
import base64
from dataclasses import dataclass
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import sys
import tempfile
from time import monotonic, sleep
from urllib.parse import quote

import ci_structured_receipt_report as receipts

history = receipts.history
require = history.require
PATH = ".github/workflows/build2-macos.yml"
REPO = history.REPO
LANE = "core+dave_the_diver+hades2"
JOB = f"tests ({LANE})"
SCOPES = ("core", "dave_the_diver", "hades2")
LABEL = "xcode-27"
IMAGE = "xcode-27-arm64"
ROOT = Path(__file__).resolve().parents[1]
PILOT = "MGT_MACOS_REUSE_PILOT"
READ_TOKEN = "MGT_MACOS_REUSE_READ_TOKEN"
LUA_MARKER = "MGT_MACOS_LUA_TOOLCHAIN_SHA256 "
XCODE_MARKER = "MGT_MACOS_XCODE_ACTUAL "
WITNESS_STEP = "Record actual macOS lane toolchain (report only)"
WITNESS_GROUP = "##[group]Run python3 Tools/ci_reuse_macos_lane.py --emit-toolchain-witness"
WITNESS_GROUPS = (WITNESS_GROUP, "##[group]Run bash Tools/ci_macos_toolchain_witness.sh")
DEADLINE = 120


def bounded_read(args, limit, deadline):
    # Keep GH and its helpers in the admission child's session so the outer
    # watchdog cancels the whole owned proof, including any in-flight download.
    require(monotonic() < deadline, "admission read timed out")
    proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
    data = bytearray()
    try:
        with selectors.DefaultSelector() as ready:
            ready.register(proc.stdout, selectors.EVENT_READ)
            while len(data) <= limit:
                remaining = deadline - monotonic()
                require(remaining > 0 and ready.select(remaining), "admission read timed out")
                chunk = os.read(proc.stdout.fileno(), min(65536, limit + 1 - len(data)))
                if not chunk:
                    break
                data.extend(chunk)
        require(len(data) <= limit, "admission response exceeds its bound")
        require(proc.wait(timeout=max(0, deadline - monotonic())) == 0 and data, "admission read failed")
        return bytes(data)
    finally:
        proc.stdout.close()
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=1)


class GitHub(receipts.GitHub):
    """No persistent or caller-provided evidence cache in the live path."""

    def __init__(self, cache, offline=False):
        super().__init__(cache, offline)
        # Finish read cleanup before the outer, whole-process-group watchdog.
        self.deadline = monotonic() + DEADLINE - 3

    def download(self, path, limit=16 * 1024 * 1024):
        return bounded_read(["gh", "api", "--allow-escape-sequences", path], limit,
                            min(self.deadline, monotonic() + 12))

    def archive(self, artifact_id):
        require(type(artifact_id) is int and artifact_id > 0, "invalid receipt archive ID")
        target = self.cache / f"artifact-{artifact_id}.zip"
        if not self.offline and not target.exists():
            target.write_bytes(self.download(f"repos/{REPO}/actions/artifacts/{artifact_id}/zip", receipts.ZIP_LIMIT))
        with target.open("rb") as source:
            return source.read(receipts.ZIP_LIMIT + 1)

    def get(self, suffix, name):
        target = self.cache / name
        if not self.offline and not target.exists():
            target.write_bytes(self.download(f"repos/{REPO}/{suffix}"))
        return target.read_text(encoding="utf-8-sig")

    def image_manifest(self, revision):
        target = self.cache / f"image-{revision}.md"
        if not self.offline and not target.exists():
            ref = quote(f"{IMAGE}/{revision}", safe="")
            data = json.loads(self.download(
                f"repos/actions/runner-images/contents/images/macos/{IMAGE}-Readme.md?ref={ref}", 128 * 1024,
            ))
            require(data["type"] == "file" and data["encoding"] == "base64"
                    and data["path"] == f"images/macos/{IMAGE}-Readme.md", "wrong official image manifest")
            target.write_bytes(base64.b64decode(data["content"]))
        return target.read_text()


@dataclass(frozen=True)
class Lane:
    repo: int
    run: int
    job: int
    commit: str
    parent: str
    tree: str
    matrix: list
    entries: dict
    runner: dict
    toolchain: dict
    foundation: str
    lua: str | None = None


def select(items, explanation):
    require(len(items) == 1, explanation)
    return items[0]


def listing(gh, endpoint, field):
    obj = gh.data(endpoint)
    require(len(obj[field]) == obj["total_count"], f"truncated {field} listing")
    return obj[field]


def hosted(job):
    require(job["labels"] == [LABEL] and job["runner_group_name"] == "GitHub Actions"
            and job["runner_id"] and isinstance(job["runner_name"], str)
            and job["runner_name"].startswith("GitHub Actions "), "not the GitHub-hosted xcode-27 lane")


def image_xcode(gh, version, toolchain):
    require(isinstance(version, str) and re.fullmatch(r"[0-9]{8}\.[0-9]{4}\.[0-9]+", version),
            "unknown runner image release")
    manifest = gh.image_manifest(version.rsplit(".", 1)[0])
    require(manifest.splitlines().count(f"- Image Version: {version}") == 1, "official image version differs")
    app = toolchain["developer_dir"].removesuffix("/Contents/Developer")
    rows = [
        (m[1], m[2]) for line in manifest.splitlines()
        if (m := re.fullmatch(r"\|\s*([0-9.]+)\s*\|\s*([A-Z0-9]+)\s*\|\s*(/Applications/[^|]+?)\s*\|.*", line))
        and m[3] == app
    ]
    xcode, build = select(rows, "Xcode build is not independently listed by the official hosted image")
    return f"Xcode {xcode}\nBuild version {build}"


def official_build(gh, runner, toolchain):
    require(runner["xcode"] == image_xcode(gh, runner["image_version"], toolchain),
            "Xcode build is not independently corroborated by the official hosted image")

def foundation_witness(log):
    return select([line for line in log if line.startswith("Foundation locale: ")],
                  "missing or ambiguous native locale")


def check_binding(checks, job, run):
    check = select([c for c in checks if c["id"] == job["id"]], "missing exact Actions check run")
    require(check["app"]["slug"] == "github-actions" and check["check_suite"]["id"] == run["check_suite_id"]
            and check["head_sha"] == run["head_sha"] and check["name"] == job["name"]
            and check["details_url"] == job["html_url"] and history.completed(check)
            and check["completed_at"] == job["completed_at"], "different or non-green GitHub Actions check")


def admit(gh, now, *, replay=False):
    """Only replay accepts an archived target run; never invoke from a runtime flag."""
    main = gh.data(f"actions/runs/{now.run}")
    workflow = gh.data("actions/workflows/build2-macos.yml")
    require(main["event"] == "push" and main["head_branch"] == "main" and main["run_attempt"] == 1
            and main["repository"]["id"] == main["head_repository"]["id"] == now.repo
            and main["path"] == workflow["path"] == PATH and main["workflow_id"] == workflow["id"]
            and main["head_sha"] == now.commit and main["id"] == now.run
            and (replay or main["status"] == "in_progress"), "not the first live main workflow attempt")
    jobs = listing(gh, f"actions/runs/{now.run}/attempts/1/jobs?per_page=100", "jobs")
    target = select([j for j in jobs if j["name"] == JOB], "missing or duplicate target lane")
    scope = select([j for j in jobs if j["name"] == "scope"], "missing or duplicate current scope")
    require(target["id"] == now.job and target["run_id"] == scope["run_id"] == now.run
            and history.completed(scope) and (replay or target["status"] == "in_progress"),
            "unexpected current hosted job or scope")
    hosted(target)
    _, checked = history.checkout_receipt(history.body(gh.log(scope["id"])))
    current = gh.data(f"git/commits/{now.commit}")
    require(current["sha"] == checked == now.commit and current["tree"]["sha"] == now.tree
            and [p["sha"] for p in current["parents"]] == [now.parent], "live checkout, tree or single parent differs")
    require(now.runner["platform"] == "macos" and now.runner["environment"] == "github-hosted"
            and now.runner["arch"] == "ARM64" and now.runner["test_full"] is False,
            "not the scoped macOS hosted runner")
    desired = {"name": LANE, "scopes": list(SCOPES), "shard": "1/1"}
    require(now.matrix.count(desired) == 1 and tuple(now.entries) == SCOPES,
            "not the original non-full lane and scope order")
    official_build(gh, now.runner, now.toolchain)

    prs = gh.data(f"commits/{now.commit}/pulls?per_page=100")
    require(isinstance(prs, list) and len(prs) < 100, "incomplete associations for the main commit")
    linked = select([p for p in prs if p["merge_commit_sha"] == now.commit], "no unique merged PR for this commit")
    n = linked["number"]
    pr = gh.data(f"pulls/{n}")
    require(pr["number"] == n and pr["merged"] and pr["merge_commit_sha"] == now.commit
            and pr["base"]["ref"] == "main" and pr["base"]["repo"]["id"] == pr["head"]["repo"]["id"] == now.repo,
            "not a same-repository merged PR")
    head = pr["head"]["sha"]
    require(re.fullmatch(history.SHA, head), "bad source SHA")
    runs = listing(gh, f"actions/workflows/{workflow['id']}/runs?head_sha={head}&event=pull_request&per_page=100",
                   "workflow_runs")
    source = select([r for r in runs if r["head_sha"] == head and r["event"] == "pull_request"],
                    "no unique original PR workflow")
    require(source["workflow_id"] == workflow["id"] and source["path"] == PATH
            and source["repository"]["id"] == source["head_repository"]["id"] == now.repo
            and source["run_attempt"] == 1 and history.completed(source)
            and isinstance(source["pull_requests"], list)
            and all(p["number"] == n for p in source["pull_requests"]), "not a successful original trusted PR run")
    sid = source["id"]
    raw = listing(gh, f"actions/runs/{sid}/attempts/1/jobs?per_page=100", "jobs")
    gate, scope, lanes = history.inventory("mac", source, raw)
    prior = lanes[JOB]
    hosted(prior)
    require(set(lanes) == {f"tests ({item['name']})" for item in now.matrix}, "different whole planned matrix")
    checks = listing(gh, f"commits/{head}/check-runs?per_page=100", "check_runs")
    for job in (gate, prior):
        check_binding(checks, job, source)
    times = [history.instant(x, "candidate timing") for x in
             (prior["completed_at"], gate["completed_at"], pr["merged_at"], main["created_at"])]
    require(times[0] <= times[1] < times[2] <= times[3], "PR was not green before merge")
    _, pr_sha = history.checkout_receipt(history.body(gh.log(scope["id"])), n)
    commit = gh.data(f"git/commits/{pr_sha}")
    require(commit["sha"] == pr_sha and [p["sha"] for p in commit["parents"]] == [now.parent, head]
            and commit["tree"]["sha"] == now.tree, "PR merge checkout has a different tree or base")
    for step in ("Install Lua 5.2", "Assemble test evidence (report only)", "Upload test evidence (report only)"):
        history.steps_ok(prior, step)
    artifacts = listing(gh, f"actions/runs/{sid}/artifacts?per_page=100", "artifacts")
    name = f"mgt-test-receipt-macos-{sid}-1-{prior['id']}"
    artifact = select([a for a in artifacts if a["name"] == name], "missing unique exact lane receipt")
    origin = artifact["workflow_run"]
    require(origin["id"] == sid and origin["repository_id"] == origin["head_repository_id"] == now.repo
            and origin["head_sha"] == head, "untrusted artifact source")
    at, start, end = [history.instant(x, "receipt timing") for x in
                      (artifact["created_at"], prior["started_at"], prior["completed_at"])]
    require(start <= at <= end, "receipt was not uploaded by the source job")
    receipts.artifact_envelope(artifact)
    data = receipts.unpack(gh.archive(artifact["id"]), artifact)
    log = gh.log(prior["id"])
    proof = receipts.normalize_receipt(data, source, prior, "macos", f"refs/pull/{n}/merge", commit, log, gh, n)
    independent = history.parse_log("mac", log, pr_sha, n)
    require(data["plan"]["base"] == now.parent and proof["plan"] == {
        "full": False, "matrix": now.matrix, "selected": desired,
    }, "source plan/base or selected lane differs")
    require(proof["runner"] == now.runner and proof["image"] == [IMAGE, now.runner["image_version"]]
            and independent["toolchain"] == now.toolchain
            and foundation_witness(history.body(log)) == now.foundation, "host, toolchain or native locale differs")
    require({scope: [path for path, _ in tests] for scope, tests, _ in proof["scopes"]} == now.entries,
            "complete discovered entry lists differ")
    evidence = {"tree": now.tree, "pr": n, "source_run": sid, "source_job": prior["id"],
                "artifact": artifact["id"], "artifact_digest": artifact["digest"],
                "entries": proof["observed_test_count"]}
    lua, xcode = recorded_toolchain(prior, log)
    if replay and (not lua or not xcode or now.lua is None):
        return {**evidence, "execution": "fresh-required", "reason": "missing independent pre-test Lua/Xcode identity"}
    require(now.lua is not None and re.fullmatch(r"[0-9a-f]{64}", now.lua) and lua == [now.lua],
            "missing or different independent pre-test Lua identity")
    require(xcode == [json.dumps(now.runner["xcode"])], "missing or different independent pre-test Xcode identity")
    return {**evidence, "execution": "reused"}


def recorded_toolchain(job, raw):
    witness = [step for step in job["steps"] if step["name"] == WITNESS_STEP]
    if not witness:
        return [], []
    history.steps_ok(job, WITNESS_STEP)
    start, end = [history.instant(witness[0][k], WITNESS_STEP) for k in ("started_at", "completed_at")]
    lines = [line.partition(" ")[::2] for line in history.ANSI.sub("", raw).splitlines()]
    first = next((i for i, (_, line) in enumerate(lines) if line.startswith("==> ")), len(lines))
    group = select([i for i, (_, line) in enumerate(lines) if line in WITNESS_GROUPS],
                   "missing or ambiguous raw toolchain step")
    boundary = next((i for i in range(group + 1, first) if lines[i][1].startswith("##[group]Run ")), first)
    require(group < boundary < first, "cannot independently bound the toolchain step before tests")
    lua, xcode = [], []
    for stamp, content in lines[group + 1:boundary]:
        for marker, target in ((LUA_MARKER, lua), (XCODE_MARKER, xcode)):
            if content.startswith(marker):
                when = history.instant(stamp, WITNESS_STEP).replace(microsecond=0)
                require(start <= when <= end, "toolchain witness came from a different step")
                target.append(content.removeprefix(marker))
    return lua, xcode



def command(args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True, timeout=12).strip()


def discover():
    return {scope: command(["bash", "Tools/test_platform.sh", "macos",
                            "--scope", scope, "--shard", "1/1"]).splitlines() for scope in SCOPES}


LOCALE = ('import Foundation; let languages = Locale.preferredLanguages; '
          'print("Foundation locale: \\(Locale.current.identifier); languages: \\(languages)")')


def lua_fingerprint(path):
    path = Path(path)
    require(path.name == "lua" and "Lua 5.2.4" in command([str(path), "-v"]),
            "current Lua executable is not 5.2.4")
    names = ("lua", "liblua.a", "lua.h", "lauxlib.h", "lualib.h", "luaconf.h")
    identities = [(name, sha256((path.parent / name).read_bytes()).hexdigest()) for name in names]
    return sha256(json.dumps(identities, separators=(",", ":")).encode()).hexdigest()


def emit_toolchain():
    lua = lua_fingerprint(os.environ["MGT_LUA52"])
    xcode = command(["xcodebuild", "-version"])
    require(re.fullmatch(r"Xcode [0-9.]+\nBuild version [A-Z0-9]+", xcode), "missing actual Xcode version/build")
    print(f"{LUA_MARKER}{lua}\n{XCODE_MARKER}{json.dumps(xcode)}", flush=True)



def live():
    e = os.environ
    require(sys.platform == "darwin" and e[PILOT] == "1" and e["GITHUB_ACTIONS"] == "true"
            and e["GITHUB_EVENT_NAME"] == "push" and e["GITHUB_REF"] == "refs/heads/main"
            and e["GITHUB_REPOSITORY"] == REPO and e["GITHUB_RUN_ATTEMPT"] == "1"
            and e["GITHUB_WORKFLOW_REF"] == f"{REPO}/{PATH}@refs/heads/main"
            and e["GITHUB_WORKFLOW_SHA"] == e["GITHUB_SHA"]
            and e["RUNNER_ENVIRONMENT"] == "github-hosted" and e["LANE_SHARD"] == "1/1"
            and e["MGT_MACOS_RUNNER_LABEL"] == LABEL and e["MGT_RECEIPT_LANE_NAME"] == LANE
            and tuple(json.loads(e["LANE_SCOPES"])) == SCOPES
            and e["MGT_CI_FULL"] == e["MGT_RECEIPT_PLAN_FULL"] == "0", "current workflow is not eligible")
    event = json.loads(Path(e["GITHUB_EVENT_PATH"]).read_text())
    sha, parent = command(["git", "rev-parse", "HEAD", "HEAD^"]).splitlines()
    require(sha == event["after"] == e["GITHUB_SHA"] and parent == event["before"] == e["MGT_RECEIPT_PLAN_BASE"]
            and event["ref"] == "refs/heads/main" and event["repository"]["id"] == int(e["GITHUB_REPOSITORY_ID"])
            and not command(["git", "status", "--porcelain=v1", "--untracked-files=no"]), "wrong or dirty checkout")
    toolchain = json.loads(e["MGT_SWIFT_TEST_JOB_TOOLCHAIN"])["identity"]
    runner = {
        "platform": "macos", "environment": e["RUNNER_ENVIRONMENT"], "arch": e["RUNNER_ARCH"],
        "image_os": e["ImageOS"], "image_version": e["ImageVersion"], "lang": e["LANG"],
        "locale": e["LC_ALL"], "language": e["LANGUAGE"], "python": sys.version.split()[0],
        "swift": command(["xcrun", "swiftc", "--version"]),
        "sdk": command(["xcrun", "--sdk", "macosx", "--show-sdk-version"]),
        "sdk_build": command(["xcrun", "--sdk", "macosx", "--show-sdk-build-version"]),
        "xcode": command(["xcodebuild", "-version"]), "test_full": False,
    }
    require(e["MGT_RECEIPT_SDK_BUILD"] == runner["sdk_build"], "current SDK differs")
    matrix = json.loads(e["MGT_RECEIPT_MATRIX"])
    require(json.loads(command([sys.executable, "Tools/ci_scope.py", "--base", parent, "--macos-plan"]))["macos_jobs"]
            == matrix, "current plan does not match independent discovery")
    return Lane(int(e["GITHUB_REPOSITORY_ID"]), int(e["GITHUB_RUN_ID"]), int(e["MGT_RECEIPT_CHECK_RUN_ID"]),
                sha, parent, command(["git", "rev-parse", "HEAD^{tree}"]), matrix,
                discover(), runner, toolchain, command(["xcrun", "swift", "-e", LOCALE]),
                lua_fingerprint(e["MGT_LUA52"]))


def admission_output(proc):
    # Observe the child without reaping it: its PID remains reserved until its
    # whole process group has been cleaned up, even for an early failure.
    deadline = monotonic() + DEADLINE
    data = bytearray()
    eof = False
    with selectors.DefaultSelector() as ready:
        ready.register(proc.stdout, selectors.EVENT_READ)
        while True:
            status = os.waitid(os.P_PID, proc.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT)
            if status is not None:
                require(status.si_code == os.CLD_EXITED and status.si_status == 0,
                        "preflight did not produce accepted GitHub evidence")
                if eof:
                    return bytes(data)
            remaining = deadline - monotonic()
            if remaining <= 0:
                raise subprocess.TimeoutExpired("macOS reuse admission", DEADLINE)
            if eof:
                sleep(min(0.05, remaining))
            elif ready.select(min(0.05, remaining)):
                chunk = os.read(proc.stdout.fileno(), 4096)
                if not chunk:
                    eof = True
                    ready.unregister(proc.stdout)
                else:
                    data.extend(chunk)
                    require(len(data) <= 4096, "invalid admission response size")



def has_waitid():
    return callable(getattr(os, "waitid", None)) and all(
        hasattr(os, attr) for attr in ("P_PID", "WEXITED", "WNOHANG", "WNOWAIT", "CLD_EXITED")
    )


def probe():
    if os.environ.get(PILOT) != "1":
        return None
    require(has_waitid(), "preflight requires non-reaping process status; run the original lane")
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", GH_PROMPT_DISABLED="1")
    token = env.pop(READ_TOKEN, "")
    require(bool(token), "pilot has no dedicated Actions-read credential")
    env["GH_TOKEN"] = token
    proc = subprocess.Popen([sys.executable, __file__, "--internal-admission"], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            start_new_session=True, bufsize=0)
    try:
        result = json.loads(admission_output(proc))
        require(result["execution"] == "reused" and result["tree"] == command(["git", "rev-parse", "HEAD^{tree}"]),
                "preflight result does not refer to current tree")
    finally:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.stdout.close()
        proc.wait(timeout=2)
    return result


def run_lane(run_tests, decide=probe):
    try:
        decision = decide()
    except Exception as e:  # unavailable or malformed evidence must never suppress tests
        decision = None
        print(f"macOS test reuse declined ({type(e).__name__}): {e}", flush=True)
    if decision and decision.get("execution") == "reused":
        print("MGT_MACOS_TEST_EXECUTION " + json.dumps(decision, sort_keys=True), flush=True)
        return 0
    return run_tests()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--internal-admission", action="store_true", help=argparse.SUPPRESS)
    p.add_argument("--emit-toolchain-witness", action="store_true", help="report actual Lua and Xcode before tests")
    p.add_argument("command", nargs=argparse.REMAINDER)
    opt = p.parse_args()
    if opt.emit_toolchain_witness:
        emit_toolchain()
        return 0
    if opt.internal_admission:
        with tempfile.TemporaryDirectory(prefix="mgt-macos-reuse-admission-") as folder:
            print(json.dumps(admit(GitHub(Path(folder), False), live())))
        return 0
    cmd = opt.command[1:] if opt.command[:1] == ["--"] else opt.command
    if not cmd:
        p.error("pass the existing lane test command after --")
    original_env = dict(os.environ)
    original_env.pop(READ_TOKEN, None)
    return run_lane(lambda: subprocess.call(cmd, env=original_env))


if __name__ == "__main__":
    raise SystemExit(main())
