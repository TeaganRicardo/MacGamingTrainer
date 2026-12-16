"""Hades I shortcut catalog, conflict/reflow rules, bilingual labels, and room-shortcut dispatch."""

MGT_PLATFORM = "macos"

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from swift_test_compiler import compile_swift_test

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades I shortcut/workbench semantics")

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

WORKER = r'''
import json, pathlib, sys, time
log_path = pathlib.Path(__file__).with_suffix(".commands.jsonl")
state_path = pathlib.Path(__file__).with_suffix(".state.json")
for raw in sys.stdin:
    req = json.loads(raw)
    cmd = req["command"]
    with log_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    state = json.loads(state_path.read_text(encoding="utf-8"))
    if cmd == "list_profiles":
        hold = log_path.parent / "hold-profiles-read"
        while hold.exists():
            time.sleep(0.01)
    elif cmd == "apply_world_exit":
        params = req.get("params", {})
        lease = {
            "room": params["room"],
            "leaseToken": "lease-exit-1",
        }
        if "reward" in params:
            lease["reward"] = params["reward"]
        state["world"]["doors"][0]["activeLease"] = lease
        state_path.write_text(json.dumps(state), encoding="utf-8")
    elif cmd == "cancel_world_exit":
        state["world"]["doors"][0]["activeLease"] = None
        state_path.write_text(json.dumps(state), encoding="utf-8")
    elif cmd == "apply_world_occurrence":
        params = req.get("params", {})
        state["world"]["occurrence"] = {
            "target": params["targetID"],
            "leaseToken": "lease-occ-1",
        }
        state_path.write_text(json.dumps(state), encoding="utf-8")
    elif cmd == "cancel_world_occurrence":
        state["world"]["occurrence"] = None
        state_path.write_text(json.dumps(state), encoding="utf-8")
    elif cmd == "set_feature":
        params = req.get("params", {})
        feature = params.get("feature")
        features = state.setdefault("features", {})
        if feature == "gameSpeed":
            # A test holds the reply for one requested speed until it removes the file.
            hold = pathlib.Path(__file__).parent / ("hold-speed-" + str(params["value"]))
            while hold.exists():
                time.sleep(0.01)
            actual = params["value"] if state["connected"] else None
            features["gameSpeed"] = {"desired": params["value"], "actual": actual, "active": actual is not None}
        else:
            features[feature] = params.get("value")
        state_path.write_text(json.dumps(state), encoding="utf-8")
    elif cmd == "disable_all":
        state["features"] = {}
        state["activeFeatures"] = {}
        state["dormantFeatures"] = {}
        state_path.write_text(json.dumps(state), encoding="utf-8")
    reply = {
        "type": "result",
        "id": req["id"],
        "protocolVersion": 6,
        "moduleProtocolVersion": MODULE_VERSION,
        "gameID": "hades",
        "ok": True,
        "result": {"profiles": []} if cmd == "list_profiles" else {} if cmd == "catalog" else state,
    }
    print(json.dumps(reply), flush=True)
'''

HARNESS = r'''
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

func pump(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func wait(_ message: String, timeout: TimeInterval = 4, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { pump(0.02) }
    check(condition(), message)
}

@MainActor
@main struct HadesShortcutSemanticsMain {
    static func main() throws {
        let python = URL(fileURLWithPath: CommandLine.arguments[1])
        let worker = URL(fileURLWithPath: CommandLine.arguments[2])
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        let stateURL = worker.deletingPathExtension().appendingPathExtension("state.json")

        // 1. Catalog order, derived defaults, conflict refusal, disableAll lock, and reflow.
        let ordered = HadesWorkbenchCatalog.orderedShortcutActions
        check(ordered.count == 24 && Set(ordered).count == 24, "expected 24 distinct Hades shortcuts")
        check(ordered.last == .disableAll, "disableAll must stay last in registry")
        let expectedBoons: [HadesShortcutAction] = [
            .boonRarityEnabled, .openSellTraits,
        ]
        check(HadesWorkbenchCatalog.shortcutActions(in: .boons) == expectedBoons,
              "boons shortcuts must match visible workbench order")
        let expectedResources: [HadesShortcutAction] = [
            .moneyMultiplierEnabled, .resourceMultiplierEnabled, .generateFishing,
        ]
        check(HadesWorkbenchCatalog.shortcutActions(in: .resources) == expectedResources,
              "resources shortcuts must match visible workbench order")
        let expectedRooms: [HadesShortcutAction] = [
            .applyWorldExit, .applyWorldOccurrence, .generateChamberObject, .generateChaosGate,
            .spawnOlympian, .spawnPickup, .spawnSpecial,
        ]
        check(HadesWorkbenchCatalog.shortcutActions(in: .rooms) == expectedRooms,
              "rooms shortcuts must match visible workbench order")

        let defaultLayout = HadesShortcutStore.defaultLayout()
        check(defaultLayout[.disableAll] == TrainerHotkeyLayout.disableAllChord,
              "disableAll default chord drifted from Control+Option+Backspace")
        check(defaultLayout[.decreaseGameSpeed]?.displayText == "⌃⌥−", "decreaseGameSpeed default chord")
        check(defaultLayout[.increaseGameSpeed]?.displayText == "⌃⌥+", "increaseGameSpeed default chord")
        check(defaultLayout[.autoFishing]?.displayText == "⌃⌥8", "autoFishing default chord")
        check(defaultLayout[.freezeTightDeadline]?.displayText == "⌃⌥9", "freezeTightDeadline default chord")
        check(defaultLayout[.boonRarityEnabled]?.displayText == "⌃⌥W", "boonRarityEnabled default chord")
        check(defaultLayout[.openSellTraits]?.displayText == "⌃⌥E", "openSellTraits default chord")
        check(!defaultLayout.values.contains { ["⌃⌥0", "⌃⌥Q"].contains($0.displayText) },
              "retired acquisition chords were reassigned by default")
        check(defaultLayout[.moneyMultiplierEnabled]?.displayText == "⌃⌥R", "moneyMultiplierEnabled default chord")
        check(defaultLayout[.resourceMultiplierEnabled]?.displayText == "⌃⌥T", "resourceMultiplierEnabled default chord")
        check(defaultLayout[.generateFishing]?.displayText == "⌃⌥Y", "generateFishing default chord")
        check(defaultLayout[.applyWorldExit]?.displayText == "⌃⌥U", "applyWorldExit default chord")
        check(defaultLayout[.applyWorldOccurrence]?.displayText == "⌃⌥I", "applyWorldOccurrence default chord")
        check(defaultLayout[.generateChamberObject]?.displayText == "⌃⌥O", "generateChamberObject default chord")
        check(defaultLayout[.generateChaosGate]?.displayText == "⌃⌥P", "generateChaosGate default chord")
        check(defaultLayout[.spawnOlympian]?.displayText == "⌃⌥A", "spawnOlympian default chord")
        check(defaultLayout[.spawnPickup]?.displayText == "⌃⌥S", "spawnPickup default chord")
        check(defaultLayout[.spawnSpecial]?.displayText == "⌃⌥D", "spawnSpecial default chord")
        check(Set(defaultLayout.values.map(TrainerHotkeyLayout.identity)).count == 24,
              "default chords collided")

        // Stale stored disableAll override or collision with another action is evicted cleanly.
        let seededDefaults = InMemoryDefaults()
        let customX = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
        seededDefaults.set(customX.payload, forKey: "hades.shortcut.disableAll")
        seededDefaults.set(TrainerHotkeyLayout.disableAllChord.payload, forKey: "hades.shortcut.applyWorldExit")
        seededDefaults.set(defaultLayout[.applyWorldOccurrence]!.payload, forKey: "hades.shortcut.generateChaosGate")
        let retiredIDs = ["acquireChaosPair", "acquireExactBoon"]
        for id in retiredIDs { seededDefaults.set(customX.payload, forKey: "hades.shortcut." + id) }
        var store = HadesShortcutStore(defaults: seededDefaults)
        for id in retiredIDs {
            check(HadesShortcutAction(rawValue: id) == nil, "retired acquisition ID can receive hotkeys")
            check(seededDefaults.object(forKey: "hades.shortcut." + id) == nil,
                  "retired local acquisition shortcut survived cleanup")
        }
        check(store.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord,
              "retired disableAll override won registration")
        check(store.chord(.applyWorldExit) != TrainerHotkeyLayout.disableAllChord,
              "another action claimed disableAll chord")
        check(store.chord(.generateChaosGate) == defaultLayout[.applyWorldOccurrence],
              "valid override for generateChaosGate lost during reflow")
        check(store.chord(.applyWorldOccurrence) != store.chord(.generateChaosGate),
              "reflow failed to move applyWorldOccurrence away from custom collision")
        check(store.set(.disableAll, chord: customX) == .conflict(.disableAll),
              "disableAll accepted rebinding")
        check(store.set(.generateChamberObject, chord: TrainerHotkeyLayout.disableAllChord) == .conflict(.disableAll),
              "reserved disableAll chord was reassigned")
        check(store.set(.generateChamberObject, chord: defaultLayout[.applyWorldExit]!) == .conflict(.applyWorldExit),
              "conflicting assignment did not identify owning action")
        store.reset()
        check(store.chord(.generateChaosGate) == defaultLayout[.generateChaosGate],
              "reset did not restore derived layout")

        var oldProfile: [String: Any] = ["_layoutVersion": 1, "generateFishing": customX.payload]
        for id in retiredIDs { oldProfile[id] = customX.payload }
        check(store.applyProfile(oldProfile) == .applied && store.chord(.generateFishing) == customX
              && retiredIDs.allSatisfy { store.payload()[$0] == nil },
              "import reassigned or kept a retired acquisition shortcut")

        // 2. Only the active native language is displayed on a HadesWorldReward.
        let reward = HadesWorldReward(
            id: "ZeusUpgrade",
            kind: "boon",
            names: ["zh-CN": "宙斯", "en": "Zeus"],
            doorAllowed: true,
            group: .olympian,
            section: "olympians",
            sectionNames: nil
        )
        check(reward.name(language: .en) == "Zeus", "EN reward label leaked Chinese: \(reward.name(language: .en))")
        check(reward.name(language: .zhCN) == "宙斯", "ZH reward label leaked English: \(reward.name(language: .zhCN))")
        let sameNameReward = HadesWorldReward(
            id: "Same",
            kind: "special",
            names: ["zh-CN": "Chaos", "en": "Chaos"],
            doorAllowed: true,
            group: .special,
            section: "special",
            sectionNames: nil
        )
        check(sameNameReward.name(language: .zhCN) == "Chaos", "duplicate zh/en reward label repeated itself")

        // 3. Real HadesTrainerModel room shortcut dispatch & hotkey audio feedback.
        var playedSounds: [TrainerHotkeyFeedback] = []
        let nativeLog = worker.deletingLastPathComponent().appendingPathComponent("Hades.log")
        try Data("seed\n".utf8).write(to: nativeLog)
        let session = TrainerBackendSession(client: BackendClient(process:
            BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
        let model = makeFixtureModel(HadesGameModule.self, session: session,
            logSink: TrainerLogSink(url: worker.deletingLastPathComponent().appendingPathComponent("fixture.log")),
            backendScriptURL: worker) {
            HadesTrainerModel(services: $0, defaults: InMemoryDefaults(),
                              runLogDirectoryURL: worker.deletingLastPathComponent(),
                              hotkeyFeedback: { playedSounds.append($0) })
        }
        wait("model backend ready") { model.backendAvailable && model.connected && !model.busy }
        check(model.selectedChamberObject == "trove" && model.canSelectChamberObject,
              "model did not select initial chamber object")

        func sentCommands() -> [[String: Any]] {
            guard let raw = try? String(contentsOf: commandLog, encoding: .utf8) else { return [] }
            return raw.split(separator: "\n").compactMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
            }
        }

        // Dispatch generate_chamber_object via global shortcut on chosen object ("purge").
        model.selectedChamberObject = "purge"
        let beforeObject = sentCommands().count
        model.performShortcut(HadesShortcutAction.generateChamberObject.rawValue)
        wait("generateChamberObject shortcut dispatched") {
            !model.busy && sentCommands().count == beforeObject + 1
        }
        let objectCmd = sentCommands().last!
        check(objectCmd["command"] as? String == "generate_chamber_object"
              && (objectCmd["params"] as? [String: Any])?["object"] as? String == "purge"
              && (objectCmd["params"] as? [String: Any])?["roomId"] as? String == "run:room:1",
              "generateChamberObject shortcut sent wrong params: \(objectCmd)")

        // Dispatch apply_world_exit then cancel_world_exit on toggle via shortcut.
        let beforeExit = sentCommands().count
        model.performShortcut(HadesShortcutAction.applyWorldExit.rawValue)
        wait("applyWorldExit shortcut dispatched") {
            !model.busy && sentCommands().count == beforeExit + 1 && model.selectedWorldExitLease != nil
        }
        check(sentCommands().last?["command"] as? String == "apply_world_exit", "expected apply_world_exit")
        model.performShortcut(HadesShortcutAction.applyWorldExit.rawValue)
        wait("cancel_world_exit via shortcut") {
            !model.busy && sentCommands().count == beforeExit + 2 && model.selectedWorldExitLease == nil
        }
        check(sentCommands().last?["command"] as? String == "cancel_world_exit", "expected cancel_world_exit")

        // Dispatch apply_world_occurrence then cancel_world_occurrence via shortcut.
        let beforeOcc = sentCommands().count
        model.performShortcut(HadesShortcutAction.applyWorldOccurrence.rawValue)
        wait("applyWorldOccurrence shortcut dispatched") {
            !model.busy && sentCommands().count == beforeOcc + 1 && model.worldOccurrenceLease != nil
        }
        check(sentCommands().last?["command"] as? String == "apply_world_occurrence", "expected apply_world_occurrence")
        model.performShortcut(HadesShortcutAction.applyWorldOccurrence.rawValue)
        wait("cancel_world_occurrence via shortcut") {
            !model.busy && sentCommands().count == beforeOcc + 2 && model.worldOccurrenceLease == nil
        }
        check(sentCommands().last?["command"] as? String == "cancel_world_occurrence", "expected cancel_world_occurrence")

        // Dispatch open_sell_traits via shortcut when allowed, and reject when unavailable.
        let beforeSell = sentCommands().count
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.openSellTraits.rawValue)
        wait("openSellTraits shortcut dispatched") {
            !model.busy && sentCommands().count == beforeSell + 1 && playedSounds.count == 1
        }
        check(sentCommands().last?["command"] as? String == "open_sell_traits" && playedSounds == [.completed],
              "openSellTraits shortcut did not dispatch with .completed sound")

        // When room targets disappear, shortcuts refuse with warning without calling backend.
        var emptyState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
        emptyState["canOpenSellTraits"] = false
        emptyState["world"] = [
            "roomId": "run:room:2", "doors": [], "canFish": false,
            "canChaos": false, "objects": [], "occurrenceTargets": [],
        ]
        try JSONSerialization.data(withJSONObject: emptyState).write(to: stateURL, options: .atomic)
        model.refreshFromHost()
        wait("empty room state observed") { !model.busy && model.world?.roomId == "run:room:2" }

        let beforeRefused = sentCommands().count
        let refusals: [(HadesShortcutAction, String)] = [
            (.openSellTraits, "hades.purgingPool.unavailable"),
            (.applyWorldExit, "hades.worldActions.noExit"),
            (.applyWorldOccurrence, "hades.occurrence.noTarget"),
            (.generateChamberObject, "hades.chamberObject.empty"),
        ]
        for (action, expectedKey) in refusals {
            model.performShortcut(action.rawValue)
            pump(0.03)
            check(model.feedback?.text.key == expectedKey && model.feedback?.tone == .warning
                  && playedSounds.last == .rejected,
                  "shortcut \(action.rawValue) did not explain the unavailable destination or rejected sound")
        }
        check(sentCommands().count == beforeRefused, "refused room/sell shortcut reached backend")

        // 4. Hotkey audio feedback for toggles (.enabled/.deferred/.unconfirmed/.disabled), game speed, and disableAll.
        var stateObj = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
        func writeStateAndRefresh(_ mutate: (inout [String: Any]) -> Void) throws {
            mutate(&stateObj)
            try JSONSerialization.data(withJSONObject: stateObj).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("refreshed state") { !model.busy }
        }

        // 4a. Toggle ON -> .enabled when activeFeatures reports true.
        playedSounds.removeAll()
        stateObj["activeFeatures"] = ["invincibility": true]
        try JSONSerialization.data(withJSONObject: stateObj).write(to: stateURL, options: .atomic)
        model.performShortcut(HadesShortcutAction.invincibility.rawValue)
        wait("invincibility ON settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.enabled], "expected .enabled sound, got \(playedSounds)")

        // 4b. Toggle OFF -> .disabled.
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.invincibility.rawValue)
        wait("invincibility OFF settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.disabled], "expected .disabled sound, got \(playedSounds)")

        // 4c. Toggle ON -> .deferred when dormantFeatures reports true.
        playedSounds.removeAll()
        stateObj["activeFeatures"] = [:]
        stateObj["dormantFeatures"] = ["fullGodGauge": true]
        try JSONSerialization.data(withJSONObject: stateObj).write(to: stateURL, options: .atomic)
        model.performShortcut(HadesShortcutAction.fullGodGauge.rawValue)
        wait("fullGodGauge dormant ON settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.deferred], "expected .deferred sound when dormant, got \(playedSounds)")

        // 4d. Toggle ON while connected+heroReady with neither active nor dormant -> .unconfirmed + notice.
        playedSounds.removeAll()
        stateObj["activeFeatures"] = [:]
        stateObj["dormantFeatures"] = [:]
        try JSONSerialization.data(withJSONObject: stateObj).write(to: stateURL, options: .atomic)
        model.performShortcut(HadesShortcutAction.infiniteAmmo.rawValue)
        wait("infiniteAmmo unconfirmed ON settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.unconfirmed], "expected .unconfirmed sound, got \(playedSounds)")
        check(model.feedback?.text.key == "hades.shortcut.unconfirmed" && model.feedback?.tone == .information,
              "expected hades.shortcut.unconfirmed notice, got \(String(describing: model.feedback))")

        // 4e. Game speed +/- -> .completed, clamped -> .rejected.
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        wait("increaseGameSpeed settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.completed], "expected .completed for increaseGameSpeed, got \(playedSounds)")
        try writeStateAndRefresh { state in
            state["features"] = ["gameSpeed": ["desired": 0.0, "actual": 0.0, "active": false]]
        }
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.decreaseGameSpeed.rawValue)
        pump(0.03)
        check(playedSounds == [.rejected], "expected .rejected when speed clamped at 0.0, got \(playedSounds)")

        // 4e2. A second speed press steps from the first press's speed, and the
        // first reply never moves it back (#1206 RG-16).
        try writeStateAndRefresh { state in
            state["features"] = ["gameSpeed": ["desired": 1.0, "actual": 1.0, "active": false]]
        }
        check(model.number(.gameSpeed) == 1.0, "speed fixture did not start at 1.0")
        func speedRequests() -> [Double] {
            sentCommands().compactMap { command in
                guard command["command"] as? String == "set_feature",
                      let params = command["params"] as? [String: Any],
                      params["feature"] as? String == "gameSpeed" else { return nil }
                return params["value"] as? Double
            }
        }
        let speedRequestsBefore = speedRequests().count
        let holdFirst = worker.deletingLastPathComponent().appendingPathComponent("hold-speed-1.1")
        let holdSecond = worker.deletingLastPathComponent().appendingPathComponent("hold-speed-1.2")
        try Data().write(to: holdFirst)
        try Data().write(to: holdSecond)
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(model.number(.gameSpeed) == 1.2, "a second speed press did not step from the first press: \(model.number(.gameSpeed))")
        wait("first speed request held by the worker") { speedRequests().count == speedRequestsBefore + 1 }
        try FileManager.default.removeItem(at: holdFirst)
        wait("first speed reply projected while the second is held") {
            speedRequests().count == speedRequestsBefore + 2 && model.observedFeature(.gameSpeed)?.number == 1.1
        }
        check(model.number(.gameSpeed) == 1.2, "the first speed reply moved the requested speed back")
        try FileManager.default.removeItem(at: holdSecond)
        wait("second speed reply settled") {
            !model.busy && playedSounds.count == 2 && model.observedFeature(.gameSpeed)?.number == 1.2
        }
        check(Array(speedRequests().suffix(2)) == [1.1, 1.2] && model.number(.gameSpeed) == 1.2
              && playedSounds == [.completed, .completed],
              "rapid speed presses sent \(speedRequests().suffix(2)), ended at \(model.number(.gameSpeed)), sounds \(playedSounds)")

        // If the worker is slow enough to fill its queue, refusing the newest
        // submission must not erase the latest speed already accepted.
        try writeStateAndRefresh { state in
            state["features"] = ["gameSpeed": ["desired": 1.0, "actual": 1.0, "active": false]]
        }
        try Data().write(to: holdFirst)
        try Data().write(to: holdSecond)
        let beforeCapacity = speedRequests().count
        playedSounds.removeAll()
        for _ in 0..<65 {
            model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        }
        check(model.number(.gameSpeed) == 7.5 && playedSounds.isEmpty, "expected one active and 64 queued speed requests")
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(model.backendStatus.errorCode == "backend_queue_full" && playedSounds == [.rejected]
              && model.number(.gameSpeed) == 7.5, "an unsent speed press displaced an accepted request")
        wait("the first speed request filled the active slot") { speedRequests().count == beforeCapacity + 1 }
        try FileManager.default.removeItem(at: holdFirst)
        wait("one speed queue slot freed") { speedRequests().count == beforeCapacity + 2 }
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(model.number(.gameSpeed) == 7.6, "the new press did not step from the latest accepted request")
        try FileManager.default.removeItem(at: holdSecond)
        wait("speed backlog settled") { !model.busy && playedSounds.count == 67 }
        let admitted = (11...76).map { Double($0) / 10 }
        check(Array(speedRequests().dropFirst(beforeCapacity)) == admitted && model.number(.gameSpeed) == 7.6
              && playedSounds.filter { $0 == .rejected }.count == 1,
              "rejected speed was sent or an accepted speed was lost")

        // 4f. Disable All shortcut -> .disabled on success, and .deferred when disconnected toggle.
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.disableAll.rawValue)
        wait("disableAll shortcut settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.disabled], "expected .disabled for disableAll, got \(playedSounds)")

        try writeStateAndRefresh { state in
            state["connected"] = false
            state["heroReady"] = false
            state["features"] = [:]
            state["activeFeatures"] = [:]
            state["dormantFeatures"] = [:]
        }
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.invincibility.rawValue)
        wait("offline toggle settled") { !model.busy && playedSounds.count == 1 }
        check(playedSounds == [.deferred], "expected .deferred for offline toggle ON, got \(playedSounds)")

        // Hold an independent read so the previous target's speed commands
        // are still queued when the target exits and the next press is detached.
        model.hostTargetLifetimeChanged(observation: .init(isRunning: true, launchGeneration: 1, processIdentifier: 42))
        session.targetLifetimeChanged()
        try writeStateAndRefresh { state in
            state["connected"] = true
            state["features"] = ["gameSpeed": ["desired": 1.0, "actual": 1.0]]
        }
        let holdProfiles = worker.deletingLastPathComponent().appendingPathComponent("hold-profiles-read")
        try Data().write(to: holdProfiles)
        model.listProfiles()
        wait("independent read held") { sentCommands().last?["command"] as? String == "list_profiles" && model.busy }
        playedSounds.removeAll()
        let beforeSpeedTargetExit = speedRequests().count
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(model.number(.gameSpeed) == 1.2 && speedRequests().count == beforeSpeedTargetExit,
              "the attached speed fixture did not queue behind the read")
        var detachedState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
        detachedState["connected"] = false
        detachedState["heroReady"] = false
        detachedState["features"] = ["gameSpeed": ["desired": 1.0]]
        try JSONSerialization.data(withJSONObject: detachedState).write(to: stateURL, options: .atomic)
        model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 1))
        session.invalidateTargetObservation()
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(!model.connected && model.number(.gameSpeed) == 1.1 && playedSounds.isEmpty,
              "the detached press counted speed requests for the retired target")
        // A later observation must not discard an admitted detached intent.
        model.hostTargetLifetimeChanged(observation: .init(isRunning: true, launchGeneration: 2, processIdentifier: 77))
        session.targetLifetimeChanged()
        check(model.number(.gameSpeed) == 1.1, "target launch discarded queued detached speed")
        try FileManager.default.removeItem(at: holdProfiles)
        wait("new detached speed settled after stale requests were refused") {
            !model.busy && playedSounds.count == 3
        }
        check(Array(speedRequests().dropFirst(beforeSpeedTargetExit)) == [1.1] && model.number(.gameSpeed) == 1.1
              && model.observedFeature(.gameSpeed)?.actualNumber == nil && playedSounds == [.rejected, .rejected, .completed],
              "an attached request was replayed or the detached command did not settle independently")

        // #1226 can retire the trusted observation without a PID change or
        // disconnect. A new press must not step from the canceled requests.
        try writeStateAndRefresh { state in
            state["connected"] = true
            state["pid"] = 77
            state["heroReady"] = true
            state["features"] = ["gameSpeed": ["desired": 1.0, "actual": 1.0]]
        }
        check(model.connected && model.pid == 77 && model.heroReady, "same-PID fixture did not reconnect")
        try Data().write(to: holdProfiles)
        model.listProfiles()
        wait("profile read holds the worker during reset") {
            sentCommands().last?["command"] as? String == "list_profiles" && model.busy
        }
        let beforeResetSpeed = speedRequests().count
        playedSounds.removeAll()
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        check(model.number(.gameSpeed) == 1.2 && speedRequests().count == beforeResetSpeed,
              "pre-reset speed requests were not both queued")
        let oldOwnerGeneration = model.runtimeOwnerGeneration
        let handle = try FileHandle(forWritingTo: nativeLog)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("App.cpp:1488 DBG| App.Reset Start\n".utf8))
        try handle.close()
        wait("native reset expires the old observation") {
            model.runtimeOwnerGeneration != oldOwnerGeneration && model.status == "waiting"
        }
        check(model.connected && model.pid == 77 && !model.heroReady && playedSounds.isEmpty,
              "the observation did not retire while staying attached and before the old callbacks")
        model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
        try FileManager.default.removeItem(at: holdProfiles)
        wait("post-reset speed settled") { !model.busy && playedSounds.count == 3 }
        let postResetSpeeds = Array(speedRequests().dropFirst(beforeResetSpeed))
        check(postResetSpeeds == [1.1] && model.number(.gameSpeed) == 1.1
              && playedSounds == [.rejected, .rejected, .completed],
              "one press after a same-PID reset sent \(postResetSpeeds), expected only [1.1]")

        session.stop(suppressTerminationError: true)
        print("hades_shortcut_semantics_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades-shortcuts-") as td:
    folder = Path(td)
    worker_path = folder / "worker.py"
    module_ver = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]
    worker_path.write_text(WORKER.replace("MODULE_VERSION", str(module_ver)), encoding="utf-8")

    initial_state = {
        "connected": True,
        "pid": 42,
        "heroReady": True,
        "health": 50,
        "maxHealth": 100,
        "money": 25,
        "rerolls": 3,
        "canOpenSellTraits": True,
        "target": {"heroId": "run:hero:1"},
        "world": {
            "roomId": "run:room:1",
            "doors": [{
                "id": "door:1",
                "doorToken": "fixture-exit:1",
                "number": 1,
                "roomName": "A_Combat02",
                "roomKind": "combat",
                "reward": "RoomRewardMoneyDrop",
                "targets": [
                    {"kind": "reward", "id": "RoomRewardMaxHealthDrop", "enabled": True},
                    {"kind": "roomCategory", "id": "combat", "enabled": True, "acceptsReward": True},
                ],
            }],
            "canFish": True,
            "canChaos": True,
            "objects": ["trove", "purge"],
            "occurrenceTargets": [{"id": "charon", "kind": "shop", "sourceId": "charon"}],
        },
    }
    worker_path.with_suffix(".state.json").write_text(json.dumps(initial_state), encoding="utf-8")

    main_path = folder / "main.swift"
    main_path.write_text(HARNESS, encoding="utf-8")
    binary = folder / "hades-shortcuts"
    compile_swift_test(
        games=("hades",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            main_path,
        ],
        output=binary,
        cwd=ROOT,
    )
    result = subprocess.run([str(binary), PYTHON, str(worker_path)], cwd=ROOT, text=True, capture_output=True)
    if result.returncode != 0:
        raise AssertionError(f"hades-shortcuts failed ({result.returncode}):\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}")
    assert "hades_shortcut_semantics_ok" in result.stdout, result.stdout
    print(result.stdout.strip())
