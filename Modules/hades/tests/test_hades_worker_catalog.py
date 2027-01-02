# mgt-test: macos
"""Verify the shipping Hades Swift worker catalog, packaging, profiles, storage, and session contracts."""

import json
import os
import platform
import plistlib
import shutil
import struct
import subprocess
from pathlib import Path
import sys
import tempfile
from time import perf_counter

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from fixture_worker_build import build_fixture_worker
from module_support import load_manifest
from build_support_fixture import compile_build_tool
from diagnostics_report_contract import assert_diagnostic_report
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_build import build_probe
from offline_xctest import run_offline_xctest
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_legacy_settings_backup import check_legacy_settings_backup
from hades_worker_session import check_worker_session
from worker_lifecycle_contract import LifecycleScenario, check_worker_lifecycle


def x86_64_uuid(path: Path) -> str:
    data = path.read_bytes()
    magic = struct.unpack_from("<I", data, 0)[0]
    slices = []
    if magic in (0xCAFEBABE, 0xBEBAFECA):
        count = struct.unpack_from(">I", data, 4)[0]
        for i in range(count):
            cputype, _, offset, size, _ = struct.unpack_from(">IIIII", data, 8 + i * 20)
            if cputype == 0x01000007:
                slices.append(offset)
    else:
        slices.append(0)
    for base in slices:
        mh_magic, cputype, _, _, ncmds = struct.unpack_from("<IIIII", data, base)
        if mh_magic != 0xFEEDFACF or cputype != 0x01000007:
            continue
        pos = base + 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", data, pos)
            if cmd == 0x1B:
                raw = data[pos + 8:pos + 24].hex().upper()
                return f"{raw[0:8]}-{raw[8:12]}-{raw[12:16]}-{raw[16:20]}-{raw[20:32]}"
            pos += cmdsize
    raise AssertionError(f"missing x86_64 LC_UUID in {path}")


with tempfile.TemporaryDirectory(prefix="mgt-hades-worker-") as temporary:
    root = Path(temporary)
    binary = root / "worker"
    started = perf_counter()
    build_fixture_worker(ROOT, "hades", binary, optimize=False)
    print(f"mgt_hades_catalog_compile build=shipping-worker wall_seconds={perf_counter() - started:.3f}", flush=True)
    manifest = load_manifest("hades").runtime
    source = root / "main.swift"
    shutil.copyfile(Path(__file__).parent / "fixtures/HadesWorkerCatalog.swift", source)
    host = root / "host"
    started = perf_counter()
    build_probe("hades_worker_catalog", core=True, harness_sources=[source], output=host, cwd=ROOT)
    print(f"mgt_hades_catalog_compile build=host wall_seconds={perf_counter() - started:.3f}", flush=True)

    fixture = root / "module.json"
    for table in (manifest.source_path.parent / "presentation/Localization").glob("*.json"):
        shutil.copyfile(table, root / table.name)
    metadata = json.loads(manifest.source_path.read_text())
    process = "mgt" + root.name[-8:]
    suffix = f"Hades/Game.macOS.app/Contents/MacOS/{process}"
    metadata["targetApplication"].update(processName=process, executablePathSuffix=suffix)
    fixture.write_text(json.dumps(metadata))
    (root / "backend").mkdir()
    (root / "data").mkdir()
    for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
        shutil.copyfile(manifest.source_path.parent / "data" / name, root / "data" / name)
    (root / "backend/symbols.json").write_text(json.dumps({"symbols": {"marker": 1}}))

    def invoke(home, launcher, batch, *, replace_journal=None, worker=binary, module=fixture):
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        extra = [str(replace_journal)] if replace_journal else []
        launch_fixture(
            [str(launcher), FixtureWorker(str(worker)), str(module), str(inputs), str(output), *extra],
            check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
        )
        return json.loads(output.read_text())

    def install_checks(reply):
        checks = {row["id"]: row for row in assert_diagnostic_report(reply)["checks"]}
        build = checks["gameBuild"]
        # An installation that was not found is no failed check.
        assert checks["install"].get("status") == (None if checks["install"]["ok"] else "unknown"), checks["install"]
        return checks["install"]["ok"], build["ok"], build.get("status"), build["detail"]

    unread_build = (False, "unknown", "host.diagnostics.detail.unavailable")

    declared = json.loads(manifest.source_path.read_bytes())

    def stage(directory):
        helper = directory / "worker/hades-worker"
        helper.parent.mkdir(parents=True)
        shutil.copy2(binary, helper)
        for resource in declared["appResources"]:
            destination = directory / resource["destination"]
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(manifest.source_path.parent / resource["source"], destination)
        return helper

    candidate = root / "candidate"
    stage(candidate)
    shutil.copyfile(manifest.source_path, candidate / "module.json")
    moved = candidate.rename(root / "Moved 候选")
    assert not list(moved.rglob("*.py"))
    check_worker_lifecycle(moved / "worker/hades-worker", moved / "module.json", "hades", root,
        LifecycleScenario(directory="Library/Application Support/Supergiant Games/Hades", log_name="Hades.log",
            partial_line="App.Reset Start", remaining_lines="\nLua interface destroyed\nDone with boot load\nMainMenuScreen.sjson\nWorld::Begin()\nend of postLoadTask\n",
            signals=("runtimeReset", "bootReady", "mainMenu", "roomTransitionStarted", "roomLoaded"),
            unfinished_scene=("initialLoading",), ready_lines="Done with boot load\nMainMenuScreen.sjson\n",
            ready_signals=("initialMenu", "bootReady"), stale_scene=("initialMenu",), reset_line="App.Reset Start\n",
            resumed_signals=("bootReady", "mainMenu")))
    for label, worker, module in (
        ("checkout", binary, fixture),
        ("moved-package", moved / "worker/hades-worker", moved / "module.json"),
    ):
        launch_fixture(
            [sys.executable, "-I", "-S", str(Path(__file__).with_name("hades_catalog_contract.py")),
             str(host), FixtureWorker(str(worker)), str(module), label],
            cwd=root, check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
        )

    # Both routes receive the same real compiled Worker. Only a validated
    # sealed schema identity enables declaration reports, not its filename.
    pack = root / "standalone"
    packed_worker = stage(pack)
    source_manifest = manifest.source_path
    # This existing launch fixture remains detached, and never loads these
    # native libraries. The mounted pack test builds/signs their real binaries.
    for library in declared.get("nativeLibraries", []):
        target = pack / "native" / library["filename"]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(b"offline native fixture")
    if declared.get("buildRequirements", {}).get("processTimeWarp"):
        native = pack / "native"
        native.mkdir(exist_ok=True)
        (native / "libMGTTimeWarp.dylib").write_bytes(b"offline native clock fixture")
        shutil.copy2(ROOT / "Native/ProcessTimeWarp/vendor/fishhook/LICENSE", native / "LICENSE.fishhook")
    tool = compile_build_tool(root / "pack-tool")
    subprocess.run([str(tool), "emit-pack-manifest", "--manifest", str(source_manifest),
                    "--pack-dir", str(pack), "--worker", "worker/hades-worker"], cwd=ROOT, check=True)
    renamed = (pack / "pack.json").rename(pack / "verified-standalone.json")
    legacy_renamed = root / "legacy-runtime.json"
    shutil.copy2(fixture, legacy_renamed)
    for name, path, executable, declared_report in (
        ("legacy-source", legacy_renamed, binary, False), ("renamed-sealed", renamed, packed_worker, True),
    ):
        isolated = root / name
        isolated.mkdir()
        reply, report = invoke(isolated, host, [{"id": "observed", "command": "status"}, {"id": "report", "command": "diagnostics"}],
                               worker=executable, module=path)["replies"]
        assert reply["ok"] and ("workbench" in reply["result"]) is declared_report, reply
        assert install_checks(report) == (False, *unread_build), report
    profile = Path(__file__).with_name("hades_worker_profiles.py")
    launch_fixture([sys.executable, "-I", "-S", str(profile), str(host), FixtureWorker(str(binary)), str(fixture)],
                   cwd=root, check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS)
    check_legacy_settings_backup(root, host, invoke)
    storage = Path(__file__).with_name("fixtures") / "hades_storage_contract.py"
    launch_fixture([sys.executable, "-I", "-S", str(storage), str(host), FixtureWorker(str(binary)), str(fixture)],
                   cwd=root, check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS)

    if platform.machine() == "arm64":
        intel, universal = root / "intel", root / "universal"
        subprocess.run(["xcrun", "clang", "-arch", "x86_64", "-x", "c", "-", "-o", str(intel)],
                       input=b"int main(void) { return 1; }", check=True)
        subprocess.run(["xcrun", "lipo", "-create", str(host), str(intel), "-output", str(universal)], check=True)
        host = universal
    uuid = x86_64_uuid(host)
    metadata["supportedBuild"]["uuid"] = uuid
    fixture.write_text(json.dumps(metadata))
    home = root / "selected-install"
    apps = home / "Library/Application Support/Steam/steamapps"
    launcher = apps / "common" / suffix
    launcher.parent.mkdir(parents=True)
    shutil.copy2(host, launcher)
    bundle = launcher.parents[2]
    (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": process}))
    buildinfo = bundle / "Contents/Resources/Content/buildinfo.txt"
    buildinfo.parent.mkdir(parents=True)
    buildinfo.write_text("synthetic-build")
    steam_app_id = metadata["steamAppId"]
    (apps / f"appmanifest_{steam_app_id}.acf").write_text("AppState { buildid \"synthetic\" }")
    (home / "Library/Application Support/Supergiant Games/Hades").mkdir(parents=True)
    observed, advisory, refused = invoke(home, launcher, [
        {"id": "selected", "command": "status"}, {"id": "report", "command": "diagnostics"},
        {"id": "attempt", "command": "connect"},
    ])["replies"]
    assert install_checks(advisory) == (True, False, "warning", "hades.status.releaseMetadataAdvisory"), advisory
    assert observed["result"]["status"] == "disconnected" and observed["result"]["releaseMetadataWarnings"]
    assert refused["error"]["code"] == "operation_failed" and not refused["state"]["connected"]
    assert refused["error"]["presentation"] == "hades.error.directLibraryMissing"
    # A readable different image is a confirmed mismatch. An unreadable one proves nothing.
    diagnose = [{"id": "report", "command": "diagnostics"}]
    other_build = root / "other-build.json"
    other_build.write_text(json.dumps(dict(
        metadata, supportedBuild=dict(metadata["supportedBuild"], uuid="00000000-0000-0000-0000-000000000000"))))
    mismatched, = invoke(home, host, diagnose, module=other_build)["replies"]
    assert install_checks(mismatched) == (True, False, None, "hades.diagnostics.detail.gameBuildMismatch"), mismatched
    unreadable = root / "unreadable-install"
    shutil.copytree(home, unreadable)
    (unreadable / launcher.relative_to(home)).write_bytes(b"not an executable image")
    unread, = invoke(unreadable, host, diagnose)["replies"]
    assert install_checks(unread) == (True, *unread_build), unread
    # Only an effect that stayed unconfirmed needs no restart. The player never reads a command's raw name.
    unknown_outcome = "host.backend.error.targetOutcomeUnknown"
    for outcome, status, detail in (("unconfirmed", "warning", unknown_outcome), ("unknown", None, unknown_outcome),
                                    ("confirmed", None, "hades.error.commandResultConnectionLost")):
        earlier = root / ("recovery-" + outcome)
        marker = earlier / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
        marker.parent.mkdir(parents=True)
        marker.write_text(json.dumps(dict(schemaVersion=5, pid=42, identity="fixture-owner", requests=[
            dict(id="1", method="set_feature", requestId="earlier", outcome=outcome, receipt=None)])))
        reply, = invoke(earlier, host, diagnose)["replies"]
        row, = (check for check in assert_diagnostic_report(reply)["checks"] if check["id"] == "recovery")
        assert (row["ok"], row.get("status"), row["detail"]) == (False, status, detail), row
        assert "detailArguments" not in row, row
    # The emitted standalone declaration uses the same real Worker and a
    # synthetic, uniquely compatible install; never rely on a real game.
    metric_manifest = renamed.with_name("metric-fixture.json")
    metric_metadata = json.loads(renamed.read_bytes())
    metric_metadata["supportedBuild"] = metadata["supportedBuild"]
    metric_metadata["targetApplication"] = metadata["targetApplication"]
    metric_manifest.write_text(json.dumps(metric_metadata))
    detached = invoke(home, host, [{"id": "first", "command": "status"}],
                      module=metric_manifest)["replies"][0]
    detached_controls = detached["result"]["workbench"]["controls"]
    assert detached["result"]["status"] == "not_running"
    assert detached_controls["health"]["preEntry"]["phase"] == "awaitingOwner"
    assert "value" not in detached_controls["health"] and "preEntry" not in detached_controls["rerolls"]
    def reported(home, manifest):
        page = invoke(home, host, [{"id": "closed", "command": "status"}], module=manifest)["replies"][0]["result"]["workbench"]
        return [row["text"] for row in page.get("currentIssues", []) if row["id"] == "unsupportedGame"]

    other_pack = renamed.with_name("other-build-pack.json")
    other_pack.write_text(json.dumps(dict(
        metric_metadata, supportedBuild=dict(metadata["supportedBuild"], uuid="00000000-0000-0000-0000-000000000000"))))
    assert reported(home, metric_manifest) == [] and reported(unreadable, other_pack) == []
    assert reported(home, other_pack) == [{"key": "hades.error.unsupportedBuild", "arguments": ["Steam synthetic"]}]
    check_worker_session(root, launcher, invoke, metric_manifest=metric_manifest)
    print("hades_worker_catalog_ok")


# These assertions exercise the Host's actual declared shortcuts and search.
fixtures = Path(__file__).with_name("fixtures")
os.environ["MGT_HADES_PACK_FIXTURE_ROOT"] = str(ROOT / "Modules/hades")
run_offline_xctest(
    "hades_declared_host_controls", core=True, test_class="HadesHostTests",
    test_sources=[fixtures / "DeclaredHadesWorkbench.swift", fixtures / "HadesHostTests.swift"],
)
