"""Independent report-only receipt cases within the existing CI scope test."""

from __future__ import annotations

import json
from pathlib import Path
import os
import shutil
import subprocess

from ci_test_receipt import checkout, job_receipt, scope_receipt

ROOT = Path(__file__).resolve().parents[1]
FIRST = "tests/test_evidence.py"


def _git(root: Path, *args: str) -> None:
    subprocess.run(["git", "-C", root, *args], check=True, capture_output=True)


def _commit(root: Path, message: str) -> None:
    _git(root, "add", "-A")
    _git(root, "-c", "user.name=Fixture", "-c", "user.email=ci@example.invalid", "commit", "-qm", message)


def _reject(action) -> None:
    try:
        action()
    except ValueError:
        return
    raise AssertionError("invalid receipt was accepted")


def check_test_receipts(work: Path) -> None:
    root = work / "checkout"
    for structure in ("tests", "Tools"):
        (root / structure).mkdir(parents=True, exist_ok=True)
    _git(root, "init", "-q")
    for name in ("ci_test_receipt.sh", "ci_test_receipt.py", "run_linux_checks.sh", "run_macos_checks.sh"):
        shutil.copy2(ROOT / "Tools" / name, root / "Tools" / name)
    for name in ("macos_fixture_policy.py", "macos_fixture_worker.py"):
        shutil.copy2(ROOT / "tests" / name, root / "tests" / name)
    (root / "Tools/test_platform.sh").write_text(
        'case " $* " in\n'
        '  *" --native-numeric-coverage "*)\n'
        '    if [ "${RECEIPT_CASE:-}" != no-native ]; then\n'
        f'      printf "%s\\t%s\\t%s\\n" "{FIRST}" receipt.probe receipt_fixture_marker\n'
        '    fi ;;\n'
        f'  *) if [ "${{RECEIPT_CASE:-}}" != empty ]; then printf "%s\\n" "{FIRST}"; fi ;;\n'
        'esac\n'
    )
    (root / "Tools/python_static_checks.py").write_text('print(\'{"sources": []}\')\n')
    (root / "Tools/generate_module_commands.py").write_text("pass\n")
    (root / FIRST).write_text(
        'import os,sys\n'
        'from macos_fixture_policy import launch_fixture\n'
        'assert not os.getenv("MGT_TEST_RECEIPT_DIR"), "nested lane could publish to the outer job"\n'
        'if os.getenv("RECEIPT_CASE") == "fail": raise SystemExit(6)\n'
        'if os.getenv("RECEIPT_CASE") == "missing-marker": del os.environ["MGT_TEST_WATCHDOG_RECEIPT"]\n'
        'result = launch_fixture([sys.executable, "-c", "print(\'receipt_fixture_marker\')"],\n'
        '    journey="receipt.probe", budgets={"receipt.probe": 15}, capture_output=True, text=True,\n'
        '    native_completion="receipt_fixture_marker", wrapper_step="leg-1/2", check=True)\n'
        'assert result.returncode == 0\n'
        'if os.getenv("RECEIPT_CASE") == "dirty":\n'
        '    with open("tracked", "a") as changed: changed.write("dirty")\n'
    )
    (root / "tracked").write_text("original")
    _commit(root, "prepare owned receipt test")
    head, tree = checkout(root).split(":")
    untracked = root / ".build-not-in-source-tree"
    untracked.write_text("local build output")
    assert checkout(root) == f"{head}:{tree}"
    untracked.unlink()

    def run_runner(plat: str, case: str, receipts: Path) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", f"Tools/run_{plat}_checks.sh", "--scope", "core"],
            cwd=root, capture_output=True, text=True, timeout=25,
            env={**os.environ, "GITHUB_ACTIONS": "false",
                 "MGT_TEST_RECEIPT_DIR": str(receipts), "RECEIPT_CASE": case},
        )

    for plat in ("linux", "macos"):
        receipts = work / f"{plat}-passing"
        result = run_runner(plat, "pass", receipts)
        assert result.returncode == 0, result.stdout + result.stderr
        scope = json.loads((receipts / "core.json").read_text())
        assert scope["plan"] == [FIRST]
        assert scope["checkout"] == {
            "commit": head, "tree": tree, "tracked_clean_before": True, "tracked_clean_after": True,
        }
        observed = scope["observe"][0]
        assert observed["test"] == FIRST and observed["started"] is True and observed["result"] == "pass"
        assert [event["phase"] for event in observed["watchdog"]] == ["start", "done"]
        assert observed["watchdog"][1]["native_completion"] == "receipt_fixture_marker"
        assert observed["watchdog"][0]["wrapper_step"] == "leg-1/2"
        assert scope["native_requirements"] == (
            {FIRST: {"journey": "receipt.probe", "completion": "receipt_fixture_marker"}} if plat == "macos" else {}
        )

        empty_dir = work / f"{plat}-empty"
        result = run_runner(plat, "empty", empty_dir)
        assert result.returncode == 0 and "executed 0 of 0 scheduled" in result.stdout and not empty_dir.exists()
        if plat == "macos":
            undeclared = work / "macos-no-native-requirement"
            result = run_runner("macos", "no-native", undeclared)
            assert result.returncode == 0, result.stdout + result.stderr
            undeclared_scope = json.loads((undeclared / "core.json").read_text())
            assert undeclared_scope["plan"] == [FIRST] and undeclared_scope["native_requirements"] == {}
            missing_dir = work / "macos-missing-marker"
            result = run_runner("macos", "missing-marker", missing_dir)
            assert result.returncode == 0 and "native_completion=receipt_fixture_marker" in result.stdout
            assert not missing_dir.exists()

        failed_dir = work / f"{plat}-failed"
        result = run_runner(plat, "fail", failed_dir)
        assert result.returncode == 1 and not failed_dir.exists()
        dirty_dir = work / f"{plat}-dirty"
        result = run_runner(plat, "dirty", dirty_dir)
        assert result.returncode == 0 and not dirty_dir.exists()
        _reject(lambda: checkout(root))
        initially_dirty = work / f"{plat}-initially-dirty"
        result = run_runner(plat, "pass", initially_dirty)
        assert result.returncode == 0 and not initially_dirty.exists()
        _git(root, "restore", "tracked")

    receipts = work / "linux-passing"
    final = work / "receipt.json"
    env = {
        "GITHUB_REPOSITORY": "owner/repo", "GITHUB_REPOSITORY_ID": "1234", "GITHUB_JOB": "checks",
        "GITHUB_WORKFLOW_REF": "owner/repo/.github/workflows/linux-contracts.yml@refs/pull/12/merge",
        "GITHUB_WORKFLOW_SHA": head, "GITHUB_SHA": head, "GITHUB_REF": "refs/pull/12/merge",
        "GITHUB_RUN_ID": "45", "GITHUB_RUN_ATTEMPT": "2", "GITHUB_EVENT_NAME": "pull_request",
        "MGT_RECEIPT_CHECK_RUN_ID": "6789", "MGT_RECEIPT_LANE_NAME": "core",
        "MGT_RECEIPT_PLAN_FULL": "0", "MGT_RECEIPT_PLAN_BASE": "a" * 40,
        "MGT_CI_FULL": "1", "LANE_SCOPES": '["core"]', "MGT_RECEIPT_MATRIX": '[{"name":"core","key":"core","scopes":["core"]}]',
        "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "LANGUAGE": "en",
        "RUNNER_ENVIRONMENT": "github-hosted", "RUNNER_ARCH": "X64", "RUNNER_OS": "Linux",
        "ImageOS": "ubuntu24", "ImageVersion": "image-1", "SECRET": "not recorded",
        "MGT_SWIFT_TEST_JOB_TOOLCHAIN": '{"request":["/tmp/private"],"identity":{"swiftc_version":"Swift 6.3"}}',
    }
    job = job_receipt("linux", receipts, final, env, root)
    assert job["github"]["run_attempt"] == "2" and job["github"]["check_run_id"] == "6789"
    assert job["plan"]["base"] == "a" * 40 and job["plan"]["selected"]["scopes"] == ["core"]
    assert job["plan"]["full"] is False and job["runner"]["test_full"] is True
    assert "not recorded" not in final.read_text() and "/tmp/private" not in final.read_text()
    bad = work / "bad.json"
    for key, value in (
        ("GITHUB_SHA", "b" * 40), ("RUNNER_ENVIRONMENT", "self-hosted"), ("LANE_SCOPES", '["core","fixture_module"]'),
        ("MGT_RECEIPT_MATRIX", "[]"), ("MGT_RECEIPT_PLAN_FULL", "2"),
    ):
        _reject(lambda: job_receipt("linux", receipts, bad, env | {key: value}, root))
        assert not bad.exists()

    cached = receipts / "core.json"
    original = cached.read_text()
    for override in (
        {"checkout": {"commit": head, "tree": "0" * 40}},
        {"observe": []},
        {"plan": [], "observe": []},
        {"observe": [{"test": FIRST, "started": False, "result": "pass", "watchdog": []}]},
    ):
        cached.write_text(json.dumps(json.loads(original) | override))
        _reject(lambda: job_receipt("linux", receipts, bad, env, root))
        assert not bad.exists()
    cached.write_text(original)
    (receipts / "unscheduled.json").write_text(original)
    _reject(lambda: job_receipt("linux", receipts, bad, env, root))

    # A successful terminal exit alone is insufficient if a result row was lost.
    lane = work / "missing-result"
    lane.mkdir()
    for file, content in (("scheduled-tests", FIRST + "\n"), ("receipt-started", FIRST + "\n"), ("test-results", "")):
        (lane / file).write_text(content)
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing", root))
    assert not (work / "missing").exists()
    (lane / "test-results").write_text(f"pass\t{FIRST}\n")
    marker = lane / "markers" / FIRST
    marker.parent.mkdir(parents=True)
    marker.write_text("macos_fixture_watchdog_start journey=probe profile=test budget=1s\n")
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing", root))
    assert not (work / "missing").exists()
