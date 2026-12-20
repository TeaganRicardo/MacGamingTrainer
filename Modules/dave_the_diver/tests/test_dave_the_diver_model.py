"""The Host and the module's real Swift worker run against a synthetic Steam tree."""

MGT_PLATFORM = "macos"

import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]

from build_swift_worker import build_worker
from cheat_catalog_contract import catalog_rows_contract
from macos_fixture_policy import FixtureWorker, launch_fixture
from macho_uuid import macho_slice_uuid
from portable_worker_fixture import worker_exchange
from supported_build import native_header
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

LIVE = r"""
if CommandLine.arguments.count == 4 {
    let step = serveDaveFixture()
    let args = CommandLine.arguments
    let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: args[2]), argumentsPrefix: [])))
    let monitor = TrainerTargetProcessMonitor(snapshot: {
        TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: getpid())
    })
    let context = TrainerGameContext<DaveTheDiverGameModule>(
        session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
        logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3])),
        targetMonitor: monitor, localization: TrainerLocalizationStore(defaults: InMemoryDefaults())
    )
    defer { session.stop() }
    let model = context.model
    waitFor("live discovery") { model.liveAvailable && model.hostActionsEnabled }
    precondition(model.connectionMode == .attachable)
    // The compatible game was started externally. Only Core may request the initial connection.
    waitFor("automatic connection to existing session") { model.connected && model.hostActionsEnabled }
    let oxygen = DaveTheDiverCheats.toggles.first { $0.id == "oxygen" }!
    let ammo = DaveTheDiverCheats.toggles.first { $0.id == "ammo" }!
    precondition(model.values.count == 22 && model.values[.oxygenLevel] == 40 && model.values[.rounds] == 4)
    precondition(model.values[.gold] == 100 && step(20) == 100 && model.locked.isEmpty)
    model.toggleLock(.gold)
    waitFor("lock observed gold") { model.locked.contains(.gold) }
    _ = step(25)
    precondition(step(20) == 100)
    model.toggleLock(.gold)
    waitFor("unlock gold") { model.locked.isEmpty }
    _ = step(25)
    precondition(step(20) == 88)
    precondition(model.values[.traps] == 0 && model.baseRounds == 6)
    let rates: [(DaveValue, Double)] = [
        (.oxygenLevel, 60), (.oxygenCapacity, 110), (.rounds, 6), (.magazine, 12),
        (.swimSpeed, 1.25), (.drones, 4), (.traps, 2), (.depthBonus, 80), (.hitGrace, 3),
        (.damageMultiplier, 2), (.damageMultiplier, 1),
        (.battery, 90), (.carryCapacity, 250.5), (.lootPrice, 2.5), (.cargoPrice, 2),
        (.breathTime, 2.5), (.gameSpeed, 2), (.gameSpeed, 1), (.oxygenLevel, 40), (.rounds, 4)
    ]
    for (field, value) in rates {
        model.setValue(field, value)
        waitFor("metric readback " + field.rawValue) { model.values[field] == value && model.hostActionsEnabled }
    }
    model.setValue(.rounds, 13)
    model.setValue(.drones, 1.5)
    model.setValue(.oxygenLevel, 0)
    model.setValue(.gameSpeed, 6)
    precondition(model.hostActionsEnabled && step(0) == 400410)
    model.performShortcut("increaseGameSpeed")
    waitFor("faster") { model.observedText(.gameSpeed) == "110" && model.hostActionsEnabled }
    model.performShortcut("decreaseGameSpeed")
    waitFor("normal") { model.values[.gameSpeed] == 1 && model.hostActionsEnabled }
    precondition(model.shortcuts.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord)
    precondition(model.shortcuts.chord(.increaseGameSpeed).keyCode == 24 && model.shortcuts.chord(.decreaseGameSpeed).keyCode == 27)
    model.performShortcut("infiniteDrones")
    waitFor("drones") { model.active == ["infiniteDrones"] && model.hostActionsEnabled }
    model.performShortcut("infiniteTraps")
    waitFor("traps") { model.active.count == 2 && model.hostActionsEnabled }
    _ = step(11)
    precondition(step(12) == 402)
    model.disableAll()
    waitFor("release supplies") { model.active.isEmpty && model.hostActionsEnabled }
    _ = step(11)
    precondition(step(12) == 301)
    model.performShortcut("infiniteBattery")
    waitFor("battery") { model.active == ["infiniteBattery"] && model.hostActionsEnabled }
    _ = step(22)
    precondition(step(24) == 90)
    _ = step(23)
    model.setValue(.battery, 100)
    waitFor("replacement tool") { model.values[.battery] == 25 && model.active == ["infiniteBattery"] && model.hostActionsEnabled }
    precondition(step(24) == 25)
    model.disableAll()
    waitFor("release new battery") { model.active.isEmpty }
    for key in ["weightless", "stealth", "perfectCatch", "autoHarpoon", "freezeFish"] {
        model.performShortcut(key)
        waitFor("dive action " + key) { model.active.contains(key) && model.hostActionsEnabled }
    }
    let fishing: Int32 = 256 | 512 | (1 << 15) | (1 << 16)
    precondition(step(13) == (fishing | 128) && model.valueReason(.carryCapacity) != nil)
    model.performShortcut("weightless")
    waitFor("release capacity") { model.values[.carryCapacity] == 250.5 && model.hostActionsEnabled }
    precondition(step(13) == fishing)
    let diveGeneration = model.editGeneration
    _ = step(14)
    model.refreshFromHost()
    waitFor("boat") { model.values[.gold] == 111 && model.hostActionsEnabled }
    precondition(model.editGeneration != diveGeneration && model.active.isEmpty && step(13) == 0)
    precondition(model.switches["freezeFish"]!.desired && model.switches["perfectCatch"]!.desired)
    precondition(model.values[.oxygenLevel] == nil && model.values[.wasabi] == nil)
    let balances: [(DaveValue, Double)] = [
        (.gold, 9999999), (.bei, 321), (.chefFlame, 8), (.followers, 1000), (.research, 30), (.trust, 15)
    ]
    for (field, desired) in balances {
        model.setValue(field, desired)
        waitFor("balance " + field.rawValue) { model.values[field] == desired && model.hostActionsEnabled }
    }
    model.setValue(.gold, -1)
    model.setValue(.bei, 1.1)
    model.setValue(.gold, 10000000)
    precondition(step(20) == 9999999 && model.hostActionsEnabled)
    _ = step(19)
    model.setValue(.gold, 42)
    waitFor("replacement profile rejected") { model.values[.gold] == 200 && model.hostActionsEnabled }
    precondition(step(20) == 200)
    _ = step(15)
    model.performShortcut("patientCustomers")
    waitFor("enter service without activating MGT") { model.active == ["patientCustomers"] && model.hostActionsEnabled }
    precondition(step(13) == 4096 && model.bounds(.wasabi).upperBound == 12)
    model.setValue(.wasabi, 13)
    precondition(model.hostActionsEnabled && step(17) == 5100)
    let service: [(DaveValue, Double)] = [(.wasabi, 9), (.stamina, 0.75), (.serving, 420), (.likes, 86),
                                          (.charm, 180), (.tips, 777), (.otherSales, 2500)]
    for (field, desired) in service {
        model.setValue(field, desired)
        waitFor(field.rawValue) { model.values[field] == desired && model.hostActionsEnabled }
    }
    _ = step(21)
    model.setValue(.tips, 500)
    waitFor("replacement report rejected") { model.values[.tips] == 14 && model.hostActionsEnabled }
    for key in ["infiniteWasabi", "infiniteStamina"] {
        model.performShortcut(key)
        waitFor(key) { model.active.contains(key) && model.hostActionsEnabled }
    }
    _ = step(16)
    precondition(step(17) == 9075)
    model.disableAll()
    waitFor("release restaurant effects") { model.active.isEmpty && model.hostActionsEnabled }
    _ = step(16)
    precondition(step(17) == 8050 && step(13) == 0)
    _ = step(18)
    model.refreshFromHost()
    waitFor("return to dive") { model.values[.oxygenLevel] == 40 && model.hostActionsEnabled }
    precondition(model.values[.wasabi] == nil && model.values[.stamina] == nil)
    model.showShortcuts = true
    model.performShortcut("oxygen")
    precondition(model.hostActionsEnabled && step(7) == 0)
    model.showShortcuts = false
    precondition(step(9) == 400410)
    model.refreshFromHost()
    waitFor("entry protection") { model.available.isEmpty && model.hostActionsEnabled }
    model.performShortcut("oxygen")
    waitFor("still protected") { model.switches["oxygen"]!.desired && model.available.isEmpty && model.hostActionsEnabled }
    precondition(step(7) == 0 && step(8) == 33)
    precondition(step(10) == 400410)
    // The protection drops and maintenance arms the switch without a second click.
    precondition(step(7) == 1 && step(8) == 1)
    model.refreshFromHost()
    waitFor("readback") { model.active == ["oxygen"] && model.hostActionsEnabled }
    precondition(step(0) == 400410 && step(7) == 1 && step(8) == 1)
    model.performShortcut("damage")
    waitFor("independent protection") { model.active == ["oxygen", "damage"] && model.hostActionsEnabled }
    precondition(step(8) == 33 && step(7) == 2)
    model.performShortcut("disableAll")
    waitFor("all off") { model.active.isEmpty && model.connected && model.hostActionsEnabled }
    precondition(step(8) == 0 && step(7) == 4)
    model.toggle(oxygen)
    waitFor("lock again") { model.active == ["oxygen"] && model.hostActionsEnabled }
    precondition(step(10) == 400410)
    model.refreshFromHost()
    waitFor("game cleared lock, desired restored") { model.active == ["oxygen"] && model.hostActionsEnabled }
    precondition(step(8) == 1 && step(7) == 6)
    model.toggle(ammo)
    waitFor("ammo enabled") { model.active.contains("ammo") && model.hostActionsEnabled }
    precondition(step(1) == 400410 && step(7) == 6 && step(2) == 400110)
    model.refreshFromHost()
    waitFor("weapon change") { model.values[.rounds] == 1 && model.active == ["oxygen", "ammo"] && model.hostActionsEnabled }
    model.toggle(ammo)
    waitFor("release new weapon") { model.active == ["oxygen"] && model.hostActionsEnabled }
    model.setValue(.gameSpeed, 0.5)
    waitFor("half speed") { model.values[.gameSpeed] == 0.5 && model.hostActionsEnabled }
    precondition(step(0) == 400105)
    model.setValue(.gameSpeed, 1.5)
    waitFor("one speed at a time") { model.active == ["oxygen", "gameSpeed"] && model.values[.gameSpeed] == 1.5 && model.hostActionsEnabled }
    precondition(step(0) == 400115 && step(3) == 400100 && step(6) == 100 && step(4) == 200115)
    model.refreshFromHost()
    waitFor("replacement") { model.values[.oxygenLevel] == 20 && model.active == ["oxygen", "gameSpeed"] }
    model.disableAll()
    waitFor("release new diver") { model.active.isEmpty && model.hostActionsEnabled }
    model.setValue(.gameSpeed, 0.5)
    waitFor("before disconnect") { model.values[.gameSpeed] == 0.5 && model.hostActionsEnabled }
    context.performConnectionAction()
    waitFor("disconnect") { !model.connected && model.active.isEmpty && model.hostActionsEnabled }
    precondition(step(0) == 200110)
    model.refreshFromHost()
    waitFor("manual disconnect sticks") { !model.connected && model.hostActionsEnabled }
    context.performConnectionAction()
    waitFor("manual reconnect") { model.connected && model.hostActionsEnabled }
    precondition(model.active == ["gameSpeed"] && model.values[.gameSpeed] == 0.5)
    model.disableAll()
    waitFor("release restored speed") { model.active.isEmpty && model.hostActionsEnabled }
    // The engine changes scale but returns after the worker deadline.
    precondition(step(5) == 200110)
    model.setValue(.gameSpeed, 0.5)
    waitFor("unknown blocks writes") { model.backendStatus.requiresTargetRestart && !model.connected }
    precondition(model.featureReason("oxygen") != nil && model.canRefreshFromHost)
    precondition(context.backendRestartAllowed)
    context.restartBackend()
    waitFor("backend restart after unknown") { model.backendStatus.backendAvailable && !model.backendStatus.busy }
    waitFor("inventory after unknown") { model.sources.count == 2 }
    waitFor("persisted restart block") {
        model.liveAvailable && model.canRefreshFromHost && model.sources.count == 2
    }
    precondition(model.connectionDetailText.key == "daveTheDiver.status.restart")
    precondition(!model.connected && !model.hostActionsEnabled && model.featureReason("oxygen") != nil)
    precondition(step(0) == 200110)
    return
}
"""

JOURNEY = r"""
let args = CommandLine.arguments
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
// Render the actual header with its icon, status column and production insets.
let game = DaveTheDiverGameModule.descriptor
let appearance = DaveTheDiverGameModule.presentation
precondition(game.displayName == "DAVE THE DIVER" && appearance.sidebarIcon != nil)
let theme = TrainerTheme.standard
let previewSwitch = DaveSwitch()
let request = previewSwitch.enqueue(true)
precondition(previewSwitch.enabled && !previewSwitch.active)
previewSwitch.observe(desired: true, available: false, active: false)
previewSwitch.settle(request)
for attached in [false, true] {
    let waiting = previewSwitch.presentation(connected: attached, issue: nil)
    precondition(waiting.tint(using: theme) == theme.warning)
}
previewSwitch.observe(desired: true, available: true, active: true)
precondition(previewSwitch.presentation(connected: true, issue: nil).tint(using: theme) == theme.accent)
previewSwitch.observe(desired: nil, available: false, active: false)
precondition(previewSwitch.enabled && !previewSwitch.active)
var stateLog = DaveRuntimeLog()
let event: [String: Any] = [
    "connected": true, "region": 1, "desired": ["freezeFish", "perfectCatch"],
    "values": ["gold": 505050, "drones": 0], "frozenFish": 4, "promotedFish": 1, "skippedFish": 2,
    "directThreeStarFish": 5, "removedStops": 3
]
let bytes = try JSONSerialization.data(withJSONObject: event)
let decoded = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
let line = stateLog.observation(decoded)!
precondition(line.contains("frozen=4 promoted=1 skipped=2") && line.contains("drones=empty"))
precondition(line.contains("directThreeStar=5 removedStops=3"))
precondition(!line.contains("505050") && stateLog.observation(decoded) == nil)
let loss: [String: Any] = ["connected": false, "statusIssue": "readback"]
precondition(stateLog.observation(loss) == "DaveState disconnected cause=readback" && stateLog.observation(loss) == nil)
precondition(stateLog.observation(["connected": false, "statusIssue": "private"]) == nil)
@MainActor func headerHeight(_ width: CGFloat) -> CGFloat {
    let token = TrainerTextToken(key: "host.connectGame")
    let card = TrainerSidebarCard(
        descriptor: game, presentation: appearance, connected: false, busy: false, targetRunning: false,
        operationToken: token, statusToken: token, detailToken: token, selected: false
    ) { EmptyView() }
        .frame(width: width)
        .trainerTheme(theme)
        .environmentObject(localization)
    return NSHostingView(rootView: card).fittingSize.height
}
let normal = headerHeight(theme.sidebarWidth - 2 * theme.sidebarPadding)
let wide = headerHeight(theme.sidebarWidth * 2)
precondition(wide > 0 && normal == wide, "Header wraps at sidebar width (\(normal) vs \(wide))")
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
// An unmodified install gets the Host Launch action without a setup override.
model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                           "preparation": "stock", "canLaunch": true])
let launchCard = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
precondition(model.primaryConnectionAction == nil && model.confirmSetup == nil)
precondition(launchCard.primaryActionTitleKey == "host.launchGame" && launchCard.primaryActionEnabled)
model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                           "preparation": "missing", "canLaunch": false])
precondition(model.launchActionFromHost == nil && !model.liveAvailable)
let search = DaveTheDiverGameModule.workbenchSearch(model: model)!
verifyCheatCatalog(searchIDs: search.search("", localization).map(\.id))
for (alias, feature) in [("currency", "gold"), ("currency", "bei"), ("threeStars", "perfectCatch"),
                         ("condiment", "infiniteWasabi")] {
    let query = localization.string("daveTheDiver.search." + alias)
    precondition(search.search(query, localization).contains { $0.id == "daveTheDiver.search." + feature })
}
let depth = search.search("", localization).first { $0.id == "daveTheDiver.search.depthBonus" }!
precondition(!model.numericControlsExpanded)
depth.onNavigate()
precondition(model.numericControlsExpanded && depth.sectionID == DaveTheDiverGameModule.values.id)
for (language, query) in [(TrainerPresentationLanguage.en, "cache"), (.zhCN, "缓存")] {
    localization.language = language
    let result = search.search(query, localization)
    precondition(result.count == 1 && result[0].sectionID == DaveTheDiverGameModule.management.id)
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
model.applyBackendPayload(["connected": false, "liveAvailable": false, "pid": 901,
                           "preparation": "stock", "directState": "verified"])
precondition(model.connectionDetailText.key == "daveTheDiver.status.noSession")
precondition(!model.connected && model.launchActionFromHost == nil && model.confirmSetup == nil)
precondition(!context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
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


def check_plugin(worker, root):
    """Drive the real stopped-game setup against synthetic Unity settings."""
    home = root / "plugin-home"
    module = root / "plugin-module"
    (module / "native").mkdir(parents=True)
    manifest = module / "module.json"
    app = home / "Library/Application Support/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "PlugIns").mkdir()
    (app / "Resources/Data").mkdir(parents=True)
    target = dict(processName="DaveDummyStopped", bundleIdentifier="com.example.mgt-fixture")
    executable = app / "MacOS" / target["processName"]
    executable.write_bytes(b"fixture")
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": target["bundleIdentifier"], "CFBundleExecutable": target["processName"],
    }))
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = target
    declaration["supportedBuild"]["originalExecutableSHA256"] = hashlib.sha256(b"fixture").hexdigest()
    manifest.write_text(json.dumps(declaration))
    reference = module / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {"MacOS/DaveDummyStopped": hashlib.sha256(b"fixture").hexdigest()}}))
    settings = app / "Resources/Data/globalgamemanagers"
    plugin = app / "PlugIns/MGTDaveUnity.bundle"
    helper = module / "native/libMGTCommandMailbox.dylib"
    helper.write_bytes(b"plugin-1")
    original = bytes(160)
    prepared = bytearray(176)
    prepared[31], prepared[64], prepared[80], prepared[104] = 176, 16, 16, 1
    prepared[108:124] = b"\x0c\0\0\0MGTDaveUnity"
    settings.write_bytes(original)
    settings.chmod(0o744)
    spec = dict(schemaVersion=1, original=hashlib.sha256(original).hexdigest(),
                prepared=hashlib.sha256(prepared).hexdigest(), buildSettingsEntry=48,
                followingObjects=1, pluginCountOffset=104, pluginListEnd=108)
    (module / "dave_the_diver.unity_plugin.json").write_text(json.dumps(spec))

    def run(*commands):
        return worker_exchange(worker, manifest, home,
                               [dict(command=name, id=str(i)) for i, name in enumerate(commands)])

    before, = run("status")
    assert before["result"]["preparation"] == "stock" and before["result"]["canLaunch"], before
    assert not before["result"]["liveAvailable"] and not before["result"]["connected"], before
    assert not plugin.exists() and settings.read_bytes() == original
    setup, again = run("prepare", "prepare")
    assert setup["result"]["canLaunch"] and again["result"]["preparation"] == "prepared", setup
    assert settings.read_bytes() == prepared and plugin.read_bytes() == b"plugin-1"
    helper.write_bytes(b"plugin-2")
    repair, updated = run("status", "prepare")
    assert repair["result"]["preparation"] == "repair" and updated["ok"]
    assert plugin.read_bytes() == b"plugin-2"
    plugin.write_bytes(b"foreign")
    assert all(not reply["ok"] for reply in run("prepare", "restore"))
    assert plugin.read_bytes() == b"foreign" and settings.read_bytes() == prepared
    plugin.write_bytes(helper.read_bytes())
    settings.write_bytes(b"updated by Steam")
    assert all(not reply["ok"] for reply in run("prepare", "restore"))
    assert settings.read_bytes() == b"updated by Steam"
    settings.write_bytes(prepared)
    restored, repeated = run("restore", "restore")
    assert restored["result"]["preparation"] == "stock" and repeated["ok"]
    assert settings.read_bytes() == original and settings.stat().st_mode & 0o777 == 0o744
    assert not plugin.exists()
    executable.write_bytes(b"unknown")
    assert not run("prepare")[0]["ok"] and not plugin.exists() and settings.read_bytes() == original
    executable.write_bytes(b"fixture")
    plugin.symlink_to(helper)
    assert not run("prepare")[0]["ok"] and plugin.is_symlink()
    assert settings.read_bytes() == original and helper.read_bytes() == b"plugin-2"
    plugin.unlink()
    assert run("prepare")[0]["ok"]
    backup, = home.rglob("*.original")
    assert backup.read_bytes() == original
    backup.write_bytes(b"damaged")
    assert not run("restore")[0]["ok"] and settings.read_bytes() == prepared


with tempfile.TemporaryDirectory(prefix="mgt-dave-host-") as scratch:
    directory = Path(scratch)
    activities = directory / "DaveActivities"
    subprocess.run([
        "xcrun", "clang", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra", "-Werror",
        "-Wno-unused-function", MODULE / "tests/fixtures/DaveActivities.c", "-o", activities,
    ], check=True)
    launch_fixture(
        [str(activities)], env=dict(os.environ), check=True,
        journey="dave_the_diver.activities", budgets={"dave_the_diver.activities": 10.0},
    )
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
    check_plugin(worker, directory)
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
    catalog = catalog_rows_contract(
        [[key, "toggle", "set_feature", "", key] for key in (
            "oxygen", "damage", "ammo", "infiniteDrones", "infiniteTraps", "weightless", "stealth",
            "perfectCatch", "infiniteBattery", "autoHarpoon", "freezeFish", "infiniteItems",
            "infiniteWasabi", "infiniteStamina", "patientCustomers",
        )]
        + [[key, "value", "set_game_speed" if key == "gameSpeed" else "set_value", "value", ""] for key in (
            "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "swimSpeed", "drones", "traps",
            "depthBonus", "hitGrace", "breathTime", "gameSpeed", "carryCapacity", "gold", "bei", "chefFlame",
            "followers", "wasabi", "stamina", "lootPrice", "cargoPrice", "research", "trust", "serving", "likes",
            "charm", "tips", "otherSales", "battery", "damageMultiplier", "itemCount",
        )],
        "DaveTheDiver", "daveTheDiver", ["decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
    )
    harness.write_text(HARNESS + catalog + main_actor_entrypoint(LIVE + JOURNEY))
    binary = directory / "DaveHost"
    compile_swift_test(games=(MODULE.name,), output=binary,
                       harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                                        MODULE / "tests/fixtures/DaveGame.swift", harness])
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
    declaration["targetApplication"] = dict(processName=binary.name, bundleIdentifier="",
                                             executablePathSuffix=f"{directory.name}/{binary.name}")
    declaration["supportedBuild"]["originalExecutableSHA256"] = hashlib.sha256(binary.read_bytes()).hexdigest()
    build = declaration["supportedBuild"]
    build["uuid"] = macho_slice_uuid(binary, architecture="arm64", require_filetype=2)
    native = directory / "native"
    native.mkdir()
    for name in ("CommandMailbox.c", "DaveRuntime.h", "DaveUnity.h", "DaveManaged.h", "DaveControls.h",
                 "DaveActivities.h", "DaveCargo.h", "DaveCombat.h", "DaveDamage.h", "DaveFish.h", "DaveHarpoon.h",
                 "DaveRestaurant.h", "DaveCatch.h", "DaveProtection.h", "DaveTime.h"):
        shutil.copyfile(MODULE / "native" / name, native / name)
    (native / "SupportedBuildIdentity.h").write_text(native_header(build, game_name=declaration["displayName"]))
    subprocess.run([
        "xcrun", "clang", "-dynamiclib", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra",
        "-I", ROOT / "Native/CommandMailbox", "-I", native, native / "CommandMailbox.c",
        MODULE / "tests/fixtures/DaveGame.c", "-o", native / "libMGTCommandMailbox.dylib",
    ], check=True)
    reference = directory / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {f"{directory.name}/{binary.name}": build["originalExecutableSHA256"]}}))
    manifest.write_text(json.dumps(declaration))
    with tempfile.TemporaryDirectory(prefix="mgt-dave-", dir="/private/tmp") as rendezvous:
        launch_fixture(
            [str(binary), str(manifest), FixtureWorker(str(worker)), str(home / "live.log")],
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                     MGT_MAILBOX_RENDEZVOUS_DIR=rendezvous), check=True,
            journey="dave_the_diver.live", budgets={"dave_the_diver.live": 45.0},
        )
    print("dave_the_diver_live_ok")
