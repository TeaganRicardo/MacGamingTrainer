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
    linked = "Modules/example/worker/ModuleManifestContract.swift"
    pack_inputs = ("workbench.json", "presentation/locale.json", "native/Bridge.h", "data/catalog.json",
                   "runtime/entry.lua", "signing/trainer-entitlements.plist")
    starter = "ContractFixtures/reference_pack/workbench.json"
    files = {
        starter: b"workbench",
        **{f"Modules/example/{path}": b"declaration" for path in pack_inputs},
        contract: b"protocol 6",
        "Modules/example/tests/test_module.py": b"module recipe",
        "Modules/example/tests/fixtures/ModuleJourney.swift": b"module journey",
        "Modules/example/tests/swiftpm-test-contracts.json": b"module graph",
        "Modules/other/tests/swiftpm-test-contracts.json": b"other graph",
        "Modules/other/tests/fixtures/OtherJourney.swift": b"other module journey",
        f"{base}/module.json": b"{}",
        f"{base}/worker/a-1.swift": b"hyphen",
        f"{base}/worker/a/Generated.swift": b"nested",
        f"{base}/worker/main.swift": b"worker binary \0 contents",
        f"{base}/commands.json": b"[]",
        f"{base}/resources/Localization/reference_fixture.en.json": b"locale",
    }
    for name, contents in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)
    (root / linked).parent.mkdir(parents=True)
    (root / linked).symlink_to(root / contract)

    def digest(records):
        data = b"".join(name.encode() + b"\0" + (files[name] + b"\0" if name in files else b"") for name in records)
        return f"scopes={hashlib.sha256(data).hexdigest()[:16]}"

    def key(*scopes):
        return subprocess.check_output([cache_tool, "cache", "macos", json.dumps(scopes)], cwd=root, text=True).strip()

    core, module, mixed = key("core"), key("example"), key("core", "example")
    assert core == digest([
        "core", f"{base}/module.json", f"{base}/worker/a/Generated.swift", f"{base}/worker/a-1.swift",
        f"{base}/worker/main.swift", f"{base}/commands.json",
        f"{base}/resources/Localization/reference_fixture.en.json", starter,
    ]), core
    locale = root / f"{base}/resources/Localization/reference_fixture.en.json"
    prior = locale.read_bytes()
    locale.write_bytes(prior + b" changed")
    assert key("core") != core and key("example") == module
    locale.write_bytes(prior)
    assert key("core") == core
    (root / starter).write_bytes(b"new workbench")
    assert key("core") != core and key("example") == module
    (root / starter).write_bytes(files[starter])
    # An edit to a module's test input, or to a shared source it only links to,
    # must invalidate that module's key and no other.
    for name in ("Modules/example/tests/fixtures/ModuleJourney.swift",
                 "Modules/example/tests/swiftpm-test-contracts.json",
                 "Modules/example/tests/test_module.py", contract, *(f"Modules/example/{path}" for path in pack_inputs)):
        path = root / name
        path.write_bytes(files[name] + b" changed")
        assert key("example") != module, f"{name} missing from its scope cache key"
        assert key("core", "example") != mixed
        assert key("core") == core, f"{name} leaked into an unrelated scope"
        path.write_bytes(files[name])
        assert key("example") == module
        assert key("core", "example") == mixed
    (root / "Modules/other/tests/fixtures/OtherJourney.swift").write_text("unrelated edit")
    (root / "Modules/other/tests/swiftpm-test-contracts.json").write_text("unrelated graph edit")
    assert key("core") == core and key("example") == module

    # Shared Core sources, build inputs and test fixtures reach every macOS key through CORE_INPUTS.
    workflow = (ROOT / ".github/workflows/build2-macos.yml").read_text()
    shared = next(line for line in workflow.splitlines() if "CORE_INPUTS: ${{ hashFiles(" in line)
    for tree in ("Sources/Core/**", "Tools/BuildSupport/**", "tests/fixtures/**", "Tools/manifest_contract.py",
                 "Tools/module_support.py", "Tools/module_inventory.py", "Tools/supported_build.py", "Tools/numeric_control.py"):
        assert f"'{tree}'" in shared, tree

    worker_keys = [line for line in workflow.splitlines() if "key: mgt-swift-tests-v7-" in line]
    assert len(worker_keys) == 2 and worker_keys[0].strip() == worker_keys[1].strip()
    assert "matrix.job.name" not in worker_keys[0]
    assert "outputs.core" in worker_keys[0] and "outputs.scopes" in worker_keys[0]
