"""Exercise Hades II source failures and single-slot recovery without a game or App."""

import hashlib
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
    static let identity = BackendProtocolExpectation(gameID: "hades2", hostProtocolVersion: 1, moduleProtocolVersion: 1)
}

let home = WorkerConfiguration.manifestURL.deletingLastPathComponent()
let saves = home.appendingPathComponent("saves")
let manifest = try BackendFiles.json(Data(contentsOf: home.appendingPathComponent("module.json")))
let installation = Hades2Installation.missing
let dataDirectory = home.appendingPathComponent("trainer")
let repairURL = saves.appendingPathComponent("Profile2.sav")
var status: () throws -> Bool = { false }
let codec = Hades2SaveCodec(installation: installation, manifest: manifest)
let worker = try WorkerSave(dataDirectory: dataDirectory, codec: codec, provider: installation.provider, running: { try status() })
let service = worker.service

func key(_ name: String) -> [String: String] { ["rootId": "main", "relativePath": name] }
func names(_ inventory: SaveObject, _ side: String) -> Set<String> {
    Set((inventory[side] as! [SaveObject]).map { $0["relativePath"] as! String })
}
func run(_ operation: String, _ params: SaveObject = [:]) throws -> SaveObject {
    defer { codec.finishRequest() }
    let result = try worker.hades2("save_editor_" + operation, params: params)
    precondition(JSONSerialization.isValidJSONObject(result))
    return result
}
func expect(_ code: String, _ label: String, _ operation: () throws -> SaveObject) throws {
    do {
        _ = try operation()
        fatalError("Expected refusal \(code)")
    } catch let error as WorkerFailure {
        precondition(error.code == code && error.presentation == label, "\(error.code) \(error.presentation): \(error.diagnostic ?? "")")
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
precondition(names(initial, "recoveryTargets") == ["Profile2.sav", "Profile4.sav"])
func sourceIssues(_ inventory: SaveObject) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (inventory["sourceIssues"] as! [SaveObject]).map {
        ($0["relativePath"] as! String, $0["code"] as! String)
    })
}
precondition(sourceIssues(initial) == ["Profile2.sav": "save_checksum_mismatch",
                                       "Profile3.sav": "save_unsupported_format",
                                       "Profile4.sav": "save_invalid_format"])
let marker = saves.appendingPathComponent("activeProfile")
let active = try Data(contentsOf: marker)
try Data("SGB1\u{09}\0\0\0Profile99".utf8).write(to: marker)
let missingActive = try run("inventory")
precondition(missingActive["defaultSource"] is NSNull)
precondition(sourceIssues(missingActive)["Profile99.sav"] == "save_not_found")
precondition(!names(missingActive, "recoveryTargets").contains("Profile99.sav"))
try active.write(to: marker)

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
precondition(selected["pendingCount"] as? Int == 0)
try expect("invalid_request", "host.backend.error.invalidRequest") { try run("apply", workspace) }
let previewOnly = try run("preview_recovery", ["source": key("Profile1.sav"), "target": target])
precondition(previewOnly["confirmationId"] is String)
let after = try contents()
precondition(after == baseline, "open, target selection, empty Apply, or preview changed disk contents")
precondition(!manager.fileExists(atPath: dataDirectory.path), "editor created data storage without a write")

// A backup can be byte-verified while a member is still not a valid editor source.
let backup = try service.backup(name: "Fixture")
let backupInventory = try run("inventory", ["snapshotId": backup.id])
precondition(names(backupInventory, "sources") == names(initial, "sources"))
precondition(sourceIssues(backupInventory) == sourceIssues(initial))
precondition(names(backupInventory, "recoveryTargets") == names(initial, "recoveryTargets"))
try expect("save_checksum_mismatch", prefix + "checksumMismatch") {
    try run("open", ["snapshotId": backup.id, "source": key("Profile2.sav")])
}
let fromBackup = try run("open", ["snapshotId": backup.id, "source": key("Profile1.sav")])
precondition(fromBackup["target"] is NSNull)

// The normal marker-based checkpoint precedence does not change.
try Data("SGB1\u{8}\0\0\0Profile1".utf8).write(to: saves.appendingPathComponent("activeProfile"))
let valid = try run("inventory")
precondition(valid["defaultSource"] as? [String: String] == key("Profile1_Temp.sav"))
// Restore has its own two-step contract; it is never an implicit or empty Apply.
func require(_ result: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !result() { fatalError(message) }
}
func preview(source: String = "Profile1.sav", target: String = "Profile2.sav", snapshot: String? = nil) throws -> SaveObject {
    var params: SaveObject = ["source": key(source), "target": key(target)]
    params["snapshotId"] = snapshot
    return try run("preview_recovery", params)
}
func confirmation(_ plan: SaveObject) -> SaveObject { ["confirmationId": plan["confirmationId"]!] }
func commit(_ plan: SaveObject) throws -> SaveObject { try run("confirm_recovery", confirmation(plan)) }

let confirmationError = "host.save.error.recoveryConfirmationRequired"
try expect("recovery_confirmation_required", confirmationError) { try run("confirm_recovery") }
for incomplete in [["source": key("Profile1.sav")], ["target": key("Profile2.sav")]] {
    try expect("invalid_request", "host.backend.error.invalidRequest") { try run("preview_recovery", incomplete) }
}
try expect("save_not_found", prefix + "sourceMissing") { try preview(source: "Profile99.sav") }
try expect("save_checksum_mismatch", prefix + "checksumMismatch") { try preview(source: "Profile2.sav", target: "Profile4.sav") }
try expect("save_target_not_damaged", prefix + "recoveryTargetHealthy") { try preview(target: "Profile1_Temp.sav") }
try expect("save_unsupported_format", prefix + "unsupportedVersion") { try preview(target: "Profile3.sav") }
let future = saves.appendingPathComponent("Profile3.sav")
var damagedFuture = baseline["Profile3.sav"]!
damagedFuture[damagedFuture.index(before: damagedFuture.endIndex)] ^= 1
try damagedFuture.write(to: future)
try expect("save_unsupported_format", prefix + "unsupportedVersion") { try preview(target: "Profile3.sav") }
try baseline["Profile3.sav"]!.write(to: future)

let ready = try preview()
precondition((ready["source"] as? [String: String])?["kind"] == "currentFile")
precondition(ready["target"] as? [String: String] == key("Profile2.sav"))
precondition(ready["sourceSHA256"] as? String == CommandLine.arguments[2])
precondition(ready["targetSHA256"] as? String == CommandLine.arguments[3])
let before = try contents()
let initialIDs = try service.snapshotRows().map { $0["id"] as! String }
try expect("recovery_confirmation_required", confirmationError) {
    try run("confirm_recovery", confirmation(ready).merging(["target": key("Profile4.sav")]) { _, new in new })
}
try require(try contents() == before, "confirmation mismatch changed a live slot")
try require(try service.snapshotRows().map { $0["id"] as! String } == initialIDs, "preview created a snapshot")

let changedTarget = Data("Replacement outside recovery".utf8)
try changedTarget.write(to: repairURL)
try expect("save_target_changed", "host.save.error.recoveryTargetChanged") { try commit(ready) }
try require(try Data(contentsOf: repairURL) == changedTarget, "stale confirmation replaced newer bytes")
try require(try service.snapshotRows().map { $0["id"] as! String } == initialIDs, "stale target created a snapshot")
try expect("recovery_confirmation_required", confirmationError) { try commit(ready) }
try before["Profile2.sav"]!.write(to: repairURL)

// A second writer arrives after the early target digest check but before capture.
let race = try preview()
status = {
    try changedTarget.write(to: repairURL)
    status = { false }
    return false
}
try expect("save_target_changed", "host.save.error.recoveryTargetChanged") { try commit(race) }
try require(try Data(contentsOf: repairURL) == changedTarget, "capture accepted a different baseline")
try require(try service.snapshotRows().map { $0["id"] as! String } == initialIDs, "stale capture checkpointed the wrong bytes")
try before["Profile2.sav"]!.write(to: repairURL)

let staleSource = try preview()
let live = saves.appendingPathComponent("Profile1.sav")
try before["Profile1_Temp.sav"]!.write(to: live)
try expect("save_source_changed", "host.save.error.recoverySourceChanged") { try commit(staleSource) }
try require(try Data(contentsOf: repairURL) == before["Profile2.sav"], "changed source reached target")
try before["Profile1.sav"]!.write(to: live)

let disappeared = try preview()
try manager.removeItem(at: repairURL)
try expect("save_target_changed", "host.save.error.recoveryTargetChanged") { try commit(disappeared) }
precondition(!manager.fileExists(atPath: repairURL.path))
try before["Profile2.sav"]!.write(to: repairURL)

let superseded = try preview()
let running = try preview()
try expect("recovery_confirmation_required", confirmationError) { try commit(superseded) }
status = { true }
try expect("save_target_running", "host.save.error.targetRunning") { try commit(running) }
status = { false }
try require(try contents() == before, "running game allowed recovery to write")
try require(try service.snapshotRows().map { $0["id"] as! String } == initialIDs, "running game allowed a checkpoint")

// This is the actual inverse exchange: simulate the game starting only after
// replacement, at the stopped-only transaction's final running check.
let rollback = try preview()
var sawInstalled = false
status = {
    if try Data(contentsOf: repairURL) == before["Profile1.sav"] {
        sawInstalled = true
        return true
    }
    return false
}
try expect("restore_failed", "host.save.error.restoreFailed") { try commit(rollback) }
status = { false }
precondition(sawInstalled, "fault occurred before atomic installation")
try require(try contents() == before, "inverse exchange did not restore exact bytes and all siblings")
let afterFailure = try service.snapshotRows().filter { !initialIDs.contains($0["id"] as! String) }
precondition(afterFailure.count == 1 && afterFailure[0]["origin"] as? String == "preRestore")
let repairKey = SaveKey(rootID: "main", relativePath: "Profile2.sav")
try require(try service.read(repairKey, snapshotID: afterFailure[0]["id"] as? String) == before["Profile2.sav"],
            "failed recovery did not preserve the original bytes in its backup")
try require(try service.recoveryFolders().isEmpty, "resolved rollback left a pending claim")

// Use a known-good managed member after the live copy changed, verify exact
// input bytes and that reopening sees a readable selected target.
try before["Profile1_Temp.sav"]!.write(to: live)
let tampered = try preview(snapshot: backup.id)
let backupSource = backup.files.first { $0.key.relativePath == "Profile1.sav" }!.url
try before["Profile1_Temp.sav"]!.write(to: backupSource)
try expect("snapshot_invalid", "host.save.error.invalidSnapshot") { try commit(tampered) }
try require(try Data(contentsOf: repairURL) == before["Profile2.sav"], "unverified snapshot reached target")
try before["Profile1.sav"]!.write(to: backupSource)
let planned = try preview(snapshot: backup.id)
precondition((planned["source"] as? [String: String])?["snapshotId"] == backup.id)
let immediatelyBefore = try contents()
let repaired = try commit(planned)
precondition(repaired["recovered"] as? Bool == true && repaired["verified"] as? Bool == true)
precondition(repaired["fileCount"] as? Int == 1 && repaired["hot"] as? Bool == false)
precondition(repaired["installedSHA256"] as? String == CommandLine.arguments[2])
let originalID = repaired["previousSnapshotId"] as! String
let originalSnapshot = try service.snapshot(originalID)
precondition(originalSnapshot.manifest["protected"] as? Bool == true)
precondition(originalSnapshot.manifest["origin"] as? String == "preRestore")
try require(try service.read(repairKey, snapshotID: originalID) == before["Profile2.sav"], "backup did not preserve damaged bytes")
try require(try service.read(SaveKey(rootID: "main", relativePath: "Profile1.sav"), snapshotID: backup.id) == before["Profile1.sav"],
            "source backup changed")
var expected = immediatelyBefore
expected["Profile2.sav"] = before["Profile1.sav"]
try require(try contents() == expected, "repair changed a sibling, marker, or source")
let reopened = try run("open", ["source": key("Profile2.sav")])
precondition(reopened["sourceSHA256"] as? String == CommandLine.arguments[2] && reopened["target"] is NSNull)
try expect("recovery_confirmation_required", confirmationError) { try commit(planned) }

// Ordinary current-file sources work too, including a different supported format.
let final = try commit(preview(source: "Profile1_Temp.sav", target: "Profile4.sav"))
precondition(final["recovered"] as? Bool == true)
expected["Profile4.sav"] = before["Profile1_Temp.sav"]
try require(try contents() == expected, "live-source repair reserialized data or changed an unrelated slot")

// Repair changed one slot, but both protected preRestore snapshots are
// ordinary full-set backups, not a single-slot undo format. Inspect bytes
// independently, then explicitly restore each through the public save route.
func restoreFullBackup(_ id: String, expected: [String: Data]) throws {
    let snapshot = try service.snapshot(id)
    precondition(snapshot.manifest["schemaVersion"] as? Int == 1)
    precondition(snapshot.manifest["origin"] as? String == "preRestore" && snapshot.manifest["protected"] as? Bool == true)
    let saved = try Dictionary(uniqueKeysWithValues: snapshot.files.map { ($0.key.relativePath, try $0.data()) })
    try require(saved == expected, "repair snapshot omitted a sibling or marker")
    let newcomer = saves.appendingPathComponent("Profile98.sav")
    try expected["Profile1_Temp.sav"]!.write(to: newcomer)
    try Data("changed after backup".utf8).write(to: saves.appendingPathComponent("activeProfile"))
    try expected["Profile1_Temp.sav"]!.write(to: saves.appendingPathComponent("Profile3.sav"))

    let reply = try worker.hades2("core.save.restore", params: ["snapshotId": id, "preserveCurrent": false])
    let operation = reply["operation"] as! SaveObject
    precondition(operation["restored"] as? Bool == true && operation["fileCount"] as? Int == expected.count)
    try require(try contents() == expected, "explicit whole-set restore did not reproduce the complete snapshot")
}

try restoreFullBackup(originalID, expected: immediatelyBefore)
try restoreFullBackup(afterFailure[0]["id"] as! String, expected: before)

print("hades2_save_source_classification_and_explicit_target_ok")
print("hades2_confirmed_single_slot_recovery_and_rollback_ok")
print("hades2_repair_checkpoints_are_full_set_restore_snapshots_ok")
'''


def checked(body):
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-selection-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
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
            backend / "WorkerAdapter.swift", backend / "WorkerSave.swift",
            *(backend / "State" / f"{name}.swift" for name in (
                "BackendFiles", "BackendTargetProbe", "RuntimeRecovery", "SteamBundleInstall",
            )),
            *sorted((backend / "Save").glob("*.swift")),
            *(worker / f"{name}.swift" for name in ("Hades2Installation", "Hades2InstalledText", "Hades2TextIndex", "Hades2TextRendering")),
            *sorted(worker.glob("Hades2Save*.swift")),
            main,
        ])
        launch_fixture(
            [binary, base, hashlib.sha256(valid).hexdigest(), hashlib.sha256(files["Profile2.sav"]).hexdigest()],
            journey="hades2.save_source_classification", provisional=True,
            env=dict(os.environ, HOME=str(base)), check=True,
        )
