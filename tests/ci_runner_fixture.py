"""Exercise the actual check runners without a native toolchain or game data."""

import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import textwrap

ROOT = Path(__file__).resolve().parents[1]


def check_runners(work: Path) -> None:
    tools = work / "Tools"
    tools.mkdir(parents=True)
    probe = work / "tests/test_probe.py"
    probe.parent.mkdir()
    for platform in ("linux", "macos"):
        shutil.copy2(ROOT / "Tools" / f"run_{platform}_checks.sh", tools)
    (tools / "test_platform.sh").write_text(
        '[ "${RUNNER_CASE:-}" != discovery-failed ] || exit 3\n'
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    printf "tests/test_probe.py\\tprobe.test\\tprobe_complete\\n" ;;\n'
        '  *) [ "${RUNNER_CASE:-}" = empty ] || echo tests/test_probe.py ;;\n'
        'esac\n'
    )
    (tools / "python_static_checks.py").write_text('print(\'{"sources": []}\')\n')
    (tools / "generate_module_commands.sh").write_text("exit 0\n")
    probe.write_text(
        'import os\n'
        'from pathlib import Path\n'
        'assert Path(os.environ["HOME"]) == Path(os.environ["TMPDIR"]) / "home"\n'
        'if os.getenv("RUNNER_CASE") == "failed": raise SystemExit(7)\n'
        'if os.getenv("RUNNER_CASE") != "missing-marker":\n'
        '    print("macos_fixture_watchdog_done journey=probe.test profile=test budget=1s "\n'
        '          "elapsed=0.1s returncode=0 native_completion=probe_complete")\n'
    )
    for platform in ("linux", "macos"):
        for case in ("passed", "failed", "empty", "missing-marker", "discovery-failed"):
            result = subprocess.run(
                ["bash", str(tools / f"run_{platform}_checks.sh"), "--scope", "core"],
                capture_output=True, text=True, timeout=15,
                env={**os.environ, "RUNNER_CASE": case, "GITHUB_STEP_SUMMARY": str(work / "summary")},
            )
            expected = 2 if case == "discovery-failed" else int(
                case == "failed" or (platform == "macos" and case == "missing-marker"))
            assert result.returncode == expected, (platform, case, result.stdout, result.stderr)
            if expected == 0:
                assert f"{platform}_checks_ok" in result.stdout
                count = 0 if case == "empty" else 1
                assert f"executed {count} of {count} scheduled" in result.stdout


def check_required_gates() -> None:
    # Each scoped main push owns its own Git range; GitHub's concurrency queue
    # cancels a waiting run sharing the same group even without cancel-in-progress.
    filename = "build2-macos.yml"
    source = (ROOT / ".github/workflows" / filename).read_text()
    assert "\n  schedule:" not in source, filename
    assert "github.event.pull_request.number || format('{0}-{1}', github.event_name, github.run_id)" in source, filename
    assert "cancel-in-progress: ${{ github.event_name == 'pull_request' }}" in source, filename
    full_policy = next(line for line in source.splitlines() if "MGT_CI_FULL:" in line)
    assert "'workflow_dispatch'" in full_policy and "'full-ci'" in full_policy, filename
    assert "options: [full, core-release]" in source and "default: full" in source
    assert "inputs.verification != 'core-release'" in full_policy
    assert "MGT_CI_CORE_RELEASE: ${{ (github.event_name == 'workflow_dispatch' && inputs.verification == 'core-release')" in source
    assert "matrix.job.app && (github.event_name == 'push' || env.MGT_CI_FULL == '1' || env.MGT_CI_CORE_RELEASE == '1')" in source
    assert "name: ${{ matrix.job.name }}" in source

    def run(name, environment):
        step = source.split(f"      - name: {name}\n", 1)[1]
        script = textwrap.dedent(re.split(r"\n(?:  [a-z_-]+:|      - )", step.split("        run: |\n", 1)[1], maxsplit=1)[0])
        return subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
                              env={**os.environ, **environment}, capture_output=True, timeout=10).returncode

    def require(name, baseline, keys):
        assert run(name, baseline) == 0, (name, baseline)
        for key in keys:
            for state in ("", "failure", "cancelled", "pending", "skipped"):
                assert run(name, baseline | {key: state}) != 0, (name, key, state)

    linux = "Require planned checks"
    plan = dict(SCOPE="success", RUN="true", CHECKS="success", SCOPES='["core","alpha"]',
                JOBS='[{"scopes":["core","alpha"]}]')
    require(linux, plan, ("SCOPE", "CHECKS"))
    for invalid in ("", "[]", '[{"scopes":["core"]}]', '[{"scopes":["core","core"]}]'):
        assert run(linux, plan | {"JOBS": invalid}) != 0, invalid
    assert run(linux, plan | dict(RUN="false", SCOPES="[]", JOBS="[]", CHECKS="skipped")) == 0

    mac = "Require every macOS job"
    no_work = dict(SCOPE="success", RUN="false", PREVIEW_PLANNED="false", APP_PLANNED="false",
                   MACOS_SCOPES="[]", PACKS_PLANNED="[]", PACK_BATCHES_PLANNED="[]",
                   COMPATIBILITY_PLANNED="none", MACOS_JOBS_PLANNED="[]", MACOS="skipped")
    assert run(mac, no_work) == 0
    assert run(mac, no_work | {"MACOS": "success"}) != 0
    steps = "Require each selected native step"
    native = dict(PRODUCTS="success", MOUNTS="skipped", COMPATIBILITY_RESULT="skipped", PREVIEW="skipped")
    for selection in ("none", "representative", "all"):
        job = dict(app=True, preview=True, packs=[], scopes=["core"], compatibility=selection,
                   name="Core and shared contracts" if selection == "none" else f"compatibility ({selection})")
        core = no_work | dict(RUN="true", MACOS="success", COMPATIBILITY_PLANNED=selection,
                              APP_PLANNED="true", MACOS_SCOPES='["core"]', PREVIEW_PLANNED="true",
                              MACOS_JOBS_PLANNED=json.dumps([job]))
        require(mac, core, ("SCOPE", "MACOS"))
        for key in core:
            assert run(mac, core | {key: ""}) != 0, key
        for change in (dict(app=False), dict(scopes=[]), dict(scopes=["core", "core"]),
                       dict(preview=False), dict(compatibility="unknown")):
            assert run(mac, core | {"MACOS_JOBS_PLANNED": json.dumps([job | change])}) != 0, change
        outcomes = native | dict(MAC_JOB=json.dumps(job), PREVIEW="success")
        required = ["PRODUCTS", "PREVIEW"]
        if selection != "none":
            required.append("COMPATIBILITY_RESULT")
            outcomes["COMPATIBILITY_RESULT"] = "success"
            assert run(mac, core | {"MACOS_JOBS_PLANNED": json.dumps([job | dict(name="wrong")])}) != 0
        require(steps, outcomes, required)
        assert run(steps, outcomes | {"MOUNTS": "success"}) != 0
    preview = dict(name="Core and shared contracts", scopes=[], packs=[], app=False, preview=True, compatibility="none")
    assert run(mac, no_work | dict(PREVIEW_PLANNED="true", MACOS="success", MACOS_JOBS_PLANNED=json.dumps([preview]))) == 0

    ids = [f"pack{i}" for i in range(100)]
    batches = [{"name": "+".join(ids[i:i+5]), "packs": ids[i:i+5]} for i in range(0, len(ids), 5)]
    jobs = [dict(name="packs (" + b["name"] + ")", packs=b["packs"], scopes=b["packs"],
                 app=False, preview=False, compatibility="none") for b in batches]
    packs = no_work | dict(RUN="true", MACOS="success", PACKS_PLANNED=json.dumps(ids),
                           PACK_BATCHES_PLANNED=json.dumps(batches), MACOS_SCOPES=json.dumps(ids),
                           MACOS_JOBS_PLANNED=json.dumps(jobs))
    require(mac, packs, ("SCOPE", "MACOS"))
    require(steps, native | dict(MAC_JOB=json.dumps(jobs[0]), MOUNTS="success"), ("PRODUCTS", "MOUNTS"))
    assert run(mac, packs | {"RUN": "false"}) != 0
    assert run(mac, packs | {"MACOS_JOBS_PLANNED": json.dumps(jobs[:-1])}) != 0
    for invalid in ([], batches[:-1], batches + [batches[0]], [batches[0] | dict(name="wrong"), *batches[1:]],
                    [dict(name="+".join(ids), packs=ids)]):
        assert run(mac, packs | {"PACK_BATCHES_PLANNED": json.dumps(invalid)}) != 0, invalid
