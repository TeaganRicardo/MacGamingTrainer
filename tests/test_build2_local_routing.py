"""The required `build` gate counts every planned macOS shard exactly once, local or hosted."""

import atexit
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build2-macos.yml"
CHILD = ROOT / ".github/workflows/macos-local-tests.yml"
sys.path.insert(0, str(ROOT / "Tools"))

from ci_macos_overflow import HADES2_OFFLINE_SAVES, hades2_partition  # noqa: E402

if not shutil.which("jq"):
    raise SystemExit("jq required")


def step_script(path: Path, step_name: str) -> str:
    """Return the literal `run: |` block of the named step."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == f"- name: {step_name}")
    run = next(i for i in range(start + 1, len(lines)) if lines[i].strip() == "run: |")
    indent = len(lines[run]) - len(lines[run].lstrip()) + 2
    body = []
    for line in lines[run + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) < indent:
            break
        body.append(line[indent:])
    return "\n".join(body) + "\n"


GATE = step_script(WORKFLOW, "Require every macOS job")
A = {"scope": "alpha", "shard": "1/1"}
B = {"scope": "core", "shard": "1/2"}
C = {"scope": "core", "shard": "2/2"}
PLANNED = [B, C, A]

BASE = {
    "SCOPE": "success", "RUN": "true", "APP_PLANNED": "false", "DIAGNOSTICS_PLANNED": "[]",
    "MACOS_JOBS_PLANNED": json.dumps(PLANNED), "APP": "skipped", "DIAGNOSTICS": "skipped",
    "CLAIM": "skipped", "LOCAL_CHILD": "", "LOCAL_DIAGNOSTIC": "skipped",
    "CLAIM_TESTS": "skipped", "LOCAL_TEST_CHILD": "", "LOCAL_TEST_JOB": "", "HOSTED_JOBS": "",
    "TESTS": "success", "LOCAL_TESTS": "skipped",
}
LOCAL = {
    "CLAIM_TESTS": "success", "LOCAL_TEST_CHILD": "123456", "LOCAL_TEST_JOB": json.dumps(A),
    "HOSTED_JOBS": json.dumps([B, C]), "LOCAL_TESTS": "success",
}


def gate_passes(**changes: str) -> bool:
    env = {**os.environ, **BASE, **changes}
    env.pop("GITHUB_STEP_SUMMARY", None)
    result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", GATE], env=env,
                            text=True, capture_output=True)
    return result.returncode == 0


# Not eligible or not claimed: the whole plan runs hosted, as before.
assert gate_passes()
assert gate_passes(CLAIM_TESTS="success", HOSTED_JOBS=json.dumps(PLANNED))
assert not gate_passes(CLAIM_TESTS="success", HOSTED_JOBS=json.dumps([B, C]))
assert not gate_passes(TESTS="skipped")
assert not gate_passes(TESTS="failure")
assert not gate_passes(CLAIM_TESTS="failure")
assert not gate_passes(CLAIM_TESTS="cancelled")
assert gate_passes(MACOS_JOBS_PLANNED="[]", TESTS="skipped")

# Claimed: the Mac's real outcome is required, and the hosted remainder is the rest.
assert gate_passes(**LOCAL)
assert not gate_passes(**{**LOCAL, "LOCAL_TESTS": "failure"})
assert not gate_passes(**{**LOCAL, "LOCAL_TESTS": "skipped"})
assert not gate_passes(**{**LOCAL, "LOCAL_TESTS": "cancelled"})
assert not gate_passes(**{**LOCAL, "TESTS": "failure"})
assert not gate_passes(**{**LOCAL, "TESTS": "skipped"})
# A dropped, duplicated or unplanned shard never passes.
assert not gate_passes(**{**LOCAL, "HOSTED_JOBS": json.dumps([B])})
assert not gate_passes(**{**LOCAL, "HOSTED_JOBS": json.dumps(PLANNED)})
assert not gate_passes(**{**LOCAL, "HOSTED_JOBS": json.dumps([B, B])})
assert not gate_passes(**{**LOCAL, "LOCAL_TEST_JOB": json.dumps({"scope": "beta", "shard": "1/1"})})
assert not gate_passes(**{**LOCAL, "LOCAL_TEST_JOB": ""})
# A single planned shard may run entirely on the Mac.
single = {**LOCAL, "MACOS_JOBS_PLANNED": json.dumps([A]), "HOSTED_JOBS": "[]"}
assert gate_passes(**single, TESTS="skipped")
assert not gate_passes(**single, TESTS="success")
# The offered shard prefers a module scope and falls back to core.
offer = step_script(WORKFLOW, "Offer the Mac one test shard for 60 seconds")
pick = next(line for line in offer.splitlines() if 'map(select(.scope != "core"))' in line)
program = pick.split("jq -c '", 1)[1].rsplit("' <<<", 1)[0]


def picked(jobs: list[dict]) -> dict:
    return json.loads(subprocess.run(["jq", "-c", program], input=json.dumps(jobs), text=True,
                                     capture_output=True, check=True).stdout)


assert picked(PLANNED) == A

assert picked([B, C]) == B

OFFLINE = sorted(HADES2_OFFLINE_SAVES)
SLICE = {"scope": Path(OFFLINE[0]).parts[1], "shard": "1/1"}
REMAINDER = ["Modules/fixture/tests/test_browser.py", "Modules/fixture/tests/test_view.py"]
FULL = [REMAINDER[0], *OFFLINE, REMAINDER[1]]
PARTITION = {"full": FULL, "local": OFFLINE, "hosted": REMAINDER}
assert hades2_partition(FULL) == PARTITION
assert hades2_partition(OFFLINE) is None
assert hades2_partition(FULL[:-1] + OFFLINE) is None
assert hades2_partition(FULL[2:]) is None
SPLIT_GATE = {
    **LOCAL, "MACOS_JOBS_PLANNED": json.dumps([SLICE, B, C]),
    "LOCAL_TEST_JOB": json.dumps({**SLICE, "exact": OFFLINE}),
    "HOSTED_JOBS": json.dumps([{**SLICE, "exact": REMAINDER}, B, C]),
    "HADES2_PARTITION": json.dumps(PARTITION),
}
assert gate_passes(**SPLIT_GATE)
for fields in (
    {"LOCAL_TESTS": "failure"}, {"TESTS": "failure"}, {"TESTS": "skipped"}, {"CLAIM_TESTS": "failure"},
    {"LOCAL_TEST_JOB": json.dumps(SLICE)},
    {"LOCAL_TEST_JOB": json.dumps({**SLICE, "exact": OFFLINE[:-1]})},
    {"HOSTED_JOBS": json.dumps([B, C])},
    {"HOSTED_JOBS": json.dumps([{**SLICE, "exact": FULL}, B, C])},
    {"HOSTED_JOBS": json.dumps([{**SLICE, "exact": REMAINDER[:-1]}, B, C])},
    {"HOSTED_JOBS": json.dumps([{**SLICE, "exact": REMAINDER + OFFLINE[:1]}, B, C]),
     "HADES2_PARTITION": json.dumps({**PARTITION, "hosted": REMAINDER + OFFLINE[:1]})},
):
    assert not gate_passes(**{**SPLIT_GATE, **fields}), fields
assert gate_passes(MACOS_JOBS_PLANNED=json.dumps([SLICE]), CLAIM_TESTS="success", HOSTED_JOBS=json.dumps([SLICE]))

# The child's gates are trusted code from main, dispatched by Build 2 itself;
# only the owner's PR reaches the Mac (behavior is checked further below).
child = CHILD.read_text(encoding="utf-8")
assert "github.ref == 'refs/heads/main'" in child
assert "github.actor == 'github-actions[bot]'" in child
assert ".user.id == 38710244" in child
assert 'bash Tools/run_macos_checks.sh --scope "$TEST_SCOPE" --shard "$TEST_SHARD"' in child
# Lua must be installed in an earlier step: it reaches the tests only through GITHUB_ENV.
assert child.index("run: bash Tools/ci_prerequisites/lua52.sh") < child.index("- name: Run macOS tests")
assert "xcodebuild -version | grep -Fx 'Xcode 27.3'" in child
workflow = WORKFLOW.read_text(encoding="utf-8")
assert "actions/workflows/macos-local-tests.yml/dispatches" in workflow
assert '{ref:"main",inputs:({$parent,$attempt,$pr,$base,$sha,$deadline,$nonce,$scope,$shard}' in workflow

# GitHub reports a run as "queued" while any of its jobs waits for a runner, so
# both children must treat a queued, unfinished parent as active (#1786).
PARENT = {
    "id": 42, "run_attempt": 1, "workflow_id": 361592077, "path": ".github/workflows/build2-macos.yml",
    "event": "pull_request", "actor": {"id": 38710244}, "triggering_actor": {"id": 38710244},
    "head_repository": {"full_name": "o/r"}, "pull_requests": [{"number": 7}],
}
ARGS = ["--arg", "id", "42", "--arg", "attempt", "1", "--arg", "pr", "7", "--arg", "repo", "o/r"]


def parent_checks(path: Path) -> list[str]:
    """Every jq program in the child that decides whether the parent run is active."""
    text = path.read_text(encoding="utf-8")
    programs = [body.rsplit("'", 1)[1] for body in text.split("' <<< \"$parent\"")[:-1]]
    checks = [program for program in programs if ".status" in program]
    assert len(checks) == 3, path
    return checks


for path in (CHILD, ROOT / ".github/workflows/macos-native-diagnostic.yml"):
    for program in parent_checks(path):
        def active(status: str, **changes: object) -> bool:
            run = {**PARENT, "status": status, **changes}
            return subprocess.run(["jq", "-e", *ARGS, program], input=json.dumps(run), text=True,
                                  capture_output=True).returncode == 0
        assert active("queued") and active("in_progress"), (path, program)
        for status in ("completed", "waiting", "pending", "requested", "action_required"):
            assert not active(status), (path, status)
        assert not active("in_progress", id=43) and not active("queued", run_attempt=2)


# ---------------------------------------------------------------------------
# Who may reach the Mac. Any owner PR of any size, .github and workflow edits
# included, routes local; fork PRs, other authors, re-run attempts and main
# pushes stay hosted.

NATIVE = ROOT / ".github/workflows/macos-native-diagnostic.yml"
REPO = "TeaganRicardo/MacGamingTrainer"
OWNER_ID = 38710244
BASE_SHA = "b" * 40
MERGE_SHA = "c" * 40
HEAD_SHA = "d" * 40


def job_if(path: Path, job: str) -> str:
    """The job-level `if:` expression of `job`, without its ${{ }} wrapper."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = lines.index(f"  {job}:")
    at = next(i for i in range(start + 1, len(lines)) if lines[i].startswith("    if:"))
    body = [lines[at].split("if:", 1)[1].strip()]
    if body[0] in (">-", ">", "|"):
        body = []
        for line in lines[at + 1:]:
            if line.strip() and len(line) - len(line.lstrip()) <= 4:
                break
            body.append(line.strip())
    text = " ".join(body).strip()
    if text.startswith("${{"):
        text = text[3:].rsplit("}}", 1)[0]
    return text


class V:
    """A GitHub expression value with loose `==`."""

    def __init__(self, value: object):
        self.value = value

    def __bool__(self) -> bool:
        return self.value not in (None, "", 0, False)

    @staticmethod
    def _number(value: object) -> float:
        if value is None:
            return 0.0
        if isinstance(value, bool):
            return float(value)
        if isinstance(value, (int, float)):
            return float(value)
        try:
            return float(value) if str(value).strip() else 0.0
        except ValueError:
            return float("nan")

    def __eq__(self, other: object) -> bool:  # type: ignore[override]
        a, b = self.value, other.value  # type: ignore[attr-defined]
        if isinstance(a, str) and isinstance(b, str):
            return a.lower() == b.lower()
        if type(a) is type(b):
            return a == b
        return self._number(a) == self._number(b)

    def __ne__(self, other: object) -> bool:  # type: ignore[override]
        return not self.__eq__(other)


TOKEN = re.compile(r"\s+|&&|\|\||==|!=|!|\(|\)|,|'(?:[^']|'')*'|-?\d+(?:\.\d+)?|[A-Za-z_][A-Za-z0-9_\-]*(?:\.[A-Za-z0-9_\-*]+)*")


def evaluate(expression: str, context: dict) -> bool:
    def lookup(path: str) -> object:
        value: object = context
        for part in path.split("."):
            value = value.get(part) if isinstance(value, dict) else None
        return value

    functions = {"cancelled": lambda: V(False), "always": lambda: V(True),
                 "success": lambda: V(True)}
    python, pos, tokens = [], 0, []
    while pos < len(expression):
        match = TOKEN.match(expression, pos)
        assert match and match.end() > pos, expression[pos:]
        tokens.append(match.group())
        pos = match.end()
    tokens = [t for t in tokens if t.strip()]
    for i, token in enumerate(tokens):
        if token == "&&":
            python.append(" and ")
        elif token == "||":
            python.append(" or ")
        elif token == "!":
            python.append(" not ")
        elif token in ("==", "!=", "(", ")", ","):
            python.append(f" {token} ")
        elif token.startswith("'"):
            python.append(f"V({token[1:-1].replace(chr(39) * 2, chr(39))!r})")
        elif re.fullmatch(r"-?\d+(?:\.\d+)?", token):
            python.append(f"V({token})")
        elif i + 1 < len(tokens) and tokens[i + 1] == "(":
            assert token in functions, token
            python.append(f"F[{token!r}]")
        else:
            python.append(f"V(L({token!r}))")
    return bool(eval("".join(python), {"V": V, "L": lookup, "F": functions}))


# The one standalone diagnostic Build 2 may hand to the Mac, read from the
# workflows themselves (Core tests name no real module).
LOCAL_DIAGNOSTICS = re.search(r"needs\.scope\.outputs\.diagnostics == '(\[[^']*\])'",
                              job_if(WORKFLOW, "claim_local")).group(1)
NATIVE_ROW = re.search(r"inputs\.row == '([a-z0-9_]+)'", job_if(NATIVE, "authorize")).group(1)
assert json.loads(LOCAL_DIAGNOSTICS) == [NATIVE_ROW]


def parent_context(**changes: object) -> dict:
    pull_request = {
        "number": 7, "base": {"ref": "main", "sha": BASE_SHA},
        "head": {"repo": {"full_name": REPO}, "sha": HEAD_SHA, "ref": "topic"},
        "user": {"login": "TeaganRicardo", "id": OWNER_ID}, "labels": [],
    }
    github = {
        "repository": REPO, "repository_id": "1375794280", "repository_owner": "TeaganRicardo",
        "actor": "TeaganRicardo", "actor_id": str(OWNER_ID), "triggering_actor": "TeaganRicardo",
        "run_attempt": "1", "event_name": "pull_request", "ref": "refs/pull/7/merge",
        "event": {"repository": {"private": False}, "pull_request": pull_request},
    }
    context = {
        "github": github, "vars": {"MGT_TRUSTED_MAC_RUNNER": "1"},
        "needs": {
            "route": {"result": "success", "outputs": {"local_mac": "true"}},
            "scope": {"result": "success", "outputs": {
                "run": "true", "app": "false", "diagnostics": LOCAL_DIAGNOSTICS,
                "macos_jobs": json.dumps([A])}},
        },
    }
    for path, value in changes.items():
        *parents, leaf = path.split("__")
        target = context
        for part in parents:
            target = target[part]
        if value is None:
            target.pop(leaf, None)
        else:
            target[leaf] = value
    return context


ROUTE_IF = job_if(WORKFLOW, "route")
CLAIM_IFS = [job_if(WORKFLOW, "claim_tests"), job_if(WORKFLOW, "claim_local")]


def reaches_mac(**changes: object) -> bool:
    """Route, then each claim job, would all pass for this event."""
    context = parent_context(**changes)
    return evaluate(ROUTE_IF, context) and all(evaluate(check, context) for check in CLAIM_IFS)


FORK = {"github__event__pull_request__head__repo__full_name": "someone/MacGamingTrainer"}
assert reaches_mac()
assert reaches_mac(github__event__pull_request__labels=[{"name": "full-ci"}])
assert not reaches_mac(**FORK)
assert not reaches_mac(github__event__pull_request__user__login="someone",
                       github__event__pull_request__user__id=1)
assert not reaches_mac(github__event__pull_request__user__id=1)
assert not reaches_mac(github__actor="someone", github__actor_id="1")
assert not reaches_mac(github__triggering_actor="someone")
assert not reaches_mac(github__run_attempt="2")
assert not reaches_mac(github__event__pull_request__base__ref="release")
assert not reaches_mac(github__repository="someone/MacGamingTrainer", github__repository_id="1")
assert not reaches_mac(vars__MGT_TRUSTED_MAC_RUNNER="0")
# A main push or manual dispatch never offers work to the Mac (it uploads artifacts).
for event in ("push", "workflow_dispatch"):
    main = {"github__event_name": event, "github__ref": "refs/heads/main",
            "github__event__pull_request": None}
    assert not reaches_mac(**main)
    # Even a route that said yes cannot make a claim job offer non-PR work.
    assert not any(evaluate(check, parent_context(**main)) for check in CLAIM_IFS)
# No claim job runs unless route chose the Mac.
assert not any(evaluate(check, parent_context(needs__route__outputs__local_mac="false")) for check in CLAIM_IFS)


# A fake `curl` answers GitHub API reads from fixtures and logs each URL.
FAKE_CURL = """#!{python} -I
import json, os, sys
url = next(arg for arg in reversed(sys.argv[1:]) if arg.startswith("http"))
with open(os.environ["FAKE_GH_LOG"], "a") as log:
    log.write(url + "\\n")
prefix = os.environ["GITHUB_API_URL"] + "/repos/" + os.environ["GITHUB_REPOSITORY"] + "/"
fixtures = json.loads(os.environ["FAKE_GH"])
answer = fixtures.get(url[len(prefix):]) if url.startswith(prefix) else None
if "--data" in sys.argv and os.environ.get("FAKE_GH_BODY"):
    with open(os.environ["FAKE_GH_BODY"], "w") as body:
        body.write(sys.argv[sys.argv.index("--data") + 1])
if answer is None:
    sys.exit(22)
sys.stdout.write(json.dumps(answer))
"""
TOOLS = Path(tempfile.mkdtemp(prefix="mgt-route-test-"))
atexit.register(shutil.rmtree, TOOLS, ignore_errors=True)
(TOOLS / "curl").write_text(FAKE_CURL.format(python=sys.executable), encoding="utf-8")
(TOOLS / "curl").chmod(stat.S_IRWXU)

# GitHub lists at most 300 files on the first page and none on later pages.
# This listing has more than GitHub can show and edits workflows, composite
# actions and a rename out of .github; none of it may matter to routing.
MANY_FILES = ([{"filename": ".github/workflows/build2-macos.yml"},
               {"filename": ".github/actions/macos-python/action.yml"},
               {"filename": "Tools/x.py", "previous_filename": ".GitHub/old.py"}] +
              [{"filename": f"Modules/alpha/f{i}.swift"} for i in range(297)])
COMPARE_PAGE_1 = {"merge_base_commit": {"sha": BASE_SHA}, "files": MANY_FILES}
COMPARE_PAGE_2 = {"merge_base_commit": {"sha": BASE_SHA}, "files": []}


def run_step(script: str, env: dict, fixtures: dict) -> tuple[bool, str, list[str]]:
    work = Path(tempfile.mkdtemp(prefix="mgt-step-", dir=TOOLS))
    (work / "out").write_text("", encoding="utf-8")
    full = {**os.environ, "PATH": f"{TOOLS}{os.pathsep}{os.environ['PATH']}",
            "GITHUB_API_URL": "https://api.example.test", "GITHUB_REPOSITORY": REPO,
            "GITHUB_OUTPUT": str(work / "out"), "GITHUB_STEP_SUMMARY": str(work / "summary"),
            "FAKE_GH": json.dumps(fixtures), "FAKE_GH_LOG": str(work / "log"),
            "GH_TOKEN": "token", **env}
    result = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script],
                            env=full, text=True, capture_output=True)
    log = (work / "log").read_text(encoding="utf-8").splitlines() if (work / "log").exists() else []
    return result.returncode == 0, (work / "out").read_text(encoding="utf-8"), log


ROUTE = step_script(WORKFLOW, "Choose the trusted Mac without running repository code")
COMPARE = f"compare/{BASE_SHA}...{MERGE_SHA}"


def route(fixtures: dict, **env: str) -> str:
    ok, out, log = run_step(ROUTE, {"BASE_SHA": BASE_SHA, "GITHUB_SHA": MERGE_SHA, **env}, fixtures)
    assert ok, out
    # Routing never reads the size-limited file listing.
    assert all(url.endswith("?per_page=1&page=2") for url in log), log
    return out


BOTH_PAGES = {f"{COMPARE}?per_page=1&page=1": COMPARE_PAGE_1,
              f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_2}
assert route(BOTH_PAGES) == "local_mac=true\n"
# Even if GitHub listed every file on page 2, .github edits and size still route local.
assert route({f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_1}) == "local_mac=true\n"
# Any API failure, an unrelated merge base or a malformed SHA stays hosted.
assert route({}) == "local_mac=false\n"
assert route({f"{COMPARE}?per_page=1&page=2": {"merge_base_commit": {"sha": "e" * 40}}}) == "local_mac=false\n"
assert route(BOTH_PAGES, BASE_SHA="") == "local_mac=false\n"


# Both children independently re-verify the parent and the PR; their own job
# `if:` admits only a first attempt dispatched from main by Build 2 itself.
CHILD_CONTEXT = {
    "github": {"repository_id": "1375794280", "ref": "refs/heads/main", "run_attempt": "1",
               "actor": "github-actions[bot]", "triggering_actor": "github-actions[bot]"},
    "vars": {"MGT_TRUSTED_MAC_RUNNER": "1"},
    "inputs": {"attempt": "1", "row": NATIVE_ROW},
}
for path in (CHILD, NATIVE):
    check = job_if(path, "authorize")
    assert evaluate(check, CHILD_CONTEXT), path
    for key, value in (("ref", "refs/heads/topic"), ("actor", "TeaganRicardo"),
                       ("triggering_actor", "TeaganRicardo"), ("run_attempt", "2")):
        assert not evaluate(check, {**CHILD_CONTEXT, "github": {**CHILD_CONTEXT["github"], key: value}}), (path, key)
    assert not evaluate(check, {**CHILD_CONTEXT, "inputs": {**CHILD_CONTEXT["inputs"], "attempt": "2"}}), path

PARENT_RUN = {
    "id": 42, "run_attempt": 1, "workflow_id": 361592077, "path": ".github/workflows/build2-macos.yml",
    "event": "pull_request", "status": "in_progress", "actor": {"id": OWNER_ID},
    "triggering_actor": {"id": OWNER_ID}, "head_repository": {"full_name": REPO},
    "pull_requests": [{"number": 7}], "head_sha": HEAD_SHA, "head_branch": "topic",
}
PULL = {
    "state": "open", "user": {"id": OWNER_ID}, "merge_commit_sha": MERGE_SHA,
    "head": {"sha": HEAD_SHA, "ref": "topic", "repo": {"full_name": REPO}},
    "base": {"ref": "main", "sha": BASE_SHA, "repo": {"full_name": REPO}},
}


def authorized(path: Path, parent: dict | None = None, pull: dict | None = None,
               compare: dict | None = None, **exact_inputs: str) -> bool:
    script = step_script(path, "Verify the exact trusted parent without checking out PR code")
    work = Path(tempfile.mkdtemp(prefix="mgt-event-", dir=TOOLS))
    (work / "event.json").write_text(json.dumps({"inputs": {"nonce": "a" * 64}}), encoding="utf-8")
    fixtures = {"actions/runs/42/attempts/1": parent or PARENT_RUN, "pulls/7": pull or PULL,
                **(compare if compare is not None else BOTH_PAGES)}
    env = {"PARENT": "42", "PARENT_ATTEMPT": "1", "PR": "7", "BASE": BASE_SHA,
           "MERGE_SHA": MERGE_SHA, "DEADLINE": str(int(time.time()) + 40),
           "TEST_SCOPE": "alpha", "TEST_SHARD": "1/1", "GITHUB_RUN_ID": "99",
           "GITHUB_EVENT_PATH": str(work / "event.json"), **exact_inputs}
    ok, _, log = run_step(script, env, fixtures)
    assert all(url.endswith("?per_page=1&page=2") for url in log if "/compare/" in url), log
    return ok


for path in (CHILD, NATIVE):
    # Over 300 files, workflow and composite-action edits: authorized. The parent
    # run of a PR that edits build2-macos.yml keeps this workflow id and path.
    assert authorized(path), path
    assert authorized(path, compare={f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_1}), path
    # Fork PRs, other authors, re-runs, main pushes and stale identities never are.
    assert not authorized(path, pull={**PULL, "head": {**PULL["head"], "repo": {"full_name": "someone/r"}}}), path
    assert not authorized(path, parent={**PARENT_RUN, "head_repository": {"full_name": "someone/r"}}), path
    assert not authorized(path, pull={**PULL, "user": {"id": 1}}), path
    assert not authorized(path, parent={**PARENT_RUN, "actor": {"id": 1}}), path
    assert not authorized(path, parent={**PARENT_RUN, "triggering_actor": {"id": 1}}), path
    assert not authorized(path, parent={**PARENT_RUN, "run_attempt": 2}), path
    assert not authorized(path, parent={**PARENT_RUN, "event": "push"}), path
    assert not authorized(path, parent={**PARENT_RUN, "workflow_id": 1}), path
    assert not authorized(path, parent={**PARENT_RUN, "path": ".github/workflows/other.yml"}), path
    assert not authorized(path, parent={**PARENT_RUN, "pull_requests": [{"number": 8}]}), path
    assert not authorized(path, pull={**PULL, "state": "closed"}), path
    assert not authorized(path, pull={**PULL, "merge_commit_sha": "e" * 40}), path
    assert not authorized(path, pull={**PULL, "head": {**PULL["head"], "sha": "e" * 40}}), path
    assert not authorized(path, pull={**PULL, "base": {**PULL["base"], "ref": "release"}}), path
    assert not authorized(path, compare={f"{COMPARE}?per_page=1&page=2": {"merge_base_commit": {"sha": "e" * 40}}}), path
    assert not authorized(path, compare={}), path

# The parent dispatches each child from main, so a PR's edits to a child never
# run before merge, and nothing in a child pins the parent to main's file.
workflow = WORKFLOW.read_text(encoding="utf-8")
assert workflow.count('{ref:"main",inputs:') == 2
for path in (CHILD, NATIVE):
    text = path.read_text(encoding="utf-8")
    assert "length < 300" not in text and "startswith(\".github/\")" not in text, path
assert "length < 300" not in workflow
# Old parents cannot offer a whole mixed shard to the upgraded child. The
# exact allowlist is enforced by protected main before the local Ready step.
exact_inputs = {"TEST_SCOPE": SLICE["scope"], "TEST_EXACT": json.dumps(OFFLINE)}
assert authorized(CHILD, **exact_inputs)
for fields in (
    {"TEST_EXACT": "[]"}, {"TEST_EXACT": json.dumps(OFFLINE[:2] + OFFLINE[:1])},
    {"TEST_EXACT": json.dumps(OFFLINE[:2] + REMAINDER[:1])}, {"TEST_SHARD": "1/2"}, {"TEST_SCOPE": "alpha"},
):
    assert not authorized(CHILD, **{**exact_inputs, **fields}), fields

with tempfile.TemporaryDirectory(prefix="mgt-offline-claim-", dir=TOOLS) as tmp:
    tmp = Path(tmp)
    body, receipt = tmp / "request.json", tmp / "local-tests-go.json"
    dispatch = "actions/workflows/macos-local-tests.yml/dispatches"
    fixtures = {dispatch: {"workflow_run_id": 99}, "actions/runs/99/attempts/1/jobs?per_page=20": {
        "jobs": [{"name": "Claim local macOS tests", "status": "in_progress", "runner_id": 22,
                  "runner_name": "mgt-mac-ci", "labels": ["mgt-local-xcode-27-3"],
                  "steps": [{"name": "Ready before checkout", "conclusion": "success"}]}],
    }}
    env = {"PR": "7", "BASE": BASE_SHA, "GITHUB_SHA": MERGE_SHA, "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "1",
           "RUNNER_TEMP": str(tmp), "FAKE_GH_BODY": str(body), "MACOS_JOBS": json.dumps([SLICE, B, C])}
    for partition, answers in (({}, fixtures), ({"HADES2_PARTITION": json.dumps(PARTITION)}, {})):
        # Missing admission inventory or an older child rejecting the new input: never emit GO.
        ok, output, _ = run_step(offer, {**env, **partition}, answers)
        assert ok and not receipt.exists() and "child=" not in output
        assert json.loads(output.split("hosted_jobs=", 1)[1]) == [SLICE, B, C]
    ok, output, _ = run_step(offer, {**env, "HADES2_PARTITION": json.dumps(PARTITION)}, fixtures)
    assert ok and json.loads(body.read_text())["inputs"]["exact"] == json.dumps(OFFLINE, separators=(",", ":"))
    fields = dict(line.split("=", 1) for line in output.splitlines())
    assert json.loads(fields["local_job"]) == {**SLICE, "exact": OFFLINE}
    assert json.loads(fields["hosted_jobs"]) == [{**SLICE, "exact": REMAINDER}, B, C]
    assert receipt.stat().st_size < 1024
    ticket = json.loads(receipt.read_text())
    assert ticket["exact"] == OFFLINE and ticket["sha"] == MERGE_SHA
    wait = step_script(CHILD, "Wait for authenticated GO before checking out or running PR code")
    receipt_program = re.search(r"'(\(\.claimed_at .*?)' >/dev/null", wait, flags=re.S)[1]
    args = ["jq", "-e"]
    for key in ("parent", "attempt", "pr", "sha", "child", "deadline", "nonce", "scope", "shard"):
        args += ["--arg", key, ticket[key]]
    args += ["--argjson", "exact", json.dumps(OFFLINE), receipt_program]

    def receipt_ok(value):
        return subprocess.run(args, text=True, input=json.dumps(value), capture_output=True).returncode == 0

    assert receipt_ok(ticket)
    assert not receipt_ok(dict(ticket, exact=[]))
    assert not receipt_ok(dict(ticket, exact=OFFLINE[::-1]))
    assert not receipt_ok(dict(ticket, sha="e" * 40))

print("build2_local_routing_ok")
