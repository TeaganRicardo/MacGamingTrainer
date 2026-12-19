"""Verify Hades Save membership, naming, hot backup and restore in Swift."""

import sys
import tempfile
from pathlib import Path

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS), str(TESTS / "fixtures")]
from hades_save_provider_contract import CREATED, MARKERS, NAMES, seed_backup
from macos_fixture_policy import launch_fixture
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_save_codec import verify_oracle
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let names = CommandLine.arguments.dropFirst(4)
let cases = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
var results = [[String: Any]]()
for path in cases {
    let home = root.appendingPathComponent(path)
    let files = names.map {
        SaveFile(key: SaveKey(rootID: "main", relativePath: $0), url: home.appendingPathComponent($0))
    }
    let provider: any SaveProvider = HadesSaveProvider()
    let snapshot = try provider.describeSnapshot(files: files, createdAt: CommandLine.arguments[2])
    results.append(["snapshot": snapshot as Any, "editor": HadesSaveProvider.editorFiles(files),
                    "members": try provider.resolve(roots: ["main": home], declared: files).map(\.relativePath)])
}
struct Manifest: Decodable { let saveManagement: SaveManagement }
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf:
    URL(fileURLWithPath: CommandLine.arguments[3])))
let home = root.deletingLastPathComponent().appendingPathComponent("home")
let spec = manifest.saveManagement
var running = false
let service = try CoreSaveService(gameID: "hades", spec: spec, dataDirectory: home.appendingPathComponent("trainer"),
                                  home: home, provider: HadesSaveProvider(), running: { running })
let members = try service.resolve()
let original = try service.backup()
let initial = try service.listState()["snapshots"] as! [SaveObject]
for member in members where member.key.relativePath != "activeProfile" {
    try Data(("changed:" + member.key.relativePath).utf8).write(to: member.url)
}
running = true
let live = try service.backup()
let restore = try service.manage("core.save.restore", params: ["snapshotId": original.id])
let operation = restore["operation"] as! SaveObject
let previous = try service.snapshot(operation["previousSnapshotId"] as! String)
let backup: SaveObject = [
    "members": members.map(\.key.relativePath), "original": original.row,
    "initial": initial, "live": live.row, "restore": operation,
    "pending": restore["pendingRestore"] as Any, "previous": previous.row,
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["markers": results, "backup": backup]))
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    slots = root / "cases"
    harness, binary = root / "main.swift", root / "provider"
    harness.write_text(HARNESS)
    linux = sys.platform == "linux"
    compile_swift_test(modules=[], flags=("-I", ROOT / "Native/LinuxWorker") if linux else (), output=binary, harness_sources=[
        ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Backend/State/BackendFiles.swift",
        ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
        *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
        *([ROOT / "Sources/Backend/State/LinuxSHA256.swift"] if linux else []),
        ROOT / "Modules/hades/worker/HadesSaveProvider.swift", harness,
    ])
    for index, marker in enumerate(MARKERS):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
    manifest = ROOT / "Modules/hades/module.json"
    seed_backup(root, manifest)
    result = launch_fixture([binary, slots, CREATED, manifest, *NAMES], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    verify_oracle("provider", root, result.stdout)
