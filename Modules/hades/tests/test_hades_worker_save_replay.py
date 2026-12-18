"""Compile one hades offline Swift Save probe and run each corpus in isolation."""

import json
from pathlib import Path
import shutil
import sys
import tempfile
import traceback

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]

from hades_save_deep_details import exercise as deep
from hades_save_workspace_native import exercise as workspace
from hades_worker_save_codec import exercise as codec
from hades_worker_save_progress import exercise as progress
from hades_worker_save_reward import exercise as reward
from macos_fixture_policy import FixtureWorker, launch_fixture
from manifest_contract import GameModuleManifest, HOST_PROTOCOL_VERSION
from swift_test_compiler import compile_swift_test, portable_runtime_core_module


def host_receipts(worker, host, root):
    module = root / "isolated/Modules/hades"
    copies = module / "tests/fixtures"
    copies.mkdir(parents=True)
    src = ROOT / "Modules/hades"
    cases = ("all", "aspects", "backups", "balances", "browse", "interrupted", "mirror", "narrative", "records",
             "relationships", "resource_editor", "runs", "scalar", "scope_native", "wire_errors", "workspace_tails")
    for name in (
        "hades_save.py", "hades_save_evidence.py", "hades_save_host_receipts.py",
        *(f"hades_save_{case}.py" for case in cases),
        "hades_save_all_pages.json.gz",
        *(f"hades_save_{name}_receipts.json.gz" for name in (
            "aspect", "backup", "balance", "browse", "interrupted", "mirror", "narrative", "relationship",
            "resource_editor", "runs", "scalar",
        )),
    ):
        shutil.copy2(src / "tests/fixtures" / name, copies / name)
    for name in ("headless_worker.py", "manifest_contract.py"):
        shutil.copy2(ROOT / "Tools" / name, copies / name)
    (module / "tools").mkdir()
    for name in ("generate_hades_catalog.py", "generate_hades_save_catalog.py"):
        shutil.copy2(src / "tools" / name, module / "tools" / name)
    locale = Path("frontend/Presentation/Localization")
    (module / locale).mkdir(parents=True)
    for language in ("en", "zh-CN"):
        name = f"hades.{language}.json"
        shutil.copy2(src / locale / name, module / locale / name)
    (module / "data").mkdir()
    for name in ("catalog.json", "resource_catalog.json", "save_catalog.json", "world_catalog.json"):
        shutil.copy2(src / "data" / name, module / "data" / name)
    raw = json.loads((src / "module.json").read_bytes())
    raw["saveManagement"]["roots"][0]["path"] = "~/saves"
    declaration = module / "module.json"
    declaration.write_text(json.dumps(raw))
    selected = GameModuleManifest.load(declaration)
    (module / "fixture-hello.json").write_text(json.dumps({
        "hostVersion": HOST_PROTOCOL_VERSION, "moduleVersion": selected.module_protocol_version,
        "gameJSON": json.dumps(selected.public_metadata()),
    }))
    launch_fixture([sys.executable, "-I", "-S", str(copies / "hades_save_host_receipts.py"), str(host),
                    FixtureWorker(str(worker)), str(module)], cwd=root / "isolated",
                   journey="hades.offline_save_host_receipts", provisional=True, check=True)


def main():
    backend, runtime, worker = ROOT / "Sources/Backend", ROOT / "Sources/Core/Runtime", ROOT / "Modules/hades/worker"
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-replay-") as temporary:
        root = Path(temporary)
        host, binary = root / "save-host", root / "save-replay"
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
            backend / "WorkerAdapter.swift", backend / "WorkerSave.swift", backend / "WorkerMain.swift",
            backend / "WorkerRouter.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
            )),
            *sorted((backend / "Save").glob("*.swift")),
            worker / "HadesLuaBrowser.swift", worker / "HadesCatalog.swift",
            *sorted(worker.glob("HadesSave*.swift")),
            fixtures / "SaveDocumentProbe.swift",
            fixtures / "SaveDeepProbe.swift",
            fixtures / "SaveProgressProbe.swift",
            fixtures / "SaveRewardProbe.swift",
            fixtures / "SaveWorkspaceProbe.swift",
            fixtures / "SaveWorkspaceRecoveryProbe.swift",
            fixtures / "SaveReplayMain.swift",
        ])
        compile_swift_test(modules=[portable_runtime_core_module(ROOT)], output=host,
                           harness_sources=[fixtures / "HadesSaveReceiptHost.swift"])
        failures = []
        for case in (progress, reward, codec, deep, workspace):
            try:
                case(binary)
            except Exception:
                traceback.print_exc()
                failures.append(case.__module__)
        try:
            host_receipts(binary, host, root)
        except Exception:
            traceback.print_exc()
            failures.append("host_receipts")
        if failures:
            raise SystemExit("Offline Save replay failed: " + ", ".join(failures))


if __name__ == "__main__":
    main()
