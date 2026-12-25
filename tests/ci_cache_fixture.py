"""Independent cache-key and toolchain cases within the existing CI scope test."""

import hashlib
import json
from pathlib import Path
import subprocess

from swift_test_toolchain import job_toolchain_snapshot

ROOT = Path(__file__).resolve().parents[1]


def check_test_cache(work: Path) -> None:
    work.mkdir(parents=True, exist_ok=True)
    cache_tool = work / "ci-cache"
    subprocess.run(["bash", str(ROOT / "Tools/CICache/compile.sh"), str(cache_tool)], check=True)
    assert json.loads(subprocess.check_output([cache_tool, "toolchain"])) == json.loads(json.dumps(job_toolchain_snapshot()))
    _check_cache_key(work / "cache-fixture", cache_tool)


def _check_cache_key(root: Path, cache_tool: Path) -> None:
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

    actual = subprocess.check_output([cache_tool, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines()
    inputs = digest([f"{base}/frontend/a-1.swift", f"{base}/frontend/a/Generated.swift",
                     f"{base}/module.json", "Sources/Core/Common.swift", contract, shared])
    recipes = digest(["tests/fixtures/native/CoreJourney.swift", "tests/module_contract_helpers.py", "tests/test_one.py"])
    assert actual == [f"inputs={inputs}", f"recipes={recipes}"], actual
    # A version-only edit to the canonical Core source must invalidate every
    # consumer of shared build inputs, even through the BuildSupport symlink.
    owner = root / contract
    owner.write_bytes(b"protocol 7")
    changed = subprocess.check_output([cache_tool, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines()
    assert changed[0] != actual[0] and changed[1] == actual[1]
    owner.write_bytes(files[contract])
    assert subprocess.check_output([cache_tool, "cache", "linux", '["core"]'], cwd=root, text=True).splitlines() == actual
    actual = subprocess.check_output([cache_tool, "cache", "macos", '["core"]'], cwd=root, text=True).strip()
    expected = digest(["core", f"{base}/module.json", f"{base}/frontend/a/Generated.swift", f"{base}/frontend/a-1.swift",
                       f"{base}/worker/main.swift", f"{base}/commands.json", f"{base}/tests/test_core.py"])
    assert actual == f"scopes={expected}", actual

    def linux(scope):
        return dict(line.split("=", 1) for line in subprocess.check_output(
            [cache_tool, "cache", "linux", json.dumps([scope])], cwd=root, text=True).splitlines())

    def macos(scope):
        return subprocess.check_output([cache_tool, "cache", "macos", json.dumps([scope])], cwd=root, text=True).strip()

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
