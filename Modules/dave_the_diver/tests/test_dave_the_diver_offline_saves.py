"""Exercise Core Save and the snapshot UI model with only synthetic files."""

import sys
import tempfile
from pathlib import Path

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests")]

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation

struct Manifest: Decodable { let saveManagement: SaveManagement }
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let spec = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf:
    URL(fileURLWithPath: CommandLine.arguments[2]))).saveManagement
var running = false
let service = try CoreSaveService(gameID: "dave_the_diver", spec: spec,
    dataDirectory: home.appendingPathComponent("trainer"), home: home,
    provider: DaveTheDiverSaves(), running: { running })

func seed(_ relative: String, _ byte: UInt8) throws -> URL {
    let url = home.appendingPathComponent("Library/Application Support/" + relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([byte]).write(to: url)
    return url
}
let local = "com.nexon.dave/SteamSData/"
let cache = "Steam/userdata/90001/1868140/remote/"
let file = "GameSave_00_GD.sav"
let steam = try seed(cache + file, 1)
// The original provider used Core's default timestamp and no localized metadata.
let legacy = try CoreSaveService(gameID: "dave_the_diver", spec: spec,
    dataDirectory: home.appendingPathComponent("trainer"), home: home, running: { false })
let old = try legacy.backup()
let original = TrainerSaveSnapshot(row: try service.snapshot(old.id).row)!
precondition(original.valid && !original.automaticName && original.displayDetails(for: "en").isEmpty)
precondition(original.displayName(for: "zh-CN") == original.name)
let first = TrainerSaveSnapshot(row: try service.backup().row)!
precondition(first.displayName(for: "zh-CN").hasSuffix(" · Steam 缓存"))
precondition(first.displayDetails(for: "en") == ["Steam cache · 1 file · 1 account folder"])
let main = try seed(local + "90001/" + file, 2)
_ = try seed(local + "90001/GameSave_00_GD_o.sav", 3)
_ = try seed(local + "90002/" + file, 4)
let ignored = try seed(local + "90002/GameSave_00_GD.sav.bak", 5)
let backup = try service.backup()
let view = TrainerSaveSnapshot(row: try service.snapshot(backup.id).row)!
precondition(view.fileCount == 4 && view.automaticName)
precondition(view.displayName(for: "en").hasSuffix(" · Local saves + Steam cache"))
precondition(view.displayDetails(for: "zh-CN") == ["本地存档 · 3 个文件 · 2 个账号目录", "Steam 缓存 · 1 个文件 · 1 个账号目录"])
for language in ["en", "zh-CN"] {
    let text = ([view.displayName(for: language)] + view.displayDetails(for: language)).joined()
    precondition(!text.contains("90001") && !text.contains("90002") && !text.contains(file))
}
let custom = TrainerSaveSnapshot(row: try service.backup(name: "Before dive").row)!
precondition(custom.displayName(for: "zh-CN") == "Before dive")
precondition(custom.displayDetails(for: "en").first == "Local saves · 3 files · 2 account folders")
try FileManager.default.removeItem(at: steam)
try Data([6]).write(to: main)
try Data([7]).write(to: ignored)
running = true
do { _ = try service.restore(backup.id, preserve: true); fatalError("unexpected restore") }
catch let error as SaveFailure { precondition(error.code == "staged_unavailable") }
running = false
let result = try service.restore(backup.id, preserve: true)
let previous = try service.snapshot(result["previousSnapshotId"] as! String)
let checkpoint = TrainerSaveSnapshot(row: previous.row)!
precondition(checkpoint.displayName(for: "en").hasSuffix(" · Local saves"))
precondition(checkpoint.displayDetails(for: "zh-CN").count == 1)
let bytes = try [steam, main, ignored].map { try Data(contentsOf: $0) }
precondition(bytes == [Data([1]), Data([2]), Data([7])])
let reread = TrainerSaveSnapshot(row: try service.snapshot(backup.id).row)!
precondition(reread.displayDetails(for: "zh-CN") == view.displayDetails(for: "zh-CN"))
'''

with tempfile.TemporaryDirectory(prefix="dave-offline-") as scratch:
    folder = Path(scratch)
    harness = folder / "main.swift"
    harness.write_text(HARNESS)
    binary = folder / "OfflineSaves"
    linux = sys.platform == "linux"
    compile_swift_test(
        modules=[],
        output=binary,
        flags=("-I", ROOT / "Native/LinuxWorker") if linux else (),
        harness_sources=[
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Core/Runtime/BackendWire.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            ROOT / "Sources/Core/Save/TrainerSaveTypes.swift",
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            *([ROOT / "Sources/Backend/State/LinuxSHA256.swift"] if linux else []),
            MODULE / "worker/Save/DaveTheDiverSaves.swift",
            harness,
        ],
    )
    launch_fixture(
        [binary, folder / "home", MODULE / "module.json"],
        check=True,
        journey="dave_the_diver.offline_snapshot",
        budgets={"dave_the_diver.offline_snapshot": 20.0},
    )
    print("dave_offline_snapshot_ok")
