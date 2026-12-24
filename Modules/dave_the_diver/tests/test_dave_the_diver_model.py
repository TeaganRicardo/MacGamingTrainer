# mgt-test: macos
"""The Host and the module's real Swift worker run against a synthetic Steam tree."""


import hashlib
import json
import os
import plistlib
from pathlib import Path
import shutil
import signal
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
from swift_fixture_layout import main_actor_entrypoint
from swiftpm_offline_fixture import build_offline_fixture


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
    waitFor("faster") { model.editorText(.gameSpeed) == "110" && model.hostActionsEnabled }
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
    // Owned items arrive once after the connection and again with each scene.
    let items = try! DaveItem.shipped.get().items
    let ore = items.first { $0.id == "inventory/1015001" }!, fish = items.first { $0.id == "ingredients/1023001" }!
    waitFor("owned items") { model.itemCount(ore) == 4 && model.hostActionsEnabled }
    precondition(model.itemCount(fish) == 12 && model.itemCounts["jungleItems"]?.count == 4094)
    let absent = items.first { $0.store == "seaPeople" }!
    precondition(model.itemCount(absent) == nil && model.itemReason(absent)?.key == "daveTheDiver.status.storage")
    for (count, kept) in [(40, 40), (5000, 99), (0, 0), (7, 7)] {
        model.setItem(ore, count: count)
        waitFor("item count \(count)") { model.itemCount(ore) == kept && model.hostActionsEnabled }
        precondition(step(29) == kept)
    }
    model.setItem(ore, count: 10000)
    model.setItem(ore, count: 7)
    precondition(model.hostActionsEnabled)
    model.setItem(fish, count: 3)
    waitFor("refused item") { step(30) == 1 && model.hostActionsEnabled }
    precondition(model.connected && model.itemCount(fish) == 12)
    _ = step(28)
    model.refreshFromHost()
    waitFor("manual refresh reads items again") { model.itemCount(ore) == 0 && model.hostActionsEnabled }
    let ripen = DaveTheDiverCheats.farmActions.first { $0.id == "ripenCrops" }!
    let breed = DaveTheDiverCheats.farmActions.first { $0.id == "breedFish" }!
    precondition(model.actionReason(ripen) == nil && model.actionReason(breed)?.key == "daveTheDiver.status.fishFarm")
    model.run(ripen)
    model.run(breed)
    waitFor("one harvest") { step(27) == 1 && model.hostActionsEnabled }
    // Gains follow their switch across scenes. A rate alone changes nothing.
    model.setRate(.moneyMultiplier, 4)
    waitFor("staged rate") { model.rate(.moneyMultiplier) == 4 && model.hostActionsEnabled }
    precondition(step(26) == 10100 && model.active.isEmpty)
    model.performShortcut("itemMultiplier")
    waitFor("item gain") { model.active == ["itemMultiplier"] && model.hostActionsEnabled }
    precondition(step(26) == 10200)
    model.setRate(.itemMultiplier, 3.5)
    model.performShortcut("moneyMultiplier")
    waitFor("both gains") { model.active == ["itemMultiplier", "moneyMultiplier"] && model.hostActionsEnabled }
    precondition(model.rate(.itemMultiplier) == 3.5 && step(26) == 40350)
    _ = step(19)
    model.setValue(.gold, 42)
    waitFor("replacement profile rejected") { model.values[.gold] == 200 && model.hostActionsEnabled }
    precondition(step(20) == 200)
    precondition(model.active == ["itemMultiplier", "moneyMultiplier"] && step(26) == 40350)
    model.disableAll()
    waitFor("release gains") { model.active.isEmpty && model.hostActionsEnabled }
    precondition(step(26) == 10100 && model.rate(.itemMultiplier) == 2)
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
    waitFor("entry protection") { model.available == DaveTheDiverCheats.everywhere && model.hostActionsEnabled }
    model.performShortcut("oxygen")
    waitFor("still protected") { model.switches["oxygen"]!.desired && !model.available.contains("oxygen") && model.hostActionsEnabled }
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
    // A game that is loading starts nothing before the worker's deadline.
    // Neither a read nor an edit may then end the connection or block writes.
    waitFor("items before loading") { model.itemCount(ore) == 0 && model.hostActionsEnabled }
    let quiet = step(7)
    context.feedback.clearNotice()
    _ = step(31)
    _ = step(33)
    model.refreshFromHost()
    waitFor("read while loading") { !model.backendStatus.busy && model.canRefreshFromHost }
    precondition(model.connected && model.values[.oxygenLevel] == 20)
    // The item read that follows is withdrawn too. Nobody asked for it, so it
    // stays silent, and the scene reads ask again without a manual refresh.
    let withdrawn = Date().addingTimeInterval(3)
    waitFor("item read while loading") {
        precondition(model.connected && context.feedback.notice == nil)
        return Date() > withdrawn
    }
    precondition(model.itemCount(ore) == 0)
    _ = step(32)
    waitFor("items after loading") { model.itemCount(ore) == 9 && model.hostActionsEnabled }
    _ = step(31)
    model.toggle(oxygen)
    precondition(model.switches["oxygen"]!.enabled)
    waitFor("edit while loading") { !model.switches["oxygen"]!.enabled && model.hostActionsEnabled }
    precondition(model.connected && !model.backendStatus.requiresTargetRestart && model.unavailableReason(.setValue) == nil)
    _ = step(32)
    model.refreshFromHost()
    waitFor("loaded") { !model.backendStatus.busy && model.active.isEmpty && model.hostActionsEnabled }
    precondition(model.connected && !model.switches["oxygen"]!.desired && step(7) == quiet && step(8) == 0)
    model.toggle(oxygen)
    waitFor("edit after loading") { model.active == ["oxygen"] && model.hostActionsEnabled }
    precondition(step(7) == quiet + 1 && step(8) == 1)
    model.disableAll()
    waitFor("release after loading") { model.active.isEmpty && model.hostActionsEnabled }
    // The engine changes scale but returns after the worker deadline.
    precondition(step(5) == 200110)
    model.setValue(.gameSpeed, 0.5)
    waitFor("unknown blocks writes") { model.backendStatus.requiresTargetRestart && !model.connected }
    let warningText = TrainerLocalizationStore(defaults: InMemoryDefaults())
    warningText.registerModulePresentation(prefix: DaveTheDiverGameModule.presentationKeyPrefix) {
        DaveTheDiverGameModule.presentationText(key: $0, arguments: $1, language: $2)
    }
    func warningNamesAction() -> Bool {
        [(TrainerPresentationLanguage.en, "Game Speed: "), (.zhCN, "游戏速度：")].allSatisfy { language, name in
            warningText.language = language
            return warningText.string(model.backendStatus.errorText).hasPrefix(name)
        }
    }
    precondition(warningNamesAction(), "unknown result does not name its action: \(model.backendStatus.errorText)")
    // Disconnected toggles stage preferences only. The same command against
    // a live target and any attempt to reconnect must remain blocked.
    precondition(model.backendStatus.admissionIssue(for: DaveTheDiverCommand.setFeature, connected: true) != nil)
    precondition(model.unavailableReason(.connect) != nil && model.unavailableReason(.setValue) != nil)
    precondition(model.featureReason("oxygen") == nil && model.canRefreshFromHost)
    let protectedBefore = step(8), switchesBefore = step(7)
    model.toggle(oxygen)
    waitFor("offline intent after unknown") { model.switches["oxygen"]!.desired && !model.backendStatus.busy }
    precondition(!model.connected && model.active.isEmpty && step(8) == protectedBefore && step(7) == switchesBefore)
    precondition(context.backendRestartAllowed)
    context.restartBackend()
    waitFor("backend restart after unknown") { model.backendStatus.backendAvailable && !model.backendStatus.busy }
    waitFor("inventory after unknown") { model.sources.count == 2 }
    waitFor("persisted restart block") {
        model.liveAvailable && model.canRefreshFromHost && model.sources.count == 2
    }
    precondition(model.connectionDetailText.key == "daveTheDiver.status.restart")
    precondition(warningNamesAction(), "a restarted worker lost the action's name: \(model.backendStatus.errorText)")
    precondition(!model.connected && !model.hostActionsEnabled && model.unavailableReason(.setValue) != nil)
    precondition(model.switches["oxygen"]!.desired && model.active.isEmpty && model.featureReason("oxygen") == nil)
    precondition(step(8) == protectedBefore && step(7) == switchesBefore)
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
    "values": ["gold": 505050, "drones": 0], "frozenFish": 4, "removedStops": 3
]
let bytes = try JSONSerialization.data(withJSONObject: event)
let decoded = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
let line = stateLog.observation(decoded)!
precondition(line.contains("frozen=4 removedStops=3") && line.contains("drones=empty"))
precondition(!line.contains("505050") && stateLog.observation(decoded) == nil)
for (values, condition) in [([String: Int](), "absent"), (["wasabi": 0], "empty"), (["wasabi": 12], "ready")] {
    let service: [String: Any] = ["connected": true, "region": 2, "values": values]
    precondition(stateLog.observation(service)?.contains("wasabi=" + condition) == true)
}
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


def compile_dummy_target(output, *, debug_entitlements=False, identifier="com.example.mgt-fixture"):
    """Compile a minimal ARM64 Mach-O target running CFRunLoopRun on the main thread."""
    with tempfile.TemporaryDirectory(prefix="mgt-dave-target-") as tmp:
        tmp_dir = Path(tmp)
        source = tmp_dir / "target.c"
        source.write_text(
            "#include <CoreFoundation/CoreFoundation.h>\n"
            "static void noop(CFRunLoopTimerRef t, void *info) { (void)t; (void)info; }\n"
            "int main(void) {\n"
            "    CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 3600, 3600, 0, 0, noop, NULL);\n"
            "    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);\n"
            "    CFRunLoopRun();\n"
            "    return 0;\n"
            "}\n"
        )
        subprocess.run([
            "xcrun", "clang", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-framework", "CoreFoundation",
            str(source), "-o", str(output),
        ], check=True)
        cmd = ["codesign", "--force", "--sign", "-", "--identifier", identifier, "--options", "runtime"]
        if debug_entitlements:
            ent = tmp_dir / "entitlements.plist"
            ent.write_bytes(plistlib.dumps({
                "com.apple.security.get-task-allow": True,
                "com.apple.security.cs.disable-library-validation": True,
                "com.apple.security.cs.disable-executable-page-protection": True,
            }))
            cmd += ["--entitlements", str(ent)]
        cmd.append(str(output))
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def check_plugin(worker, root):
    """Drive stopped-game debug-signature setup and legacy Unity plug-in restore."""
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
    compile_dummy_target(executable, debug_entitlements=False, identifier=target["bundleIdentifier"])
    stock_bytes = executable.read_bytes()
    stock_sha = hashlib.sha256(stock_bytes).hexdigest()
    stock_uuid = macho_slice_uuid(executable, architecture="arm64", require_filetype=2)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": target["bundleIdentifier"], "CFBundleExecutable": target["processName"],
    }))
    dep = app / "Resources/Data/dep.bin"
    dep.write_bytes(b"dep-v1")
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = target
    declaration["supportedBuild"]["uuid"] = stock_uuid
    declaration["supportedBuild"]["originalExecutableSHA256"] = stock_sha
    manifest.write_text(json.dumps(declaration))
    reference = module / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {"Resources/Data/dep.bin": hashlib.sha256(b"dep-v1").hexdigest()}}))
    settings = app / "Resources/Data/globalgamemanagers"
    plugin = app / "PlugIns/MGTDaveUnity.bundle"
    helper = module / "native/libMGTCommandMailbox.dylib"
    helper.write_bytes(b"plugin-1")
    original = bytes(160)
    prepared_settings = bytearray(176)
    prepared_settings[31], prepared_settings[64], prepared_settings[80], prepared_settings[104] = 176, 16, 16, 1
    prepared_settings[108:124] = b"\x0c\0\0\0MGTDaveUnity"
    settings.write_bytes(original)
    settings.chmod(0o744)
    spec = dict(schemaVersion=1, original=hashlib.sha256(original).hexdigest(),
                prepared=hashlib.sha256(prepared_settings).hexdigest(), buildSettingsEntry=48,
                followingObjects=1, pluginCountOffset=104, pluginListEnd=108)
    (module / "dave_the_diver.unity_plugin.json").write_text(json.dumps(spec))

    def run(*commands):
        return worker_exchange(worker, manifest, home,
                               [dict(command=name, id=str(i)) for i, name in enumerate(commands)])

    # 1. Stock executable: prepare debug signature without touching Unity settings or installing a plug-in.
    before, = run("status")
    assert before["result"]["preparation"] == "stock" and before["result"]["canLaunch"], before
    assert not before["result"]["liveAvailable"] and not before["result"]["connected"], before
    assert not plugin.exists() and settings.read_bytes() == original
    setup, again = run("prepare", "prepare")
    assert setup["ok"] and again["ok"], (setup, again)
    assert setup["result"]["preparation"] == "prepared" and setup["result"]["canLaunch"], setup
    assert again["result"]["preparation"] == "prepared", again
    assert not plugin.exists() and settings.read_bytes() == original
    assert executable.read_bytes() != stock_bytes
    ent_out = subprocess.run(
        ["codesign", "-d", "--entitlements", ":-", str(executable)],
        check=True, capture_output=True,
    )
    ent_text = (ent_out.stdout + ent_out.stderr).decode("utf-8", errors="ignore")
    assert "com.apple.security.get-task-allow" in ent_text, ent_text
    assert "com.apple.security.cs.disable-library-validation" in ent_text, ent_text

    # 2. Corrupt backup refuses restore without modifying executable.
    backup_dir = next(home.rglob("signature-*"))
    backup_bin = backup_dir / target["processName"]
    assert backup_bin.read_bytes() == stock_bytes
    prepared_bytes = executable.read_bytes()
    backup_bin.write_bytes(b"damaged")
    assert not run("restore")[0]["ok"] and executable.read_bytes() == prepared_bytes
    backup_bin.write_bytes(stock_bytes)

    # 3. Restore returns byte-identical original executable and is idempotent.
    restored, repeated = run("restore", "restore")
    assert restored["ok"] and repeated["ok"], (restored, repeated)
    assert restored["result"]["preparation"] == "stock" and repeated["result"]["preparation"] == "stock"
    assert executable.read_bytes() == stock_bytes

    # 4. Foreign debug-signed executable without MGT record is refused as conflict.
    compile_dummy_target(executable, debug_entitlements=True, identifier=target["bundleIdentifier"])
    foreign_bytes = executable.read_bytes()
    conflict_status, = run("status")
    assert conflict_status["result"]["preparation"] == "conflict", conflict_status
    assert all(not reply["ok"] for reply in run("prepare", "restore"))
    assert executable.read_bytes() == foreign_bytes
    executable.write_bytes(stock_bytes)

    # 5. Legacy Unity plug-in installation is detected as repair and cleanly restored or upgraded.
    data_dir = backup_dir.parent.parent
    legacy_backup = data_dir / "unity-plugin/v1" / f"{hashlib.sha256(original).hexdigest()}.original"
    legacy_backup.parent.mkdir(parents=True, exist_ok=True)
    legacy_backup.write_bytes(original)
    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    legacy_status, = run("status")
    assert legacy_status["result"]["preparation"] == "repair", legacy_status
    legacy_restore, = run("restore")
    assert legacy_restore["ok"] and legacy_restore["result"]["preparation"] == "stock", legacy_restore
    assert settings.read_bytes() == original and not plugin.exists()

    settings.write_bytes(prepared_settings)
    plugin.write_bytes(b"plugin-1")
    upgraded, = run("prepare")
    assert upgraded["ok"] and upgraded["result"]["preparation"] == "prepared", upgraded
    assert settings.read_bytes() == original and not plugin.exists()
    assert run("restore")[0]["result"]["preparation"] == "stock"
    assert executable.read_bytes() == stock_bytes


def build_fixture_mailbox(module, declaration, *, cold):
    native = module / "native"
    native.mkdir()
    # Keep the synthetic build identity beside the translation unit. Resolve
    # all other headers from the module, just as the production build does.
    shutil.copyfile(MODULE / "native/CommandMailbox.c", native / "CommandMailbox.c")
    (native / "SupportedBuildIdentity.h").write_text(
        native_header(declaration["supportedBuild"], game_name=declaration["displayName"])
    )
    subprocess.run([
        "xcrun", "clang", "-dynamiclib", "-arch", "arm64", "-std=c11", "-Wall", "-Wextra",
        *(["-DMGT_DAVE_DIRECT_FIXTURE"] if cold else []),
        "-I", ROOT / "Native/CommandMailbox", "-I", MODULE / "native", native / "CommandMailbox.c",
        MODULE / "tests/fixtures/DaveGame.c", "-o", native / "libMGTCommandMailbox.dylib",
    ], check=True)


def lose_reader(worker, manifest, home, reader):
    """Connect, then have the game kill this worker before it acknowledges an item read."""
    with tempfile.TemporaryDirectory(prefix="mgt-ipc-") as session:
        (Path(session) / "session.json").write_text(json.dumps(dict(version=1, inlineBytes=4096, hostPID=os.getpid())))
        process = subprocess.Popen(
            [str(worker), str(manifest), "--game", MODULE.name], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), MGT_JSONL_SESSION_V1=session),
        )
        try:
            process.stdin.write(b'{"command": "connect", "id": "r1"}\n')
            process.stdin.flush()
            connected = json.loads(process.stdout.readline())
            assert connected.get("ok", True), connected
            reader.write_text(str(process.pid))
            process.stdin.write(b'{"command": "observe_items", "id": "r2"}\n')
            process.stdin.flush()
            assert process.wait(timeout=10) == -signal.SIGKILL
        finally:
            process.kill()
            process.communicate()
            reader.unlink(missing_ok=True)


def check_cold_connect(worker, root):
    """Verify real ARM64 Mach cold bootstrap against running stock and debug-signed processes."""
    home = root / "cold-home"
    module = root / "cold-module"
    module.mkdir()
    manifest = module / "module.json"
    app = home / "Library/Application Support/Steam/steamapps/common/Dave the Diver/DaveTheDiver.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    (app / "Resources/Data").mkdir(parents=True)
    target = dict(processName="DaveColdTarget", bundleIdentifier="com.example.dave-cold")
    executable = app / "MacOS" / target["processName"]
    compile_dummy_target(executable, debug_entitlements=False, identifier=target["bundleIdentifier"])
    stock_bytes = executable.read_bytes()
    stock_sha = hashlib.sha256(stock_bytes).hexdigest()
    stock_uuid = macho_slice_uuid(executable, architecture="arm64", require_filetype=2)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": target["bundleIdentifier"], "CFBundleExecutable": target["processName"],
    }))
    dep = app / "Resources/Data/dep.bin"
    dep.write_bytes(b"cold-dep")
    declaration = json.loads((MODULE / "module.json").read_text())
    declaration["targetApplication"] = dict(
        processName=target["processName"], bundleIdentifier="",
        executablePathSuffix=f"MacOS/{target['processName']}",
    )
    declaration["supportedBuild"]["uuid"] = stock_uuid
    declaration["supportedBuild"]["originalExecutableSHA256"] = stock_sha
    manifest.write_text(json.dumps(declaration))
    reference = module / "dave_the_diver.installed_source_hashes.json"
    reference.write_text(json.dumps({"files": {"Resources/Data/dep.bin": hashlib.sha256(b"cold-dep").hexdigest()}}))

    build_fixture_mailbox(module, declaration, cold=True)

    signed_worker = root / "DaveColdWorkerSigned"
    shutil.copy2(worker, signed_worker)
    subprocess.run([
        "codesign", "--force", "--sign", "-", "--timestamp=none",
        "--entitlements", str(MODULE / "signing/trainer-entitlements.plist"),
        str(signed_worker),
    ], check=True, capture_output=True)

    with tempfile.TemporaryDirectory(prefix="mgt-dave-cold-", dir="/private/tmp") as rendezvous:
        previous_rdv = os.environ.get("MGT_MAILBOX_RENDEZVOUS_DIR")
        os.environ["MGT_MAILBOX_RENDEZVOUS_DIR"] = rendezvous

        def run(*requests):
            return worker_exchange(signed_worker, manifest, home, list(requests))

        try:
            # 1. Stock-signed running process: detected as verified, never injected, diagnostics still work.
            stock_proc = subprocess.Popen([str(executable)])
            try:
                st, diag = run(
                    dict(command="status", id="s1"),
                    dict(command="diagnostics", id="d1"),
                )
                assert st["ok"] and st["result"]["directState"] == "verified", st
                assert not st["result"]["liveAvailable"] and not st["result"]["connected"], st
                assert st["result"]["pid"] == stock_proc.pid, st
                assert diag["ok"], diag
                assert list(Path(rendezvous).iterdir()) == []
                assert executable.read_bytes() == stock_bytes
            finally:
                stock_proc.terminate()
                stock_proc.wait(timeout=5)

            # 2. Prepare debug signature via real worker command, then launch already-running target (Order A).
            prep, = run(dict(command="prepare", id="p1"))
            assert prep["ok"] and prep["result"]["preparation"] == "prepared", prep

            proc1 = subprocess.Popen([str(executable)])
            try:
                # Discovery must NOT inject or create a mailbox socket.
                disc, = run(dict(command="status", id="s2"))
                assert disc["ok"] and disc["result"]["directState"] == "ready", disc
                assert disc["result"]["liveAvailable"] and not disc["result"]["connected"], disc
                assert disc["result"]["pid"] == proc1.pid, disc
                assert list(Path(rendezvous).iterdir()) == []

                # Cold connect via Arm64MachBootstrap, oxygen lock -> release -> disconnect, warm reconnect.
                conn, lock_on, lock_off, disc_reply, reconn = run(
                    dict(command="connect", id="c1"),
                    dict(command="set_feature", id="f1", params={"feature": "oxygen", "enabled": True}),
                    dict(command="set_feature", id="f2", params={"feature": "oxygen", "enabled": False}),
                    dict(command="disconnect", id="x1"),
                    dict(command="connect", id="c2"),
                )
                assert conn["ok"] and conn["result"]["connected"], conn
                assert "oxygen" in conn["result"]["available"] and "oxygen" not in conn["result"]["active"], conn
                assert lock_on["ok"] and "oxygen" in lock_on["result"]["active"], lock_on
                assert lock_off["ok"] and "oxygen" not in lock_off["result"]["active"], lock_off
                assert disc_reply["ok"] and not disc_reply["result"]["connected"], disc_reply
                assert reconn["ok"] and reconn["result"]["connected"], reconn

                # Unresolved journal entry persists across worker restart and blocks connect without replay.
                lstart = subprocess.run(
                    ["ps", "-p", str(proc1.pid), "-o", "lstart="],
                    check=True, capture_output=True, text=True, env=dict(os.environ, TZ="UTC", LC_ALL="C"),
                ).stdout.strip()
                identity = "ps-utc-v1:" + " ".join(lstart.split())
                journal_path = home / "Library/Application Support/MacGamingTrainer/dave_the_diver/runtime-recovery.json"
                journal_path.parent.mkdir(parents=True, exist_ok=True)
                journal_path.write_text(json.dumps({
                    "schemaVersion": 1,
                    "pid": proc1.pid,
                    "identity": identity,
                    "requests": [{
                        "id": "lost-1", "method": "set_feature", "requestId": None,
                        "outcome": "unknown", "receipt": None,
                    }],
                }))
                blocked_status, blocked_connect = run(
                    dict(command="status", id="s3"),
                    dict(command="connect", id="c3"),
                )
                assert blocked_status["ok"] and blocked_status["result"]["liveRestartRequired"], blocked_status
                assert not blocked_connect["ok"] and blocked_connect["error"]["code"] == "outcome_unknown", blocked_connect
                assert blocked_connect["error"]["earlierAction"] is True, blocked_connect
            finally:
                proc1.terminate()
                proc1.wait(timeout=5)

            # 3. Replacement process retires prior lifetime block and cold-connects cleanly.
            reader = root / "reader.pid"
            proc2 = subprocess.Popen([str(executable)], env=dict(os.environ, MGT_DAVE_FIXTURE_READER=str(reader)))
            try:
                st2, conn2 = run(
                    dict(command="status", id="s4"),
                    dict(command="connect", id="c4"),
                )
                assert st2["ok"] and not st2["result"]["liveRestartRequired"] and st2["result"]["liveAvailable"], st2
                assert conn2["ok"] and conn2["result"]["connected"] and conn2["result"]["pid"] == proc2.pid, conn2

                # A worker lost during a read leaves a receipt that only the next Connect meets.
                lose_reader(signed_worker, manifest, home, reader)
                kept, again = run(dict(command="connect", id="c5"), dict(command="connect", id="c6"))
                for refused in (kept, again):
                    assert refused["error"]["code"] == "outcome_unknown", refused
                    assert refused["error"]["earlierAction"] is True, refused
            finally:
                proc2.terminate()
                proc2.wait(timeout=5)
        finally:
            if previous_rdv is None:
                os.environ.pop("MGT_MAILBOX_RENDEZVOUS_DIR", None)
            else:
                os.environ["MGT_MAILBOX_RENDEZVOUS_DIR"] = previous_rdv
    print("dave_the_diver_cold_connect_ok")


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
    build_worker(MODULE.name, worker, optimize=False, direct=True)
    check_plugin(worker, directory)
    check_cold_connect(worker, directory)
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
            "infiniteWasabi", "infiniteStamina", "patientCustomers", "perfectServiceResult", "fishFarmIgnoreDensity",
            "moneyMultiplier", "itemMultiplier", "noMaterialConsume",
        )]
        + [["waterCrops", "one_shot", "water_crops", "", ""], ["ripenCrops", "one_shot", "ripen_crops", "", ""],
           ["breedFish", "one_shot", "breed_fish", "", ""]]
        + [[key, "value", "set_game_speed" if key == "gameSpeed" else "set_value", "value", ""] for key in (
            "oxygenLevel", "oxygenCapacity", "rounds", "magazine", "swimSpeed", "drones", "traps",
            "depthBonus", "hitGrace", "breathTime", "gameSpeed", "carryCapacity", "gold", "bei", "chefFlame",
            "followers", "wasabi", "stamina", "lootPrice", "cargoPrice", "research", "trust", "serving", "likes",
            "charm", "tips", "otherSales", "battery", "damageMultiplier", "itemCount",
        )]
        + [[key, "value", "set_multiplier", "value", ""] for key in ("moneyMultiplierRate", "itemMultiplierRate")],
        "DaveTheDiver", "daveTheDiver", ["decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
    )
    harness.write_text(HARNESS + catalog + main_actor_entrypoint(LIVE + JOURNEY))
    binary = directory / "DaveHost"
    for language in ("en", "zh-CN"):
        shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", directory / f"{language}.lproj")
    build_offline_fixture("dave_the_diver_model", games=(MODULE.name,), output=binary,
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
    build_fixture_mailbox(directory, declaration, cold=False)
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
