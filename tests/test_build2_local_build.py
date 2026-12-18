"""Build 2 builds and tests each planned unit exactly once, hosted or on the trusted Mac.

Hosted mode (forks, other authors, main pushes, full-ci, re-runs) is the old
gate; race mode is covered by test_build2_local_race.py. This file checks the
hosted gate, that each race twin runs the hosted job's very steps behind its
claim, and that the Mac worker runs the same recipes with Xcode 27.3.
"""

import base64
import json
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build2_workflow_support import (  # noqa: E402
    TOOLS,
    WORKER,
    WORKFLOW,
    block_scalar,
    job_block,
    outputs,
    python_heredoc,
    run_step,
    step_script,
)

PARENT_TEXT = WORKFLOW.read_text(encoding="utf-8")
WORKER_TEXT = WORKER.read_text(encoding="utf-8")

# ---------------------------------------------------------------- hosted gate
GATE = step_script(WORKFLOW, "Require every macOS job")
ALL = ["beta", "alpha", "gamma"]
HOSTED = {
    "SCOPE": "success", "RUN": "true", "APP_PLANNED": "true", "DIAGNOSTICS_PLANNED": json.dumps(ALL),
    "MACOS_JOBS_PLANNED": '[{"scope":"core","shard":"1/1"}]', "APP": "success", "DIAGNOSTICS": "skipped",
    "TESTS": "success", "RACE": "skipped", "RACE_ENABLED": "", "RACE_UNITS": "", "WORKERS": "",
    "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "1", "MGT_RACE_POLL_SECONDS": "0",
}


def gate(**changes: str) -> tuple[bool, list[dict], str]:
    ok, _, log, text = run_step(GATE, {**HOSTED, **changes}, {})
    return ok, log, text


def gate_passes(**changes: str) -> bool:
    ok, log, _ = gate(**changes)
    assert not log, log  # Hosted mode reads nothing from GitHub and creates no claims.
    return ok


ok, _, text = gate()
assert ok and "Built hosted with Xcode 27.2: unified App and diagnostics" in text, text
for broken in ({"APP": "failure"}, {"APP": "skipped"}, {"APP": "cancelled"}, {"DIAGNOSTICS": "success"},
               {"TESTS": "failure"}, {"TESTS": "skipped"}, {"TESTS": "cancelled"}, {"SCOPE": "failure"},
               {"SCOPE": "cancelled"}):
    assert not gate_passes(**broken), broken
assert gate_passes(MACOS_JOBS_PLANNED="[]", TESTS="skipped")
assert not gate_passes(MACOS_JOBS_PLANNED="[]", TESTS="success")
single = {"APP_PLANNED": "false", "DIAGNOSTICS_PLANNED": '["gamma"]', "APP": "skipped"}
assert gate_passes(**single, DIAGNOSTICS="success")
for broken in ("failure", "skipped", "cancelled"):
    assert not gate_passes(**single, DIAGNOSTICS=broken)
assert not gate_passes(**{**single, "DIAGNOSTICS": "success", "APP": "success"})
assert gate_passes(APP_PLANNED="false", DIAGNOSTICS_PLANNED="[]", APP="skipped")
assert not gate_passes(APP_PLANNED="false", DIAGNOSTICS_PLANNED="[]", APP="skipped", DIAGNOSTICS="success")
# Documentation-only changes need nothing.
ok, _, text = gate(RUN="false", APP="skipped", TESTS="skipped")
assert ok and "Only non-build documentation changed." in text
# The race job itself failing leaves every unit hosted, judged as above.
assert gate_passes(RACE="failure")
assert gate_passes(RACE="success", RACE_ENABLED="false")
# A partial re-run (attempt 2, "Re-run failed jobs") keeps attempt 1's race
# outputs but runs no twins: it must fail and point at "Re-run all jobs",
# because that runs everything hosted. A full re-run does not carry them.
ok, _, text = gate(RACE="success", RACE_ENABLED="true", GITHUB_RUN_ATTEMPT="2")
assert not ok and "use Re-run all jobs" in text, text
assert gate_passes(GITHUB_RUN_ATTEMPT="2")
assert gate_passes(RACE="skipped", GITHUB_RUN_ATTEMPT="2")
# Race outputs without a successful race job never pass on hosted results alone.
assert not gate_passes(RACE="failure", RACE_ENABLED="true")
# A racing gate cannot be satisfied by the hosted jobs.
UNITS_JQ = block_scalar(WORKFLOW, "MGT_RACE_UNITS_JQ")
PLANNED_UNITS = subprocess.run(
    ["jq", "-cn", "--arg", "app", HOSTED["APP_PLANNED"], "--arg", "diagnostics", HOSTED["DIAGNOSTICS_PLANNED"],
     "--arg", "jobs", HOSTED["MACOS_JOBS_PLANNED"], UNITS_JQ], text=True, capture_output=True, check=True).stdout.strip()
ok, log, text = gate(RACE="success", RACE_ENABLED="true", RACE_UNITS=PLANNED_UNITS, WORKERS="[]",
                     MGT_RACE_UNITS_JQ=UNITS_JQ)
assert not ok and not log, text

# ------------------------------------------------- twins run the hosted steps
STEP_ITEM = re.compile(r"^      - (?:\*([a-z_]+)|&([a-z_]+)|(.*))$")


def steps(job: str) -> list[str]:
    """The job's step list as anchor names (`&x` and `*x` both read `x`), else the line."""
    block = job_block(WORKFLOW, job)
    found = []
    for line in block.splitlines():
        match = STEP_ITEM.match(line)
        if match:
            found.append(match.group(1) or match.group(2) or match.group(3).strip())
    return found


UPLOAD = "uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4.6.2"
assert steps("app") == ["checkout", "python", "restore_lua", "install_lua", "build_app", UPLOAD]
assert steps("race_app") == ["race_claim", "checkout", "python", "restore_lua", "install_lua", "build_app"]
assert steps("diagnostics") == ["checkout", "python", "restore_lua", "install_lua", "build_diagnostic"]
assert steps("race_diagnostics") == ["race_claim", *steps("diagnostics")]
assert steps("race_tests") == ["race_claim", *steps("tests")]
assert steps("tests")[-2:] == ["run_tests", "report_test_caches"]
# Twins never upload the App: full-ci never races, and the upload stays hosted.
for twin in ("race_app", "race_diagnostics", "race_tests"):
    assert "upload-artifact" not in job_block(WORKFLOW, twin)
# The same machine image and Xcode as the hosted job, and the twin's name is
# exactly what the gate looks for ("race " + unit id).
for hosted, twin, name in (("app", "race_app", "race app"),
                           ("diagnostics", "race_diagnostics", "race diagnostic-${{ matrix.game }}"),
                           ("tests", "race_tests", "race ${{ matrix.job.id }}")):
    hosted_block, twin_block = job_block(WORKFLOW, hosted), job_block(WORKFLOW, twin)
    assert f"\n    name: {name}\n" in twin_block, twin
    for key in ("runs-on:", "DEVELOPER_DIR:"):
        hosted_lines = [line.strip() for line in hosted_block.splitlines() if line.strip().startswith(key)]
        assert hosted_lines == [line.strip() for line in twin_block.splitlines() if line.strip().startswith(key)], key
    assert "permissions:\n      contents: write\n" in twin_block
    assert "needs: [scope, race]" in twin_block
    assert "MGT_RACE_UNIT:" in twin_block
assert "MGT_RACE_UNIT: app\n" in job_block(WORKFLOW, "race_app")
assert "MGT_RACE_UNIT: diagnostic-${{ matrix.game }}\n" in job_block(WORKFLOW, "race_diagnostics")
assert "MGT_RACE_UNIT: ${{ matrix.job.id }}\n" in job_block(WORKFLOW, "race_tests")
assert "max-parallel: 4" in job_block(WORKFLOW, "race_tests")
assert "contents: write" not in "".join(job_block(WORKFLOW, job) for job in ("app", "diagnostics", "tests"))

# Every anchored step after the claim does nothing once the twin has lost.
anchored = []
for line in PARENT_TEXT.splitlines():
    if line.startswith("      - &"):
        anchored.append((line[len("      - &"):], []))
    elif anchored and (line.startswith("        ") or not line.strip()) and not anchored[-1][1][-1:] == ["<end>"]:
        anchored[-1][1].append(line)
    elif anchored:
        anchored[-1][1].append("<end>")
anchored = [(name, "\n".join(lines)) for name, lines in anchored]
names = [name for name, _ in anchored]
assert names[:12] == ["checkout", "python", "restore_lua", "install_lua", "build_app", "build_diagnostic",
                      "configure_swift_cache", "restore_swift_tests", "restore_lua_tests", "install_lua_tests",
                      "run_tests", "report_test_caches"], names
for name, body in anchored:
    if name == "race_claim":
        assert "MGT_RACE_LOST" not in body.split("run: |")[0]
        continue
    condition = next(line for line in body.splitlines() if line.startswith("        if:"))
    assert "env.MGT_RACE_LOST != '1'" in condition, (name, condition)
    assert " || " not in condition, (name, condition)
claim = step_script(WORKFLOW, "Claim this unit before the Mac")
assert "MGT_RACE_LOST=1" in python_heredoc(claim)
# The hosted gate names for each unit's work step are the hosted steps' names.
for step in ("Build unified and planned diagnostic Apps", "Build and verify diagnostic App",
             '"Run macOS tests (" + .scope + " " + .shard + ")"'):
    assert step in PARENT_TEXT.split("MGT_RACE_GATE_JQ: |", 1)[1], step
assert "name: Run macOS tests (${{ matrix.job.scope }} ${{ matrix.job.shard }})" in PARENT_TEXT

# ------------------------------------------------------------- the Mac worker
RUN = step_script(WORKER, "Run claimed units")
PROGRAM = python_heredoc(RUN)
commands = PROGRAM[PROGRAM.index("COMMANDS = {"):PROGRAM.index("LIMIT_MINUTES")]
build_app = step_script(WORKFLOW, "Build unified and planned diagnostic Apps")
build_diagnostic = step_script(WORKFLOW, "Build and verify diagnostic App")
# The worker runs the hosted recipes; only the archive path and the diagnostics
# source (the unit, not the job env) differ.
for line in ("./build.sh --all",
             'python3 Tools/verify_module_build.py "$game" --archive "$diagnostic_archive" --linked-sdk "$MGT_PACKAGING_SDK" --require-python-free --require-lldb-free',
             './build.sh "$game"', 'echo "==> Diagnostic App ($game)"'):
    assert line in build_app and line in commands, line
assert ('python3 Tools/verify_module_build.py all --archive "$archive" --linked-sdk "$MGT_PACKAGING_SDK" '
        "--probe-local-swift-workers --require-python-free --require-lldb-free") in build_app
assert ('python3 Tools/verify_module_build.py all --archive "$MGT_LOCAL_ARCHIVE" --linked-sdk "$MGT_PACKAGING_SDK" '
        "--probe-local-swift-workers --require-python-free --require-lldb-free") in commands
for line in ('./build.sh "$MGT_DIAGNOSTIC_GAME"',
             'python3 Tools/verify_module_build.py "$MGT_DIAGNOSTIC_GAME" --archive "$diagnostic_archive" '
             '--linked-sdk "$MGT_PACKAGING_SDK" --require-python-free --require-lldb-free'):
    assert line in build_diagnostic and line in commands, line
assert commands.count('if [ "$MGT_ARCHIVE_PROFILE" = strict-python-lldb-v1 ]; then') == 3
assert commands.count('shasum -a 256 "$diagnostic_archive"') == 2
assert 'shasum -a 256 "$diagnostic_archive"' in build_app and 'shasum -a 256 "$diagnostic_archive"' in build_diagnostic
assert 'bash Tools/run_macos_checks.sh --scope "$TEST_SCOPE" --shard "$TEST_SHARD"' in commands
# No unit field is ever spliced into a command: only env reaches the recipes.
assert "{" not in commands.split("COMMANDS = {", 1)[1].replace("${games[@]}", "").replace("{\n", "\n").rsplit("}", 1)[0]
assert 'MGT_PACKAGING_SDK="27.3"' in PROGRAM and 'MGT_MACOS_RUNNER_LABEL="mgt-local-xcode-27-3"' in PROGRAM
assert "xcodebuild -version | grep -Fx 'Xcode 27.3'" in WORKER_TEXT
assert "test \"$(xcrun --sdk macosx --show-sdk-version)\" = '27.3'" in WORKER_TEXT
# The worker never uploads anything; the only artifact is the parent's GO.
assert "upload-artifact" not in WORKER_TEXT
assert PARENT_TEXT.count("actions/upload-artifact@") == 2  # full-ci App, GO
# Lua and Python before the units; PR code only after the GO and runner checks.
order = [WORKER_TEXT.index(marker) for marker in (
    "- name: Ready before checkout", "- name: Verify this job runs on a trusted Mac runner",
    "- name: Wait for authenticated GO", "- name: Keep build units that match",
    "- name: Skip setup when hosted twins", "- name: Verify Xcode and macOS SDK 27.3",
    "uses: actions/checkout@", "uses: ./.github/actions/macos-python", "- name: Install Lua 5.2",
    "- name: Run claimed units")]
assert order == sorted(order), order
checkout = WORKER_TEXT[WORKER_TEXT.index("uses: actions/checkout@"):][:300]
assert "ref: ${{ inputs.sha }}" in checkout and "persist-credentials: false" in checkout
lua_setup = step_script(WORKER, "Install Lua 5.2")
assert lua_setup.splitlines() == [
    'test "$(git rev-parse HEAD)" = "$MERGE_SHA"',
    "bash Tools/ci_prerequisites/lua52.sh",
]
python_at, lua_at, claim_at = order[-3:]
assert WORKER_TEXT[python_at:lua_at].count("- *require_active_parent") == 1
lua_end = WORKER_TEXT.index(lua_setup.splitlines()[-1], lua_at) + len(lua_setup.splitlines()[-1])
assert WORKER_TEXT[lua_end:claim_at].lstrip().startswith("- *require_active_parent")
assert WORKER_TEXT.count("- *require_active_parent") == 4
assert "name: Local macOS worker\n" in job_block(WORKER, "work")
# Slot 1 is mgt-mac-ci under mgt-local-xcode-27-3; slots 2 and 3 have labels of their own.
assert ("runs-on: ${{ (inputs.worker == '2' && 'mgt-local-mac-2') || (inputs.worker == '3' && 'mgt-local-mac-3') || "
        "'mgt-local-xcode-27-3' }}") in job_block(WORKER, "work")
# The gate looks for exactly these names.
assert 'select(.name == "Local macOS worker")' in PARENT_TEXT and 'ok_step("Run claimed units")' in PARENT_TEXT
assert '("Local macOS worker for Build 2 run " + ($in.parent | tostring))' in PARENT_TEXT
assert "run-name: Local macOS worker for Build 2 run ${{ inputs.parent }}" in WORKER_TEXT

# ---------------------------------------- app.json decides which builds the Mac may take
FILTER = step_script(WORKER, "Keep build units that match the merge commit's app.json")
MERGE_SHA = "c" * 40
UNITS = [{"id": "app", "kind": "app", "diagnostics": "beta,alpha,gamma"},
         {"id": "diagnostic-gamma", "kind": "diagnostic", "game": "gamma"},
         {"id": "diagnostic-reference", "kind": "diagnostic", "game": "reference"},
         {"id": "tests-core-1of2", "kind": "tests", "scope": "core", "shard": "1/2"}]


def contents(modules: object) -> dict:
    encoded = base64.b64encode(json.dumps({"modules": modules}).encode()).decode()
    return {"type": "file", "encoding": "base64", "content": encoded[:20] + "\n" + encoded[20:]}


def kept(answer: object, units: list[dict] = UNITS) -> list[str]:
    path = Path(TOOLS) / "units.json"
    path.write_text(json.dumps(units), encoding="utf-8")
    fixtures = {} if answer is None else {f"contents/app.json?ref={MERGE_SHA}": answer}
    ok, _, _, text = run_step(FILTER, {"MGT_RACE_UNITS": str(path), "MERGE_SHA": MERGE_SHA}, fixtures)
    assert ok, text
    return [unit["id"] for unit in json.loads(path.read_text(encoding="utf-8"))]


assert kept(contents(ALL)) == ["app", "diagnostic-gamma", "tests-core-1of2"]
assert kept(contents(["beta", "alpha"])) == ["tests-core-1of2"]
assert kept(contents(["alpha", "beta", "gamma"])) == ["diagnostic-gamma", "tests-core-1of2"]
for broken in (contents("alpha"), contents([]), contents(["app"]), contents(["Alpha"]), contents(["a", "a"]),
               contents([f"m{i}" for i in range(9)]), {"type": "dir"}, None):
    assert kept(broken) == ["tests-core-1of2"], broken

# ------------------------------- a worker with nothing left skips all setup
PENDING = step_script(WORKER, "Skip setup when hosted twins already hold every unit")
PREFIX = "ci-claims/build2/42-1"


def pending(fixtures: dict, units: list[dict] = UNITS[:2]) -> str:
    path = Path(TOOLS) / "pending-units.json"
    path.write_text(json.dumps(units), encoding="utf-8")
    ok, out, log, text = run_step(PENDING, {"MGT_RACE_UNITS": str(path), "PARENT": "42", "PARENT_ATTEMPT": "1"},
                                  fixtures)
    assert ok, text
    assert all(call["method"] == "GET" for call in log), log
    return outputs(out)["work"]


def ref(name: str) -> dict:
    return {"ref": f"refs/{PREFIX}/{name}", "object": {"sha": "e" * 40}}


assert pending({}) == "true"
assert pending({f"git/ref/{PREFIX}-closed": {"status": 404, "body": {}},
                f"git/matching-refs/{PREFIX}": {"status": 200, "body": [ref("app")]}}) == "true"
assert pending({f"git/ref/{PREFIX}-closed": {"status": 404, "body": {}},
                f"git/matching-refs/{PREFIX}": {"status": 200,
                                               "body": [ref("app"), ref("diagnostic-gamma")]}}) == "false"
# Another run's or attempt's claims never count.
assert pending({f"git/matching-refs/{PREFIX}": {"status": 200, "body": [
    ref("app"), {"ref": f"refs/{PREFIX}0/diagnostic-gamma"}, {"ref": "refs/ci-claims/build2/42-2/diagnostic-gamma"}]}}) == "true"
assert pending({f"git/ref/{PREFIX}-closed": {"status": 200, "body": {}}}) == "false"
assert pending({f"git/matching-refs/{PREFIX}": {"status": 500, "body": [ref("app"), ref("diagnostic-gamma")]}}) == "true"
print("build2_local_build_ok")
