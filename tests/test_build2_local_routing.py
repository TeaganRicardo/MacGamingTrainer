"""The required `build` gate counts every planned macOS shard exactly once, local or hosted.

Up to two shards may run on the Mac: one on the main runner and, only when the
plan proved it opens no windows, one on the optional second runner.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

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

# Only trusted code from main reaches the Mac: the child refuses workflow changes
# and must be dispatched by Build 2 itself.
child = CHILD.read_text(encoding="utf-8")
assert "github.ref == 'refs/heads/main'" in child
assert "github.actor == 'github-actions[bot]'" in child
assert 'startswith(".github/") | not' in child and ".user.id == 38710244" in child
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
print("build2_local_routing_ok")
