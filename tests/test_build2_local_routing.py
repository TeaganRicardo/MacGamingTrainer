"""The required `build` gate counts every planned macOS shard exactly once, local or hosted."""

import atexit
import base64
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

if not shutil.which("jq"):
    raise SystemExit("jq required")


def step_script(path: Path, step_name: str) -> str:
    """Return the literal `run: |` block of the named step."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == f"- name: {step_name}")
    run = next(i for i in range(start + 1, len(lines)) if re.fullmatch(r"run: (?:&\w+ )?\|", lines[i].strip()))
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
    "TESTS": "success", "LOCAL_TESTS": "skipped", "GITHUB_RUN_ATTEMPT": "1",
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
assert '{ref:"main",inputs:{$parent,$attempt,$pr,$base,$sha,$deadline,$nonce,$scope,$shard}}' in workflow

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
            if part == "*":
                value = list(value) if isinstance(value, list) else []
            elif isinstance(value, list):
                # After `*`, each later part maps over the list (labels.*.name).
                value = [item.get(part) if isinstance(item, dict) else None for item in value]
            else:
                value = value.get(part) if isinstance(value, dict) else None
        return value

    def contains(haystack: V, needle: V) -> V:
        if isinstance(haystack.value, list):
            return V(any(V(item) == needle for item in haystack.value))
        return V(str(needle.value).lower() in str(haystack.value or "").lower())

    functions = {"cancelled": lambda: V(False), "always": lambda: V(True),
                 "success": lambda: V(True), "contains": contains}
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


# Synthetic product modules (Core tests name no real module). Since #1792 the
# planned build may be the unified App or any one diagnostic App; neither the
# parent's claim nor the child's own `if:` names a module.
PRODUCT = ["beta", "alpha"]
assert "needs.scope.outputs.diagnostics ==" not in job_if(WORKFLOW, "claim_local")
assert "inputs.row" not in job_if(NATIVE, "authorize")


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
                "run": "true", "app": "true", "diagnostics": json.dumps(PRODUCT),
                "macos_jobs": json.dumps([A])}},
            # claim_tests waits for claim_local; by default no build was claimed.
            "claim_local": {"result": "success", "outputs": {"child": ""}},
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
CLAIM_BUILD_IF = job_if(WORKFLOW, "claim_local")
CLAIM_TESTS_IF = job_if(WORKFLOW, "claim_tests")
CLAIM_IFS = [CLAIM_TESTS_IF, CLAIM_BUILD_IF]


def build_reaches_mac(**changes: object) -> bool:
    """Route, then claim_local, would pass for this event."""
    context = parent_context(**changes)
    return evaluate(ROUTE_IF, context) and evaluate(CLAIM_BUILD_IF, context)


def tests_reach_mac(**changes: object) -> bool:
    """Route, then claim_tests (after an unclaimed claim_local), would pass for this event."""
    context = parent_context(**changes)
    return evaluate(ROUTE_IF, context) and evaluate(CLAIM_TESTS_IF, context)


def reaches_mac(**changes: object) -> bool:
    """Route, then each claim job, would all pass for this event."""
    return build_reaches_mac(**changes) and tests_reach_mac(**changes)


FORK = {"github__event__pull_request__head__repo__full_name": "someone/MacGamingTrainer"}
assert reaches_mac()
# Any planned build may be offered: the unified App or one standalone diagnostic App.
assert reaches_mac(needs__scope__outputs__app="false", needs__scope__outputs__diagnostics='["alpha"]')
# Nothing to build: only the test shard is offered (claim_local is then skipped).
assert not build_reaches_mac(needs__scope__outputs__app="false", needs__scope__outputs__diagnostics="[]")
assert tests_reach_mac(needs__scope__outputs__app="false", needs__scope__outputs__diagnostics="[]",
                       needs__claim_local__result="skipped", needs__claim_local__outputs={})
# full-ci uploads the App, so its build stays hosted; a test shard may still go local.
assert not build_reaches_mac(github__event__pull_request__labels=[{"name": "full-ci"}])
assert tests_reach_mac(github__event__pull_request__labels=[{"name": "full-ci"}])
assert build_reaches_mac(github__event__pull_request__labels=[{"name": "documentation"}])
# The build has priority: a claimed (or ambiguous) build offers no test shard.
assert not tests_reach_mac(needs__claim_local__outputs={"child": "123456"})
assert not tests_reach_mac(needs__claim_local__result="failure")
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
# Each of those alone keeps both the build and the test shard hosted.
for hosted in (FORK, {"github__event__pull_request__user__id": 1}, {"github__actor_id": "1"},
               {"github__triggering_actor": "someone"}, {"github__run_attempt": "2"},
               {"github__event__pull_request__base__ref": "release"},
               {"github__repository_id": "1"}, {"vars__MGT_TRUSTED_MAC_RUNNER": "0"}):
    context = parent_context(**hosted)
    assert not any(evaluate(check, context) for check in CLAIM_IFS), hosted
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
if answer is None:
    sys.exit(22)
if isinstance(answer, list):
    assert "-X" not in sys.argv and "--request" not in sys.argv
    with open(os.environ["FAKE_GH_LOG"]) as log:
        request_number = log.read().splitlines().count(url)
    status, body = answer[min(request_number, len(answer)) - 1]
    assert sys.argv[sys.argv.index("--write-out") + 1] == "%{{http_code}}"
    with open(sys.argv[sys.argv.index("--output") + 1], "w") as output:
        json.dump(body, output)
    if clock := os.environ.get("FAKE_GO_CLOCK"):
        with open(clock) as source:
            now = int(source.read())
        with open(clock, "w") as destination:
            destination.write(str(now + 1))
    sys.stdout.write(str(status))
else:
    sys.stdout.write(json.dumps(answer))
"""
TOOLS = Path(tempfile.mkdtemp(prefix="mgt-route-test-"))
atexit.register(shutil.rmtree, TOOLS, ignore_errors=True)
(TOOLS / "curl").write_text(FAKE_CURL.format(python=sys.executable), encoding="utf-8")
(TOOLS / "curl").chmod(stat.S_IRWXU)
(TOOLS / "date").write_text(
    '#!/bin/sh\nif [ -n "$FAKE_GO_CLOCK" ]; then cat "$FAKE_GO_CLOCK"; else exec /bin/date "$@"; fi\n',
    encoding="utf-8",
)
(TOOLS / "date").chmod(stat.S_IRWXU)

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
    "inputs": {"attempt": "1", "row": "app"},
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


def app_json(modules: object) -> dict:
    """GitHub's contents API answer for app.json, wrapped like the real base64."""
    content = base64.b64encode(json.dumps({"modules": modules}).encode()).decode()
    return {"type": "file", "encoding": "base64", "content": content[:30] + "\n" + content[30:]}


APP_JSON = {f"contents/app.json?ref={MERGE_SHA}": app_json(PRODUCT)}


def authorized(path: Path, parent: dict | None = None, pull: dict | None = None,
               compare: dict | None = None, product: dict | None = None,
               row: str = "app", diagnostics: str = ",".join(PRODUCT)) -> bool:
    script = step_script(path, "Verify the exact trusted parent without checking out PR code")
    work = Path(tempfile.mkdtemp(prefix="mgt-event-", dir=TOOLS))
    (work / "event.json").write_text(json.dumps({"inputs": {"nonce": "a" * 64}}), encoding="utf-8")
    fixtures = {"actions/runs/42/attempts/1": parent or PARENT_RUN, "pulls/7": pull or PULL,
                **(compare if compare is not None else BOTH_PAGES),
                **(product if product is not None else APP_JSON)}
    env = {"PARENT": "42", "PARENT_ATTEMPT": "1", "PR": "7", "BASE": BASE_SHA,
           "MERGE_SHA": MERGE_SHA, "DEADLINE": str(int(time.time()) + 40),
           "TEST_SCOPE": "alpha", "TEST_SHARD": "1/1", "ROW": row, "DIAGNOSTICS": diagnostics,
           "GITHUB_RUN_ID": "99", "GITHUB_EVENT_PATH": str(work / "event.json")}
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

# The native build child also checks the planned build against the merge
# commit's own app.json (details in test_build2_local_build.py).
assert authorized(NATIVE, row="alpha", diagnostics="alpha")
assert authorized(NATIVE, compare={f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_1}, row="beta", diagnostics="beta")
assert not authorized(NATIVE, row="gamma", diagnostics="gamma")
assert not authorized(NATIVE, row="app", diagnostics="beta")
assert not authorized(NATIVE, row="alpha", diagnostics="alpha,beta")
assert not authorized(NATIVE, product={})
assert not authorized(NATIVE, product={f"contents/app.json?ref={MERGE_SHA}": app_json(["gamma"])}, row="app",
                      diagnostics="beta,alpha")

# The parent dispatches each child from main, so a PR's edits to a child never
# run before merge, and nothing in a child pins the parent to main's file.
workflow = WORKFLOW.read_text(encoding="utf-8")
assert workflow.count('{ref:"main",inputs:') == 2
for path in (CHILD, NATIVE):
    text = path.read_text(encoding="utf-8")
    assert "length < 300" not in text and "startswith(\".github/\")" not in text, path
assert "length < 300" not in workflow
# ---------------------------------------------------------------- re-runs
# "Re-run failed jobs" keeps attempt 1's successful claim jobs and their outputs
# but reports them to `needs` as skipped (their `if:` needs run_attempt == 1),
# as on PR #1792's run 50125440029 attempt 2. The gate then reads attempt 1 and
# the child from the API and accepts only a verified local success.
def parent_jobs(**conclusions: str) -> dict:
    names = ("route", "scope", "claim_local", "claim_tests", "local_tests_result",
             "local_diagnostic_result", "app", "diagnostics", "build")
    defaults = {"claim_local": "success", "claim_tests": "success", "local_tests_result": "success",
                "local_diagnostic_result": "skipped", "diagnostics": "skipped", "build": "failure"}
    jobs = [{"name": name, "run_attempt": 1, "status": "completed",
             "conclusion": conclusions.get(name, defaults.get(name, "success"))} for name in names]
    return {"total_count": len(jobs), "jobs": jobs}


def child_run(child: int, workflow: str, title: str, **changes) -> dict:
    return {"id": child, "run_attempt": 1, "event": "workflow_dispatch", "path": f".github/workflows/{workflow}",
            "head_branch": "main", "status": "completed", "conclusion": "success", "display_title": title, **changes}


def child_jobs(name: str, steps: list[str], **changes) -> dict:
    return {"jobs": [{"name": name, "runner_id": 22, "runner_name": "mgt-mac-ci", "conclusion": "success",
                      "steps": [{"name": "Ready before checkout", "conclusion": "success"}] +
                               [{"name": step, "conclusion": "success"} for step in steps], **changes}]}


TEST_CHILD = 123456
TEST_TITLE = "Local macOS tests alpha 1/1 for Build 2 run 42"


def test_fixtures(parent: dict | None = None, run: dict | None = None, jobs: dict | None = None) -> dict:
    return {"actions/runs/42/attempts/1/jobs?per_page=100": parent or parent_jobs(),
            f"actions/runs/{TEST_CHILD}/attempts/1": run or child_run(TEST_CHILD, "macos-local-tests.yml", TEST_TITLE),
            f"actions/runs/{TEST_CHILD}/attempts/1/jobs?per_page=20":
                jobs or child_jobs("Claim local macOS tests", ["Run macOS tests"])}


# Attempt 2 of a failed-only rerun: the claim and its result read skipped, outputs stay.
CARRIED = {**LOCAL, "CLAIM_TESTS": "skipped", "LOCAL_TESTS": "skipped", "GITHUB_RUN_ATTEMPT": "2",
           "GITHUB_RUN_ID": "42"}


def rerun_gate(env: dict, fixtures: dict) -> tuple[bool, list[str]]:
    ok, _, log = run_step(GATE, {**BASE, **env}, fixtures)
    return ok, log


ok, log = rerun_gate(CARRIED, test_fixtures())
assert ok, log
assert any(url.endswith("/actions/runs/42/attempts/1/jobs?per_page=100") for url in log), log
# The same holds if GitHub ever reports the carried jobs as success.
assert rerun_gate({**CARRIED, "CLAIM_TESTS": "success", "LOCAL_TESTS": "success"}, test_fixtures())[0]
# The hosted remainder must still pass in this attempt.
assert not rerun_gate({**CARRIED, "TESTS": "failure"}, test_fixtures())[0]
assert not rerun_gate({**CARRIED, "TESTS": "cancelled"}, test_fixtures())[0]
assert not rerun_gate({**CARRIED, "LOCAL_TESTS": "failure"}, test_fixtures())[0]
assert not rerun_gate({**CARRIED, "CLAIM_TESTS": "failure"}, test_fixtures())[0]
# A local unit that failed, or anything unknown about it, fails closed.
for broken in (
    test_fixtures(parent=parent_jobs(local_tests_result="failure")),
    test_fixtures(parent=parent_jobs(local_tests_result="cancelled")),
    test_fixtures(parent=parent_jobs(claim_tests="failure")),
    test_fixtures(parent={"total_count": 0, "jobs": []}),
    test_fixtures(parent={**parent_jobs(), "total_count": 150}),
    test_fixtures(parent={"total_count": 9, "jobs": [{**job, "run_attempt": 2} for job in parent_jobs()["jobs"]]}),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", TEST_TITLE, conclusion="failure")),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", TEST_TITLE, status="in_progress")),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", "Local macOS tests alpha 1/1 for Build 2 run 41")),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", "Local macOS tests core 1/2 for Build 2 run 42")),
    test_fixtures(run=child_run(TEST_CHILD, "other.yml", TEST_TITLE)),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", TEST_TITLE, head_branch="topic")),
    test_fixtures(run=child_run(TEST_CHILD, "macos-local-tests.yml", TEST_TITLE, event="push")),
    test_fixtures(run=child_run(TEST_CHILD + 1, "macos-local-tests.yml", TEST_TITLE)),
    test_fixtures(jobs=child_jobs("Claim local macOS tests", ["Run macOS tests"], runner_id=23)),
    test_fixtures(jobs=child_jobs("Claim local macOS tests", ["Run macOS tests"], conclusion="failure")),
    test_fixtures(jobs=child_jobs("Claim local macOS tests", [])),
    test_fixtures(jobs=child_jobs("Something else", ["Run macOS tests"])),
    {},
):
    assert not rerun_gate(CARRIED, broken)[0], broken
# Malformed or self-referencing child ids never reach the API.
for child_id in ("42", "0", "12a", "-1"):
    ok, log = rerun_gate({**CARRIED, "LOCAL_TEST_CHILD": child_id}, test_fixtures())
    assert not ok and log == [], child_id
# "Re-run all jobs": the claim re-runs as skipped without outputs and the whole
# plan runs hosted, as in attempt 1 without a claim; no API read is needed.
ok, log = rerun_gate({"GITHUB_RUN_ATTEMPT": "3", "GITHUB_RUN_ID": "42"}, {})
assert ok and log == []
assert not rerun_gate({"GITHUB_RUN_ATTEMPT": "3", "GITHUB_RUN_ID": "42", "TESTS": "failure"}, {})[0]
# A planned unit nobody ran (no claim recorded, not in the hosted matrix) fails.
assert not rerun_gate({**CARRIED, "HOSTED_JOBS": json.dumps([B])}, test_fixtures())[0]
assert not rerun_gate({**CARRIED, "LOCAL_TEST_CHILD": ""}, test_fixtures())[0]
assert not rerun_gate({"GITHUB_RUN_ATTEMPT": "2", "HOSTED_JOBS": json.dumps([B, C])}, {})[0]
# A malformed attempt number fails closed.
assert not gate_passes(GITHUB_RUN_ATTEMPT="")
assert not gate_passes(GITHUB_RUN_ATTEMPT="0")

# A carried local build is verified the same way, from the native build child.
BUILD_CHILD = 654321
BUILD_TITLE = "Native build app for Build 2 run 42"
CARRIED_BUILD = {
    "GITHUB_RUN_ATTEMPT": "2", "GITHUB_RUN_ID": "42", "APP_PLANNED": "true",
    "DIAGNOSTICS_PLANNED": '["beta","alpha"]', "CLAIM": "skipped", "LOCAL_CHILD": str(BUILD_CHILD),
    "LOCAL_DIAGNOSTIC": "skipped", "LOCAL_BUILD_ROW": "app", "LOCAL_BUILD_DIAGNOSTICS": "beta,alpha",
    "APP": "skipped", "MGT_CI_FULL": "0",
}
BUILD_STEPS = ["Verify Xcode and macOS SDK 27.3", "Build and verify planned Apps"]


def build_fixtures(parent: dict | None = None, run: dict | None = None, jobs: dict | None = None) -> dict:
    return {"actions/runs/42/attempts/1/jobs?per_page=100":
                parent or parent_jobs(claim_tests="skipped", local_tests_result="skipped",
                                      local_diagnostic_result="success", app="skipped"),
            f"actions/runs/{BUILD_CHILD}/attempts/1": run or child_run(BUILD_CHILD, "macos-native-diagnostic.yml", BUILD_TITLE),
            f"actions/runs/{BUILD_CHILD}/attempts/1/jobs?per_page=20": jobs or child_jobs("Claim native build", BUILD_STEPS)}


ok, log = rerun_gate(CARRIED_BUILD, build_fixtures())
assert ok, log
# If the rerun also re-evaluated `app` and built hosted, that copy must have passed.
assert rerun_gate({**CARRIED_BUILD, "APP": "success"}, build_fixtures())[0]
assert not rerun_gate({**CARRIED_BUILD, "APP": "failure"}, build_fixtures())[0]
assert not rerun_gate({**CARRIED_BUILD, "LOCAL_DIAGNOSTIC": "failure"}, build_fixtures())[0]
assert not rerun_gate({**CARRIED_BUILD, "MGT_CI_FULL": "1"}, build_fixtures())[0]
for broken in (
    build_fixtures(parent=parent_jobs(local_diagnostic_result="failure")),
    build_fixtures(parent=parent_jobs(local_diagnostic_result="skipped")),
    build_fixtures(run=child_run(BUILD_CHILD, "macos-native-diagnostic.yml", BUILD_TITLE, conclusion="failure")),
    build_fixtures(run=child_run(BUILD_CHILD, "macos-native-diagnostic.yml", "Native build beta for Build 2 run 42")),
    build_fixtures(run=child_run(BUILD_CHILD, "macos-local-tests.yml", BUILD_TITLE)),
    build_fixtures(jobs=child_jobs("Claim native build", BUILD_STEPS[1:])),
    build_fixtures(jobs=child_jobs("Claim native build", BUILD_STEPS, runner_name="other")),
    {},
):
    assert not rerun_gate(CARRIED_BUILD, broken)[0], broken
# Attempt 1 still requires the claim jobs themselves to succeed, with no API read.
assert not rerun_gate({**CARRIED_BUILD, "GITHUB_RUN_ATTEMPT": "1"}, build_fixtures())[0]
assert not rerun_gate({**CARRIED, "GITHUB_RUN_ATTEMPT": "1"}, test_fixtures())[0]
# Claims are never re-offered: every claim job admits only attempt 1.
for job in ("route", "claim_local", "claim_tests"):
    text = WORKFLOW.read_text(encoding="utf-8")
    block = text[text.index(f"\n  {job}:\n"):]
    assert "github.run_attempt == 1" in block[:block.index("runs-on:")], job

# The upload may succeed before its metadata becomes visible. Retry only the
# exact GET; a terminal 404 or mismatched 200 must never report a claim.
VERIFY_GO = step_script(WORKFLOW, "Verify the authorization artifact exists")
assert workflow.count("run: *confirm_go_receipt") == 1
artifact_id, child_id = 1234, 777
artifact_endpoint = f"actions/artifacts/{artifact_id}"
artifact_url = f"https://api.example.test/repos/{REPO}/{artifact_endpoint}"


def confirm_go(responses, go_name, *, time_left=4, advance_clock=False, build=False):
    work = Path(tempfile.mkdtemp(prefix="mgt-go-receipt-", dir=TOOLS))
    go = work / "go.json"
    now = int(time.time())
    clock = work / "clock"
    if advance_clock:
        clock.write_text(str(now), encoding="utf-8")
    go.write_text(json.dumps({"deadline": str(now + time_left - 30)}), encoding="utf-8")
    return run_step(VERIFY_GO, {
        "ARTIFACT": str(artifact_id), "CHILD": str(child_id), "GO_NAME": go_name, "GO_PAYLOAD": str(go),
        "CLAIM_SUMMARY": "Claim accepted", "RUNNER_TEMP": str(work), "GITHUB_SERVER_URL": "https://github.example.test",
        "FAKE_GO_CLOCK": str(clock) if advance_clock else "",
        "ROW": "app" if build else "", "DIAGNOSTICS": "deadcells,hades,hades2" if build else "",
    }, {artifact_endpoint: responses})


not_visible = (404, {"message": "Not Found"})
go_prefixes = re.findall(
    r"^\s+GO_NAME: (\S+)-\$\{\{ github\.run_attempt \}\}-\$\{\{ steps\.offer\.outputs\.child \}\}$",
    workflow,
    re.MULTILINE,
)
assert len(go_prefixes) == len(set(go_prefixes)) == 2, go_prefixes
for prefix in go_prefixes:
    go_name = f"{prefix}-1-{child_id}"
    receipt = {"id": artifact_id, "name": go_name, "expired": False}
    build = prefix == "native-build-go"
    ok, output, calls = confirm_go([not_visible, (200, receipt)], go_name, build=build)
    expected = f"child={child_id}\n"
    if build:
        expected += "row=app\ndiagnostics=deadcells,hades,hades2\n"
    assert ok and output == expected and calls == [artifact_url] * 2, (prefix, output, calls)
    for forbidden in (403, 500):
        ok, output, calls = confirm_go([(forbidden, {}), (200, receipt)], go_name, build=build)
        assert not ok and not output and calls == [artifact_url], (prefix, forbidden, calls)

ok, output, calls = confirm_go([not_visible], go_name, time_left=3)
assert not ok and not output and 1 <= len(calls) <= 3 and set(calls) == {artifact_url}, calls
for invalid in (dict(receipt, id=artifact_id + 1), dict(receipt, name="wrong"), dict(receipt, expired=True), None):
    ok, output, calls = confirm_go([(200, invalid)], go_name)
    assert not ok and not output and calls == [artifact_url], invalid

# A matching 200 returned exactly at the child's strict handoff cutoff is late.
ok, output, calls = confirm_go([(200, receipt)], go_name, time_left=1, advance_clock=True)
assert not ok and not output and calls == [artifact_url], (output, calls)

print("build2_local_routing_ok")
