"""The required `build` gate counts every planned macOS shard exactly once, local or hosted.

Up to two shards may run on the Mac: one on the main runner and, only when the
plan proved it opens no windows, one on the optional second runner.
"""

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

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from test_platform import windowless_jobs, windows_for_test

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build2-macos.yml"
CHILD = ROOT / ".github/workflows/macos-local-tests.yml"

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
    # The second runner is off: its job is skipped and its outputs are empty.
    "WINDOWLESS_PLANNED": "", "LOCAL_TEST_CHILD_2": "", "LOCAL_TEST_JOB_2": "", "LOCAL_TESTS_2": "skipped",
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
# Two claims: the second runner's shard must be one the plan proved windowless.
TWO = {**LOCAL, "WINDOWLESS_PLANNED": json.dumps([C]), "LOCAL_TEST_CHILD_2": "654321",
       "LOCAL_TEST_JOB_2": json.dumps(C), "HOSTED_JOBS": json.dumps([B]), "LOCAL_TESTS_2": "success"}
assert gate_passes(**TWO)
assert not gate_passes(**{**TWO, "LOCAL_TESTS_2": "failure"})
assert not gate_passes(**{**TWO, "LOCAL_TESTS_2": "skipped"})
assert not gate_passes(**{**TWO, "LOCAL_TESTS_2": "cancelled"})
assert not gate_passes(**{**TWO, "LOCAL_TESTS": "failure"})
assert not gate_passes(**{**TWO, "TESTS": "failure"})
assert not gate_passes(**{**TWO, "TESTS": "skipped"})
# A window shard on the second runner never passes, nor a missing proof.
assert not gate_passes(**{**TWO, "WINDOWLESS_PLANNED": json.dumps([A])})
assert not gate_passes(**{**TWO, "WINDOWLESS_PLANNED": "[]"})
assert not gate_passes(**{**TWO, "WINDOWLESS_PLANNED": ""})
# Both runners on one shard, a shard both local and hosted, or a dropped shard.
assert not gate_passes(**{**TWO, "LOCAL_TEST_JOB_2": json.dumps(A), "WINDOWLESS_PLANNED": json.dumps([A]),
                          "HOSTED_JOBS": json.dumps([B, C])})
assert not gate_passes(**{**TWO, "HOSTED_JOBS": json.dumps([B, C])})
assert not gate_passes(**{**TWO, "HOSTED_JOBS": "[]"})
assert not gate_passes(**{**TWO, "LOCAL_TEST_JOB_2": ""})
# Every shard local: the hosted matrix must not run.
all_local = {**TWO, "MACOS_JOBS_PLANNED": json.dumps([A, C]), "HOSTED_JOBS": "[]"}
assert gate_passes(**all_local, TESTS="skipped")
assert not gate_passes(**all_local, TESTS="success")
# Only the second runner claimed.
ONLY_2 = {**BASE, "CLAIM_TESTS": "success", "WINDOWLESS_PLANNED": json.dumps([C]),
          "LOCAL_TEST_CHILD_2": "654321", "LOCAL_TEST_JOB_2": json.dumps(C), "LOCAL_TESTS_2": "success",
          "HOSTED_JOBS": json.dumps([B, A])}
assert gate_passes(**ONLY_2)
assert not gate_passes(**{**ONLY_2, "LOCAL_TESTS": "success"})
assert not gate_passes(**{**ONLY_2, "LOCAL_TEST_JOB": json.dumps(A)})
assert not gate_passes(**{**ONLY_2, "LOCAL_TESTS_2": "failure"})
# No claim: a stray second-runner result is not accepted.
assert not gate_passes(LOCAL_TESTS_2="success")


# The offer, with GitHub's API replaced by a recording stub. The stub answers
# each child's jobs listing as the runner named in RUNNER_FOR_SLOT would.
OFFER = step_script(WORKFLOW, "Offer the Mac test shards for 60 seconds")
FAKE_CURL = r"""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
state = Path(os.environ["FAKE_STATE"])
args = sys.argv[1:]
url = next(a for a in args if a.startswith("http"))
data = args[args.index("--data") + 1] if "--data" in args else None
method = args[args.index("-X") + 1] if "-X" in args else "GET"
with open(state / "log", "a") as log:
    log.write(json.dumps({"method": method, "url": url, "data": data}) + "\n")
if url.endswith("/dispatches"):
    request = json.loads(data)
    counter = state / "counter"
    child = int(counter.read_text()) + 1 if counter.exists() else 900001
    counter.write_text(str(child))
    (state / f"child-{child}").write_text(request["inputs"].get("slot", "1"))
    print(json.dumps({"workflow_run_id": child}))
elif "/jobs" in url:
    child = url.split("/runs/")[1].split("/")[0]
    slot = (state / f"child-{child}").read_text()
    runner = json.loads(os.environ["RUNNER_FOR_SLOT"]).get(slot)
    jobs = [] if runner is None else [{
        "name": "Claim local macOS tests", "status": "in_progress", "runner_id": runner[0],
        "runner_name": runner[1], "labels": [runner[2]],
        "steps": [{"name": "Ready before checkout", "conclusion": "success"}]}]
    print(json.dumps({"jobs": jobs}))
elif url.endswith("/cancel"):
    print("{}")
else:
    sys.exit(22)
"""
# `date` jumps ahead so an unclaimed offer ends without a real minute's wait.
FAKE_DATE = """#!/usr/bin/env bash
f="$FAKE_STATE/now"; now=$(cat "$f" 2>/dev/null || echo 1800000000); echo $((now + 7)) > "$f"; echo "$now"
"""
RUNNER_1 = (22, "mgt-mac-ci", "mgt-local-xcode-27-3")
RUNNER_2 = (77, "mgt-mac-ci-2", "mgt-local-xcode-27-3-nowindow")


def run_offer(planned, *, windowless="", runner_2_id="", runners=None):
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        bin_dir, state, runner_temp = root / "bin", root / "state", root / "temp"
        for directory in (bin_dir, state, runner_temp):
            directory.mkdir()
        for name, body in (("curl", FAKE_CURL), ("date", FAKE_DATE), ("sleep", "#!/bin/sh\n")):
            (bin_dir / name).write_text(body)
            (bin_dir / name).chmod(0o755)
        output, summary = root / "output", root / "summary"
        env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "FAKE_STATE": str(state),
               "RUNNER_FOR_SLOT": json.dumps(runners or {}), "GITHUB_OUTPUT": str(output),
               "GITHUB_STEP_SUMMARY": str(summary), "RUNNER_TEMP": str(runner_temp),
               "GITHUB_API_URL": "https://api.example.invalid", "GITHUB_REPOSITORY": "owner/repo",
               "GITHUB_RUN_ID": "555", "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": "a" * 40,
               "GH_TOKEN": "token", "PR": "7", "BASE": "b" * 40, "MACOS_JOBS": json.dumps(planned),
               "WINDOWLESS_JOBS": windowless, "RUNNER_2_ID": runner_2_id}
        subprocess.run(["bash", "-e", "-o", "pipefail", "-c", OFFER], env=env, check=True,
                       capture_output=True, text=True)
        outputs = {}
        for line in output.read_text().splitlines():
            key, value = line.split("=", 1)
            outputs[key] = value  # GitHub keeps the last value written.
        log = [json.loads(line) for line in (state / "log").read_text().splitlines()]
        dispatched = [json.loads(entry["data"])["inputs"] for entry in log if entry["url"].endswith("/dispatches")]
        cancelled = [entry["url"].split("/runs/")[1].split("/")[0] for entry in log if entry["url"].endswith("/cancel")]
        grants = {slot: json.loads((runner_temp / f"local-tests-go-{slot}/local-tests-go.json").read_text())
                  for slot in ("1", "2") if (runner_temp / f"local-tests-go-{slot}/local-tests-go.json").exists()}
        return outputs, dispatched, cancelled, grants


TODAY_INPUTS = {"parent", "attempt", "pr", "base", "sha", "deadline", "nonce", "scope", "shard"}

# Second runner off (variable unset): exactly one offer, as before.
outputs, dispatched, cancelled, grants = run_offer(PLANNED, runners={"1": RUNNER_1})
assert [set(inputs) for inputs in dispatched] == [TODAY_INPUTS] and dispatched[0]["scope"] == "alpha"
assert outputs["child"] == "900001" and json.loads(outputs["local_job"]) == A
assert json.loads(outputs["hosted_jobs"]) == [B, C] and "child_2" not in outputs and "runner_2_id" not in outputs
assert set(grants) == {"1"} and "slot" not in grants["1"] and grants["1"]["scope"] == "alpha"
# The same with a windowless shard planned but no runner id: still one offer.
outputs, dispatched, *_ = run_offer(PLANNED, windowless=json.dumps([C]), runners={"1": RUNNER_1})
assert [inputs["scope"] for inputs in dispatched] == ["alpha"]
# A bad id (or runner 1's own id) disables the second runner.
for bad in ("22", "abc", "0", "-1"):
    _, dispatched, *_ = run_offer(PLANNED, windowless=json.dumps([C]), runner_2_id=bad, runners={"1": RUNNER_1})
    assert len(dispatched) == 1, bad
# Runner 1 prefers a module shard and falls back to core.
outputs, *_ = run_offer([B, C], runners={"1": RUNNER_1})
assert json.loads(outputs["local_job"]) == B and json.loads(outputs["hosted_jobs"]) == [C]
# Unclaimed: cancelled and hosted, as before.
outputs, dispatched, cancelled, grants = run_offer(PLANNED)
assert cancelled == ["900001"] and json.loads(outputs["hosted_jobs"]) == PLANNED and "child" not in outputs
assert not grants

# Second runner on: it gets the windowless shard, runner 1 the preferred other one.
both = run_offer(PLANNED, windowless=json.dumps([C]), runner_2_id="77", runners={"1": RUNNER_1, "2": RUNNER_2})
outputs, dispatched, cancelled, grants = both
assert [(inputs["scope"], inputs["shard"], inputs.get("slot")) for inputs in dispatched] == [
    ("alpha", "1/1", None), ("core", "2/2", "2")]
assert dispatched[0]["nonce"] != dispatched[1]["nonce"] and not cancelled
assert outputs["child"] == "900001" and json.loads(outputs["local_job"]) == A
assert outputs["child_2"] == "900002" and json.loads(outputs["local_job_2"]) == C
assert outputs["runner_2_id"] == "77" and json.loads(outputs["hosted_jobs"]) == [B]
assert grants["2"]["slot"] == "2" and grants["2"]["child"] == "900002" and "slot" not in grants["1"]
assert grants["1"]["nonce"] == dispatched[0]["nonce"] and grants["2"]["nonce"] == dispatched[1]["nonce"]
# No windowless shard: the second runner is offered nothing, even when enabled.
for windowless in ("[]", "", "not json"):
    outputs, dispatched, *_ = run_offer(PLANNED, windowless=windowless, runner_2_id="77",
                                        runners={"1": RUNNER_1, "2": RUNNER_2})
    assert [inputs.get("slot") for inputs in dispatched] == [None], windowless
# A windowless entry that was not planned is ignored.
_, dispatched, *_ = run_offer([A, B], windowless=json.dumps([C]), runner_2_id="77", runners={"1": RUNNER_1})
assert [inputs.get("slot") for inputs in dispatched] == [None]
# The only planned shard is windowless: it goes to the second runner alone.
outputs, dispatched, *_ = run_offer([C], windowless=json.dumps([C]), runner_2_id="77", runners={"2": RUNNER_2})
assert [inputs.get("slot") for inputs in dispatched] == ["2"] and json.loads(outputs["hosted_jobs"]) == []
assert "child" not in outputs and outputs["child_2"] == "900001"
# A runner only counts for its own slot: the second runner (or a wrong id)
# claiming runner 1's child, or runner 1 claiming the windowless child, is no claim.
outputs, dispatched, cancelled, grants = run_offer(
    PLANNED, windowless=json.dumps([C]), runner_2_id="77", runners={"1": RUNNER_2, "2": RUNNER_1})
assert sorted(cancelled) == ["900001", "900002"] and json.loads(outputs["hosted_jobs"]) == PLANNED and not grants
outputs, *_ , grants = run_offer(PLANNED, windowless=json.dumps([C]), runner_2_id="78",
                                 runners={"1": RUNNER_1, "2": RUNNER_2})
assert set(grants) == {"1"} and json.loads(outputs["hosted_jobs"]) == [B, C]
# One of two claims: the other shard stays hosted.
outputs, dispatched, cancelled, grants = run_offer(
    PLANNED, windowless=json.dumps([C]), runner_2_id="77", runners={"2": RUNNER_2})
assert cancelled == ["900001"] and set(grants) == {"2"} and json.loads(outputs["hosted_jobs"]) == [B, A]


# Eligibility: a shard is windowless only when every test in it says so.
def windowless_scenarios(root: Path) -> None:
    def write(path: str, text: str) -> None:
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(text)

    subprocess.run(["git", "init", "-q", str(root)], check=True)
    write("Modules/alpha/module.json", "{}")
    write("Modules/beta/module.json", "{}")
    write("Modules/alpha/tests/test_quiet.py", "MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'none'\n")
    write("Modules/alpha/tests/test_still.py", "MGT_PLATFORM = 'both'\nMGT_MACOS_WINDOWS: str = 'none'\n")
    write("Modules/alpha/tests/test_linux.py", "print('portable')\n")
    write("Modules/beta/tests/test_quiet.py", "MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'none'\n")
    write("Modules/beta/tests/test_window.py", "MGT_PLATFORM = 'macos'\n")
    write("tests/test_core.py", "MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'none'\n")
    subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
    alpha, beta, core = ({"scope": scope, "shard": "1/1"} for scope in ("alpha", "beta", "core"))
    beta_halves = [{"scope": "beta", "shard": "1/2"}, {"scope": "beta", "shard": "2/2"}]
    assert windowless_jobs([alpha, beta, core], root) == [alpha, core]
    # Halves are judged by their own tests: one half is clean, one is not.
    assert windowless_jobs(beta_halves, root) == [beta_halves[0]]
    # An empty shard or the `all` scope is never offered.
    assert windowless_jobs([{"scope": "alpha", "shard": "3/3"}, {"scope": "all", "shard": "1/1"}], root) == []
    assert windows_for_test(root / "Modules/beta/tests/test_window.py") == "may-use"
    for bad in ("MGT_MACOS_WINDOWS = 'None'\n", "MGT_MACOS_WINDOWS = NONE\n",
                "MGT_MACOS_WINDOWS = 'none'\nMGT_MACOS_WINDOWS = 'none'\n"):
        write("Modules/alpha/tests/test_quiet.py", "MGT_PLATFORM = 'macos'\n" + bad)
        try:
            windowless_jobs([alpha], root)
        except ValueError:
            pass
        else:
            raise AssertionError(f"accepted {bad!r}")


with tempfile.TemporaryDirectory() as temporary:
    windowless_scenarios(Path(temporary))
# The real plan's shards are checked by the same function at the exact commit.
cli = subprocess.run([sys.executable, str(ROOT / "Tools/test_platform.py"), "macos", "--windowless-jobs",
                      json.dumps([{"scope": "core", "shard": "1/1"}])], text=True, capture_output=True, check=True)
assert isinstance(json.loads(cli.stdout), list)
assert subprocess.run([sys.executable, str(ROOT / "Tools/test_platform.py"), "macos", "--windowless-jobs",
                       json.dumps([{"scope": "../x", "shard": "1/1"}])], capture_output=True).returncode == 2

# The child's gates are trusted code from main, dispatched by Build 2 itself;
# only the owner's PR reaches the Mac (behavior is checked further below).
child = CHILD.read_text(encoding="utf-8")
assert "github.ref == 'refs/heads/main'" in child
assert "github.actor == 'github-actions[bot]'" in child
assert ".user.id == 38710244" in child
assert 'bash Tools/run_macos_checks.sh --scope "$TEST_SCOPE" --shard "$TEST_SHARD"' in child
# Exact labels keep each slot on its own runner; slot 2 rechecks its shard after checkout.
assert "runs-on: ${{ inputs.slot == '2' && 'mgt-local-xcode-27-3-nowindow' || 'mgt-local-xcode-27-3' }}" in child
assert child.index("--windowless-jobs") < child.index("- name: Run macOS tests")
assert "[ \"$SLOT\" != 2 ] || expected=mgt-mac-ci-2" in child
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
               compare: dict | None = None) -> bool:
    script = step_script(path, "Verify the exact trusted parent without checking out PR code")
    work = Path(tempfile.mkdtemp(prefix="mgt-event-", dir=TOOLS))
    (work / "event.json").write_text(json.dumps({"inputs": {"nonce": "a" * 64}}), encoding="utf-8")
    fixtures = {"actions/runs/42/attempts/1": parent or PARENT_RUN, "pulls/7": pull or PULL,
                **(compare if compare is not None else BOTH_PAGES)}
    env = {"PARENT": "42", "PARENT_ATTEMPT": "1", "PR": "7", "BASE": BASE_SHA,
           "MERGE_SHA": MERGE_SHA, "DEADLINE": str(int(time.time()) + 40),
           "TEST_SCOPE": "alpha", "TEST_SHARD": "1/1", "GITHUB_RUN_ID": "99",
           "SLOT": "1",
           "GITHUB_EVENT_PATH": str(work / "event.json")}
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
print("build2_local_routing_ok")
