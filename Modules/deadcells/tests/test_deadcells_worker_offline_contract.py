# mgt-test: macos
"""Exercise the Swift Host and Worker without the Python adapter or runtime package."""

from pathlib import Path
import json
import os
import subprocess
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from build_swift_worker import build_worker  # noqa: E402
from build_support_fixture import compile_build_tool  # noqa: E402
from deadcells_save_vectors import scalar_slot, check_scalar_edit  # noqa: E402
from fixtures.offline_contract import pak  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from package_app import package_app_resources  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture as compile_offline_host  # noqa: E402
from swift_fixture_layout import portable_runtime_core_module, SwiftModule, SWIFT_CORE_MODULE  # noqa: E402


def build_offline_fixture(root):
    build_worker("deadcells", root / "worker", optimize=False)
    main = root / "main.swift"
    main.write_text((Path(__file__).with_name("fixtures") / "OfflineContractHost.swift").read_text())
    compile_offline_host("deadcells_worker_offline_contract", modules=[portable_runtime_core_module(ROOT)], harness_sources=[main], output=root / "host")


def check_production_pack(root):
    """Build the real signed Mac pack and mount it in the unchanged Core-only host."""
    home = root / "pack-home"
    install = home / "Library/Application Support/MacGamingTrainer/Modules/deadcells.pack"
    install.parent.mkdir(parents=True)
    tool = compile_build_tool(root / "mgt-build-tool")
    built = subprocess.run([str(tool), "build-pack", "--module-dir", str(ROOT / "Modules/deadcells"),
                            "--output", str(install)], cwd=ROOT, check=True, capture_output=True, text=True)
    assert json.loads(built.stdout)["id"] == "deadcells", built.stdout
    verified = subprocess.run([str(tool), "verify-pack", str(install)], cwd=ROOT, check=True, capture_output=True, text=True)
    assert json.loads(verified.stdout)["id"] == "deadcells"
    manifest = json.loads((install / "pack.json").read_bytes())
    assert manifest["capabilities"]["workbench"] == "workbench.json"
    assert "native/libMGTDeadCellsCommandMailbox.dylib" in manifest["capabilities"]["residentResources"]
    for rel in (manifest["worker"]["path"], "native/libMGTDeadCellsCommandMailbox.dylib"):
        subprocess.run(["codesign", "--verify", "--strict", "--all-architectures", str(install / rel)], check=True)
    save = home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/user_0.dat"
    save.parent.mkdir(parents=True)
    save.write_bytes(scalar_slot(42))
    source = root / "pack-input.pak"
    source.write_bytes(pak(json.dumps({"sheets": [{"name": "hero", "lines": [{"props": {"heroLife": 100}}]}]}).encode(), 0))
    destination = root / "pack-export"
    destination.mkdir()
    harness = root / "DeadCellsPackJourney"
    core = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)
    compile_offline_host("deadcells_pack_core_only", modules=[core], support_flags=("-parse-as-library", "-swift-version", "5"),
                         harness_sources=[Path(__file__).with_name("fixtures") / "DeadCellsPackJourney.swift",
                                          ROOT / "tests/fixtures/swift/NativeAccessibility.swift", ROOT / "tests/fixtures/swift/InMemoryDefaults.swift"],
                         output=harness, cwd=ROOT)
    env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
    env.pop("MGT_MODULE_RESOURCES_ROOT", None)
    run = subprocess.run([str(harness), str(home), str(source), str(destination)], cwd=root, env=env,
                         check=True, capture_output=True, text=True, timeout=120)
    assert "deadcells_production_pack_journey_ok" in run.stdout, run.stdout + run.stderr
    check_scalar_edit(save.read_bytes())
    print("deadcells_production_pack_journey_ok")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-contract-") as temporary:
        root = Path(temporary)
        module = ROOT / "Modules/deadcells"
        # Stage only declared app resources, not the fallback runtime package.
        package_app_resources(module / "module.json", module, root / "resources")
        isolated = root / "isolated"
        shutil.copytree(root / "resources/data", isolated / "data")
        for locale in ("deadcells.en.json", "deadcells.zh-CN.json"):
            shutil.copy2(root / "resources" / locale, isolated / locale)
        shutil.copyfile(module / "module.json", isolated / "module.json")
        build_offline_fixture(root)
        for name in ("host", "worker"):
            shutil.copy2(root / name, isolated / name)
        driver = shutil.copy2(Path(__file__).with_name("fixtures") / "offline_contract.py", isolated)
        # The isolated interpreter keeps only fixture-owned staged helpers.
        shutil.copy2(ROOT / "tests/diagnostics_report_contract.py", isolated)
        launch_fixture([sys.executable, "-I", "-S", driver, FixtureWorker(str(isolated / "worker"))],
                       journey="deadcells_swift_offline_contract", provisional=True, cwd=isolated, check=True)

        check_production_pack(root)
