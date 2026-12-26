"""Exercise the actual check runners without a native toolchain or game data."""

import os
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
    def run(workflow, name, environment):
        source = (ROOT / ".github/workflows" / workflow).read_text()
        step = source.split(f"      - name: {name}\n", 1)[1]
        script = textwrap.dedent(step.split("        run: |\n", 1)[1])
        return subprocess.run(["bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script],
                              env={**os.environ, **environment}, capture_output=True, timeout=10).returncode

    linux = {"SCOPE": "success", "RUN": "true", "CHECKS": "success"}
    mac = {
        "SCOPE": "success", "RUN": "true", "APP_PLANNED": "true",
        "APP": "success", "DIAGNOSTICS": "skipped", "TESTS": "success", "PACKS": "skipped", "PACKS_PLANNED": "[]",
        "DIAGNOSTICS_PLANNED": '["fixture"]', "MACOS_JOBS_PLANNED": '[{"name":"core"}]',
    }
    cases = (
        ("linux-contracts.yml", "Require planned checks", linux, ("SCOPE", "CHECKS")),
        ("build2-macos.yml", "Require every macOS job", mac, ("SCOPE", "APP", "TESTS")),
    )
    for workflow, name, baseline, required in cases:
        assert run(workflow, name, baseline) == 0
        for key in required:
            for state in ("", "failure", "cancelled", "pending", "skipped"):
                assert run(workflow, name, baseline | {key: state}) != 0, (workflow, key, state)
    assert run("linux-contracts.yml", "Require planned checks", linux | {"RUN": "false", "CHECKS": "skipped"}) == 0
    docs = mac | {"RUN": "false", "APP_PLANNED": "false", "APP": "skipped", "TESTS": "skipped",
                  "DIAGNOSTICS_PLANNED": "[]", "MACOS_JOBS_PLANNED": "[]"}
    assert run("build2-macos.yml", "Require every macOS job", docs) == 0
    diagnostics = docs | {"RUN": "true", "DIAGNOSTICS_PLANNED": '["fixture"]', "DIAGNOSTICS": "success"}
    assert run("build2-macos.yml", "Require every macOS job", diagnostics) == 0
    for state in ("", "failure", "cancelled", "pending", "skipped"):
        assert run("build2-macos.yml", "Require every macOS job", diagnostics | {"DIAGNOSTICS": state}) != 0
    pack = docs | {"RUN": "true", "PACKS_PLANNED": '["fixture"]', "PACKS": "success"}
    assert run("build2-macos.yml", "Require every macOS job", pack) == 0
    for state in ("", "failure", "cancelled", "pending", "skipped"):
        assert run("build2-macos.yml", "Require every macOS job", pack | {"PACKS": state}) != 0
    assert run("build2-macos.yml", "Require every macOS job", mac | {"PACKS": "success"}) != 0
    assert run("build2-macos.yml", "Require every macOS job", pack | {"RUN": "false"}) != 0
    for key in ("RUN", "APP_PLANNED", "DIAGNOSTICS_PLANNED", "PACKS_PLANNED", "MACOS_JOBS_PLANNED"):
        assert run("build2-macos.yml", "Require every macOS job", mac | {key: ""}) != 0, key
