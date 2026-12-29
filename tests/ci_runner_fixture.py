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
    (work / "tests").mkdir()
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
    (work / "tests/test_probe.py").write_text(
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
    assert "env.MGT_CI_CORE_RELEASE == '1'" in source.split("  app:\n", 1)[1].split("  packs:\n", 1)[0]
    assert "name: compatibility (${{ needs.scope.outputs.compatibility }})" in source

    def run(workflow, name, environment):
        source = (ROOT / ".github/workflows" / workflow).read_text()
        step = source.split(f"      - name: {name}\n", 1)[1]
        script = textwrap.dedent(re.split(r"\n  [a-z_-]+:\n", step.split("        run: |\n", 1)[1], maxsplit=1)[0])
        return subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
                              env={**os.environ, **environment}, capture_output=True, timeout=10).returncode

    linux = {"SCOPE": "success", "RUN": "true", "CHECKS": "success"}
    mac = {
        "SCOPE": "success", "RUN": "true", "APP_PLANNED": "true", "PREVIEW_PLANNED": "false", "PREVIEW": "skipped",
        "APP": "success", "TESTS": "success", "PACKS": "skipped", "PACKS_PLANNED": "[]",
        "MACOS_JOBS_PLANNED": '[{"name":"core"}]',
        "COMPATIBILITY_PLANNED": "none", "COMPATIBILITY": "skipped",
        "PACK_BATCHES_PLANNED": "[]",
    }
    cases = (
        ("build2-macos.yml", "Require planned checks", linux, ("SCOPE", "CHECKS")),
        ("build2-macos.yml", "Require every macOS job", mac, ("SCOPE", "APP", "TESTS")),
    )
    for workflow, name, baseline, required in cases:
        assert run(workflow, name, baseline) == 0
        for key in required:
            for state in ("", "failure", "cancelled", "pending", "skipped"):
                assert run(workflow, name, baseline | {key: state}) != 0, (workflow, key, state)
    assert run("build2-macos.yml", "Require planned checks", linux | {"RUN": "false", "CHECKS": "skipped"}) == 0
    docs = mac | {"RUN": "false", "APP_PLANNED": "false", "APP": "skipped", "TESTS": "skipped",
                  "MACOS_JOBS_PLANNED": "[]"}
    assert run("build2-macos.yml", "Require every macOS job", docs) == 0
    preview = docs | {"PREVIEW_PLANNED": "true", "PREVIEW": "success"}
    assert run(filename, "Require every macOS job", preview) == 0
    for state in ("", "failure", "cancelled", "pending", "skipped"):
        assert run(filename, "Require every macOS job", preview | {"PREVIEW": state}) != 0
    assert run(filename, "Require every macOS job", docs | {"PREVIEW": "success"}) != 0
    pack = docs | {"RUN": "true", "PACKS_PLANNED": '["fixture"]', "PACKS": "success",
                   "PACK_BATCHES_PLANNED": '[{"name":"fixture","packs":["fixture"]}]'}
    assert run("build2-macos.yml", "Require every macOS job", pack) == 0
    for state in ("", "failure", "cancelled", "pending", "skipped"):
        assert run("build2-macos.yml", "Require every macOS job", pack | {"PACKS": state}) != 0
    assert run("build2-macos.yml", "Require every macOS job", mac | {"PACKS": "success"}) != 0
    assert run("build2-macos.yml", "Require every macOS job", pack | {"RUN": "false"}) != 0
    for selection in ("representative", "all"):
        compatibility = docs | {"RUN": "true", "COMPATIBILITY_PLANNED": selection, "COMPATIBILITY": "success"}
        assert run("build2-macos.yml", "Require every macOS job", compatibility) == 0
        assert run("build2-macos.yml", "Require every macOS job", pack | {
            "COMPATIBILITY_PLANNED": selection, "COMPATIBILITY": "success"}) == 0
        for state in ("", "failure", "cancelled", "pending", "skipped"):
            assert run("build2-macos.yml", "Require every macOS job", compatibility | {"COMPATIBILITY": state}) != 0
        assert run("build2-macos.yml", "Require every macOS job", compatibility | {"RUN": "false"}) != 0
    assert run("build2-macos.yml", "Require every macOS job", docs | {"COMPATIBILITY": "success"}) != 0
    assert run("build2-macos.yml", "Require every macOS job", mac | {"COMPATIBILITY_PLANNED": "unknown"}) != 0
    two_batches = pack | {"PACKS_PLANNED": '["alpha","beta"]',
                          "PACK_BATCHES_PLANNED": '[{"name":"alpha","packs":["alpha"]},{"name":"beta","packs":["beta"]}]'}
    assert run("build2-macos.yml", "Require every macOS job", two_batches) == 0
    for batches in ("[]", '[{"name":"alpha","packs":["alpha"]}]',
                    '[{"name":"alpha","packs":["alpha"]},{"name":"alpha","packs":["alpha"]}]',
                    '[{"name":"wrong","packs":["alpha","beta"]}]'):
        assert run("build2-macos.yml", "Require every macOS job", two_batches | {"PACK_BATCHES_PLANNED": batches}) != 0
    hundred = [f"pack{i}" for i in range(100)]
    batches = [{"name": "+".join(hundred[i:i+5]), "packs": hundred[i:i+5]} for i in range(0, 100, 5)]
    hundred_plan = pack | {"PACKS_PLANNED": json.dumps(hundred), "PACK_BATCHES_PLANNED": json.dumps(batches)}
    assert run("build2-macos.yml", "Require every macOS job", hundred_plan) == 0
    oversized = [{"name": "+".join(hundred), "packs": hundred}]
    assert run("build2-macos.yml", "Require every macOS job",
               hundred_plan | {"PACK_BATCHES_PLANNED": json.dumps(oversized)}) != 0
    for key in ("RUN", "PREVIEW_PLANNED", "APP_PLANNED", "PACKS_PLANNED", "PACK_BATCHES_PLANNED", "MACOS_JOBS_PLANNED", "COMPATIBILITY_PLANNED"):
        assert run("build2-macos.yml", "Require every macOS job", mac | {key: ""}) != 0, key
