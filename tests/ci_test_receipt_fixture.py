"""Independent report-only receipt cases within the existing CI scope test."""

from __future__ import annotations

import hashlib
import json
import platform
from pathlib import Path
import os
import shutil
import subprocess

from ci_test_receipt import checkout, job_receipt, scope_receipt
from swift_test_toolchain import job_toolchain_snapshot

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
    work.mkdir(parents=True, exist_ok=True)
    evidence = work / "ci-evidence"
    subprocess.run(["bash", str(ROOT / "Tools/CIEvidence/compile.sh"), str(evidence)], check=True)
    assert json.loads(subprocess.check_output([evidence, "toolchain"])) == json.loads(json.dumps(job_toolchain_snapshot()))
    _check_cache_key(work / "cache-fixture", evidence)
    root = work / "checkout"
    for structure in ("tests", "Tools"):
        (root / structure).mkdir(parents=True, exist_ok=True)
    _git(root, "init", "-q")
    for name in ("ci_test_receipt.sh", "ci_test_receipt.py", "run_linux_checks.sh", "run_macos_checks.sh"):
        shutil.copy2(ROOT / "Tools" / name, root / "Tools" / name)
    shutil.copy2(ROOT / "tests" / "macos_fixture_policy.py", root / "tests" / "macos_fixture_policy.py")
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
    (root / "Tools/generate_module_commands.sh").write_text("exit 0\n")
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
    def native(*args, environment=None):
        return subprocess.run([evidence, *args], cwd=root, capture_output=True,
                              env={**os.environ, **(environment or {})}, timeout=15)

    head, tree = checkout(root).split(":")
    assert native("checkout").stdout == f"{head}:{tree}\n".encode()
    untracked = root / ".build-not-in-source-tree"
    untracked.write_text("local build output")
    assert checkout(root) == f"{head}:{tree}"
    untracked.unlink()

    def run_runner(plat: str, case: str, receipts: Path) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["bash", f"Tools/run_{plat}_checks.sh", "--scope", "core"],
            cwd=root, capture_output=True, text=True, timeout=25,
            env={**os.environ, "GITHUB_ACTIONS": "false",
                 "MGT_TEST_RECEIPT_DIR": str(receipts), "RECEIPT_CASE": case, "MGT_CI_EVIDENCE": str(evidence)},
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
        assert native("checkout").returncode == 2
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
        "MGT_RECEIPT_PYTHON": platform.python_version(),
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
    native_final = work / "native-receipt.json"

    def native_job(output, overrides=None):
        return native("job", "linux", receipts, output, environment=env | (overrides or {}))

    result = native_job(native_final)
    assert result.returncode == 0, result.stderr
    assert native_final.read_bytes() == final.read_bytes()
    assert native_job(native_final).returncode == 2 and native_final.read_bytes() == final.read_bytes()

    mac_env = env | {
        "GITHUB_WORKFLOW_REF": "owner/repo/.github/workflows/build2-macos.yml@refs/pull/12/merge",
        "MGT_RECEIPT_MATRIX": '[{"name":"core","scopes":["core"],"shard":"1/1"}]',
        "RUNNER_OS": "macOS", "MGT_RECEIPT_SDK_BUILD": "27A100", "MGT_RECEIPT_XCODE": "Xcode 27.2\nBuild version 18B41",
        "MGT_SWIFT_TEST_JOB_TOOLCHAIN": '{"identity":{"swiftc_version":"Swift 6.3","sdk_version":"27.2"}}',
        "ImageVersion": "runner-\u00e9",
    }
    mac_final, mac_native = work / "mac-oracle.json", work / "mac-native.json"
    job_receipt("macos", work / "macos-passing", mac_final, mac_env, root)
    result = native("job", "macos", work / "macos-passing", mac_native, environment=mac_env)
    assert result.returncode == 0, result.stderr
    assert mac_native.read_bytes() == mac_final.read_bytes()

    bitrise = mac_env | {"RUNNER_ENVIRONMENT": "self-hosted", "MGT_MACOS_RUNNER_LABEL": "mgt-bitrise-mac",
                         "RUNNER_ARCH": "ARM64"}
    b_oracle, b_native = work / "bitrise-oracle.json", work / "bitrise-native.json"
    b_job = job_receipt("macos", work / "macos-passing", b_oracle, bitrise, root)
    assert b_job["runner"]["environment"] == "self-hosted" and b_job["runner"]["pool_label"] == "mgt-bitrise-mac"
    assert b_job["scopes"] == job_receipt("macos", work / "macos-passing", work / "mac-copy", mac_env, root)["scopes"]
    result = native("job", "macos", work / "macos-passing", b_native, environment=bitrise)
    assert result.returncode == 0 and b_native.read_bytes() == b_oracle.read_bytes()
    bad = work / "bad.json"
    for wrong in ({"RUNNER_ARCH": "X64"}, {"RUNNER_OS": "Linux"}, {"MGT_MACOS_RUNNER_LABEL": "xcode-27"}):
        _reject(lambda: job_receipt("macos", work / "macos-passing", bad, bitrise | wrong, root))
        assert native("job", "macos", work / "macos-passing", bad, environment=bitrise | wrong).returncode == 2
    for key, value in (
        ("GITHUB_SHA", "b" * 40), ("RUNNER_ENVIRONMENT", "self-hosted"), ("LANE_SCOPES", '["core","fixture_module"]'),
        ("MGT_RECEIPT_MATRIX", "[]"), ("MGT_RECEIPT_PLAN_FULL", "2"),
    ):
        _reject(lambda: job_receipt("linux", receipts, bad, env | {key: value}, root))
        assert native_job(bad, {key: value}).returncode == 2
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
        assert native_job(bad).returncode == 2
        assert not bad.exists()
    cached.write_text(original)
    (receipts / "unscheduled.json").write_text(original)
    _reject(lambda: job_receipt("linux", receipts, bad, env, root))
    assert native_job(bad).returncode == 2 and not bad.exists()

    # A successful terminal exit alone is insufficient if a result row was lost.
    lane = work / "missing-result"
    lane.mkdir()
    for file, content in (("scheduled-tests", FIRST + "\n"), ("receipt-started", FIRST + "\n"), ("test-results", "")):
        (lane / file).write_text(content)
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing", root))
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing").returncode == 2
    assert not (work / "missing").exists()
    (lane / "test-results").write_text(f"pass\t{FIRST}\n")
    marker = lane / "markers" / FIRST
    marker.parent.mkdir(parents=True)
    marker.write_text("macos_fixture_watchdog_start journey=probe profile=test budget=1s\n")
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing", root))
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "missing").returncode == 2
    assert not (work / "missing").exists()

    marker.write_text(marker.read_text() + "macos_fixture_watchdog_done journey=probe profile=test budget=1s elapsed=0.1s returncode=0\n")
    scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "oracle", root)
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "native").returncode == 0
    assert (work / "native/core.json").read_bytes() == (work / "oracle/core.json").read_bytes()

    regular = marker.with_name("regular-watchdog")
    marker.rename(regular)
    marker.mkdir()
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "bad-watchdog", root))
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "bad-watchdog").returncode == 2
    marker.rmdir()
    os.mkfifo(marker)
    _reject(lambda: scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "bad-watchdog", root))
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "bad-watchdog").returncode == 2
    assert not (work / "bad-watchdog").exists()
    marker.unlink()
    marker.symlink_to(regular)
    scope_receipt("linux", "core", "1/1", f"{head}:{tree}", lane, work / "symlink-oracle", root)
    assert native("scope", "linux", "core", "1/1", f"{head}:{tree}", lane, work / "symlink-native").returncode == 0
    assert (work / "symlink-native/core.json").read_bytes() == (work / "symlink-oracle/core.json").read_bytes()


def _check_cache_key(root: Path, evidence: Path) -> None:
    base = "ContractFixtures/reference_module"
    contract = "Sources/Core/Runtime/ModuleManifestContract.swift"
    shared = "Tools/BuildSupport/ModuleManifestContract.swift"
    files = {
        "Sources/Core/Common.swift": b"core binary \0 contents",
        contract: b"protocol 6",
        shared: b"protocol 6",
        "tests/module_contract_helpers.py": b"helper",
        "tests/test_one.py": b"recipe",
        "tests/fixtures/native/CoreJourney.swift": b"core journey",
        "Modules/example/tests/test_module.py": b"module recipe",
        "Modules/example/tests/fixtures/ModuleJourney.swift": b"module journey",
        "Modules/example/tests/swiftpm-test-contracts.json": b"module graph",
        "Modules/other/tests/swiftpm-test-contracts.json": b"other graph",
        "Modules/other/tests/fixtures/OtherJourney.swift": b"other module journey",
        f"{base}/module.json": b"{}",
        f"{base}/frontend/a-1.swift": b"hyphen",
        f"{base}/frontend/a/Generated.swift": b"nested",
        f"{base}/worker/main.swift": b"worker",
        f"{base}/commands.json": b"[]",
        f"{base}/tests/test_core.py": b"reference-only test recipe",
    }
    for name, contents in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)

    (root / shared).unlink()
    (root / shared).symlink_to(root / contract)

    def digest(records):
        data = b"".join(name.encode() + b"\0" + (files[name] + b"\0" if name in files else b"") for name in records)
        return hashlib.sha256(data).hexdigest()[:16]

    actual = subprocess.check_output([evidence, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines()
    inputs = digest([f"{base}/frontend/a-1.swift", f"{base}/frontend/a/Generated.swift",
                     f"{base}/module.json", "Sources/Core/Common.swift", contract, shared])
    recipes = digest(["tests/fixtures/native/CoreJourney.swift", "tests/module_contract_helpers.py", "tests/test_one.py"])
    assert actual == [f"inputs={inputs}", f"recipes={recipes}"], actual
    # A version-only edit to the canonical Core source must invalidate every
    # consumer of shared build inputs, even through the BuildSupport symlink.
    owner = root / contract
    owner.write_bytes(b"protocol 7")
    changed = subprocess.check_output([evidence, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines()
    assert changed[0] != actual[0] and changed[1] == actual[1]
    owner.write_bytes(files[contract])
    assert subprocess.check_output([evidence, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines() == actual
    actual = subprocess.check_output([evidence, "cache", "macos", '["core"]'], cwd=root, text=True).strip()
    expected = digest(["core", f"{base}/module.json", f"{base}/frontend/a/Generated.swift", f"{base}/frontend/a-1.swift",
                       f"{base}/worker/main.swift", f"{base}/commands.json", f"{base}/tests/test_core.py"])
    assert actual == f"scopes={expected}", actual

    def linux(scope):
        return dict(line.split("=", 1) for line in subprocess.check_output(
            [evidence, "cache", "linux", json.dumps([scope])], cwd=root, text=True).splitlines())

    def macos(scope):
        return subprocess.check_output([evidence, "cache", "macos", json.dumps([scope])], cwd=root, text=True).strip()

    core, module = linux("core"), linux("example")
    assert module["recipes"] == digest([
        "Modules/example/tests/fixtures/ModuleJourney.swift", "Modules/example/tests/swiftpm-test-contracts.json",
        "Modules/example/tests/test_module.py",
        "tests/module_contract_helpers.py",
    ])
    for name, scope in (("tests/fixtures/native/CoreJourney.swift", "core"),
                        ("Modules/example/tests/fixtures/ModuleJourney.swift", "example"),
                        ("Modules/example/tests/swiftpm-test-contracts.json", "example")):
        path = root / name
        unrelated_scope = "example" if scope == "core" else "core"
        before, unrelated = linux(scope), linux(unrelated_scope)
        before_mac, unrelated_mac = macos(scope), macos(unrelated_scope)
        path.write_bytes(files[name] + b" changed")
        changed = linux(scope)
        assert changed["inputs"] == before["inputs"], "fixture change invalidated reusable libraries"
        assert changed["recipes"] != before["recipes"], "native fixture missing from cache key"
        assert linux(unrelated_scope) == unrelated, "fixture leaked into unrelated scope"
        if scope != "core":
            assert macos(scope) != before_mac, "module test input missing from macOS scope cache key"
            assert macos(unrelated_scope) == unrelated_mac, "module test input leaked into unrelated macOS scope"
        path.write_bytes(files[name])
        assert linux(scope) == before and macos(scope) == before_mac
    (root / "Modules/other/tests/fixtures/OtherJourney.swift").write_text("unrelated edit")
    (root / "Modules/other/tests/swiftpm-test-contracts.json").write_text("unrelated graph edit")
    (root / "tests/fixtures/native/README.md").write_text("fixture documentation")
    assert linux("core") == core and linux("example") == module
