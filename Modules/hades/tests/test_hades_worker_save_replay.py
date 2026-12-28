# mgt-test: macos
"""Replay isolated Hades Save corpora and smoke-test shipping Save ingress."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import traceback

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]

from build_swift_worker import build_worker
from hades_save import build_save, sized
from headless_worker import worker_fixture_localization_files, stage_worker_localizations
from hades_save_deep_details import exercise as deep
from hades_save_workspace_native import exercise as workspace
from hades_save_readonly_scope import exercise as readonly_scope
from hades_worker_save_codec import exercise as codec
from hades_worker_save_progress import exercise as progress
from hades_worker_save_reward import exercise as reward
from macos_fixture_policy import FixtureWorker, launch_fixture
from manifest_contract import GameModuleManifest, HOST_PROTOCOL_VERSION
from swift_fixture_layout import portable_runtime_core_module
from swiftpm_offline_fixture import OfflineExecutable, build_offline_executables


def stage_module(root):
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
    # The isolated -I -S Python client reads the same version owner, not a
    # symlink back into the real checkout. The Linux workspace entry exercises
    # this exact staging path too.
    contract = copies / "BuildSupport/ModuleManifestContract.swift"
    contract.parent.mkdir()
    shutil.copy2(ROOT / "Sources/Core/Runtime/ModuleManifestContract.swift", contract)
    (module / "tools").mkdir()
    for name in ("generate_hades_catalog.py", "generate_hades_save_catalog.py"):
        shutil.copy2(src / "tools" / name, module / "tools" / name)
    locale = Path("presentation/Localization")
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
    stage_worker_localizations(declaration, module)
    selected = GameModuleManifest.load(declaration)
    (module / "fixture-hello.json").write_text(json.dumps({
        "hostVersion": HOST_PROTOCOL_VERSION, "moduleVersion": selected.module_protocol_version,
        "gameJSON": json.dumps(selected.public_metadata()),
    }))
    return module


def host_receipts(worker, host, root):
    module = stage_module(root)
    copies = module / "tests/fixtures"
    launch_fixture([sys.executable, "-I", "-S", str(copies / "hades_save_host_receipts.py"), str(host),
                    FixtureWorker(str(worker)), str(module)], cwd=root / "isolated",
                   journey="hades.offline_save_host_receipts", provisional=True, check=True)


def shipping_save_smoke(host, module, root):
    """Exercise the ordinary Save route through the shipping adapter and Host IPC."""
    worker = root / "shipping-save-worker"
    build_worker("hades", worker, optimize=False)
    home = root / "shipping-save-home"
    saves = home / "saves"
    saves.mkdir(parents=True)
    target = {"rootId": "main", "relativePath": "Profile1.sav"}
    original, changed = build_save(70), build_save(113)
    profile = saves / target["relativePath"]
    profile.write_bytes(original)
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile1"))
    unrelated = saves / "Hades.log"
    unrelated.write_bytes(b"not a managed save")

    declaration = module / "shipping-save-module.json"
    metadata = json.loads((module / "module.json").read_bytes())
    # A unique absent target keeps this journey offline even on a Mac running Hades.
    name = root.name.removeprefix("mgt-hades-save-replay-")
    metadata["targetApplication"].update(
        processName=f"mgt-{name}", executablePathSuffix=f"mgt-{name}", bundleIdentifier=""
    )
    declaration.write_text(json.dumps(metadata))

    def request(label, command, **params):
        return {"id": label, "command": command, "params": params}

    def run(*requests):
        inputs, output = home / "requests.json", home / "replies.json"
        inputs.write_text(json.dumps(requests))
        launch_fixture([str(host), FixtureWorker(str(worker)), str(declaration), str(inputs), str(output)],
                       journey="hades.shipping_offline_save", provisional=True, check=True,
                       env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
        replies = json.loads(output.read_bytes())
        assert [reply["id"] for reply in replies] == [item["id"] for item in requests], replies
        return replies

    inventory, opened, page, refused = run(
        request("inventory", "save_editor_inventory"),
        request("open", "save_editor_open", target=target, contract=1),
        request("resources", "save_editor_query", workspaceId="$open", baselineGeneration="$open", domain="resources"),
        request("missing", "save_editor_open", source=dict(target, relativePath="Profile99.sav")),
    )
    assert inventory["result"]["defaultSource"] == target, inventory
    assert opened["ok"] and opened["result"]["source"] == dict(target, kind="currentFile"), opened
    assert {"id": "resources", "title": "Permanent Resources"} in opened["result"]["domains"], opened
    assert page["ok"], page
    darkness = next(row for row in page["result"]["rows"] if row["id"] == "resource:MetaPoints")
    assert darkness["value"] == 70 and type(darkness["value"]) is int and "typedValue" not in darkness, darkness
    assert darkness["domain"] == "resources", darkness
    assert refused["ok"] is False, refused
    assert (refused["error"]["code"], refused["error"]["presentation"]) == (
        "save_editor_invalid", "hades.saveEditor.error.operationFailed"
    ), refused

    backup = request("backup", "core.save.backup")
    backed_up, replay, listing = run(backup, backup, request("list", "core.save.list"))
    assert backed_up["ok"] and backed_up == replay, (backed_up, replay)
    snapshot = backed_up["result"]["operation"]
    assert snapshot["hot"] is False, snapshot
    sid = snapshot["id"]
    assert [row["id"] for row in listing["result"]["snapshots"]] == [sid], listing

    profile.write_bytes(changed)
    extra = saves / "Profile2.sav"
    extra.write_bytes(build_save(2))
    restored, listing = run(request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True),
                            request("list-after-restore", "core.save.list"))
    operation = restored["result"]["operation"]
    assert operation["restored"] and operation["hot"] is False and operation["snapshotId"] == sid, operation
    assert profile.read_bytes() == original and not extra.exists()
    assert unrelated.read_bytes() == b"not a managed save"
    checkpoint = next(row for row in listing["result"]["snapshots"] if row["id"] == operation["previousSnapshotId"])
    checkpoint_root = Path(checkpoint["path"]).resolve()
    assert checkpoint_root.is_relative_to(home.resolve()), checkpoint
    assert (checkpoint_root / "files/main/Profile1.sav").read_bytes() == changed
    print("hades_shipping_offline_save_admission_backup_restore_ok")


def exercise_unbound(binary, root):
    home = root / "unbound-home"
    home.mkdir()
    original = b"untouched"
    path = home / "Profile1.sav"
    path.write_bytes(original)
    manifest = json.loads((ROOT / "Modules/hades/module.json").read_bytes())
    for field in ("saveManagement", "targetApplication"):
        folder = root / f"unbound-{field}"
        folder.mkdir()
        (folder / "module.json").write_text(json.dumps({key: value for key, value in manifest.items() if key != field}))
        subprocess.run([binary, folder, "unbound"], env=dict(os.environ, HOME=str(home)), check=True, timeout=15)
    assert list(home.iterdir()) == [path] and path.read_bytes() == original


def main(*, workspace_only=False):
    # This standalone replay program takes its fixture directory rather than a manifest.
    os.environ["MGT_WORKER_LOCALIZATION_FILES"] = worker_fixture_localization_files(ROOT, "hades")
    backend, runtime, worker = ROOT / "Sources/Backend", ROOT / "Sources/Core/Runtime", ROOT / "Modules/hades/worker"
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-replay-") as temporary:
        root = Path(temporary)
        host, binary = root / "save-host", root / "save-replay"
        linux = sys.platform == "linux"
        flags = ("-I", ROOT / "Native/LinuxWorker", "-I", ROOT / "tests/fixtures/linux_compression",
                 "-Xlinker", "-l:liblz4.so.1") if linux else ()
        replay = OfflineExecutable(binary, flags=flags, sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
            backend / "WorkerAdapter.swift", backend / "WorkerSave.swift", backend / "WorkerMain.swift",
            backend / "WorkerRouter.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "AtomicFilePublication", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall", "WorkerLifecycle",
            )),
            *([backend / "State/LinuxSHA256.swift"] if linux else []),
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            *sorted((backend / "Save").glob("*.swift")),
            worker / "HadesLuaBrowser.swift", worker / "HadesCatalog.swift",
            *sorted(worker.glob("HadesSave*.swift")),
            fixtures / "SaveDocumentProbe.swift",
            fixtures / "SaveDeepProbe.swift",
            fixtures / "SaveProgressProbe.swift",
            fixtures / "SaveReadonlyScopeProbe.swift",
            fixtures / "SaveRewardProbe.swift",
            fixtures / "SaveWorkspaceProbe.swift",
            fixtures / "SaveWorkspaceRecoveryProbe.swift",
            fixtures / "SaveReplayMain.swift",
        ])
        receipt_host = OfflineExecutable(host, [fixtures / "HadesSaveReceiptHost.swift"],
                                         modules=[portable_runtime_core_module(ROOT)])
        build_offline_executables("hades_save_replay", [replay, receipt_host])
        failures = []
        if workspace_only:
            exercise_unbound(binary, root)
        for case in ((workspace,) if workspace_only else (progress, reward, codec, deep, readonly_scope)):
            try:
                case(binary)
            except Exception:
                traceback.print_exc()
                failures.append(case.__module__)
        try:
            if workspace_only:
                host_receipts(binary, host, root)
            elif not linux:
                shipping_save_smoke(host, stage_module(root), root)
        except Exception:
            traceback.print_exc()
            failures.append("host_receipts" if workspace_only else "shipping_save_smoke")
        if failures:
            raise SystemExit("Offline Save replay failed: " + ", ".join(failures))


if __name__ == "__main__":
    main()
