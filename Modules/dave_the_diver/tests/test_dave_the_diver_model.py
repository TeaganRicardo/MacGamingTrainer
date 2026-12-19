"""The Host and the module's real Swift worker run against a synthetic Steam tree."""

MGT_PLATFORM = "macos"

import json
import os
from pathlib import Path
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from build_swift_worker import build_worker
from macos_fixture_policy import FixtureWorker, launch_fixture
from portable_worker_fixture import worker_exchange
from swift_test_compiler import compile_swift_test, main_actor_entrypoint


HARNESS = r"""
import Foundation
import SwiftUI

@MainActor func waitFor(_ text: String, _ predicate: () -> Bool) {
    let limit = Date().addingTimeInterval(15)
    while !predicate() && Date() < limit {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(predicate(), text)
}
"""

JOURNEY = r"""
let args = CommandLine.arguments
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
    executableURL: URL(fileURLWithPath: args[2]), argumentsPrefix: [])))
var observed = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
let monitor = TrainerTargetProcessMonitor(snapshot: { observed })
let context = TrainerGameContext<DaveTheDiverGameModule>(
    session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
    logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3])),
    targetMonitor: monitor, localization: localization
)
defer { session.stop() }
let model = context.model
let manager = context.saveManager
waitFor("initial inventory") { model.sources.count == 2 && !manager.busy && model.hostActionsEnabled }
precondition(context.canOpenSaveManagementFromHost && !model.connected && model.connectionMode == .offlineOnly)
precondition(!context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
precondition(model.sources.map(\.detail.arguments) == [["4", "2"], ["2", "1"]])
let search = DaveTheDiverGameModule.workbenchSearch(model: model)!
for (language, query) in [(TrainerPresentationLanguage.en, "cache"), (.zhCN, "缓存")] {
    localization.language = language
    let result = search.search(query, localization)
    precondition(result.count == 1 && result[0].sectionID == DaveTheDiverGameModule.saves.id)
    let count = localization.string(model.sources[0].detail)
    precondition(count.contains("4") && count.contains("2") && !count.contains("{"))
}

@MainActor func checkPresence(_ running: Bool) throws {
    waitFor("observed game lifetime") { model.gameRunning == running && model.hostActionsEnabled }
    precondition(model.statusTitle.key == (running ? "daveTheDiver.status.running" : "daveTheDiver.status.stopped"))
    precondition(!model.connected && !context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
    var exported: Data?
    model.exportDiagnostics { data, _, done in
        exported = data
        done(.saved)
    }
    waitFor("diagnostics") { exported != nil && model.hostActionsEnabled }
    let report = try JSONSerialization.jsonObject(with: exported!) as! [String: Any]
    precondition(report["gameRunning"] as? Bool == running)
    precondition(report["connected"] as? Bool == false && report["liveControlsAvailable"] as? Bool == false)
    precondition((report["checks"] as? [[String: Any]])?.count == 2)
}
try checkPresence(false)
observed = .init(isRunning: true, launchGeneration: 1, processIdentifier: 901)
monitor.refresh()
try checkPresence(true)
context.restartBackend()
waitFor("restart while game is present") { model.sources.count == 2 && model.hostActionsEnabled }
try checkPresence(true)
let betweenDives = URL(fileURLWithPath: args[4]).deletingLastPathComponent().appendingPathComponent("GameSave_08_GD.sav")
try Data([1]).write(to: betweenDives)
observed = .init(isRunning: false, launchGeneration: 1)
monitor.refresh()
waitFor("rescan on game exit") { model.sources.first?.detail.arguments == ["5", "2"] }
try checkPresence(false)
observed = .init(isRunning: true, launchGeneration: 2, processIdentifier: 902)
monitor.refresh()
try checkPresence(true)
try FileManager.default.removeItem(at: betweenDives)
observed = .init(isRunning: false, launchGeneration: 2)
monitor.refresh()
waitFor("rescan on second exit") { model.sources.first?.detail.arguments == ["4", "2"] && model.hostActionsEnabled }
manager.backup(name: "Before dive")
waitFor("backup") { !manager.busy && manager.snapshots.count == 1 }
let snapshot = manager.snapshots[0]
precondition(snapshot.valid && snapshot.fileCount == 6 && !snapshot.hot && snapshot.name == "Before dive")
let changed = URL(fileURLWithPath: args[4])
let original = try Data(contentsOf: changed)
let newBytes = Data([7, 5, 3])
try newBytes.write(to: changed)
let removed = URL(fileURLWithPath: args[5])
try FileManager.default.removeItem(at: removed)
let later = changed.deletingLastPathComponent().appendingPathComponent("GameSave_03_GD.sav")
try newBytes.write(to: later)
manager.restore(id: snapshot.id, preserveCurrent: true)
waitFor("verified restore") { !manager.busy && manager.snapshots.count == 2 }
let restored = try Data(contentsOf: changed)
precondition(restored == original && !FileManager.default.fileExists(atPath: later.path))
precondition(FileManager.default.fileExists(atPath: removed.path))
let checkpoint = manager.snapshots.first { $0.origin == "preRestore" }!
precondition(checkpoint.valid && checkpoint.protected)
manager.restore(id: checkpoint.id, preserveCurrent: true)
waitFor("recovery snapshot") { !manager.busy && manager.snapshots.count == 3 }
let recovered = try Data(contentsOf: changed)
precondition(recovered == newBytes && FileManager.default.fileExists(atPath: later.path))
precondition(!FileManager.default.fileExists(atPath: removed.path))
waitFor("rescan after restore") {
    model.sources.map(\.detail.arguments) == [["5", "2"], ["1", "1"]] && model.hostActionsEnabled
}
try FileManager.default.removeItem(at: later)
context.restartBackend()
waitFor("restart and rescan") {
    model.sources.map(\.detail.arguments) == [["4", "2"], ["1", "1"]] && model.hostActionsEnabled
}
precondition(!model.connected)
"""


with tempfile.TemporaryDirectory(prefix="mgt-dave-host-") as scratch:
    directory = Path(scratch)
    home = directory / "home"
    support = home / "Library/Application Support"
    local = support / "com.nexon.dave/SteamSData"
    remote = support / "Steam/userdata/501/1868140/remote"
    changed = local / "10001/GameSave_00_GD.sav"
    removed = remote / "GameSave_00_GD.sav"
    files = [
        changed, local / "10001/GameSave_00_GD_o.sav", local / "10001/GameSave_00_UO.sav",
        local / "10002/GameSave_00_GD.sav", removed, remote / "GameSave_00_UP.sav",
    ]
    ignored = [
        local / "10001/GameSave_00_GD.sav.bak", local / "10001/GameSave_notes.sav",
        local / "10001-copy/GameSave_00_GD.sav", remote / "other.sav",
        support / "Steam/userdata/501/999/remote/GameSave_00_GD.sav",
    ]
    originals = {file: bytes([i, 255, 0]) for i, file in enumerate(files + ignored)}
    for file, data in originals.items():
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)

    manifest = directory / "module.json"
    declaration = json.loads((MODULE / "module.json").read_text())
    worker = directory / "DaveOffline"
    build_worker(MODULE.name, worker, optimize=False)
    # Use the fixture worker itself as a running target, then a missing sibling.
    # A real Steam session on the developer machine cannot influence either case.
    running_target = dict(processName=worker.name, bundleIdentifier="",
                          executablePathSuffix=f"{directory.name}/{worker.name}")
    declaration["targetApplication"] = running_target
    manifest.write_text(json.dumps(declaration))
    rejected, = worker_exchange(worker, manifest, home, [dict(command="core.save.backup", id="busy")])
    assert rejected["error"]["code"] == "save_busy", rejected
    declaration["targetApplication"] = dict(processName="DaveAbsent", bundleIdentifier="com.example.dave-absent")
    manifest.write_text(json.dumps(declaration))
    harness = directory / "main.swift"
    harness.write_text(HARNESS + main_actor_entrypoint(JOURNEY))
    binary = directory / "DaveHost"
    compile_swift_test(games=(MODULE.name,), output=binary,
                       harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", harness])
    launch_fixture(
        [str(binary), str(manifest), FixtureWorker(str(worker)), str(home / "dave.log"), str(changed), str(removed)],
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)), check=True,
        journey="dave_the_diver.offline_saves", budgets={"dave_the_diver.offline_saves": 45.0},
    )
    inventory, = worker_exchange(worker, manifest, home, [dict(command="core.save.list", id="list")])
    snapshot = next(row for row in inventory["result"]["snapshots"] if row["origin"] == "manual")
    stored = Path(snapshot["path"]) / "files/local/10001/GameSave_00_GD.sav"
    assert stored.read_bytes() == originals[changed]
    request = dict(command="core.save.restore", id="restore", params={"snapshotId": snapshot["id"]})
    stopped = manifest.read_text()
    declaration["targetApplication"] = running_target
    manifest.write_text(json.dumps(declaration))
    busy, = worker_exchange(worker, manifest, home, [request])
    assert busy["error"]["code"] == "staged_unavailable", busy
    manifest.write_text(stopped)
    stored.write_bytes(b"damaged")
    invalid, listing = worker_exchange(worker, manifest, home, [request, dict(command="core.save.list", id="list")])
    assert invalid["error"]["code"] == "snapshot_invalid", invalid
    assert listing["result"]["pendingRestore"] is None
    assert changed.read_bytes() == bytes([7, 5, 3]) and not removed.exists()
    for file in files + ignored:
        if file not in (changed, removed):
            assert file.read_bytes() == originals[file], file
    print("dave_the_diver_offline_saves_ok")
