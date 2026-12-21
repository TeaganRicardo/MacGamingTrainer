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

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from build_swift_worker import build_worker
from module_support import load_manifest
from package_app import stage_runtime
from product_support import load_selection
from macos_fixture_policy import FixtureWorker, launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import main_actor_entrypoint, portable_runtime_core_module
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_legacy_settings_backup import check_legacy_settings_backup
from hades_worker_session import check_worker_session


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
    build_worker("hades", binary, optimize=False)
    print(f"mgt_hades_catalog_compile build=shipping-worker wall_seconds={perf_counter() - started:.3f}", flush=True)
    manifest = load_manifest("hades").runtime
    source = root / "main.swift"
    source.write_text("import Foundation\n" + main_actor_entrypoint(r"""
    let args = CommandLine.arguments
    if args.count == 1 {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        return
    }
    let requests = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [[String: Any]]
    let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])
    var replies = [[String: Any]]()
    var exited = false
    try process.start(scriptURL: URL(fileURLWithPath: args[2]), gameID: "hades",
                      onMessage: { replies.append($0) }, onProtocolError: { fatalError($0) },
                      onStderr: { fputs($0, stderr) }, onTermination: { _ in exited = true })
    let deadline = Date().addingTimeInterval(15)
    for (index, original) in requests.enumerated() {
        var request = original
        let step = request["id"] as? String
        if step == "refresh-diagnose" || step == "changed-receipt" {
            while replies.count < index && !exited && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            precondition(replies.count == index)
            if step == "changed-receipt" {
                let path = URL(fileURLWithPath: args[5])
                try Data(contentsOf: path.appendingPathExtension("next")).write(to: path, options: .atomic)
            } else {
                let contents = URL(fileURLWithPath: args[0]).deletingLastPathComponent().deletingLastPathComponent()
                try Data("changed-build".utf8).write(to: contents.appendingPathComponent("Resources/Content/buildinfo.txt"))
            }
        }
        if var params = request["params"] as? [String: Any] {
            for field in ["workspaceId", "baselineGeneration", "parentId", "entryId", "confirmationId"] {
                guard let raw = params[field] as? String, raw.hasPrefix("$") || raw.hasPrefix("p:$") else { continue }
                let marker = raw.hasPrefix("$") ? raw : String(raw.split(separator: ":")[1])
                let label = String(marker.dropFirst())
                func receipt() -> [String: Any]? {
                    replies.first { $0["id"] as? String == label }?["result"] as? [String: Any]
                }
                while receipt() == nil && !exited && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.005))
                }
                let key = field == "parentId" || field == "entryId" ? "baselineGeneration" : field
                guard let value = receipt()?[key] as? String else { fatalError("Missing receipt: \(label)") }
                params[field] = raw.replacingOccurrences(of: marker, with: value)
            }
            request["params"] = params
        }
        process.send(request) { error in precondition(error == nil) }
    }
    while replies.count < requests.count && !exited && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    precondition(replies.count == requests.count, "Missing worker reply")
    process.stop()
    while !exited && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    precondition(exited)
    let result: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "replies": replies]
    try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: args[4]))
    """))
    host = root / "host"
    started = perf_counter()
    build_offline_fixture("hades_worker_catalog", modules=[portable_runtime_core_module(ROOT)], harness_sources=[source], output=host, cwd=ROOT)
    print(f"mgt_hades_catalog_compile build=host wall_seconds={perf_counter() - started:.3f}", flush=True)

    fixture = root / "module.json"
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

    candidate = load_selection("hades", swift_worker="hades")
    app = root / "candidate.app"
    stage_runtime(candidate.normalized(), ROOT, app / "Contents/Resources")
    helper = app / "Contents/Helpers/hades-worker"
    helper.parent.mkdir()
    shutil.copy2(binary, helper)
    moved = app.rename(root / "Moved 候选.app")
    packaged = moved / "Contents/Resources"
    assert not (packaged / "Python").exists() and not (packaged / "Backend").exists()
    assert not list(packaged.rglob("*.py"))
    for label, worker, module in (
        ("checkout", binary, fixture),
        ("moved-package", moved / "Contents/Helpers/hades-worker", packaged / "Modules/hades/module.json"),
    ):
        launch_fixture(
            [sys.executable, "-I", "-S", str(Path(__file__).with_name("hades_catalog_contract.py")),
             str(host), FixtureWorker(str(worker)), str(module), label],
            cwd=root, check=True, journey="hades.worker_catalog", budgets=JOURNEY_BUDGETS,
        )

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
    observed, refused = invoke(home, launcher, [
        {"id": "selected", "command": "status"}, {"id": "attempt", "command": "connect"},
    ])["replies"]
    assert observed["result"]["status"] == "disconnected" and observed["result"]["releaseMetadataWarnings"]
    assert refused["error"]["code"] == "operation_failed" and not refused["state"]["connected"]
    assert refused["error"]["presentation"] == "hades.error.directLibraryMissing"
    check_worker_session(root, launcher, invoke, metadata["steamAppId"])
    print("hades_worker_catalog_ok")
