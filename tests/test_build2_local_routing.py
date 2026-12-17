"""The required `build` gate counts every planned macOS shard exactly once, local or hosted."""

import json
import os
from pathlib import Path
import shutil
import subprocess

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
A = {"scope": "deadcells", "shard": "1/1"}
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
assert not gate_passes(**{**LOCAL, "LOCAL_TEST_JOB": json.dumps({"scope": "hades", "shard": "1/1"})})
assert not gate_passes(**{**LOCAL, "LOCAL_TEST_JOB": ""})
# A single planned shard may run entirely on the Mac.
single = {**LOCAL, "MACOS_JOBS_PLANNED": json.dumps([A]), "HOSTED_JOBS": "[]"}
assert gate_passes(**single, TESTS="skipped")
assert not gate_passes(**single, TESTS="success")
# The existing Hades handoff is unchanged alongside it.
assert gate_passes(**LOCAL, DIAGNOSTICS_PLANNED='["hades"]', CLAIM="success", LOCAL_CHILD="654321",
                   LOCAL_DIAGNOSTIC="success")
assert not gate_passes(**LOCAL, DIAGNOSTICS_PLANNED='["hades"]', CLAIM="success", LOCAL_CHILD="654321",
                       LOCAL_DIAGNOSTIC="failure")

# The offered shard prefers a module scope and falls back to core.
offer = step_script(WORKFLOW, "Offer the Mac one test shard for 60 seconds")
pick = next(line for line in offer.splitlines() if 'map(select(.scope != "core"))' in line)
program = pick.split("jq -c '", 1)[1].rsplit("' <<<", 1)[0]


def picked(jobs: list[dict]) -> dict:
    return json.loads(subprocess.run(["jq", "-c", program], input=json.dumps(jobs), text=True,
                                     capture_output=True, check=True).stdout)


assert picked(PLANNED) == A
assert picked([B, C]) == B

# Only trusted code from main reaches the Mac: the child refuses workflow changes
# and must be dispatched by Build 2 itself.
child = CHILD.read_text(encoding="utf-8")
assert "github.ref == 'refs/heads/main'" in child
assert "github.actor == 'github-actions[bot]'" in child
assert 'startswith(".github/") | not' in child and ".user.id == 38710244" in child
assert 'bash Tools/run_macos_checks.sh --scope "$TEST_SCOPE" --shard "$TEST_SHARD"' in child
# Lua must be installed in an earlier step: it reaches the tests only through GITHUB_ENV.
assert child.index("run: bash Tools/ci_prerequisites/lua52.sh") < child.index("- name: Run macOS tests")
assert "xcodebuild -version | grep -Fx 'Xcode 27.3'" in child
workflow = WORKFLOW.read_text(encoding="utf-8")
assert "actions/workflows/macos-local-tests.yml/dispatches" in workflow
assert '{ref:"main",inputs:{$parent,$attempt,$pr,$base,$sha,$deadline,$nonce,$scope,$shard}}' in workflow
print("build2_local_routing_ok")
