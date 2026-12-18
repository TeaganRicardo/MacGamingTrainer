"""Who may race the trusted Mac, and that everything else stays hosted exactly as before.

Any owner PR of any size, .github and workflow edits included, races its macOS
units on attempt 1; fork PRs, other authors, full-ci, re-run attempts, main
pushes and manual dispatches run every unit hosted and create no claims.
"""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build2_workflow_support import (  # noqa: E402
    OWNER_ID,
    REPO,
    TOOLS,
    WORKER,
    WORKFLOW,
    block_scalar,
    evaluate,
    job_if,
    outputs,
    run_step,
    step_script,
    window_lock_fixtures,
)

BASE_SHA = "b" * 40
MERGE_SHA = "c" * 40
HEAD_SHA = "d" * 40
A = {"scope": "alpha", "shard": "1/1"}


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
                "run": "true", "app": "true", "diagnostics": json.dumps(["beta", "alpha"]),
                "macos_jobs": json.dumps([A])}},
            "race": {"result": "success", "outputs": {
                "enabled": "true", "app": "true", "diagnostics": "[]",
                "test_units": json.dumps([{"id": "tests-alpha-1of1", "kind": "tests", **A}])}},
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
RACE_IF = job_if(WORKFLOW, "race")


def races(**changes: object) -> bool:
    """Route, then the race job, would both run for this event."""
    context = parent_context(**changes)
    return evaluate(ROUTE_IF, context) and evaluate(RACE_IF, context)


FORK = {"github__event__pull_request__head__repo__full_name": "someone/MacGamingTrainer"}
assert races()
# Size and .github edits never matter (route reads no file list; see below).
assert races(needs__scope__outputs__app="false", needs__scope__outputs__diagnostics='["alpha"]')
assert races(github__event__pull_request__labels=[{"name": "documentation"}])
# full-ci uploads the App and stays wholly hosted.
assert not races(github__event__pull_request__labels=[{"name": "full-ci"}])
for hosted in (FORK, {"github__event__pull_request__user__login": "someone", "github__event__pull_request__user__id": 1},
               {"github__event__pull_request__user__id": 1}, {"github__actor": "someone", "github__actor_id": "1"},
               {"github__actor_id": "1"}, {"github__triggering_actor": "someone"}, {"github__run_attempt": "2"},
               {"github__event__pull_request__base__ref": "release"},
               {"github__repository": "someone/MacGamingTrainer", "github__repository_id": "1"},
               {"github__repository_id": "1"}, {"vars__MGT_TRUSTED_MAC_RUNNER": "0"},
               {"needs__scope__outputs__run": "false"}, {"needs__scope__result": "failure"}):
    assert not races(**hosted), hosted
    # Even a route that said yes cannot make the race job run for these.
    assert not evaluate(RACE_IF, parent_context(**hosted)), hosted
# A main push or manual dispatch never races (it uploads artifacts).
for event in ("push", "workflow_dispatch"):
    main = {"github__event_name": event, "github__ref": "refs/heads/main", "github__event__pull_request": None}
    assert not races(**main)
    assert not evaluate(RACE_IF, parent_context(**main))
assert not evaluate(RACE_IF, parent_context(needs__route__outputs__local_mac="false"))
assert not evaluate(RACE_IF, parent_context(needs__route__result="skipped"))


# Each planned kind runs exactly one way: hosted jobs, or race twins.
PAIRS = {"app": "race_app", "diagnostics": "race_diagnostics", "tests": "race_tests"}
HOSTED_IFS = {job: job_if(WORKFLOW, job) for job in PAIRS}
TWIN_IFS = {job: job_if(WORKFLOW, twin) for job, twin in PAIRS.items()}
OFFER_IF = job_if(WORKFLOW, "offer_mac")
CLEANUP_IF = job_if(WORKFLOW, "race_cleanup")
RERUN_PLAN_IF = job_if(WORKFLOW, "rerun_plan")

RACING = parent_context(needs__race__outputs__diagnostics='["beta"]',
                        needs__scope__outputs__app="false", needs__scope__outputs__diagnostics='["beta"]')
RACING["needs"]["race"]["outputs"]["app"] = "false"
assert not any(evaluate(check, RACING) for check in HOSTED_IFS.values())
assert evaluate(TWIN_IFS["diagnostics"], RACING) and evaluate(TWIN_IFS["tests"], RACING)
assert not evaluate(TWIN_IFS["app"], RACING)
assert evaluate(OFFER_IF, RACING) and evaluate(CLEANUP_IF, RACING)
racing_app = parent_context()
assert evaluate(TWIN_IFS["app"], racing_app) and not evaluate(TWIN_IFS["diagnostics"], racing_app)
assert not evaluate(HOSTED_IFS["app"], racing_app) and not evaluate(HOSTED_IFS["diagnostics"], racing_app)
assert not evaluate(TWIN_IFS["tests"], parent_context(needs__race__outputs__test_units="[]"))

for not_racing in ({"needs__race__result": "skipped", "needs__race__outputs": {}},
                   # A failed race job leaves no outputs: everything runs hosted.
                   {"needs__race__result": "failure", "needs__race__outputs": {}},
                   {"needs__race__outputs__enabled": "false"},
                   # "Re-run all jobs" re-runs race as skipped, without outputs.
                   {"github__run_attempt": "2", "needs__race__result": "skipped", "needs__race__outputs": {}}):
    context = parent_context(**not_racing)
    assert evaluate(HOSTED_IFS["app"], context) and evaluate(HOSTED_IFS["tests"], context), not_racing
    assert not any(evaluate(check, context) for check in TWIN_IFS.values()), not_racing
    assert not evaluate(OFFER_IF, context) and not evaluate(CLEANUP_IF, context), not_racing
    assert not evaluate(RERUN_PLAN_IF, context), not_racing

# "Re-run failed jobs" after a race keeps race's outputs (its result reads
# skipped: its `if:` needs attempt 1). No twin, worker or cleanup runs again;
# rerun_plan runs, and the hosted jobs run only the units it lists.
for result in ("skipped", "success"):
    partial = parent_context(github__run_attempt="2", needs__race__result=result)
    assert evaluate(RERUN_PLAN_IF, partial), result
    assert not any(evaluate(check, partial) for check in TWIN_IFS.values())
    assert not evaluate(OFFER_IF, partial) and not evaluate(CLEANUP_IF, partial)
    # Without a successful rerun plan nothing runs hosted (the gate then fails).
    assert not any(evaluate(check, partial) for check in HOSTED_IFS.values()), result
    for plan_result in ("skipped", "failure"):
        partial["needs"]["rerun_plan"] = {"result": plan_result, "outputs": {
            "app": "true", "diagnostics": '["beta"]', "macos_jobs": json.dumps([A])}}
        assert not any(evaluate(check, partial) for check in HOSTED_IFS.values()), plan_result
    partial["needs"]["rerun_plan"] = {"result": "success", "outputs": {
        "app": "false", "diagnostics": "[]", "macos_jobs": json.dumps([A])}}
    assert evaluate(HOSTED_IFS["tests"], partial)
    assert not evaluate(HOSTED_IFS["app"], partial) and not evaluate(HOSTED_IFS["diagnostics"], partial)
    partial["needs"]["rerun_plan"]["outputs"] = {"app": "true", "diagnostics": "[]", "macos_jobs": "[]"}
    assert evaluate(HOSTED_IFS["app"], partial) and not evaluate(HOSTED_IFS["tests"], partial)
    partial["needs"]["rerun_plan"]["outputs"] = {"app": "false", "diagnostics": '["beta"]', "macos_jobs": "[]"}
    assert evaluate(HOSTED_IFS["diagnostics"], partial) and not evaluate(HOSTED_IFS["app"], partial)
assert not evaluate(RERUN_PLAN_IF, RACING)
assert not evaluate(RERUN_PLAN_IF, parent_context(github__run_attempt="2", needs__scope__outputs__run="false"))
# The hosted matrices follow the rerun plan when it has one, else the scope plan.
workflow_text = WORKFLOW.read_text(encoding="utf-8")
assert "job: ${{ fromJSON(needs.rerun_plan.outputs.macos_jobs || needs.scope.outputs.macos_jobs) }}" in workflow_text
assert "game: ${{ fromJSON(needs.rerun_plan.outputs.diagnostics || needs.scope.outputs.diagnostics) }}" in workflow_text
diagnostics_only = parent_context(needs__race__result="skipped", needs__race__outputs={},
                                  needs__scope__outputs__app="false", needs__scope__outputs__diagnostics='["beta"]')
assert evaluate(HOSTED_IFS["diagnostics"], diagnostics_only) and not evaluate(HOSTED_IFS["app"], diagnostics_only)
assert not evaluate(HOSTED_IFS["tests"], parent_context(needs__race__result="skipped", needs__race__outputs={},
                                                        needs__scope__outputs__macos_jobs="[]"))
# Cancelling the run stops new work; cleanup still runs to delete claims.
assert not evaluate(TWIN_IFS["tests"], RACING, cancelled=True)
assert not evaluate(HOSTED_IFS["tests"], parent_context(github__run_attempt="2", needs__race__outputs={}),
                    cancelled=True)
assert evaluate(CLEANUP_IF, RACING, cancelled=True)
# The gate always runs and never needs a twin (a losing twin may sit queued).
build_needs = next(line for line in WORKFLOW.read_text(encoding="utf-8").split("\n  build:\n", 1)[1].splitlines()
                   if line.startswith("    needs:"))
assert build_needs == "    needs: [scope, race, offer_mac, rerun_plan, app, diagnostics, tests]", build_needs


# ---------------------------------------------------------------------------
# Routing never reads the size-limited file listing.
MANY_FILES = ([{"filename": ".github/workflows/build2-macos.yml"},
               {"filename": ".github/actions/macos-python/action.yml"},
               {"filename": "Tools/x.py", "previous_filename": ".GitHub/old.py"}] +
              [{"filename": f"Modules/alpha/f{i}.swift"} for i in range(297)])
COMPARE_PAGE_1 = {"merge_base_commit": {"sha": BASE_SHA}, "files": MANY_FILES}
COMPARE_PAGE_2 = {"merge_base_commit": {"sha": BASE_SHA}, "files": []}
ROUTE = step_script(WORKFLOW, "Choose the trusted Mac without running repository code")
COMPARE = f"compare/{BASE_SHA}...{MERGE_SHA}"


def route(fixtures: dict, **env: str) -> str:
    ok, out, log, text = run_step(ROUTE, {"BASE_SHA": BASE_SHA, "GITHUB_SHA": MERGE_SHA, **env}, fixtures)
    assert ok, text
    assert all(call["url"].endswith("?per_page=1&page=2") for call in log), log
    return out


BOTH_PAGES = {f"{COMPARE}?per_page=1&page=1": COMPARE_PAGE_1, f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_2}
assert route(BOTH_PAGES) == "local_mac=true\n"
assert route({f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_1}) == "local_mac=true\n"
assert route({}) == "local_mac=false\n"
assert route({f"{COMPARE}?per_page=1&page=2": {"merge_base_commit": {"sha": "e" * 40}}}) == "local_mac=false\n"
assert route(BOTH_PAGES, BASE_SHA="") == "local_mac=false\n"


# The race job lists units only from a strictly shaped plan, and never for full-ci.
RACE_STEP = step_script(WORKFLOW, "List the units the Mac may race for")
UNITS_JQ = block_scalar(WORKFLOW, "MGT_RACE_UNITS_JQ")


def race_outputs(app: str, diagnostics: str, jobs: str, full: str = "0") -> dict:
    ok, out, log, text = run_step(RACE_STEP, {"MGT_RACE_UNITS_JQ": UNITS_JQ, "APP_PLANNED": app,
                                              "DIAGNOSTICS_PLANNED": diagnostics, "MACOS_JOBS_PLANNED": jobs,
                                              "MGT_CI_FULL": full}, {})
    assert ok and not log, text
    return outputs(out)


got = race_outputs("true", '["beta","alpha"]', json.dumps([A]))
assert got["enabled"] == "true" and got["app"] == "true" and got["diagnostics"] == "[]"
assert json.loads(got["test_units"]) == [{"id": "tests-alpha-1of1", "kind": "tests", **A}]
assert [unit["id"] for unit in json.loads(got["units"])] == ["app", "tests-alpha-1of1"]
got = race_outputs("false", '["beta"]', "[]")
assert got["app"] == "false" and got["diagnostics"] == '["beta"]' and got["test_units"] == "[]"
assert race_outputs("true", '["beta"]', json.dumps([A]), full="1") == {"enabled": "false"}
assert race_outputs("false", "[]", "[]") == {"enabled": "false"}
assert race_outputs("true", '["Beta"]', "[]") == {"enabled": "false"}
assert race_outputs("true", "not json", "[]") == {"enabled": "false"}


# ---------------------------------------------------------------------------
# The worker's own gates: a first attempt dispatched from main by Build 2 itself.
CHILD_CONTEXT = {
    "github": {"repository_id": "1375794280", "ref": "refs/heads/main", "run_attempt": "1",
               "actor": "github-actions[bot]", "triggering_actor": "github-actions[bot]"},
    "vars": {"MGT_TRUSTED_MAC_RUNNER": "1"},
    "inputs": {"attempt": "1"},
}
check = job_if(WORKER, "authorize")
assert evaluate(check, CHILD_CONTEXT)
for key, value in (("ref", "refs/heads/topic"), ("actor", "TeaganRicardo"),
                   ("triggering_actor", "TeaganRicardo"), ("run_attempt", "2"), ("repository_id", "1")):
    assert not evaluate(check, {**CHILD_CONTEXT, "github": {**CHILD_CONTEXT["github"], key: value}}), key
assert not evaluate(check, {**CHILD_CONTEXT, "inputs": {"attempt": "2"}})
assert not evaluate(check, {**CHILD_CONTEXT, "vars": {"MGT_TRUSTED_MAC_RUNNER": "0"}})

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
AUTHORIZE = step_script(WORKER, "Verify the exact trusted parent without checking out PR code")
WORKER_RUNNERS_JQ = block_scalar(WORKER, "MGT_TRUSTED_RUNNERS_JQ")
WORKER_LOCK_JQ = block_scalar(WORKER, "MGT_WINDOW_LOCK_JQ")
LAST_AUTHORIZE: dict = {}


def authorized(parent: dict | None = None, pull: dict | None = None, compare: dict | None = None,
               deadline: int | None = None, worker: str = "1", runner_2: str = "", runner_3: str = "",
               lock: dict | None = None) -> bool:
    work = Path(tempfile.mkdtemp(prefix="mgt-event-", dir=TOOLS))
    (work / "event.json").write_text(json.dumps({"inputs": {"nonce": "a" * 64}}), encoding="utf-8")
    fixtures = {"actions/runs/42/attempts/1": parent or PARENT_RUN, "pulls/7": pull or PULL,
                **(compare if compare is not None else BOTH_PAGES), **(lock or {})}
    env = {"PARENT": "42", "PARENT_ATTEMPT": "1", "PR": "7", "BASE": BASE_SHA, "MERGE_SHA": MERGE_SHA,
           "DEADLINE": str(deadline or int(time.time()) + 7000), "WORKER": worker,
           "GITHUB_RUN_ID": "99", "GITHUB_EVENT_PATH": str(work / "event.json"),
           "RUNNER_2_ID": runner_2, "RUNNER_3_ID": runner_3,
           "MGT_TRUSTED_RUNNERS_JQ": WORKER_RUNNERS_JQ, "MGT_WINDOW_LOCK_JQ": WORKER_LOCK_JQ}
    ok, out, log, _ = run_step(AUTHORIZE, env, fixtures)
    assert all(call["url"].endswith("?per_page=1&page=2") for call in log if "/compare/" in call["url"]), log
    LAST_AUTHORIZE.clear()
    LAST_AUTHORIZE.update(outputs=outputs(out), log=log)
    return ok


# Over 300 files, workflow and composite-action edits: authorized.
assert authorized()
assert authorized(compare={f"{COMPARE}?per_page=1&page=2": COMPARE_PAGE_1})
# A worker may start late (the Mac was busy), but never past a 2-hour deadline.
assert not authorized(deadline=int(time.time()) + 7300)
assert not authorized(deadline=int(time.time()) - 1)
assert not authorized(worker="4") and not authorized(worker="1; true")
# Slot 1 never looks at the window lock, whatever the variables say.
assert authorized(runner_2="31") and not any("/contents/" in c["url"] for c in LAST_AUTHORIZE["log"])
assert LAST_AUTHORIZE["outputs"]["window_lock"] == "false"
# Slot 2 or 3 needs its runner id variable AND the window lock in the merge commit.
LOCK = window_lock_fixtures(MERGE_SHA)
assert not authorized(worker="2", lock=LOCK)
assert not authorized(worker="2", runner_3="40", lock=LOCK)
assert not authorized(worker="2", runner_2="31")
assert not authorized(worker="2", runner_2="31", lock=window_lock_fixtures(MERGE_SHA, lock=False))
assert not authorized(worker="2", runner_2="31", lock=window_lock_fixtures(MERGE_SHA, wired=False))
assert not authorized(worker="2", runner_2="22", lock=LOCK)
assert not authorized(worker="2", runner_2="31", lock=window_lock_fixtures("e" * 40))
assert authorized(worker="2", runner_2="31", lock=LOCK) and LAST_AUTHORIZE["outputs"]["window_lock"] == "true"
assert authorized(worker="3", runner_3="40", lock=LOCK)
assert not authorized(worker="3", runner_2="31", lock=LOCK)
# Fork PRs, other authors, re-runs, main pushes and stale identities never are.
assert not authorized(pull={**PULL, "head": {**PULL["head"], "repo": {"full_name": "someone/r"}}})
assert not authorized(parent={**PARENT_RUN, "head_repository": {"full_name": "someone/r"}})
assert not authorized(pull={**PULL, "user": {"id": 1}})
assert not authorized(parent={**PARENT_RUN, "actor": {"id": 1}})
assert not authorized(parent={**PARENT_RUN, "triggering_actor": {"id": 1}})
assert not authorized(parent={**PARENT_RUN, "run_attempt": 2})
assert not authorized(parent={**PARENT_RUN, "event": "push"})
assert not authorized(parent={**PARENT_RUN, "workflow_id": 1})
assert not authorized(parent={**PARENT_RUN, "path": ".github/workflows/other.yml"})
assert not authorized(parent={**PARENT_RUN, "pull_requests": [{"number": 8}]})
assert not authorized(parent={**PARENT_RUN, "status": "completed"})
assert not authorized(pull={**PULL, "state": "closed"})
assert not authorized(pull={**PULL, "merge_commit_sha": "e" * 40})
assert not authorized(pull={**PULL, "head": {**PULL["head"], "sha": "e" * 40}})
assert not authorized(pull={**PULL, "base": {**PULL["base"], "ref": "release"}})
assert not authorized(compare={f"{COMPARE}?per_page=1&page=2": {"merge_base_commit": {"sha": "e" * 40}}})
assert not authorized(compare={})

# GitHub reports a run as "queued" while any of its jobs waits for a runner, so
# the worker must treat a queued, unfinished parent as active (#1786).
PARENT = {key: PARENT_RUN[key] for key in ("id", "run_attempt", "workflow_id", "path", "event", "actor",
                                           "triggering_actor", "head_repository", "pull_requests")}
ARGS = ["--arg", "id", "42", "--arg", "attempt", "1", "--arg", "pr", "7", "--arg", "repo", REPO]
text = WORKER.read_text(encoding="utf-8")
programs = [body.rsplit("'", 1)[1] for body in text.split("' <<< \"$parent\"")[:-1]]
checks = [program for program in programs if ".status" in program]
assert len(checks) == 3, len(checks)
for program in checks:
    def active(status: str, program: str = program, **changes: object) -> bool:
        run = {**PARENT, "status": status, **changes}
        return subprocess.run(["jq", "-e", *ARGS, program], input=json.dumps(run), text=True,
                              capture_output=True).returncode == 0
    assert active("queued") and active("in_progress"), program
    for status in ("completed", "waiting", "pending", "requested", "action_required"):
        assert not active(status), status
    assert not active("in_progress", id=43) and not active("queued", run_attempt=2)

# The worker runs on a trusted Mac runner only: by name before anything, and by
# GitHub's record of the job's runner id before any PR code.
READY = step_script(WORKER, "Ready before checkout")
assert '[ "$WORKER" = 1 ] || expected="mgt-mac-ci-$WORKER"' in READY
assert '"$RUNNER_NAME_EXACT" == "$expected"' in READY and "self-hosted" in READY
RUNNER_CHECK = step_script(WORKER, "Verify this job runs on a trusted Mac runner")
RUNNERS_JQ = block_scalar(WORKER, "MGT_TRUSTED_RUNNERS_JQ")
JOBS = "actions/runs/99/attempts/1/jobs?per_page=20"
SLOT_LABEL = {"1": "mgt-local-xcode-27-3", "2": "mgt-local-mac-2", "3": "mgt-local-mac-3"}


def on_trusted_runner(runner_id: int, name: str, runner_2: str = "", runner_3: str = "", *, worker: str = "1",
                      window_lock: str = "true", labels: tuple | None = None) -> bool:
    job = {"name": "Local macOS worker", "status": "in_progress", "runner_id": runner_id, "runner_name": name,
           "labels": list(labels if labels is not None else (SLOT_LABEL[worker],))}
    ok, _, _, _ = run_step(RUNNER_CHECK, {"GITHUB_RUN_ID": "99", "RUNNER_NAME_EXACT": name, "RUNNER_2_ID": runner_2,
                                          "RUNNER_3_ID": runner_3, "WORKER": worker, "WINDOW_LOCK": window_lock,
                                          "MGT_TRUSTED_RUNNERS_JQ": RUNNERS_JQ},
                           {JOBS: {"jobs": [{"name": "authorize", "status": "completed"}, job]}})
    return ok


assert on_trusted_runner(22, "mgt-mac-ci")
assert on_trusted_runner(22, "mgt-mac-ci", window_lock="false")
assert on_trusted_runner(31, "mgt-mac-ci-2", runner_2="31", worker="2")
assert on_trusted_runner(40, "mgt-mac-ci-3", runner_3="40", worker="3")
assert not on_trusted_runner(31, "mgt-mac-ci-2", worker="2")
assert not on_trusted_runner(31, "mgt-mac-ci-2", runner_2="31", worker="2", window_lock="false")
assert not on_trusted_runner(23, "mgt-mac-ci")
assert not on_trusted_runner(22, "mgt-mac-ci", labels=("macos-26",))
# Each slot accepts exactly its own runner: id, name and label.
assert not on_trusted_runner(31, "mgt-mac-ci-2", runner_2="31", worker="1", labels=("mgt-local-mac-2",))
assert not on_trusted_runner(22, "mgt-mac-ci", runner_2="31", worker="2")
assert not on_trusted_runner(31, "mgt-mac-ci-2", runner_2="31", worker="2", labels=("mgt-local-xcode-27-3",))
assert not on_trusted_runner(31, "mgt-mac-ci-3", runner_2="31", worker="2")
assert not on_trusted_runner(40, "mgt-mac-ci-3", runner_2="31", runner_3="40", worker="2", labels=("mgt-local-mac-2",))
assert not on_trusted_runner(31, "mgt-mac-ci-2", runner_2="31", runner_3="40", worker="3")

# The parent dispatches the worker from main, so a PR's edits to it never run
# before merge; nothing limits the PR's size or .github edits.
workflow = WORKFLOW.read_text(encoding="utf-8")
assert workflow.count('{ref:"main",inputs:') == 1
assert "actions/workflows/macos-local-tests.yml/dispatches" in workflow
assert "macos-native-diagnostic" not in workflow
assert not (WORKFLOW.parent / "macos-native-diagnostic.yml").exists()
for source in (workflow, text):
    assert "length < 300" not in source and 'startswith(".github/")' not in source
assert "github.ref == 'refs/heads/main'" in text and "github.actor == 'github-actions[bot]'" in text
assert ".user.id == 38710244" in text
print("build2_local_routing_ok")
