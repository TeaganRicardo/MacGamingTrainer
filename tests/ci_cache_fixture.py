"""Independent cache-key and toolchain cases within the existing CI scope test."""

import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def check_test_cache(work: Path) -> None:
    work.mkdir(parents=True, exist_ok=True)
    cache_tool = work / "ci-cache"
    subprocess.run(["bash", str(ROOT / "Tools/CICache/compile.sh"), str(cache_tool)], check=True)
    _check_toolchain(cache_tool)
    _check_cache_key(work / "cache-fixture", cache_tool)
    _check_shared_tests(work / "shared-cache", cache_tool)


def _check_toolchain(cache_tool: Path) -> None:
    snapshot = json.loads(subprocess.check_output([cache_tool, "toolchain"]))
    swiftc = shutil.which("swiftc")
    context = [os.environ.get(name, "").strip() for name in ("SDKROOT", "DEVELOPER_DIR")]
    assert snapshot["request"] == [swiftc, *context, os.environ["PATH"]], snapshot
    identity = snapshot["identity"]
    assert identity["resolved_swiftc"] == str(Path(swiftc).resolve()), identity
    # The python3 shim can point SDKROOT at the CommandLineTools SDK, which the job does not use.
    requested = "" if context[0].startswith("/Library/Developer/CommandLineTools/") else context[0]
    # Ask with the same reduced environment, so another toolchain setting cannot change the answer.
    selected = {"PATH": os.environ["PATH"], "SDKROOT": requested, "DEVELOPER_DIR": context[1]}
    env = {name: value for name, value in selected.items() if value}

    def ask(*command):
        return subprocess.check_output(command, text=True, stderr=subprocess.STDOUT, env=env).strip()

    assert identity["arch"] == platform.machine() and identity["swiftc_version"] == ask(swiftc, "--version"), identity
    if sys.platform == "darwin":
        sdk = requested or ask("xcrun", "--sdk", "macosx", "--show-sdk-path")
        assert identity["sdk_path"] == sdk, identity
        assert identity["sdk_version"] == ask("xcrun", "--sdk", sdk, "--show-sdk-version"), identity
        assert identity["xcrun_swiftc"] == ask("xcrun", "--find", "swiftc"), identity


def _check_shared_tests(root: Path, cache_tool: Path) -> None:
    inputs = ("tests/fixtures/shared.swift", "tests/SwiftPMPlugins/Plugin/Entry.swift",
              "tests/swift_build.py")
    for name in inputs:
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"original")

    def key(*, valid=True):
        result = subprocess.run([cache_tool, "shared-tests"], cwd=root, text=True, capture_output=True)
        if not valid:
            assert result.returncode != 0 and not result.stdout, result
            return None
        assert result.returncode == 0 and len(result.stdout.strip()) == 16, result
        return result.stdout.strip()

    original = key()
    for name in inputs:
        path = root / name
        path.write_bytes(b"modified")
        assert key() != original, name
        path.write_bytes(b"original")
        assert key() == original
    extra = root / "tests/fixtures/added.bin"
    extra.write_bytes(b"\0binary")
    added = key()
    assert added != original
    extra.chmod(0o755)
    assert key() != added
    extra.unlink()
    assert key() == original

    for name in ("first", "second"):
        (root / name).write_bytes(b"data")
    extra.symlink_to("../../first")
    linked = key()
    assert linked != original
    extra.unlink()
    extra.symlink_to("../../second")
    retargeted = key()
    assert retargeted != linked
    (root / "second").write_bytes(b"edit")
    assert key() != retargeted
    (root / "second").unlink()
    key(valid=False)
    extra.unlink()
    extra.symlink_to(".")
    key(valid=False)
    extra.unlink()
    outside = root.parent / "outside-input"
    outside.write_bytes(b"external")
    extra.symlink_to(outside)
    key(valid=False)
    extra.unlink()
    alias = root / "source"
    alias.mkdir()
    extra.symlink_to("../../source", target_is_directory=True)
    empty = key()
    (alias / "new.bin").write_bytes(b"payload")
    assert key() != empty
    extra.unlink()
    assert key() == original
    (root / inputs[-1]).unlink()
    key(valid=False)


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

    # Common production and shared test inputs both reach every macOS key.
    workflow = (ROOT / ".github/workflows/build2-macos.yml").read_text()
    shared = next(line for line in workflow.splitlines() if "CORE_INPUTS: ${{ hashFiles(" in line)
    for tree in ("Sources/Core/**", "Tools/BuildSupport/**", "Tools/manifest_contract.py",
                 "Tools/module_support.py", "Tools/module_inventory.py", "Tools/supported_build.py", "Tools/native_build_tool.py"):
        assert f"'{tree}'" in shared, tree
    assert 'shared_tests="$("$cache_tool" shared-tests)"' in workflow
    assert 'echo "core=$CORE_INPUTS-$shared_tests" >> "$GITHUB_OUTPUT"' in workflow

    worker_keys = [line for line in workflow.splitlines() if "key: mgt-swift-tests-v7-" in line]
    assert len(worker_keys) == 2 and worker_keys[0].strip() == worker_keys[1].strip()
    assert "matrix.job.name" not in worker_keys[0]
    assert "outputs.core" in worker_keys[0] and "outputs.scopes" in worker_keys[0]
