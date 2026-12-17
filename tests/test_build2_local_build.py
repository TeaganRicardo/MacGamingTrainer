"""Build 2 builds each planned App exactly once: on the trusted Mac after an exact GO, else hosted."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build2-macos.yml"
CHILD = ROOT / ".github/workflows/macos-native-diagnostic.yml"

if not shutil.which("jq") or not shutil.which("openssl"):
    raise SystemExit("jq and openssl required")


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


def job_block(path: Path, job: str) -> str:
    text = path.read_text(encoding="utf-8")
    start = text.index(f"\n  {job}:\n")
    end = re.search(r"\n  [a-z_0-9]+:\n", text[start + 1:])
    return text[start:start + 1 + end.start()] if end else text[start:]


def job_condition(job: str) -> str:
    """The job-level `if:` expression, folded to one line."""
    lines = job_block(WORKFLOW, job).splitlines()
    at = next(i for i, line in enumerate(lines) if line.startswith("    if:"))
    parts = [lines[at].split("if:", 1)[1].strip().removeprefix(">-").strip()]
    for line in lines[at + 1:]:
        if not line.startswith("      "):
            break
        parts.append(line.strip())
    return " ".join(part for part in parts if part)


# ---------------------------------------------------------------- job routing
def evaluate(expression: str, context: dict) -> bool:
    """Evaluate the small subset of GitHub expressions that these conditions use."""
    expr = expression.strip().removeprefix("${{").removesuffix("}}")
    expr = expr.replace("github.event.pull_request.labels.*.name", "github.event.pull_request.label_names")
    expr = expr.replace("!cancelled()", "True").replace("!contains(", "not contains(")
    assert "!" not in expr.replace("!=", ""), expr
    expr = expr.replace("&&", " and ").replace("||", " or ")
    expr = re.sub(r"\b(?:needs|github|vars)(?:\.[A-Za-z0-9_]+)+",
                  lambda match: f"ctx({match.group(0)!r})", expr)

    def ctx(path: str):
        value = context
        for key in path.split("."):
            value = value.get(key, "") if isinstance(value, dict) else ""
        return value

    return bool(eval(expr, {"__builtins__": {}}, {"ctx": ctx, "contains": lambda items, x: x in items,
                                                  "True": True}))


def context(*, app="true", diagnostics='["hades2","hades","deadcells"]', claim="success", child="",
            labels=(), macos_jobs='[{"scope":"core","shard":"1/1"}]') -> dict:
    return {
        "vars": {"MGT_TRUSTED_MAC_RUNNER": "1"},
        "github": {
            "event_name": "pull_request", "run_attempt": 1, "repository_id": "1375794280",
            "actor_id": "38710244", "triggering_actor": "owner", "repository_owner": "owner",
            "repository": "owner/repo",
            "event": {"pull_request": {
                "base": {"ref": "main"}, "head": {"repo": {"full_name": "owner/repo"}},
                "user": {"id": 38710244}, "label_names": list(labels),
            }},
        },
        "needs": {
            "route": {"result": "success", "outputs": {"local_mac": "true"}},
            "scope": {"result": "success", "outputs": {
                "run": "true", "app": app, "diagnostics": diagnostics, "macos_jobs": macos_jobs}},
            "claim_local": {"result": claim, "outputs": {"child": child}},
        },
    }


CLAIM_LOCAL, APP_JOB, DIAGNOSTICS_JOB, CLAIM_TESTS = (
    job_condition(job) for job in ("claim_local", "app", "diagnostics", "claim_tests"))

# Any planned build of an eligible owner PR may be offered: the App or one diagnostic.
assert evaluate(CLAIM_LOCAL, context())
assert evaluate(CLAIM_LOCAL, context(app="false", diagnostics='["deadcells"]'))
assert not evaluate(CLAIM_LOCAL, context(app="false", diagnostics="[]"))
# full-ci uploads the App: nothing of it is ever offered to the Mac.
assert not evaluate(CLAIM_LOCAL, context(labels=["full-ci"]))
assert not evaluate(CLAIM_LOCAL, context(app="false", diagnostics='["hades"]', labels=["full-ci"]))
for broken in ({"github": {"run_attempt": 2}}, {"github": {"event_name": "push"}},
               {"vars": {"MGT_TRUSTED_MAC_RUNNER": "0"}}):
    ctx = context()
    for key, value in broken.items():
        ctx[key] = {**ctx[key], **value}
    assert not evaluate(CLAIM_LOCAL, ctx), broken
ctx = context()
ctx["needs"]["route"]["outputs"]["local_mac"] = "false"
assert not evaluate(CLAIM_LOCAL, ctx)

# Claimed: nothing of the build runs hosted, and runner 22 is not offered a shard.
claimed = context(claim="success", child="123456")
assert not evaluate(APP_JOB, claimed)
assert not evaluate(CLAIM_TESTS, claimed)
assert not evaluate(DIAGNOSTICS_JOB, context(app="false", diagnostics='["deadcells"]', child="123456"))
# Unclaimed or ineligible: hosted App or diagnostic, and the test shard is offered.
for claim in ({"claim": "success", "child": ""}, {"claim": "skipped"}):
    assert evaluate(APP_JOB, context(**claim)) and evaluate(CLAIM_TESTS, context(**claim))
    assert not evaluate(DIAGNOSTICS_JOB, context(**claim))
    single = context(app="false", diagnostics='["deadcells"]', **claim)
    assert evaluate(DIAGNOSTICS_JOB, single) and not evaluate(APP_JOB, single)
# An ambiguous claim starts no hosted copy (and the gate fails).
assert not evaluate(APP_JOB, context(claim="failure"))
assert not evaluate(CLAIM_TESTS, context(claim="failure"))
assert "needs: [scope, route, claim_local]" in job_block(WORKFLOW, "claim_tests")
assert "needs: [scope, claim_local]" in job_block(WORKFLOW, "app")

# ---------------------------------------------------------------- build gate
GATE = step_script(WORKFLOW, "Require every macOS job")
ALL = ["hades2", "hades", "deadcells"]
BASE = {
    "SCOPE": "success", "RUN": "true", "APP_PLANNED": "true", "DIAGNOSTICS_PLANNED": json.dumps(ALL),
    "MACOS_JOBS_PLANNED": "[]", "APP": "success", "DIAGNOSTICS": "skipped", "TESTS": "skipped",
    "CLAIM": "skipped", "LOCAL_CHILD": "", "LOCAL_DIAGNOSTIC": "skipped",
    "LOCAL_BUILD_ROW": "", "LOCAL_BUILD_DIAGNOSTICS": "",
    "CLAIM_TESTS": "skipped", "LOCAL_TEST_CHILD": "", "LOCAL_TEST_JOB": "", "HOSTED_JOBS": "",
    "LOCAL_TESTS": "skipped", "MGT_CI_FULL": "0",
}
LOCAL_APP = {
    "CLAIM": "success", "LOCAL_CHILD": "123456", "LOCAL_DIAGNOSTIC": "success", "APP": "skipped",
    "LOCAL_BUILD_ROW": "app", "LOCAL_BUILD_DIAGNOSTICS": ",".join(ALL),
}
LOCAL_DEADCELLS = {
    **LOCAL_APP, "APP_PLANNED": "false", "DIAGNOSTICS_PLANNED": '["deadcells"]',
    "LOCAL_BUILD_ROW": "deadcells", "LOCAL_BUILD_DIAGNOSTICS": "deadcells",
}


def gate(**changes: str) -> subprocess.CompletedProcess:
    env = {**os.environ, **BASE, **changes}
    env.pop("GITHUB_STEP_SUMMARY", None)
    return subprocess.run(["bash", "-e", "-o", "pipefail", "-c", GATE], env=env, text=True, capture_output=True)


def gate_passes(**changes: str) -> bool:
    return gate(**changes).returncode == 0


# Unclaimed: hosted builds with Xcode 27.2, as before.
result = gate()
assert result.returncode == 0 and "Built hosted with Xcode 27.2" in result.stdout, result
assert gate_passes(CLAIM="success")
assert not gate_passes(APP="failure")
assert not gate_passes(APP="skipped")
assert not gate_passes(CLAIM="failure", APP="skipped")
assert not gate_passes(LOCAL_DIAGNOSTIC="success")
hosted_single = {"APP_PLANNED": "false", "DIAGNOSTICS_PLANNED": '["deadcells"]', "APP": "skipped"}
assert gate_passes(**hosted_single, DIAGNOSTICS="success")
assert not gate_passes(**hosted_single, DIAGNOSTICS="failure")
assert gate_passes(APP_PLANNED="false", DIAGNOSTICS_PLANNED="[]", APP="skipped")

# Local App: the Mac's real outcome is the only build, and the log names Xcode 27.3.
result = gate(**LOCAL_APP)
assert result.returncode == 0, result
assert "Built locally on the trusted Mac with Xcode 27.3" in result.stdout, result.stdout
assert "unified App and diagnostics hades2,hades,deadcells" in result.stdout
for status in ("failure", "cancelled", "skipped"):
    # No hidden hosted retry: a claimed build that did not succeed fails the gate.
    assert not gate_passes(**{**LOCAL_APP, "LOCAL_DIAGNOSTIC": status})
    assert not gate_passes(**{**LOCAL_APP, "LOCAL_DIAGNOSTIC": status, "APP": "success"})
assert not gate_passes(**{**LOCAL_APP, "APP": "success"})
assert not gate_passes(**{**LOCAL_APP, "DIAGNOSTICS": "success"})
assert not gate_passes(**{**LOCAL_APP, "LOCAL_BUILD_DIAGNOSTICS": "hades2,hades"})
assert not gate_passes(**{**LOCAL_APP, "LOCAL_BUILD_DIAGNOSTICS": "hades,hades2,deadcells"})
assert not gate_passes(**{**LOCAL_APP, "LOCAL_BUILD_ROW": "hades2"})
assert not gate_passes(**{**LOCAL_APP, "MGT_CI_FULL": "1"})

# Local diagnostic: any single product module, not only Hades.
result = gate(**LOCAL_DEADCELLS)
assert result.returncode == 0 and "diagnostic App deadcells" in result.stdout and "Xcode 27.3" in result.stdout
assert not gate_passes(**{**LOCAL_DEADCELLS, "LOCAL_DIAGNOSTIC": "failure"})
assert not gate_passes(**{**LOCAL_DEADCELLS, "DIAGNOSTICS": "success"})
assert not gate_passes(**{**LOCAL_DEADCELLS, "LOCAL_BUILD_ROW": "hades", "LOCAL_BUILD_DIAGNOSTICS": "hades"})
assert not gate_passes(**{**LOCAL_DEADCELLS, "LOCAL_BUILD_ROW": "app"})
assert not gate_passes(**{**LOCAL_DEADCELLS, "DIAGNOSTICS_PLANNED": '["app"]', "LOCAL_BUILD_ROW": "app",
                          "LOCAL_BUILD_DIAGNOSTICS": "app"})
assert not gate_passes(**{**LOCAL_DEADCELLS, "DIAGNOSTICS_PLANNED": '["deadcells","hades"]',
                          "LOCAL_BUILD_DIAGNOSTICS": "deadcells,hades"})
assert gate_passes(**{**LOCAL_DEADCELLS, "APP_PLANNED": "false", "DIAGNOSTICS_PLANNED": '["hades"]',
                      "LOCAL_BUILD_ROW": "hades", "LOCAL_BUILD_DIAGNOSTICS": "hades"})

# ---------------------------------------------------------------- offer + GO
OFFER = step_script(WORKFLOW, "Offer the Mac a 60-second pickup window")
FAKE_CURL = r"""#!/usr/bin/env bash
data=""; url=""
while (($#)); do
  case "$1" in --data) data="$2"; shift ;; http*) url="$1" ;; esac
  shift
done
printf '%s %s\n' "$url" "$data" >> "$CALLS"
case "$url" in
  */dispatches) [ "$DISPATCH" = ok ] && echo '{"workflow_run_id": 777}' || exit 22 ;;
  */runs/777/attempts/1/jobs*)
    [ "$CLAIMS" = yes ] || { echo '{"jobs": []}'; exit 0; }
    echo '{"jobs": [{"name": "Claim native build", "status": "in_progress", "runner_id": 22,
      "runner_name": "mgt-mac-ci", "labels": ["mgt-local-xcode-27-3"],
      "steps": [{"name": "Ready before checkout", "conclusion": "success"}]}]}' ;;
  */cancel) echo '{}' ;;
  *) exit 22 ;;
esac
"""


def offer(app: str, diagnostics: str, *, full: str = "0", dispatch: str = "ok", claims: str = "yes"):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / "bin").mkdir()
        (tmp / "bin/curl").write_text(FAKE_CURL)
        (tmp / "bin/curl").chmod(0o755)
        (tmp / "bin/sleep").write_text("#!/bin/sh\nexit 0\n")
        (tmp / "bin/sleep").chmod(0o755)
        # A clock that advances 10 s per reading, so an unclaimed window ends quickly.
        (tmp / "bin/date").write_text(
            '#!/usr/bin/env bash\n[ "$*" = +%s ] || exec /bin/date "$@"\n'
            'n=$(cat "$CLOCK" 2>/dev/null || echo 0); echo $((n + 1)) > "$CLOCK"; echo $((1800000000 + n * 10))\n')
        (tmp / "bin/date").chmod(0o755)
        for name in ("calls", "output", "summary"):
            (tmp / name).write_text("")
        env = {
            **os.environ, "PATH": f"{tmp / 'bin'}:{os.environ['PATH']}", "CALLS": str(tmp / "calls"), "CLOCK": str(tmp / "clock"),
            "DISPATCH": dispatch, "CLAIMS": claims, "GH_TOKEN": "t", "PR": "7", "BASE": "b" * 40,
            "APP_PLANNED": app, "DIAGNOSTICS_PLANNED": diagnostics, "MGT_CI_FULL": full,
            "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": "a" * 40,
            "GITHUB_API_URL": "https://api.invalid", "GITHUB_REPOSITORY": "o/r",
            "RUNNER_TEMP": str(tmp), "GITHUB_OUTPUT": str(tmp / "output"),
            "GITHUB_STEP_SUMMARY": str(tmp / "summary"),
        }
        run = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", OFFER], env=env,
                             text=True, capture_output=True, timeout=60)
        assert run.returncode == 0, run.stderr
        outputs = dict(line.split("=", 1) for line in (tmp / "output").read_text().splitlines())
        go = tmp / "native-build-go.json"
        return (outputs, json.loads(go.read_text()) if go.exists() else None,
                (tmp / "calls").read_text().splitlines())


# The child's GO check, run against what the parent actually writes.
child_text = CHILD.read_text(encoding="utf-8")
go_program = child_text[child_text.index("'(.claimed_at"):]
go_program = go_program[1:go_program.index("' >/dev/null")]


def child_accepts(go: dict, *, row: str, diagnostics: str, child: str = "777") -> bool:
    args = {"parent": "42", "attempt": "1", "pr": "7", "sha": "a" * 40, "child": child,
            "deadline": go["deadline"], "nonce": go["nonce"], "row": row, "diagnostics": diagnostics}
    flags = [part for key, value in args.items() for part in ("--arg", key, value)]
    return subprocess.run(["jq", "-e", *flags, go_program], input=json.dumps(go), text=True,
                          capture_output=True).returncode == 0


outputs, go, calls = offer("true", json.dumps(ALL))
assert outputs == {"child": "777", "row": "app", "diagnostics": "hades2,hades,deadcells"}, outputs
request = json.loads(calls[0].split(" ", 1)[1])
assert request["ref"] == "main"
assert request["inputs"]["row"] == "app" and request["inputs"]["diagnostics"] == "hades2,hades,deadcells"
assert child_accepts(go, row="app", diagnostics="hades2,hades,deadcells")
assert not child_accepts(go, row="app", diagnostics="hades2,hades")
assert not child_accepts(go, row="hades2", diagnostics="hades2,hades,deadcells")
assert not child_accepts(go, row="app", diagnostics="hades2,hades,deadcells", child="778")

outputs, go, calls = offer("false", '["deadcells"]')
assert outputs == {"child": "777", "row": "deadcells", "diagnostics": "deadcells"}, outputs
assert child_accepts(go, row="deadcells", diagnostics="deadcells")
assert not child_accepts(go, row="hades", diagnostics="hades")

# Never offered: full-ci, malformed or unsupported plans (no API call at all).
for app, diagnostics, full in (
    ("true", json.dumps(ALL), "1"), ("false", '["deadcells"]', "1"),
    ("false", '["hades","deadcells"]', "0"), ("false", "[]", "0"), ("false", '["app"]', "0"),
    ("true", "[]", "0"), ("true", '["Hades"]', "0"), ("true", '["hades","hades"]', "0"),
    ("true", '["a;b"]', "0"), ("true", json.dumps([f"m{i}" for i in range(9)]), "0"),
    ("maybe", '["hades"]', "0"), ("false", '"hades"', "0"),
):
    outputs, go, calls = offer(app, diagnostics, full=full)
    assert outputs == {} and go is None and calls == [], (app, diagnostics, full, calls)
# A lost dispatch or a Mac that never claims leaves the build hosted.
outputs, go, calls = offer("true", json.dumps(ALL), dispatch="lost")
assert outputs == {} and go is None and len(calls) == 1
outputs, go, calls = offer("true", json.dumps(ALL), claims="no")
assert outputs == {} and go is None and calls[-1].startswith("https://api.invalid/repos/o/r/actions/runs/777/cancel")

# ---------------------------------------------------------------- the child
# The child re-verifies the change set and the planned modules on its own, from main.
authorize = step_script(CHILD, "Verify the exact trusted parent without checking out PR code")
paths_program = authorize[authorize.index("def ordinary_path"):]
paths_program = paths_program[:paths_program.index("' >/dev/null")]
modules_program = authorize[authorize.index('(.type == "file"'):]
modules_program = modules_program[:modules_program.index("' >/dev/null")]


def paths_ok(*files: dict) -> bool:
    compare = {"merge_base_commit": {"sha": "b" * 40}, "files": list(files)}
    return subprocess.run(["jq", "-e", "--arg", "base", "b" * 40, paths_program], input=json.dumps(compare),
                          text=True, capture_output=True).returncode == 0


assert paths_ok({"filename": "Modules/deadcells/x.swift"}, {"filename": "Sources/Core/y.swift"})
assert not paths_ok({"filename": ".github/workflows/build2-macos.yml"})
assert not paths_ok({"filename": ".GitHub/actions/x.yml"})
assert not paths_ok({"filename": "Modules/a", "previous_filename": ".github/a"})
assert not paths_ok()


def modules_ok(row: str, diagnostics: str, modules: object = ALL) -> bool:
    import base64
    content = base64.b64encode(json.dumps({"modules": modules}).encode()).decode()
    payload = {"type": "file", "encoding": "base64", "content": content[:20] + "\n" + content[20:]}
    return subprocess.run(["jq", "-e", "--arg", "row", row, "--arg", "diagnostics", diagnostics, modules_program],
                          input=json.dumps(payload), text=True, capture_output=True).returncode == 0


assert modules_ok("app", "hades2,hades,deadcells")
assert not modules_ok("app", "hades2,hades")
assert not modules_ok("app", "hades,hades2,deadcells")
assert modules_ok("deadcells", "deadcells") and modules_ok("hades2", "hades2")
assert not modules_ok("reference", "reference")
assert not modules_ok("deadcells", "deadcells,hades")
assert not modules_ok("app", "app", modules=["app"])
assert not modules_ok("hades", "hades", modules="hades")

assert "inputs.row == 'hades'" not in child_text and "Modules/hades/" not in child_text
assert "github.ref == 'refs/heads/main'" in child_text
assert "github.actor == 'github-actions[bot]'" in child_text
assert "MGT_PACKAGING_SDK: '27.3'" in child_text
assert "xcodebuild -version | grep -Fx 'Xcode 27.3'" in child_text
# The child never uploads build output; the only artifact in the design is the parent's GO.
assert "upload-artifact" not in child_text
build = step_script(CHILD, "Build and verify planned Apps")
assert "./build.sh --all" in build and '--linked-sdk "$MGT_PACKAGING_SDK" --probe-local-swift-workers' in build
assert child_text.index("run: bash Tools/ci_prerequisites/lua52.sh") < child_text.index("- name: Build and verify planned Apps")
# The parent waits for exactly these names.
workflow = WORKFLOW.read_text(encoding="utf-8")
assert "name: Claim native build\n" in child_text and workflow.count('.name == "Claim native build"') == 2
assert '.name == "Build and verify planned Apps"' in workflow
assert '.name == "Verify Xcode and macOS SDK 27.3"' in workflow
assert '"Native build $ROW for Build 2 run $GITHUB_RUN_ID"' in workflow
assert "run-name: Native build ${{ inputs.row }} for Build 2 run ${{ inputs.parent }}" in child_text
print("build2_local_build_ok")
