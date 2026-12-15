"""Exercise Hades II source failures and explicit target selection, without a game or App."""

import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import zlib

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path.insert(0, str(ROOT / "tests"))
from hades2_raw_corpus import header, original  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

HARNESS = r'''
import Foundation

enum WorkerConfiguration {
    static let manifestURL = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("module.json")
}

let home = WorkerConfiguration.manifestURL.deletingLastPathComponent()
let saves = home.appendingPathComponent("saves")
let manifest = try BackendFiles.json(Data(contentsOf: home.appendingPathComponent("module.json")))
let spec = try JSONDecoder().decode(SaveManagement.self,
    from: JSONSerialization.data(withJSONObject: manifest["saveManagement"]!))
let installation = Hades2Installation.missing
let dataDirectory = home.appendingPathComponent("trainer")
let service = try CoreSaveService(gameID: "hades2", spec: spec, dataDirectory: dataDirectory,
    home: home, provider: installation.provider, running: { false })
let codec = Hades2SaveCodec(installation: installation, manifest: manifest)
let editor = CoreSaveEditor(service: service, codec: codec)

func key(_ name: String) -> [String: String] { ["rootId": "main", "relativePath": name] }
func names(_ inventory: SaveObject, _ side: String) -> Set<String> {
    Set((inventory[side] as! [SaveObject]).map { $0["relativePath"] as! String })
}
func run(_ operation: String, _ params: SaveObject = [:]) throws -> SaveObject {
    defer { codec.finishRequest() }
    return try editor.dispatch("save_editor_" + operation, params: params)
}
func expect(_ code: String, _ label: String, _ operation: () throws -> SaveObject) throws {
    do {
        _ = try operation()
        fatalError("Expected refusal \(code)")
    } catch let error as SaveFailure {
        precondition(error.code == code && error.presentation == label, "\(error.code) \(error.presentation): \(error)")
    }
}
let manager = FileManager.default
func contents() throws -> [String: Data] {
    try Dictionary(uniqueKeysWithValues: manager.contentsOfDirectory(atPath: saves.path).map {
        ($0, try Data(contentsOf: saves.appendingPathComponent($0)))
    })
}
let baseline = try contents()
let initial = try run("inventory")
precondition(names(initial, "sources") == ["Profile1.sav", "Profile1_Temp.sav"])
precondition(names(initial, "targets").contains("Profile2.sav"))
precondition(!names(initial, "targets").contains("Profile99.sav"))
precondition(initial["defaultSource"] is NSNull, "a corrupt source was offered as the default")

let prefix = "hades2.saveEditor.error."
for (file, code, label) in [("Profile99.sav", "save_not_found", "sourceMissing"),
                            ("Profile2.sav", "save_checksum_mismatch", "checksumMismatch"),
                            ("Profile3.sav", "save_unsupported_format", "unsupportedVersion"),
                            ("Profile4.sav", "save_invalid_format", "invalidFormat")] {
    try expect(code, prefix + label) { try run("open", ["source": key(file)]) }
}
try expect("save_checksum_mismatch", prefix + "checksumMismatch") { try run("open") }

let opened = try run("open", ["source": key("Profile1.sav")])
precondition(opened["target"] is NSNull)
let workspace = opened.filter { ["workspaceId", "baselineGeneration"].contains($0.key) }
let target = key("Profile2.sav")
let selected = try run("target", workspace.merging(["target": target]) { _, new in new })
precondition(selected["target"] as? [String: String] == target)
precondition((selected["review"] as! SaveObject)["count"] as? Int == 0)
try expect("invalid_request", "host.backend.error.invalidRequest") { try run("apply", workspace) }
let after = try contents()
precondition(after == baseline, "open, target selection or empty Apply changed disk contents")
precondition(!manager.fileExists(atPath: dataDirectory.path), "editor created data storage without a write")

// A backup can be byte-verified while a member is still not a valid editor source.
let backup = try service.backup(name: "Fixture")
let backupInventory = try run("inventory", ["snapshotId": backup.id])
precondition(names(backupInventory, "sources") == names(initial, "sources"))
try expect("save_checksum_mismatch", prefix + "checksumMismatch") {
    try run("open", ["snapshotId": backup.id, "source": key("Profile2.sav")])
}
let fromBackup = try run("open", ["snapshotId": backup.id, "source": key("Profile1.sav")])
precondition(fromBackup["target"] is NSNull)

// The normal marker-based checkpoint precedence does not change.
try Data("SGB1\u{8}\0\0\0Profile1".utf8).write(to: saves.appendingPathComponent("activeProfile"))
let valid = try run("inventory")
precondition(valid["defaultSource"] as? [String: String] == key("Profile1_Temp.sav"))
print("hades2_save_source_classification_and_explicit_target_ok")
'''


def checked(body):
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-selection-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = "~/saves"
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        valid = original(18)
        past_header = 8 + len(header(18))
        files = {
            "Profile1.sav": valid,
            "Profile1_Temp.sav": original(17),
            "Profile1.v.sav": b"marker",
            "Profile2.sav": valid[:-1] + bytes((valid[-1] ^ 1,)),
            "Profile3.sav": checked(struct.pack("<H", 19) + valid[10:]),
            "Profile4.sav": checked(valid[8:past_header] + struct.pack("<I", 1) + b"broken"),
            "activeProfile": b"SGB1\x08\0\0\0Profile2",
        }
        for name, data in files.items():
            (saves / name).write_bytes(data)
            stamp = 1_725_000_000_000_000_000 + (1 if name == "Profile1.v.sav" else 0)
            os.utime(saves / name, ns=(stamp, stamp))
        main, binary = base / "main.swift", base / "save-selection"
        main.write_text(HARNESS)
        backend = ROOT / "Sources/Backend"
        runtime = ROOT / "Sources/Core/Runtime"
        worker = MODULE / "worker"
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            *(runtime / f"{name}.swift" for name in ("TrainerJSON", "BackendWire", "TrainerTargetExecutable")),
            backend / "WorkerAdapter.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
            )),
            *sorted((backend / "Save").glob("*.swift")),
            *(worker / f"{name}.swift" for name in ("Hades2Installation", "Hades2InstalledText", "Hades2TextIndex", "Hades2TextRendering")),
            *sorted(file for file in worker.glob("Hades2Save*.swift") if file.stem != "Hades2SaveEditor"),
            main,
        ])
        launch_fixture([binary, base], journey="hades2.save_source_classification", provisional=True, check=True)
