"""Build 2's race: every planned macOS unit runs exactly once, on whichever side claims it first.

Covers the unit list, the atomic claim (against a fake GitHub that creates each
ref once), the hosted twin, the Mac worker's claim-run loop, the `build` gate's
verdicts and its polling step, the offer of Mac workers and the cleanup. Run it
under each supported jq (1.6, 1.7, 1.8): every jq program here is executed.
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build2_workflow_support import (  # noqa: E402
    REPO,
    TOOLS,
    WORKER,
    WORKFLOW,
    FakeGitHub,
    block_scalar,
    jq,
    no_proxy_env,
    outputs,
    python_heredoc,
    run_step,
    step_script,
    window_lock_fixtures,
)

UNITS_JQ = block_scalar(WORKFLOW, "MGT_RACE_UNITS_JQ")
RUNNERS_JQ = block_scalar(WORKFLOW, "MGT_TRUSTED_RUNNERS_JQ")
GATE_JQ = block_scalar(WORKFLOW, "MGT_RACE_GATE_JQ")
GO_JQ = block_scalar(WORKER, "MGT_RACE_GO_JQ")
PARENT_TEXT = WORKFLOW.read_text(encoding="utf-8")
PARENT = 4242
MERGE = "c" * 40


def units_for(app: str, diagnostics: object, jobs: object) -> list | None:
    result = jq(UNITS_JQ, "--arg", "app", app, "--arg", "diagnostics", json.dumps(diagnostics),
                "--arg", "jobs", json.dumps(jobs), null_input=True)
    return json.loads(result.stdout) if result.returncode == 0 else None


# ------------------------------------------------------------------ the units
CORE1, CORE2, ALPHA = ({"scope": "core", "shard": "1/2"}, {"scope": "core", "shard": "2/2"},
                       {"scope": "alpha", "shard": "1/1"})
APP_PLAN = units_for("true", ["beta", "alpha"], [CORE1, CORE2, ALPHA])
assert APP_PLAN == [
    {"id": "app", "kind": "app", "diagnostics": "beta,alpha"},
    {"id": "tests-core-1of2", "kind": "tests", "scope": "core", "shard": "1/2"},
    {"id": "tests-core-2of2", "kind": "tests", "scope": "core", "shard": "2/2"},
    {"id": "tests-alpha-1of1", "kind": "tests", "scope": "alpha", "shard": "1/1"},
], APP_PLAN
# Without the App, each diagnostic App is its own unit.
assert units_for("false", ["beta", "alpha"], []) == [
    {"id": "diagnostic-beta", "kind": "diagnostic", "game": "beta"},
    {"id": "diagnostic-alpha", "kind": "diagnostic", "game": "alpha"}]
assert units_for("false", [], []) == []
assert units_for("true", [], []) == [{"id": "app", "kind": "app", "diagnostics": ""}]
# Anything not strictly shaped is no race at all (the run stays hosted).
for app, diagnostics, jobs in (
        ("maybe", [], []), ("true", "alpha", []), ("true", ["app"], []), ("true", ["Alpha"], []),
        ("true", ["a", "a"], []), ("true", [f"m{i}" for i in range(9)], []), ("true", [], [CORE1, CORE1]),
        ("true", [], [{"scope": "core", "shard": "1/10"}]), ("true", [], [{"scope": "core"}]),
        ("true", [], [{**CORE1, "extra": 1}]), ("true", [], [{"scope": "../x", "shard": "1/1"}]),
        ("true", [], [CORE1] * 41)):
    assert units_for(app, diagnostics, jobs) is None, (app, diagnostics, jobs)
assert jq(UNITS_JQ, "--arg", "app", "true", "--arg", "diagnostics", "", "--arg", "jobs", "[]",
          null_input=True).returncode != 0

# The worker accepts exactly what the parent derives, and the race job publishes it.
GO = {"parent": "4242", "attempt": "1", "pr": "7", "base": "b" * 40, "sha": MERGE, "deadline": "1999999999",
      "workers": [{"child": "501", "nonce": "n" * 64, "worker": "1"}, {"child": "502", "nonce": "m" * 64, "worker": "2"}],
      "units": APP_PLAN}
GO_ARGS = ["--arg", "parent", "4242", "--arg", "attempt", "1", "--arg", "pr", "7", "--arg", "base", "b" * 40,
           "--arg", "sha", MERGE, "--arg", "deadline", "1999999999", "--arg", "child", "501",
           "--arg", "nonce", "n" * 64, "--arg", "worker", "1"]


def go_ok(go: object, *args: str) -> bool:
    return jq(GO_JQ, "-e", *(args or GO_ARGS), data=go).returncode == 0


assert go_ok(GO)
assert go_ok({**GO, "units": units_for("false", ["beta", "alpha"], [ALPHA])})
assert not go_ok({**GO, "sha": "d" * 40})
assert not go_ok({**GO, "parent": "4243"})
# Another worker's entry, a wrong nonce or a duplicate entry is not this worker's GO.
assert not go_ok({**GO, "workers": [{"child": "502", "nonce": "n" * 64, "worker": "1"}]})
assert not go_ok({**GO, "workers": [{"child": "501", "nonce": "x" * 64, "worker": "1"}]})
assert not go_ok({**GO, "workers": [GO["workers"][0]] * 2})
assert not go_ok({**GO, "units": []})
assert not go_ok({**GO, "units": APP_PLAN + [APP_PLAN[1]]})
for broken in ({"id": "app", "kind": "app", "diagnostics": "a;b"},
               {"id": "diagnostic-x", "kind": "diagnostic", "game": "y"},
               {"id": "tests-core-1of2", "kind": "tests", "scope": "core", "shard": "2/2"},
               {"id": "tests-core-1of2", "kind": "tests", "scope": "core", "shard": "1/2", "x": 1},
               {"id": "rm", "kind": "shell", "command": "rm -rf /"}):
    assert not go_ok({**GO, "units": [broken]}), broken

# Trusted runner slots: mgt-mac-ci (slot 1) always; slot 2 or 3 only with a
# plain numeric id of its own AND the window lock in the code under test.
SLOT_1 = {"slot": 1, "id": 22, "name": "mgt-mac-ci", "label": "mgt-local-xcode-27-3"}


def slots(runner_2: str, runner_3: str, window_lock: str = "true") -> list:
    result = jq(RUNNERS_JQ, "--arg", "runner_2", runner_2, "--arg", "runner_3", runner_3,
                "--arg", "window_lock", window_lock, null_input=True)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


assert slots("", "") == [SLOT_1]
assert slots("31", "x") == [SLOT_1, {"slot": 2, "id": 31, "name": "mgt-mac-ci-2", "label": "mgt-local-mac-2"}]
assert slots("22", "40") == [SLOT_1, {"slot": 3, "id": 40, "name": "mgt-mac-ci-3", "label": "mgt-local-mac-3"}]
assert [r["slot"] for r in slots("31", "40")] == [1, 2, 3]
# One runner cannot hold two slots; leading zeros, signs and spaces are no ids.
assert [r["slot"] for r in slots("31", "31")] == [1, 2]
for bad in ("031", "-31", "31 ", "3.1", "1e3", "12345678901234567890"):
    assert slots(bad, "") == [SLOT_1], bad
# Without the window lock only slot 1 exists, whatever the variables say.
for lock in ("false", "", "True", "1"):
    assert slots("31", "40", lock) == [SLOT_1], lock
assert block_scalar(WORKER, "MGT_TRUSTED_RUNNERS_JQ") == RUNNERS_JQ

# The window lock counts only when the lock file holds a flock and
# run_macos_checks.sh calls it, read from contents API answers.
LOCK_JQ = block_scalar(WORKFLOW, "MGT_WINDOW_LOCK_JQ")
assert block_scalar(WORKER, "MGT_WINDOW_LOCK_JQ") == LOCK_JQ


def lock_present(lock: object, checks: object) -> str:
    """MGT_WINDOW_LOCK_JQ on two contents API answers (None: the call failed)."""
    result = jq(LOCK_JQ, "-r", "--arg", "lock", "null" if lock is None else json.dumps(lock),
                "--arg", "checks", "null" if checks is None else json.dumps(checks), null_input=True)
    assert result.returncode == 0, result.stderr
    return result.stdout.strip()


FILES = window_lock_fixtures(MERGE)
LOCK_FILE, CHECKS_FILE = (FILES[f"contents/Tools/{name}?ref={MERGE}"] for name in ("ci_runner/window_lock.py",
                                                                                     "run_macos_checks.sh"))
UNWIRED = window_lock_fixtures(MERGE, wired=False)[f"contents/Tools/run_macos_checks.sh?ref={MERGE}"]
assert lock_present(LOCK_FILE, CHECKS_FILE) == "true"
assert lock_present(None, CHECKS_FILE) == "false" and lock_present(LOCK_FILE, None) == "false"
assert lock_present(LOCK_FILE, UNWIRED) == "false" and lock_present(CHECKS_FILE, CHECKS_FILE) == "false"
for broken in ({"type": "dir"}, {"type": "file", "encoding": "none", "content": "x"},
               {"type": "file", "encoding": "base64", "content": 7}, {"message": "Not Found"}, [1], "text"):
    assert lock_present(broken, CHECKS_FILE) == "false", broken
    assert lock_present(LOCK_FILE, broken) == "false", broken


# ------------------------------------------------------------- gate verdicts
def message(unit: str, side: str, run: int, **extra: object) -> str:
    record = {"parent": PARENT, "attempt": 1, "unit": unit, "side": side, "run": run, "nonce": "0" * 32, **extra}
    return "build2-race-claim v1\n" + json.dumps(record, sort_keys=True) + "\n"


def twin(unit: dict, status: str = "completed", conclusion: str | None = "success", ran: bool = True) -> dict:
    step = ("Build unified and planned diagnostic Apps" if unit["kind"] == "app" else
            "Build and verify diagnostic App" if unit["kind"] == "diagnostic" else
            f"Run macOS tests ({unit['scope']} {unit['shard']})")
    return {"name": f"race {unit['id']}", "status": status, "conclusion": conclusion,
            "steps": [{"name": "Claim this unit before the Mac", "conclusion": "success"},
                      {"name": step, "conclusion": "success" if ran else "skipped"}]}


def worker(child: int, status: str = "completed", conclusion: str | None = "success", *,
           runner: tuple[int, str] = (22, "mgt-mac-ci"), step: str = "success", title: str | None = None,
           path: str = ".github/workflows/macos-local-tests.yml", label: str | None = None) -> dict:
    if label is None:
        label = "mgt-local-mac-" + runner[1].rsplit("-", 1)[1] if runner[1].startswith("mgt-mac-ci-") else "mgt-local-xcode-27-3"
    return {"run": {"id": child, "run_attempt": 1, "event": "workflow_dispatch", "path": path, "head_branch": "main",
                    "status": status, "display_title": title or f"Local macOS worker for Build 2 run {PARENT}"},
            "jobs": [{"name": "Local macOS worker", "status": status, "conclusion": conclusion,
                      "runner_id": runner[0], "runner_name": runner[1], "labels": [label],
                      "steps": [{"name": "Run claimed units", "conclusion": step}]}]}


APP, CORE_1, CORE_2, ALPHA_1 = APP_PLAN
HOSTED = {u["id"]: message(u["id"], "hosted", PARENT, job=f"race {u['id']}") for u in APP_PLAN}
MAC = {u["id"]: message(u["id"], "mac", 501, runner="mgt-mac-ci") for u in APP_PLAN}
RUNNERS = slots("31", "")


def verdicts(claims: dict, jobs: list, children: dict | None = None, workers: list | None = None,
             units: list | None = None) -> dict:
    data = {"parent": PARENT, "units": APP_PLAN if units is None else units, "claims": claims, "jobs": jobs,
            "children": children or {}, "workers": [501, 502] if workers is None else workers, "runners": RUNNERS}
    result = jq(GATE_JQ, data=data)
    assert result.returncode == 0, result.stderr
    return {v["id"]: v["state"] for v in json.loads(result.stdout)}


def decided(states: dict) -> str:
    """What the gate does with these verdicts: fail, pass or keep waiting."""
    values = set(states.values())
    return "fail" if "fail" in values else "pass" if values == {"pass"} else "wait"


all_twins_won = [twin(u) for u in APP_PLAN]
assert decided(verdicts(HOSTED, all_twins_won)) == "pass"
# Mixed: the Mac took the App and one shard, hosted twins the rest; the losing
# twins are still queued, and the gate must not wait for them.
mixed_claims = {**HOSTED, "app": MAC["app"], "tests-alpha-1of1": MAC["tests-alpha-1of1"]}
mixed_jobs = [twin(APP, "queued", None, False), twin(CORE_1), twin(CORE_2), twin(ALPHA_1, "queued", None, False)]
assert decided(verdicts(mixed_claims, mixed_jobs, {"501": worker(501)})) == "pass"
# Every unit taken by the Mac while all hosted twins still wait for runners.
assert decided(verdicts(MAC, [twin(u, "queued", None, False) for u in APP_PLAN], {"501": worker(501)})) == "pass"
# A second worker on the optional second runner.
two = {**MAC, "tests-core-2of2": message("tests-core-2of2", "mac", 502)}
assert decided(verdicts(two, [], {"501": worker(501), "502": worker(502, runner=(31, "mgt-mac-ci-2"))})) == "pass"

# Never passes with a unit unclaimed: waits while its twin may still claim it,
# fails once the twin ended without a claim.
partial = {k: v for k, v in HOSTED.items() if k != "tests-core-2of2"}
assert verdicts(partial, all_twins_won)["tests-core-2of2"] == "fail"
assert decided(verdicts(partial, [twin(u) for u in APP_PLAN if u is not CORE_2])) == "wait"
assert decided(verdicts(partial, [*[twin(u) for u in APP_PLAN if u is not CORE_2], twin(CORE_2, "queued", None)])) == "wait"
assert decided(verdicts(partial, [*[twin(u) for u in APP_PLAN if u is not CORE_2],
                                  twin(CORE_2, "completed", "cancelled", False)])) == "fail"
assert decided(verdicts({}, [])) == "wait"
# What the waiting line says about an unclaimed unit: its twin not listed yet or
# queued for a hosted Mac, or running on one but not claimed yet.
def why(claims: dict, jobs: list, unit: str) -> str:
    result = jq(GATE_JQ, data={"parent": PARENT, "units": APP_PLAN, "claims": claims, "jobs": jobs,
                               "children": {}, "workers": [501], "runners": RUNNERS})
    assert result.returncode == 0, result.stderr
    return next(v["why"] for v in json.loads(result.stdout) if v["id"] == unit)


assert why({}, [], "tests-core-2of2") == "waiting for a hosted Mac"
for queued in ("queued", "waiting", "pending", "requested"):
    assert why(partial, [twin(CORE_2, queued, None, False)], "tests-core-2of2") == "waiting for a hosted Mac", queued
assert why(partial, [twin(CORE_2, "in_progress", None, False)], "tests-core-2of2") == "hosted Mac starting"
assert why(partial, [twin(CORE_2, "completed", "cancelled", False)], "tests-core-2of2") == (
    "never claimed, and its hosted twin ended without claiming it")

# Never passes when the winner did not succeed.
for broken_twin in (twin(CORE_1, "completed", "failure"), twin(CORE_1, "completed", "cancelled"),
                    twin(CORE_1, "completed", "success", ran=False)):
    assert verdicts(HOSTED, [twin(APP), broken_twin, twin(CORE_2), twin(ALPHA_1)])["tests-core-1of2"] == "fail"
assert verdicts(HOSTED, [twin(APP), twin(CORE_1, "in_progress", None), twin(CORE_2), twin(ALPHA_1)])[
    "tests-core-1of2"] == "wait"
# The Mac claimed and then died, failed, was cancelled or timed out: fail closed,
# even though its (losing) hosted twin succeeded without work.
for dead in (worker(501, conclusion="failure", step="failure"), worker(501, conclusion="cancelled", step="cancelled"),
             worker(501, conclusion="success", step="skipped"), worker(501, conclusion="failure", step="success")):
    assert verdicts(MAC, all_twins_won, {"501": dead})["app"] == "fail", dead
assert verdicts(MAC, [], {"501": worker(501, "in_progress", None, step="in_progress")})["app"] == "wait"
assert verdicts(MAC, [], {})["app"] == "wait"
# A worker that never reached its job, ran elsewhere, or is not this run's worker.
gone = worker(501)
gone["jobs"] = []
assert verdicts(MAC, [], {"501": gone})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, runner=(99, "mgt-mac-ci"))})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, runner=(22, "mgt-mac-ci-2"))})["app"] == "fail"
# A runner passes only under its own slot's label.
assert verdicts(MAC, [], {"501": worker(501, label="mgt-local-mac-2")})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, runner=(31, "mgt-mac-ci-2"), label="mgt-local-xcode-27-3")})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, runner=(40, "mgt-mac-ci-3"))})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, title="Local macOS worker for Build 2 run 1")})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501, path=".github/workflows/other.yml")})["app"] == "fail"
assert verdicts(MAC, [], {"501": worker(501)}, workers=[502])["app"] == "fail"
unlabelled = worker(501)
unlabelled["jobs"][0]["labels"] = ["self-hosted"]
assert verdicts(MAC, [], {"501": unlabelled})["app"] == "fail"
# Claim records must belong to this run and unit and name a known side.
assert verdicts({**HOSTED, "app": None}, all_twins_won)["app"] == "wait"
for bad in (message("app", "hosted", PARENT + 1, job="race app"), message("tests-core-1of2", "hosted", PARENT),
            message("app", "hosted", PARENT, job="race tests-core-1of2"), message("app", "elsewhere", PARENT),
            "not a claim", "build2-race-claim v1\n{broken\n",
            "build2-race-claim v1\n" + json.dumps({"parent": PARENT, "attempt": 2, "unit": "app", "side": "hosted",
                                                   "run": PARENT, "job": "race app"}) + "\n"):
    assert verdicts({**HOSTED, "app": bad}, all_twins_won)["app"] == "fail", bad
# Extra claims for units outside the plan change nothing.
assert decided(verdicts({**HOSTED, "tests-zeta-1of1": HOSTED["app"]}, all_twins_won)) == "pass"

# Per-unit Mac results. A worker that claims several units writes each unit's
# own outcome to <unit>-result; a claim with "results" promises one, bound by
# that key. One failed unit no longer fails the units that passed beside it.
KEY = "a" * 32
CEDAR, ELM, FIR = ({"scope": "cedar", "shard": "1/1"}, {"scope": "elm", "shard": "1/1"},
                            {"scope": "fir", "shard": "1/1"})
TRIO = units_for("true", [], [CEDAR, ELM])
assert [u["id"] for u in TRIO] == ["app", "tests-cedar-1of1", "tests-elm-1of1"]


def mac_claim(unit: str, run: int = 501, key: object = KEY, runner: str = "mgt-mac-ci") -> str:
    return message(unit, "mac", run, runner=runner, results=key)


def mac_result(unit: str, outcome: str, run: int = 501, key: str = KEY, runner: str = "mgt-mac-ci",
               header: str = "build2-race-result v1", **extra: object) -> str:
    record = {"parent": PARENT, "attempt": 1, "unit": unit, "side": "mac", "run": run, "runner": runner,
              "claim": key, "result": outcome, "seconds": 9, "nonce": "1" * 32, **extra}
    return header + "\n" + json.dumps(record, sort_keys=True) + "\n"


TRIO_CLAIMS = {u["id"]: mac_claim(u["id"]) for u in TRIO}
TRIO_RESULTS = {"app-result": mac_result("app", "pass"),
                "tests-cedar-1of1-result": mac_result("tests-cedar-1of1", "pass"),
                "tests-elm-1of1-result": mac_result("tests-elm-1of1", "fail")}
red_worker = {"501": worker(501, conclusion="failure", step="failure")}
# A synthetic multi-unit worker can be red even when the App and one shard passed.
# Only the failed shard is red; credit the successful units on their own.
assert verdicts({**TRIO_CLAIMS, **TRIO_RESULTS}, [], red_worker, units=TRIO) == {
    "app": "pass", "tests-cedar-1of1": "pass", "tests-elm-1of1": "fail"}
# Losing twins that ended green in seconds without running anything change nothing.
lost = [twin(u, "completed", "success", ran=False) for u in TRIO]
assert verdicts({**TRIO_CLAIMS, **TRIO_RESULTS}, lost, red_worker, units=TRIO)["tests-cedar-1of1"] == "pass"
# A unit's pass counts as soon as it is recorded, while the worker runs on.
running = {"501": worker(501, "in_progress", None, step="in_progress")}
assert verdicts({**TRIO_CLAIMS, "app-result": TRIO_RESULTS["app-result"]}, [], running, units=TRIO) == {
    "app": "pass", "tests-cedar-1of1": "wait", "tests-elm-1of1": "wait"}
# A result whose ref is listed but whose commit is not read yet: wait.
assert verdicts({**TRIO_CLAIMS, **TRIO_RESULTS, "app-result": None}, [], red_worker, units=TRIO)["app"] == "wait"


def trio_why(claims: dict, children: dict, unit: str = "tests-elm-1of1") -> str:
    result = jq(GATE_JQ, data={"parent": PARENT, "units": TRIO, "claims": claims, "jobs": [],
                               "children": children, "workers": [501], "runners": RUNNERS})
    assert result.returncode == 0, result.stderr
    return next(v["state"] + ": " + v["why"] for v in json.loads(result.stdout) if v["id"] == unit)


assert trio_why({**TRIO_CLAIMS, **TRIO_RESULTS}, red_worker) == "fail: failed on the Mac (worker run 501)"
assert trio_why({**TRIO_CLAIMS, **TRIO_RESULTS}, red_worker, "app") == (
    "pass: ran on the trusted Mac mgt-mac-ci (Xcode 27.3)")
# The worker ended without a result for a unit it claimed (died, timed out, or
# could not record it): that unit fails, whatever the job's conclusion.
no_elm = {k: v for k, v in TRIO_RESULTS.items() if k != "tests-elm-1of1-result"}
for ended in (red_worker, {"501": worker(501)}, {"501": worker(501, conclusion="cancelled", step="cancelled")}):
    assert trio_why({**TRIO_CLAIMS, **no_elm}, ended) == (
        "fail: claimed by the Mac (worker run 501), which ended without a result for it"), ended
    assert trio_why({**TRIO_CLAIMS, **no_elm}, ended, "tests-cedar-1of1").startswith("pass"), ended
assert trio_why({**TRIO_CLAIMS, **no_elm}, running) == "wait: running on the Mac"
# Forged or mismatched result records never pass: another claim key, worker run,
# runner, unit, parent, attempt or side; a wrong header, broken JSON, an unknown
# outcome, or a record copied from another unit.
for bad in (mac_result("tests-elm-1of1", "pass", key="b" * 32), mac_result("tests-elm-1of1", "pass", run=502),
            mac_result("tests-elm-1of1", "pass", runner="mgt-mac-ci-2"), mac_result("app", "pass"),
            mac_result("tests-elm-1of1", "pass", parent=PARENT + 1), mac_result("tests-elm-1of1", "pass", attempt=2),
            mac_result("tests-elm-1of1", "pass", side="hosted"),
            mac_result("tests-elm-1of1", "pass", header="build2-race-claim v1"),
            "build2-race-result v1\n{broken\n", "pass", mac_result("tests-elm-1of1", "maybe"),
            mac_result("tests-elm-1of1", "PASS")):
    assert trio_why({**TRIO_CLAIMS, **TRIO_RESULTS, "tests-elm-1of1-result": bad}, red_worker).startswith("fail"), bad
# A genuine pass record still needs this run's worker, from main, on a trusted runner.
all_pass = {**TRIO_CLAIMS, **{f"{u['id']}-result": mac_result(u["id"], "pass") for u in TRIO}}
assert decided(verdicts(all_pass, [], red_worker, units=TRIO)) == "pass"
for untrusted in ({"501": worker(501, runner=(99, "mgt-mac-ci"))}, {"501": worker(501, label="mgt-local-mac-2")},
                  {"501": worker(501, title="Local macOS worker for Build 2 run 1")},
                  {"501": worker(501, path=".github/workflows/other.yml")}):
    assert set(verdicts(all_pass, [], untrusted, units=TRIO).values()) == {"fail"}, untrusted
assert set(verdicts(all_pass, [], red_worker, workers=[502], units=TRIO).values()) == {"fail"}
# The claim's result key must be well formed; the result must repeat it.
for key in ("", "A" * 32, "a" * 31, 7, None):
    assert verdicts({**all_pass, "app": mac_claim("app", key=key)}, [], red_worker, units=TRIO)["app"] == "fail", key
# A result ref beside a hosted claim is ignored: the twin's own job decides.
assert verdicts({**HOSTED, "app-result": mac_result("app", "pass")}, [twin(APP, "completed", "failure"), twin(CORE_1),
                                                                     twin(CORE_2), twin(ALPHA_1)])["app"] == "fail"
# A claim without "results" comes from an older worker (main before per-unit
# results): the whole job decides, exactly as before.
legacy = {u["id"]: message(u["id"], "mac", 501, runner="mgt-mac-ci") for u in TRIO}
assert set(verdicts(legacy, [], red_worker, units=TRIO).values()) == {"fail"}
assert set(verdicts({**legacy, **TRIO_RESULTS}, [], red_worker, units=TRIO).values()) == {"fail"}
assert set(verdicts(legacy, [], {"501": worker(501)}, units=TRIO).values()) == {"pass"}


# ------------------------------------------------- the claim helper, for real
PARENT_SCRIPT = step_script(WORKFLOW, "Claim this unit before the Mac")
WORKER_SCRIPT = step_script(WORKER, "Run claimed units")


def helper(program: str) -> str:
    start = program.index("# --- race claim helper")
    end = program.index("# --- end race claim helper ---")
    return program[start:end]


HELPER = helper(python_heredoc(PARENT_SCRIPT))
assert HELPER == helper(python_heredoc(WORKER_SCRIPT)), "the claim helper differs between the twin and the worker"
os.environ.update(no_proxy_env())
for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"):
    os.environ.pop(key, None)
os.environ["GITHUB_REPOSITORY"] = REPO
namespace: dict = {"__name__": "race_helper"}
exec(compile(HELPER, "race_helper", "exec"), namespace)  # noqa: S102
Race, ClaimUnknown = namespace["Race"], namespace["ClaimUnknown"]
PREFIX = f"ci-claims/build2/{PARENT}-1"


def fresh() -> FakeGitHub:
    github = FakeGitHub(MERGE)
    os.environ["GITHUB_API_URL"] = github.url
    return github


github = fresh()
# Many claimants at once: exactly one wins each unit, and the ref names the winner.
for unit in ("app", "tests-core-1of2"):
    results: list = []
    barrier = threading.Barrier(8)

    def contend(index: int, unit: str = unit) -> None:
        race = Race("secret-token", PREFIX, pause=0.01)
        barrier.wait()
        results.append((index, race.claim(unit, MERGE, {"parent": PARENT, "attempt": 1, "side": "mac", "run": index})))

    threads = [threading.Thread(target=contend, args=(i,)) for i in range(8)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    winners = [index for index, won in results if won]
    assert len(results) == 8 and len(winners) == 1, results
    held = github.refs[f"refs/{PREFIX}/{unit}"]
    record = json.loads(github.commits[held]["message"].splitlines()[1])
    assert github.commits[held]["message"].splitlines()[0] == "build2-race-claim v1"
    assert record["run"] == winners[0] and record["unit"] == unit and len(record["nonce"]) == 32
    assert github.commits[held]["tree"] == {"sha": "e" * 40}
race = Race("secret-token", PREFIX, pause=0.01)
assert race.holder("app") == github.refs[f"refs/{PREFIX}/app"]
assert race.holder("tests-alpha-1of1") is None
assert race.claim("tests-alpha-1of1", MERGE, {"side": "hosted"}) is True
assert race.claim("tests-alpha-1of1", MERGE, {"side": "hosted"}) is False
for bad_unit, bad_sha in (("../app", MERGE), ("App", MERGE), ("app", "short")):
    try:
        race.claim(bad_unit, bad_sha, {})
    except ValueError:
        pass
    else:
        raise AssertionError((bad_unit, bad_sha))

# A lost answer to our own create still counts as ours: the ref's target decides.
github.after_ref_create = lambda ref: (502, {"message": "Bad gateway"})
assert Race("secret-token", PREFIX, pause=0.01).claim("diagnostic-beta", MERGE, {}) is True
github.after_ref_create = None
# Nothing could be created: None (the twin fails; the worker leaves the rest).
github.on_request = lambda method, path: (500, {}) if (method, path) == ("POST", "git/commits") else None
assert Race("secret-token", PREFIX, pause=0.01).claim("diagnostic-gamma", MERGE, {}) is None
github.on_request = lambda method, path: (500, {}) if path.startswith("git/commits/") else None
assert Race("secret-token", PREFIX, pause=0.01).claim("diagnostic-gamma", MERGE, {}) is None
# The create may have happened but nobody can read the ref: unknown, never "lost".
github.on_request = lambda method, path: (500, {}) if path.startswith("git/ref") else None
try:
    Race("secret-token", PREFIX, pause=0.01).claim("diagnostic-gamma", MERGE, {})
except ClaimUnknown:
    pass
else:
    raise AssertionError("an unreadable claim must not count as won or lost")
github.on_request = None
# The token only travels in the Authorization header (the fake asserts it).
github.close()


# ------------------------------------------------------------ the hosted twin
def run_twin(github: FakeGitHub, unit: str) -> tuple[int, str, str]:
    work = Path(tempfile.mkdtemp(prefix="mgt-twin-", dir=TOOLS))
    env = {**no_proxy_env(), "GITHUB_API_URL": github.url, "GITHUB_REPOSITORY": REPO, "GITHUB_RUN_ID": str(PARENT),
           "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": MERGE, "MGT_RACE_UNIT": unit, "MGT_RACE_TOKEN": "secret-token",
           "GITHUB_ENV": str(work / "env"), "GITHUB_STEP_SUMMARY": str(work / "summary")}
    result = subprocess.run(["bash", "-eo", "pipefail", "-c", PARENT_SCRIPT], env=env, text=True,
                            capture_output=True, timeout=120)
    read = lambda name: (work / name).read_text(encoding="utf-8") if (work / name).exists() else ""  # noqa: E731
    return result.returncode, read("env"), read("summary")


github = fresh()
code, env_file, summary = run_twin(github, "tests-core-1of2")
assert code == 0 and "MGT_RACE_LOST" not in env_file and "claimed tests-core-1of2" in summary
record = json.loads(github.commits[github.refs[f"refs/{PREFIX}/tests-core-1of2"]]["message"].splitlines()[1])
assert record == {**record, "parent": PARENT, "attempt": 1, "side": "hosted", "run": PARENT,
                  "job": "race tests-core-1of2", "unit": "tests-core-1of2"}
# The Mac (or anyone) got there first: no work, green.
code, env_file, summary = run_twin(github, "tests-core-1of2")
assert code == 0 and env_file == "MGT_RACE_LOST=1\n" and "does no work" in summary
# The twin's own claim must fail loudly when it cannot claim or cannot tell.
github.on_request = lambda method, path: (500, {}) if (method, path) == ("POST", "git/commits") else None
assert run_twin(github, "app")[0] != 0
github.on_request = lambda method, path: (500, {}) if path.startswith("git/ref") else None
assert run_twin(github, "app")[0] != 0
github.on_request = None
github.close()


# ---------------------------------------------------------- the Mac worker
def git(repo: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *args], check=True, text=True, capture_output=True).stdout.strip()


def worker_repo(log: Path, extra: dict[str, str] | None = None) -> tuple[Path, str]:
    """A checkout whose build and test entry points log their call and fail on request."""
    repo = Path(tempfile.mkdtemp(prefix="mgt-worker-repo-", dir=TOOLS))
    fake = f"""#!/bin/bash
echo "$(basename "$0") $*" >> {log}
if [ -n "${{MGT_RACE_TOKEN:-}}" ]; then echo "token leaked" >> {log}; fi
# Each unit starts on a clean checkout: the first command of a unit sees no leftovers.
case "$(basename "$0") $*" in "build.sh --all"|run_macos_checks.sh*)
  if [ -e untracked-leftover ]; then echo "dirty checkout" >> {log}; fi;;
esac
touch untracked-leftover
case " $* " in *" $FAIL_ON "*) exit 3;; esac
exit 0
"""
    (repo / "Tools").mkdir()
    for name in ("build.sh", "Tools/run_macos_checks.sh"):
        (repo / name).write_text(fake, encoding="utf-8")
        (repo / name).chmod(0o755)
    (repo / "Tools/verify_module_build.py").write_text(
        f"import os, sys\nopen({str(log)!r}, 'a').write('verify ' + ' '.join(sys.argv[1:]) + ' sdk=' + "
        "os.environ.get('MGT_PACKAGING_SDK', '') + '\\n')\n"
        "if '--archive' in sys.argv:\n    open(sys.argv[sys.argv.index('--archive') + 1], 'w').write('zip')\n",
        encoding="utf-8")
    for name, text in (extra or {}).items():
        (repo / name).parent.mkdir(parents=True, exist_ok=True)
        (repo / name).write_text(text, encoding="utf-8")
    git(repo, "init", "-q")
    git(repo, "add", ".")
    git(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "merge")
    return repo, git(repo, "rev-parse", "HEAD")


WORKER_PROGRAM = WORKER_SCRIPT  # the whole step: it checks HEAD, then runs the Python loop.
USER = subprocess.run(["id", "-un"], check=True, capture_output=True, text=True).stdout.strip()


def session_tools(manager: str | None, console: str | None) -> Path:
    """Fake launchctl and stat: the launchd session name and the console's owner, or no such tool."""
    tools = Path(tempfile.mkdtemp(prefix="mgt-worker-session-", dir=TOOLS))
    # Shadow the host's real tools even for unavailable fake inputs. On a
    # logged-in developer Mac, falling through can report a real GUI session.
    (tools / "launchctl").write_text(
        '#!/bin/bash\nexit 127\n' if manager is None else
        f'#!/bin/bash\n[ "$*" = managername ] || exit 64\necho {manager}\n', encoding="utf-8")
    (tools / "stat").write_text(
        '#!/bin/bash\nexit 127\n' if console is None else
        f'#!/bin/bash\n[ "$*" = "-f %Su /dev/console" ] || exit 64\necho {console}\n', encoding="utf-8")
    for tool in tools.iterdir():
        tool.chmod(0o755)
    return tools


GUI_SESSION = session_tools("Aqua", USER)  # a LaunchAgent in the runner user's logged-in session


def run_worker(github: FakeGitHub, repo: Path, merge: str, units: list, *, fail_on: str = "-",
               child: int = 501, parent_status: str = "in_progress",
               session: Path = GUI_SESSION, archive_profile: str = "") -> tuple[int, str, str]:
    work = Path(tempfile.mkdtemp(prefix="mgt-worker-", dir=TOOLS))
    (work / "units.json").write_text(json.dumps(units), encoding="utf-8")
    github.runs[f"actions/runs/{PARENT}/attempts/1"] = {"id": PARENT, "run_attempt": 1, "status": parent_status}
    env = {**no_proxy_env(), "GITHUB_API_URL": github.url, "GITHUB_REPOSITORY": REPO, "GITHUB_RUN_ID": str(child),
           "PARENT": str(PARENT), "PARENT_ATTEMPT": "1", "MERGE_SHA": merge, "MGT_RACE_TOKEN": "secret-token",
           "MGT_RACE_UNITS": str(work / "units.json"), "MGT_RACE_PAUSE": "0.01", "MGT_RACE_POLL": "0.2",
           "RUNNER_TEMP": str(work), "RUNNER_NAME": "mgt-mac-ci", "GITHUB_STEP_SUMMARY": str(work / "summary"),
           "FAIL_ON": fail_on, "MGT_ARCHIVE_PROFILE": archive_profile}
    env["PATH"] = f"{session}{os.pathsep}{env.get('PATH', os.defpath)}"
    result = subprocess.run(["bash", "-eo", "pipefail", "-c", WORKER_PROGRAM], cwd=repo, env=env, text=True,
                            capture_output=True, timeout=120)
    summary = work / "summary"
    return result.returncode, result.stdout + result.stderr, summary.read_text(encoding="utf-8") if \
        summary.exists() else ""


def claimed_by(github: FakeGitHub, unit: str) -> int | None:
    sha = github.refs.get(f"refs/{PREFIX}/{unit}")
    return json.loads(github.commits[sha]["message"].splitlines()[1])["run"] if sha else None


log = Path(tempfile.mkdtemp(prefix="mgt-worker-log-", dir=TOOLS)) / "calls"
repo, head = worker_repo(log)
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
plan = units_for("true", ["beta", "alpha"], [CORE1, ALPHA])
# A hosted twin already holds one shard: the worker takes the rest, builds first,
# module shards next, core last, each on a clean checkout without the token.
hosted = Race("secret-token", PREFIX, pause=0.01)
assert hosted.claim("tests-alpha-1of1", head, {"side": "hosted", "run": PARENT}) is True
code, out, _ = run_worker(github, repo, head, plan)
assert code == 0, out
calls = log.read_text(encoding="utf-8").splitlines()
assert calls[0] == "build.sh --all" and calls[2:] == [
    "build.sh beta", "verify beta --linked-sdk 27.3 sdk=27.3", "build.sh alpha", "verify alpha --linked-sdk 27.3 sdk=27.3",
    "run_macos_checks.sh --scope core --shard 1/2"], calls
assert calls[1].startswith("verify all --archive ") and calls[1].endswith("--linked-sdk 27.3 --probe-local-swift-workers sdk=27.3")
assert "token leaked" not in calls and "dirty checkout" not in calls
assert claimed_by(github, "app") == 501 and claimed_by(github, "tests-core-1of2") == 501
assert claimed_by(github, "tests-alpha-1of1") == PARENT
# Everything claimed already: nothing runs, still green.
log.write_text("", encoding="utf-8")
code, out, _ = run_worker(github, repo, head, plan, child=502)
assert code == 0 and log.read_text(encoding="utf-8") == "", out

# Each unit it ran has its own result record, bound to its claim by the claim's key.
def result_of(github: FakeGitHub, unit: str) -> dict | None:
    sha = github.refs.get(f"refs/{PREFIX}/{unit}-result")
    if sha is None:
        return None
    lines = github.commits[sha]["message"].splitlines()
    assert lines[0] == "build2-race-result v1", lines
    return json.loads(lines[1])


def claim_of(github: FakeGitHub, unit: str) -> dict:
    return json.loads(github.commits[github.refs[f"refs/{PREFIX}/{unit}"]]["message"].splitlines()[1])


for unit in ("app", "tests-core-1of2"):
    claim, result = claim_of(github, unit), result_of(github, unit)
    assert result is not None and result["result"] == "pass", result
    assert len(claim["results"]) == 32 and result["claim"] == claim["results"], (claim, result)
    assert {k: result[k] for k in ("parent", "attempt", "side", "run", "runner", "unit")} == {
        "parent": PARENT, "attempt": 1, "side": "mac", "run": 501, "runner": "mgt-mac-ci", "unit": unit}
assert result_of(github, "tests-alpha-1of1") is None  # the hosted twin's unit

# A strict-capable worker verifies a fresh ZIP for each package before it succeeds.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
log.write_text("", encoding="utf-8")
strict_plan = [*plan[:1], {"id": "diagnostic-gamma", "kind": "diagnostic", "game": "gamma"}]
code, out, _ = run_worker(github, repo, head, strict_plan, archive_profile="strict-python-lldb-v1")
assert code == 0, out
verifier_calls = [line for line in log.read_text(encoding="utf-8").splitlines() if line.startswith("verify ")]
for call, name in zip(verifier_calls, ("all", "beta", "alpha", "gamma"), strict=True):
    assert call.startswith(f"verify {name} --archive "), call
    assert ("MacGamingTrainer.zip" if name == "all" else f"MacGamingTrainer-{name}.zip") in call, call
    assert call.endswith("--require-python-free --require-lldb-free sdk=27.3"), call
assert claimed_by(github, "app") == 501 and claimed_by(github, "diagnostic-gamma") == 501
strict_records = {ref.rsplit("/", 1)[1]: github.commits[sha]["message"] for ref, sha in github.refs.items()}
assert decided(verdicts(strict_records, [], {"501": worker(501)}, workers=[501], units=strict_plan)) == "pass"
without_app_result = {key: value for key, value in strict_records.items() if key != "app-result"}
assert decided(verdicts(without_app_result, [], {"501": worker(501, step="failure")}, workers=[501],
                        units=strict_plan)) == "fail"

# One unit fails: the worker records it, keeps claiming and running the rest,
# and fails the step at the end (live runs 50214745488 and 50215461251).
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
log.write_text("", encoding="utf-8")
quad = units_for("true", [], [CEDAR, ELM, FIR])
code, out, _ = run_worker(github, repo, head, quad, fail_on="elm")
assert code != 0 and "tests-elm-1of1 on the Mac: FAILED" in out and "Failed on the Mac: tests-elm-1of1." in out, out
assert log.read_text(encoding="utf-8").splitlines()[-1] == "run_macos_checks.sh --scope fir --shard 1/1"
assert {u["id"]: claimed_by(github, u["id"]) for u in quad} == {u["id"]: 501 for u in quad}
assert {u["id"]: result_of(github, u["id"])["result"] for u in quad} == {
    "app": "pass", "tests-cedar-1of1": "pass", "tests-elm-1of1": "fail", "tests-fir-1of1": "pass"}
assert "token leaked" not in log.read_text(encoding="utf-8")
# What the gate makes of exactly these records with the red worker job.
WORKER_REFS = {ref.rsplit("/", 1)[1]: github.commits[sha]["message"] for ref, sha in github.refs.items()}
assert verdicts(WORKER_REFS, [twin(u, "completed", "success", ran=False) for u in quad], red_worker, units=quad) == {
    "app": "pass", "tests-cedar-1of1": "pass", "tests-elm-1of1": "fail", "tests-fir-1of1": "pass"}
# Two failures in a row stop the claiming: the rest stays for hosted twins.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
code, out, _ = run_worker(github, repo, head, plan, fail_on="alpha")  # the App builds alpha; then the alpha shard
assert code != 0 and "2 units failed in a row" in out, out
assert result_of(github, "app")["result"] == "fail" and result_of(github, "tests-alpha-1of1")["result"] == "fail"
assert claimed_by(github, "tests-core-1of2") is None
# A result that cannot be recorded counts as failed: no more claims, red step,
# and the gate fails that unit (claimed, worker ended, no result).
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
github.on_request = lambda method, path: (500, {}) if (method, path) == ("POST", "git/commits") and \
    ("POST", "git/refs") in github.calls else None
code, out, _ = run_worker(github, repo, head, plan)
assert code != 0 and "could not record its result" in out, out
assert claimed_by(github, "app") == 501 and result_of(github, "app") is None
assert claimed_by(github, "tests-core-1of2") is None and claimed_by(github, "tests-alpha-1of1") is None
assert verdicts({"app": github.commits[github.refs[f"refs/{PREFIX}/app"]]["message"]}, [], red_worker,
                units=plan[:1]) == {"app": "fail"}
github.on_request = None
# The race closed while the unit ran (the gate is done): no result is written,
# so nothing outlives the cleanup, and the step fails.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
github.on_request = lambda method, path: (200, {"ref": f"refs/{PREFIX}-closed", "object": {"sha": head}}) if \
    (method, path) == ("GET", f"git/ref/{PREFIX}-closed") and ("POST", "git/refs") in github.calls else None
code, out, _ = run_worker(github, repo, head, plan)
assert code != 0 and "the race closed before its result could count" in out, out
assert list(github.refs) == [f"refs/{PREFIX}/app"], github.refs
github.on_request = None
# A parent that already finished, or a closed race, gets no claims at all.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
code, out, _ = run_worker(github, repo, head, plan, parent_status="completed")
assert code == 0 and not github.refs, out
github.refs[f"refs/{PREFIX}-closed"] = head
code, out, _ = run_worker(github, repo, head, plan)
assert code == 0 and list(github.refs) == [f"refs/{PREFIX}-closed"], out
del github.refs[f"refs/{PREFIX}-closed"]
# A claim that may be ours but cannot be read fails the step (fail closed).
github.after_ref_create = lambda ref: (502, {})
github.on_request = lambda method, path: (500, {}) if (method, path[:8]) == ("GET", "git/ref/") and \
    len([c for c in github.calls if c[0] == "POST" and c[1] == "git/refs"]) > 0 else None
code, out, _ = run_worker(github, repo, head, plan)
assert code != 0 and "Cannot" in out, out
github.after_ref_create = github.on_request = None
# A checkout that is not the merge commit runs nothing.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
log.write_text("", encoding="utf-8")
code, out, _ = run_worker(github, repo, "d" * 40, plan)
assert code != 0 and log.read_text(encoding="utf-8") == "" and not github.refs
github.close()

# Without a logged-in GUI session (the Mac's LaunchDaemon) the worker leaves every
# test unit that selects a test declaring MGT_MACOS_WINDOWS = 'gui-session' to its
# hosted twin, asking the merge commit's own Tools/test_platform.py per scope and
# shard. The fake checkout has one all-GUI shard and one mixed pair.
GUI_TEST = "MGT_PLATFORM = 'macos'\nMGT_MACOS_WINDOWS = 'gui-session'\n"
PLAIN_TEST = "MGT_PLATFORM = 'macos'\n"
classified, classified_head = worker_repo(log, {
    "Tools/test_platform.py": (Path(__file__).resolve().parents[1] / "Tools/test_platform.py").read_text(encoding="utf-8"),
    "tests/test_core_plain.py": PLAIN_TEST,
    "tests/test_core_linux.py": "",
    **{f"Modules/{game}/module.json": "{}\n" for game in ("cedar", "elm", "fir")},
    "Modules/cedar/tests/test_cedar_plain.py": PLAIN_TEST,
    "Modules/elm/tests/test_elm_frontend.py": GUI_TEST,
    "Modules/elm/tests/test_elm_plain.py": PLAIN_TEST,
    # Two shards of equal weight: the GUI test lands in 1/2 (sorted first), the plain one in 2/2.
    "Modules/fir/tests/test_fir_a_gui.py": GUI_TEST,
    "Modules/fir/tests/test_fir_b_plain.py": PLAIN_TEST,
})
mixed = units_for("true", [], [{"scope": "core", "shard": "1/1"}, CEDAR, ELM,
                              {"scope": "fir", "shard": "1/2"}, {"scope": "fir", "shard": "2/2"}])
MIXED_IDS = [u["id"] for u in mixed]
assert MIXED_IDS == ["app", "tests-core-1of1", "tests-cedar-1of1", "tests-elm-1of1",
                     "tests-fir-1of2", "tests-fir-2of2"], MIXED_IDS
NO_GUI_SKIPS = {"tests-elm-1of1": "Modules/elm/tests/test_elm_frontend.py",
                "tests-fir-1of2": "Modules/fir/tests/test_fir_a_gui.py"}
for session in (session_tools("System", USER),           # a LaunchDaemon: launchd's system session
                session_tools("Background", USER),       # a LaunchAgent outside any GUI login
                session_tools("Aqua", f"not-{USER}"),    # a GUI login, but another user owns the console
                session_tools("Aqua", None),             # the console's owner cannot be read
                session_tools(None, None)):              # no launchctl or stat at all: fail safe
    github.close()
    github = FakeGitHub(classified_head)
    os.environ["GITHUB_API_URL"] = github.url
    log.write_text("", encoding="utf-8")
    code, out, summary = run_worker(github, classified, classified_head, mixed, session=session)
    assert code == 0, out
    for unit, test in NO_GUI_SKIPS.items():
        line = f"Skipping {unit}: needs a logged-in GUI session, which this runner lacks ({test})."
        assert line in out and line in summary, (out, summary)
        assert claimed_by(github, unit) is None and result_of(github, unit) is None
    assert "No logged-in GUI session on this runner" in summary, summary
    assert {u: claimed_by(github, u) for u in MIXED_IDS if u not in NO_GUI_SKIPS} == {
        "app": 501, "tests-core-1of1": 501, "tests-cedar-1of1": 501, "tests-fir-2of2": 501}, out
    assert [c for c in log.read_text(encoding="utf-8").splitlines() if c.startswith("run_macos_checks.sh")] == [
        "run_macos_checks.sh --scope cedar --shard 1/1", "run_macos_checks.sh --scope fir --shard 2/2",
        "run_macos_checks.sh --scope core --shard 1/1"]
    assert "left to hosted twins (no GUI session): tests-elm-1of1, tests-fir-1of2" in summary, summary
# The skipped units stay free for their hosted twins.
twin_side = Race("secret-token", PREFIX, pause=0.01)
assert all(twin_side.claim(unit, classified_head, {"side": "hosted", "run": PARENT}) is True for unit in NO_GUI_SKIPS)
# With a logged-in GUI session on the console, nothing changes: it claims every unit.
github.close()
github = FakeGitHub(classified_head)
os.environ["GITHUB_API_URL"] = github.url
log.write_text("", encoding="utf-8")
code, out, summary = run_worker(github, classified, classified_head, mixed)
assert code == 0 and "Skipping" not in out and "GUI session" not in summary, out
assert {u: claimed_by(github, u) for u in MIXED_IDS} == {u: 501 for u in MIXED_IDS}, out
# Only the hosted twins hold the rest: no claim, and it says so.
github.close()
github = FakeGitHub(classified_head)
os.environ["GITHUB_API_URL"] = github.url
elm_only = units_for("true", [], [ELM])
assert hosted.claim("app", classified_head, {"side": "hosted", "run": PARENT}) is True
code, out, summary = run_worker(github, classified, classified_head, elm_only, session=session_tools("System", USER))
assert code == 0 and "Mac worker passed: nothing; left to hosted twins (no GUI session): tests-elm-1of1" in out, out
assert "claimed every unit first" not in out and claimed_by(github, "tests-elm-1of1") is None
# A merge commit that cannot say which tests need a GUI session (no classifier
# here): every test unit stays with its hosted twin, build units still run.
github.close()
github = FakeGitHub(head)
os.environ["GITHUB_API_URL"] = github.url
log.write_text("", encoding="utf-8")
code, out, summary = run_worker(github, repo, head, plan, session=session_tools("System", USER))
assert code == 0, out
for unit in ("tests-core-1of2", "tests-alpha-1of1"):
    assert (f"Skipping {unit}: needs a logged-in GUI session, which this runner lacks "
            "(could not tell which of its tests need one).") in summary, summary
    assert claimed_by(github, unit) is None
assert claimed_by(github, "app") == 501
assert not [c for c in log.read_text(encoding="utf-8").splitlines() if c.startswith("run_macos_checks.sh")]
github.close()


# ------------------------------------------------------- the gate's polling step
GATE = step_script(WORKFLOW, "Require every macOS job")
PLANNED = {"APP_PLANNED": "true", "DIAGNOSTICS_PLANNED": json.dumps(["beta", "alpha"]),
           "MACOS_JOBS_PLANNED": json.dumps([CORE1, CORE2, ALPHA])}
RACE_ENV = {**PLANNED, "SCOPE": "success", "RUN": "true", "APP": "skipped", "DIAGNOSTICS": "skipped",
            "TESTS": "skipped", "RACE": "success", "RACE_ENABLED": "true", "RACE_UNITS": json.dumps(APP_PLAN),
            "WORKERS": "[501]", "RUNNER_2_ID": "", "RUNNER_3_ID": "", "GITHUB_RUN_ID": str(PARENT),
            "GITHUB_RUN_ATTEMPT": "1", "MGT_RACE_POLL_SECONDS": "0", "MGT_RACE_UNITS_JQ": UNITS_JQ,
            "MGT_TRUSTED_RUNNERS_JQ": RUNNERS_JQ, "MGT_RACE_GATE_JQ": GATE_JQ}
REFS_KEY = f"git/matching-refs/{PREFIX}"
JOBS_KEY = f"actions/runs/{PARENT}/attempts/1/jobs?per_page=100&page=1"


def api_fixtures(claims: dict, jobs: list, children: dict | None = None) -> dict:
    fixtures: dict = {REFS_KEY: [], JOBS_KEY: {"total_count": len(jobs), "jobs": jobs}}
    for index, (unit, text) in enumerate(sorted(claims.items())):
        sha = f"{index:040x}"
        fixtures[REFS_KEY].append({"ref": f"refs/{PREFIX}/{unit}", "object": {"sha": sha}})
        fixtures[f"git/commits/{sha}"] = {"sha": sha, "message": text}
    # A claim for another attempt's namespace is never this run's.
    fixtures[REFS_KEY].append({"ref": f"refs/{PREFIX}0/app", "object": {"sha": "f" * 40}})
    for child, data in (children or {}).items():
        fixtures[f"actions/runs/{child}/attempts/1"] = data["run"]
        fixtures[f"actions/runs/{child}/attempts/1/jobs?per_page=20"] = {"jobs": data["jobs"]}
    return fixtures


def gate(fixtures: object, **changes: str) -> tuple[bool, str, list]:
    ok, _, log, out = run_step(GATE, {**RACE_ENV, **changes}, fixtures, timeout=60, advance=[REFS_KEY])
    return ok, out, log


ok, out, _ = gate(api_fixtures(mixed_claims, mixed_jobs, {"501": worker(501)}))
assert ok, out
assert "app: pass, ran on the trusted Mac mgt-mac-ci (Xcode 27.3)" in out and "tests-core-1of2: pass, ran hosted" in out
ok, out, _ = gate(api_fixtures(MAC, [], {"501": worker(501, conclusion="failure", step="failure")}))
assert not ok and "app: fail" in out and "Re-run all jobs" in out
# It waits through phases: nothing claimed, then the Mac running, then done.
phases = [api_fixtures({}, [twin(u, "queued", None, False) for u in APP_PLAN]),
          api_fixtures(mixed_claims, mixed_jobs, {"501": worker(501, "in_progress", None, step="in_progress")}),
          api_fixtures(mixed_claims, mixed_jobs, {"501": worker(501)})]
ok, out, log = gate(phases)
assert ok and out.count("Waiting for:") == 2, out
assert sum(1 for call in log if call["url"].endswith(REFS_KEY)) == 3
# Each claim record is read once, however long the gate polls.
assert sum(1 for call in log if "/git/commits/" in call["url"]) == len(mixed_claims), log
# Unreadable GitHub fails closed after a while instead of passing.
ok, out, _ = gate({})
assert not ok and "Cannot read the race state" in out
# The race units must be the plan's units, and nothing may have run hosted beside them.
ok, out, _ = gate(api_fixtures(HOSTED, all_twins_won), RACE_UNITS=json.dumps(APP_PLAN[:-1]))
assert not ok and "differ from the plan" in out
ok, out, _ = gate(api_fixtures(HOSTED, all_twins_won), TESTS="success")
assert not ok
# A worker list that is not a list of run ids trusts no Mac claim.
ok, out, _ = gate(api_fixtures(MAC, [], {"501": worker(501)}), WORKERS="garbage")
assert not ok and "did not dispatch" in out
# No Mac worker at all (main's worker predates the race): hosted twins win everything.
ok, out, _ = gate(api_fixtures(HOSTED, all_twins_won), WORKERS="")
assert ok, out
# A worker on the second runner counts only when offer_mac saw the window lock
# (and so dispatched slot 2) and the runner's id variable is still set.
on_second = {"501": worker(501, runner=(31, "mgt-mac-ci-2"))}
ok, out, _ = gate(api_fixtures(MAC, [], on_second), RUNNER_2_ID="31", WINDOW_LOCK="true")
assert ok and "app: pass, ran on the trusted Mac mgt-mac-ci-2 (Xcode 27.3)" in out, out
for changes in ({"RUNNER_2_ID": "31"}, {"RUNNER_2_ID": "31", "WINDOW_LOCK": "false"},
                {"RUNNER_2_ID": "", "WINDOW_LOCK": "true"}, {"RUNNER_2_ID": "32", "WINDOW_LOCK": "true"}):
    ok, out, _ = gate(api_fixtures(MAC, [], on_second), **changes)
    assert not ok and "app: fail" in out, (changes, out)

# The attempt-1 gate logs each new set of claim commits for a later rerun.
assert "MGT_RACE_CLAIMS " in out
ok, out, _ = gate(api_fixtures(mixed_claims, mixed_jobs, {"501": worker(501)}))
logged_lines = [line for line in out.splitlines() if line.startswith("MGT_RACE_CLAIMS ")]
assert len(logged_lines) == 1, out
LOGGED = json.loads(logged_lines[0].split(" ", 1)[1])
assert set(LOGGED) == set(mixed_claims) and all(len(sha) == 40 for sha in LOGGED.values()), LOGGED
ok, out, _ = gate(phases)
assert [line.split(" ", 1)[1] for line in out.splitlines() if line.startswith("MGT_RACE_CLAIMS ")] == \
    ["{}", json.dumps(LOGGED, separators=(",", ":"))], out
# The polling step with per-unit Mac results: the worker's records are read like
# claims, each unit scored on its own, and the logged set includes the results.
TRIO_ENV = {"RACE_UNITS": json.dumps(TRIO), "APP_PLANNED": "true", "DIAGNOSTICS_PLANNED": "[]",
            "MACOS_JOBS_PLANNED": json.dumps([CEDAR, ELM])}
ok, out, _ = gate(api_fixtures({**TRIO_CLAIMS, **TRIO_RESULTS}, lost, red_worker), **TRIO_ENV)
assert not ok, out
for line in ("app: pass, ran on the trusted Mac mgt-mac-ci (Xcode 27.3)",
             "tests-cedar-1of1: pass, ran on the trusted Mac mgt-mac-ci (Xcode 27.3)",
             "tests-elm-1of1: fail, failed on the Mac (worker run 501)"):
    assert line in out, (line, out)
logged = json.loads([line for line in out.splitlines() if line.startswith("MGT_RACE_CLAIMS ")][-1].split(" ", 1)[1])
assert set(logged) == set(TRIO_CLAIMS) | set(TRIO_RESULTS), logged
ok, out, _ = gate(api_fixtures(all_pass, lost, red_worker), **TRIO_ENV)
assert ok, out
# Results arrive one by one while the worker runs; the gate waits, then passes.
# (Commit SHAs stay the same from phase to phase, as on GitHub: the gate reads each once.)
def only_refs(fixtures: dict, names: set) -> dict:
    return {**fixtures, REFS_KEY: [r for r in fixtures[REFS_KEY] if r["ref"].rsplit("/", 1)[1] in names]}


every = api_fixtures(all_pass, lost, running)
trio_phases = [only_refs(every, set(TRIO_CLAIMS)), only_refs(every, set(TRIO_CLAIMS) | {"app-result"}), every]
ok, out, _ = gate(trio_phases, **TRIO_ENV)
assert ok and out.count("Waiting for:") == 2 and "Waiting for: tests-cedar-1of1 (running on the Mac)" in out, out


# ------------------------------------------- "Re-run failed jobs" after a race
# GitHub keeps attempt 1's race/offer_mac outputs and re-evaluates the rest:
# rerun_plan judges each unit from attempt 1's records with the gate's own jq;
# only units without a verified winner run hosted, and the gate checks that.
RERUN_PLAN = step_script(WORKFLOW, "Keep the units attempt 1 verifiably finished")
RERUN_ENV = {**PLANNED, "RACE_UNITS": json.dumps(APP_PLAN), "WORKERS": "[501]", "RUNNER_2_ID": "", "RUNNER_3_ID": "",
             "GITHUB_RUN_ID": str(PARENT), "GITHUB_RUN_ATTEMPT": "2", "MGT_RACE_UNITS_JQ": UNITS_JQ,
             "MGT_TRUSTED_RUNNERS_JQ": RUNNERS_JQ, "MGT_RACE_GATE_JQ": GATE_JQ}
GATE_JOB_ID = 777


def attempt_one(claims: dict, jobs: list, children: dict | None = None, *, refs: bool = True,
                log: str | None = None) -> dict:
    """Attempt 1 as the API shows it after the run: its jobs (gate included), claims, Mac workers."""
    jobs = [{**job, "run_attempt": 1} for job in jobs] + [
        {"name": "build", "id": GATE_JOB_ID, "run_attempt": 1, "status": "completed", "conclusion": "failure"}]
    fixtures = api_fixtures(claims, jobs, children)
    if not refs:
        fixtures[REFS_KEY] = []
    if log is not None:
        fixtures[f"actions/jobs/{GATE_JOB_ID}/logs"] = {"raw": log}
    return fixtures


def gate_log(claims: dict) -> str:
    """What GitHub serves as the attempt-1 gate's log: timestamps, the echoed script, the record."""
    shas = {unit: f"{index:040x}" for index, (unit, _) in enumerate(sorted(claims.items()))}
    return ("\ufeff2026-12-17T21:53:26.5101419Z ##[group]Run echo \"scope=...\"\n"
            '2026-12-17T21:53:26.5102000Z \x1b[36;1m    echo "MGT_RACE_CLAIMS $logged"\x1b[0m\n'
            "2026-12-17T21:53:27.0000000Z MGT_RACE_CLAIMS {}\n"
            f"2026-12-17T21:54:27.0000000Z MGT_RACE_CLAIMS {json.dumps(shas, separators=(',', ':'))}\n"
            "2026-12-17T21:55:27.0000000Z tests-core-1of2: fail, claimed by its hosted twin\n")


def rerun_plan(fixtures: dict, **changes: str) -> tuple[bool, dict, str, list]:
    ok, out, log, text = run_step(RERUN_PLAN, {**RERUN_ENV, **changes}, fixtures)
    return ok, outputs(out), text, log


ALL_KEPT = {"passed": json.dumps([u["id"] for u in APP_PLAN], separators=(",", ":")),
            "app": "false", "diagnostics": "[]", "macos_jobs": "[]"}
won = [twin(APP, "completed", "success", False), twin(CORE_1), twin(CORE_2), twin(ALPHA_1, "completed", "success", False)]
# Every winner succeeded (the gate failed for another reason): nothing reruns.
ok, plan, text, calls = rerun_plan(attempt_one(mixed_claims, won, {"501": worker(501)}))
assert ok and plan == ALL_KEPT, (plan, text)
assert not any("/logs" in call["url"] for call in calls)
# The refs are gone: the claim commits attempt 1's gate logged give the same result.
ok, plan, text, calls = rerun_plan(attempt_one(mixed_claims, won, {"501": worker(501)}, refs=False,
                                               log=gate_log(mixed_claims)))
assert ok and plan == ALL_KEPT and "attempt 1 gate log" in text, (plan, text)
# A second-runner win from attempt 1 is kept only with offer_mac's window lock.
second = {"501": worker(501, runner=(31, "mgt-mac-ci-2"))}
ok, plan, text, _ = rerun_plan(attempt_one(mixed_claims, won, second), RUNNER_2_ID="31", WINDOW_LOCK="true")
assert ok and plan == ALL_KEPT, (plan, text)
ok, plan, text, _ = rerun_plan(attempt_one(mixed_claims, won, second), RUNNER_2_ID="31")
assert ok and plan["app"] == "true" and "app" not in json.loads(plan["passed"]), (plan, text)
# The Mac failed its units: exactly those run hosted now (the App, and the alpha shard).
dead_mac = {"501": worker(501, conclusion="failure", step="failure")}
for fixtures in (attempt_one(mixed_claims, won, dead_mac),
                 attempt_one(mixed_claims, won, dead_mac, refs=False, log=gate_log(mixed_claims))):
    ok, plan, text, _ = rerun_plan(fixtures)
    assert ok and plan == {"passed": '["tests-core-1of2","tests-core-2of2"]', "app": "true", "diagnostics": "[]",
                           "macos_jobs": json.dumps([ALPHA], separators=(",", ":"))}, (plan, text)
# A hosted twin failed its unit: only that shard reruns.
ok, plan, text, _ = rerun_plan(attempt_one(mixed_claims, [twin(APP, "completed", "success", False),
                                                         twin(CORE_1, "completed", "failure"), twin(CORE_2),
                                                         twin(ALPHA_1, "completed", "success", False)],
                                           {"501": worker(501)}))
assert ok and plan == {"passed": '["app","tests-core-2of2","tests-alpha-1of1"]', "app": "false", "diagnostics": "[]",
                       "macos_jobs": json.dumps([CORE1], separators=(",", ":"))}, (plan, text)
# A unit nobody claimed, an unreadable claim or worker, or no record at all: hosted.
NOTHING_KEPT = {"passed": "[]", "app": "true", "diagnostics": "[]",
                "macos_jobs": json.dumps([CORE1, CORE2, ALPHA], separators=(",", ":"))}
partial_claims = {k: v for k, v in mixed_claims.items() if k != "tests-core-2of2"}
ok, plan, _, _ = rerun_plan(attempt_one(partial_claims, won, {"501": worker(501)}))
assert ok and json.loads(plan["macos_jobs"]) == [CORE2] and plan["app"] == "false"
ok, plan, _, _ = rerun_plan(attempt_one(mixed_claims, won, {}))
assert ok and plan["app"] == "true" and json.loads(plan["macos_jobs"]) == [ALPHA]
unreadable = attempt_one(mixed_claims, won, {"501": worker(501)})
del unreadable[f"git/commits/{0:040x}"]  # the App's claim commit
ok, plan, _, _ = rerun_plan(unreadable)
assert ok and plan["app"] == "true" and "app" not in json.loads(plan["passed"])
for fixtures in (attempt_one(mixed_claims, won, {"501": worker(501)}, refs=False),
                 attempt_one(mixed_claims, won, {"501": worker(501)}, refs=False, log="no record here\n")):
    ok, plan, text, _ = rerun_plan(fixtures)
    assert ok and plan == NOTHING_KEPT and "Claims from: none" in text, (plan, text)
# A malformed last record falls back to an earlier (here empty) one: claims only
# ever grow, so an older record can only keep fewer units.
ok, plan, _, _ = rerun_plan(attempt_one(mixed_claims, won, {"501": worker(501)}, refs=False,
                                        log=gate_log(mixed_claims).replace('MGT_RACE_CLAIMS {"', 'MGT_RACE_CLAIMS ["')))
assert ok and plan == NOTHING_KEPT, plan
# Records of another run never count: a Mac claim by a worker this run did not dispatch.
ok, plan, _, _ = rerun_plan(attempt_one(mixed_claims, won, {"501": worker(501)}), WORKERS="[502]")
assert ok and plan["app"] == "true"
# Attempt 1's jobs must be readable; otherwise the plan fails (re-run it again).
broken = attempt_one(mixed_claims, won, {"501": worker(501)})
del broken[JOBS_KEY]
assert not rerun_plan(broken)[0]
# The race units must still be the plan's units.
assert not rerun_plan(attempt_one(mixed_claims, won, {"501": worker(501)}), RACE_UNITS=json.dumps(APP_PLAN[:-1]))[0]
# Per-unit Mac results: only the unit that failed on the Mac reruns hosted; the
# ones that passed beside it are kept, from the refs or from the logged records.
TRIO_RERUN = {"RACE_UNITS": json.dumps(TRIO), "APP_PLANNED": "true", "DIAGNOSTICS_PLANNED": "[]",
              "MACOS_JOBS_PLANNED": json.dumps([CEDAR, ELM])}
ELM_ONLY = {"passed": '["app","tests-cedar-1of1"]', "app": "false", "diagnostics": "[]",
              "macos_jobs": json.dumps([ELM], separators=(",", ":"))}
trio_records = {**TRIO_CLAIMS, **TRIO_RESULTS}
for fixtures in (attempt_one(trio_records, lost, red_worker),
                 attempt_one(trio_records, lost, red_worker, refs=False, log=gate_log(trio_records))):
    ok, plan, text, _ = rerun_plan(fixtures, **TRIO_RERUN)
    assert ok and plan == ELM_ONLY, (plan, text)
# The worker's last results came after the gate stopped: race_cleanup's log has
# them (it logs the final records before deleting the refs), and wins over the gate's.
CLEANUP_JOB_ID = 778
shas = {unit: f"{index:040x}" for index, (unit, _) in enumerate(sorted(trio_records.items()))}
early = {k: v for k, v in shas.items() if k != "tests-cedar-1of1-result"}
late = attempt_one(trio_records, lost, red_worker, refs=False,
                   log=f"2026-12-18T03:31:00.0000000Z MGT_RACE_CLAIMS {json.dumps(early, separators=(',', ':'))}\n")
late[JOBS_KEY]["jobs"].append({"name": "race_cleanup", "id": CLEANUP_JOB_ID, "run_attempt": 1, "status": "completed",
                               "conclusion": "success"})
late[JOBS_KEY]["total_count"] += 1
ok, plan, text, _ = rerun_plan(late, **TRIO_RERUN)
assert ok and plan["passed"] == '["app"]' and "attempt 1 gate log" in text, (plan, text)  # cleanup log unreadable
late[f"actions/jobs/{CLEANUP_JOB_ID}/logs"] = {
    "raw": f"2026-12-18T03:58:00.0000000Z MGT_RACE_CLAIMS {json.dumps(shas, separators=(',', ':'))}\n"}
ok, plan, text, _ = rerun_plan(late, **TRIO_RERUN)
assert ok and plan == ELM_ONLY and "attempt 1 cleanup log" in text, (plan, text)
# A claimed unit whose result never came: reruns hosted.
ok, plan, text, _ = rerun_plan(attempt_one({**TRIO_CLAIMS, **no_elm}, lost, red_worker), **TRIO_RERUN)
assert ok and plan == ELM_ONLY, (plan, text)

# The gate after a failed-only rerun: kept units plus exactly the hosted rest.
RERUN_GATE = {**RACE_ENV, "GITHUB_RUN_ATTEMPT": "2", "RACE": "skipped", "RERUN_PLAN": "success"}


def rerun_gate(plan: dict, **changes: str) -> tuple[bool, str]:
    env = {**RERUN_GATE, "RERUN_PASSED": plan["passed"], "RERUN_APP": plan["app"],
           "RERUN_DIAGNOSTICS": plan["diagnostics"], "RERUN_MACOS_JOBS": plan["macos_jobs"], **changes}
    ok, _, log, text = run_step(GATE, env, {})
    assert not log, log  # the gate itself reads nothing from GitHub here
    return ok, text


MAC_FAILED = {"passed": '["tests-core-1of2","tests-core-2of2"]', "app": "true", "diagnostics": "[]",
              "macos_jobs": json.dumps([ALPHA])}
ok, text = rerun_gate(MAC_FAILED, APP="success", TESTS="success")
assert ok and "Kept from attempt 1" in text, text
for changes in ({"APP": "failure", "TESTS": "success"}, {"APP": "success", "TESTS": "failure"},
                {"APP": "skipped", "TESTS": "success"}, {"APP": "success", "TESTS": "skipped"},
                {"APP": "success", "TESTS": "cancelled"}, {"APP": "success", "TESTS": "success", "DIAGNOSTICS": "success"}):
    assert not rerun_gate(MAC_FAILED, **changes)[0], changes
# Every unit already had a verified winner: nothing runs hosted, and that passes.
assert rerun_gate(ALL_KEPT)[0]
assert not rerun_gate(ALL_KEPT, TESTS="failure")[0]
# No usable rerun plan, or one that drops, repeats or invents a unit: fail.
assert not rerun_gate(MAC_FAILED, APP="success", TESTS="success", RERUN_PLAN="skipped")[0]
assert not rerun_gate(MAC_FAILED, APP="success", TESTS="success", RERUN_PLAN="failure")[0]
for broken_plan in ({**MAC_FAILED, "passed": '["tests-core-1of2"]'},
                    {**MAC_FAILED, "passed": '["tests-core-1of2","tests-core-2of2","tests-alpha-1of1"]'},
                    {**MAC_FAILED, "passed": '["tests-core-1of2","tests-core-2of2","tests-core-2of2"]'},
                    {**MAC_FAILED, "passed": '["tests-core-1of2","tests-core-2of2","tests-zeta-1of1"]'},
                    {**MAC_FAILED, "app": "false"}, {**MAC_FAILED, "macos_jobs": "[]"},
                    {**MAC_FAILED, "macos_jobs": json.dumps([ALPHA, CORE1])}, {**MAC_FAILED, "passed": ""},
                    {**MAC_FAILED, "diagnostics": '["beta"]'}):
    assert not rerun_gate(broken_plan, APP="success", TESTS="success", DIAGNOSTICS="success")[0], broken_plan
    assert not rerun_gate(broken_plan, APP="success", TESTS="success")[0], broken_plan
assert not rerun_gate(MAC_FAILED, APP="success", TESTS="success", RACE_UNITS=json.dumps(APP_PLAN[:-1]))[0]
# The plan rerun_plan writes is exactly what the gate accepts, end to end.
ok, plan, _, _ = rerun_plan(attempt_one(mixed_claims, won, dead_mac, refs=False, log=gate_log(mixed_claims)))
assert ok and rerun_gate(plan, APP="success", TESTS="success")[0]
assert not rerun_gate(plan, APP="success", TESTS="skipped")[0]
# And for per-unit Mac results: only the elm shard ran hosted, and that passes.
assert rerun_gate(ELM_ONLY, **TRIO_RERUN, TESTS="success")[0]
assert not rerun_gate(ELM_ONLY, **TRIO_RERUN, TESTS="failure")[0]
assert not rerun_gate(ELM_ONLY, **TRIO_RERUN, TESTS="success", APP="success")[0]
# "Re-run all jobs": race re-runs as skipped without outputs; the whole plan runs hosted.
full = {**RACE_ENV, "GITHUB_RUN_ATTEMPT": "2", "RACE": "skipped", "RACE_ENABLED": "", "RACE_UNITS": "",
        "WORKERS": "", "RERUN_PLAN": "skipped", "APP": "success", "TESTS": "success"}
ok, _, log, text = run_step(GATE, full, {})
assert ok and not log, text
ok, _, _, _ = run_step(GATE, {**full, "TESTS": "failure"}, {})
assert not ok


# ------------------------------------------------------- offering the workers
OFFER = step_script(WORKFLOW, "Dispatch trusted Mac workers")
DISPATCH = "POST actions/workflows/macos-local-tests.yml/dispatches"


STARTED = {"status": 200, "body": {"workflow_run_id": 501}}


def offer(fixtures: dict, **env: str) -> tuple[bool, dict, list, Path]:
    temp = Path(tempfile.mkdtemp(prefix="mgt-offer-", dir=TOOLS))
    base = {"GITHUB_RUN_ID": str(PARENT), "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": MERGE, "PR": "7",
            "BASE": "b" * 40, "UNITS": json.dumps(APP_PLAN), "RUNNER_2_ID": "", "RUNNER_3_ID": "",
            "MGT_TRUSTED_RUNNERS_JQ": RUNNERS_JQ, "MGT_WINDOW_LOCK_JQ": LOCK_JQ, "RUNNER_TEMP": str(temp)}
    ok, out, log, text = run_step(OFFER, {**base, **env}, fixtures)
    assert ok, text
    OFFER_TEXT[0] = text
    return ok, outputs(out), log, temp


OFFER_TEXT = [""]


def dispatched(log: list) -> list:
    return [json.loads(c["data"])["inputs"]["worker"] for c in log if c["url"].endswith(DISPATCH.split(" ", 1)[1])]


_, out, log, temp = offer({DISPATCH: STARTED})
assert out["workers"] == "[501]" and out["window_lock"] == "false", out
# No extra runner variable: the window lock is not even looked up.
assert len(log) == 1 and not any("/contents/" in c["url"] for c in log), log
request = json.loads(log[0]["data"])
assert request["ref"] == "main" and set(request["inputs"]) == {
    "parent", "attempt", "pr", "base", "sha", "deadline", "nonce", "worker", "archive_profile"}
assert request["inputs"]["archive_profile"] == "strict-python-lldb-v1"
go = json.loads((temp / "build2-race-go.json").read_text(encoding="utf-8"))
assert go["units"] == APP_PLAN and go["workers"] == [{"child": "501", "nonce": request["inputs"]["nonce"], "worker": "1"}]
# The GO the parent writes is exactly what that worker accepts, and no other.
go_args = ["--arg", "parent", str(PARENT), "--arg", "attempt", "1", "--arg", "pr", "7", "--arg", "base", "b" * 40,
           "--arg", "sha", MERGE, "--arg", "deadline", go["deadline"], "--arg", "child", "501",
           "--arg", "nonce", request["inputs"]["nonce"], "--arg", "worker", "1"]
assert go_ok(go, *go_args)
assert not go_ok(go, *go_args[:-4], "--arg", "nonce", "0" * 64, "--arg", "worker", "1")
assert int(go["deadline"]) - time.time() <= 7200
# One worker per trusted slot, never more than the units or three; a worker's
# number is its slot (and so its runner label).
WITH_LOCK = {DISPATCH: STARTED, **window_lock_fixtures(MERGE)}
_, out, log, _ = offer(WITH_LOCK, RUNNER_2_ID="31", RUNNER_3_ID="40")
assert dispatched(log) == ["1", "2", "3"] and out["window_lock"] == "true", (out, log)
_, out, log, _ = offer(WITH_LOCK, RUNNER_3_ID="40")
assert dispatched(log) == ["1", "3"], log
_, out, log, _ = offer(WITH_LOCK, RUNNER_2_ID="31", UNITS=json.dumps(APP_PLAN[:1]))
assert dispatched(log) == ["1"]
# Runner variables set, but the merge commit has no window lock (or does not
# call it), or GitHub cannot say: slot 1 only, exactly as with one runner.
for fixtures in ({DISPATCH: STARTED},
                 {DISPATCH: STARTED, **window_lock_fixtures(MERGE, lock=False)},
                 {DISPATCH: STARTED, **window_lock_fixtures(MERGE, wired=False)},
                 {DISPATCH: STARTED, **window_lock_fixtures("e" * 40)}):
    _, out, log, _ = offer(fixtures, RUNNER_2_ID="31", RUNNER_3_ID="40")
    assert dispatched(log) == ["1"] and out["window_lock"] == "false", (out, log)
# The gate and rerun_plan rebuild the slots from offer_mac's window_lock output.
assert PARENT_TEXT.count("WINDOW_LOCK: ${{ needs.offer_mac.outputs.window_lock }}") == 2
assert PARENT_TEXT.count('--arg window_lock "${WINDOW_LOCK:-false}"') == 2
# A tests-only plan does not require a newer worker.
tests_only = [unit for unit in APP_PLAN if unit["kind"] == "tests"]
_, out, log, temp = offer({DISPATCH: STARTED}, UNITS=json.dumps(tests_only))
assert out["workers"] == "[501]"
assert "archive_profile" not in json.loads(log[0]["data"])["inputs"]
assert json.loads((temp / "build2-race-go.json").read_text(encoding="utf-8"))["units"] == tests_only
# main's worker refuses the dispatch (it predates the race): no GO, hosted twins
# run everything, and the run says so in a warning instead of silently.
REFUSED = "GitHub refused to start Mac workers (HTTP 422); this run uses hosted Macs only."
_, out, log, temp = offer({DISPATCH: {"status": 422, "body": {"message": "Unexpected inputs provided"}}})
assert json.loads(log[0]["data"])["inputs"]["archive_profile"] == "strict-python-lldb-v1"
assert out["workers"] == "[]" and not (temp / "build2-race-go.json").exists()
assert f"::warning title=No Mac workers::{REFUSED}" in OFFER_TEXT[0], OFFER_TEXT[0]
# GitHub did not answer at all: hosted only, with its own warning.
_, out, log, temp = offer({})
assert json.loads(log[0]["data"])["inputs"]["archive_profile"] == "strict-python-lldb-v1"
assert out["workers"] == "[]" and not (temp / "build2-race-go.json").exists()
assert decided(verdicts(MAC, [], {"501": worker(501)}, workers=json.loads(out["workers"]))) == "fail"
assert decided(verdicts(HOSTED, all_twins_won, workers=json.loads(out["workers"]))) == "pass"
assert "::warning title=No Mac workers::GitHub did not answer" in OFFER_TEXT[0], OFFER_TEXT[0]
# A success answer that names no usable worker run (or names this run) starts nothing.
for body in ({"workflow_run_id": PARENT}, None, {}):
    _, out, _, _ = offer({DISPATCH: {"status": 200, "body": body}})
    assert out["workers"] == "[]" and "::warning title=No Mac workers::" in OFFER_TEXT[0], (body, OFFER_TEXT[0])
# A started worker raises no warning.
_, out, _, _ = offer({DISPATCH: STARTED})
assert out["workers"] == "[501]" and "::warning" not in OFFER_TEXT[0], OFFER_TEXT[0]


# ------------------------------------------------------------------ cleanup
CLEANUP = step_script(WORKFLOW, "Close the race and delete its claims")
fixtures = {
    "POST git/refs": {"ref": f"refs/{PREFIX}-closed"},
    REFS_KEY: [{"ref": f"refs/{PREFIX}/app", "object": {"sha": "1" * 40}},
               {"ref": f"refs/{PREFIX}/app-result", "object": {"sha": "2" * 40}},
               {"ref": f"refs/{PREFIX}/tests-core-1of2", "object": {"sha": "3" * 40}},
               {"ref": f"refs/{PREFIX}0/app", "object": {"sha": "4" * 40}},
               {"ref": f"refs/{PREFIX}-closed", "object": {"sha": "5" * 40}}],
    f"DELETE git/refs/{PREFIX}/app": {}, f"DELETE git/refs/{PREFIX}/app-result": {},
    f"DELETE git/refs/{PREFIX}/tests-core-1of2": {}, f"DELETE git/refs/{PREFIX}-closed": {},
    "actions/runs/501": {"status": "queued"}, "actions/runs/502": {"status": "in_progress"},
    "POST actions/runs/501/cancel": {},
}
ok, _, log, text = run_step(CLEANUP, {"GITHUB_RUN_ID": str(PARENT), "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": MERGE,
                                      "WORKERS": "[501, 502]"}, fixtures)
calls = [(c["method"], c["url"].split(REPO + "/", 1)[1]) for c in log]
assert ok, text
assert calls[0] == ("POST", "git/refs") and json.loads(log[0]["data"])["ref"] == f"refs/{PREFIX}-closed"
assert ("POST", "actions/runs/501/cancel") in calls and ("POST", "actions/runs/502/cancel") not in calls
deletes = [path for method, path in calls if method == "DELETE"]
assert deletes == [f"git/refs/{PREFIX}/app", f"git/refs/{PREFIX}/app-result", f"git/refs/{PREFIX}/tests-core-1of2",
                   f"git/refs/{PREFIX}-closed"], deletes
# Before deleting, it logs the final claims and results for a failed-only rerun.
assert f"MGT_RACE_CLAIMS {json.dumps({'app': '1' * 40, 'app-result': '2' * 40, 'tests-core-1of2': '3' * 40}, separators=(',', ':'))}" \
    in text, text
# Cleanup is best effort: GitHub errors never fail it.
ok, _, _, text = run_step(CLEANUP, {"GITHUB_RUN_ID": str(PARENT), "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": MERGE,
                                    "WORKERS": "nonsense"}, {})
assert ok, text
print("build2_local_race_ok")
