"""Exercise the Swift Host and Worker without the Python adapter or runtime package."""

from pathlib import Path
import os
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]
from build_swift_worker import build_worker  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from package_app import package_app_resources  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture as compile_offline_host  # noqa: E402
from swift_fixture_layout import portable_runtime_core_module  # noqa: E402


def build_offline_fixture(root):
    build_worker("deadcells", root / "worker", optimize=False)
    main = root / "main.swift"
    main.write_text((Path(__file__).with_name("fixtures") / "OfflineContractHost.swift").read_text())
    compile_offline_host("deadcells_worker_offline_contract", modules=[portable_runtime_core_module(ROOT)], harness_sources=[main], output=root / "host")


def check_isolated_contract(products):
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
        for name in ("host", "worker"):
            shutil.copy2(products / name, isolated / name)
        driver = shutil.copy2(Path(__file__).with_name("fixtures") / "offline_contract.py", isolated)
        # The isolated interpreter keeps only fixture-owned staged helpers.
        shutil.copy2(ROOT / "tests/diagnostics_report_contract.py", isolated)
        launch_fixture([sys.executable, "-I", "-S", driver, FixtureWorker(str(isolated / "worker"))],
                       journey="deadcells_swift_offline_contract", provisional=True, cwd=isolated, check=True,
                       env=dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root)))
