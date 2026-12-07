"""Hades II model/typed API/real Host-session behavior without foreground activation."""

MGT_PLATFORM = "macos"

import json
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from macos_fixture_policy import launch_fixture, FixtureWorker
from hades2_flow_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades2 live-trait model flow test")

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

worker = r'''
import argparse, json, pathlib, sys, time
p=argparse.ArgumentParser(); p.add_argument('--game', required=True); args=p.parse_args()
log_path=pathlib.Path(__file__).with_suffix('.commands.jsonl')
ready_path=pathlib.Path(__file__).with_suffix('.ready')
ready_path.write_text('ready', encoding='utf-8')
for raw in sys.stdin:
    req=json.loads(raw)
    with log_path.open('a', encoding='utf-8') as handle:
        handle.write(json.dumps(req, sort_keys=True) + '\n')
    observation = pathlib.Path(__file__).with_suffix('.observation.json')
    result = json.loads(observation.read_text()) if observation.exists() else {'connected':True}
    if req['command'] == 'hold':
        release = pathlib.Path(__file__).with_suffix('.release_hold')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
    if req['command'] == 'late-observation':
        release = pathlib.Path(__file__).with_suffix('.release')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        result = {'health': 999, 'lastAction': {
            'requestId': req['id'], 'command': 'remove_trait', 'outcome': 'completed',
        }}
    if req['command'] == 'stale-pid':
        result = {'connected': True, 'pid': 4141, 'health': 999}
    if req['command'] == 'queued-observation':
        result = {'health': 999}
    if req['command'] == 'reset_desired':
        # The backend's transport-free reset retains the retired attachment PID.
        result = {'connected': False, 'pid': 5151}
    if req['command'] == 'set_desired':
        feature = req['params']['feature']; value = req['params']['value']
        hold_feature = pathlib.Path(__file__).with_suffix('.hold_feature')
        if hold_feature.exists():
            release_feature = pathlib.Path(__file__).with_suffix('.release_feature')
            deadline = time.monotonic() + 5
            while not release_feature.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
        if feature == 'gameSpeed': result['gameSpeed'] = value
        else:
            result.setdefault('desiredFeatures', {})[feature] = value
            if not (pathlib.Path(__file__).with_suffix('.no_activate').exists()):
                result.setdefault('activeFeatures', {})[feature] = value
        if observation.exists(): observation.write_text(json.dumps(result))
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':__MGT_MODULE_PROTOCOL__,'gameID':args.game,'ok':True,
        'result':result,
    }), flush=True)
'''

harness = r'''
import Combine
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

func commands(at url: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func makeBoon(
    id: String,
    group: String,
    kind: String = "trait",
    sourceID: String = "Artemis",
    nativeChoice: Bool = false,
    acquisitionMode: String = "",
    targetID: String? = nil,
    rarities: [String] = [],
    supportsLevel: Bool = false
) -> BoonOption {
    BoonOption(
        id: id,
        name: id,
        englishName: id,
        category: group == "exact" ? "角色奖励" : "Character Rewards",
        englishCategory: "Character Rewards",
        kind: kind,
        group: group,
        targetID: targetID ?? (id.hasPrefix("trait:") ? String(id.dropFirst("trait:".count)) : id),
        officialName: true,
        sectionTitle: sourceID,
        englishSectionTitle: sourceID,
        sourceId: sourceID,
        sourceName: sourceID,
        sourceEnglishName: sourceID,
        nativeChoice: nativeChoice,
        nativeChoiceTitle: nativeChoice ? "奖励选择" : "",
        nativeChoiceEnglishTitle: nativeChoice ? "Reward Choice" : "",
        acquisitionMode: acquisitionMode,
        rarities: rarities,
        supportsLevel: supportsLevel,
        sortSection: group == "exact" ? 25 : 30,
        sortGroup: 1,
        sortOrder: 1
    )
}

func makeTrait(
    family: String = "directSpecial",
    lifecycleState: String = "",
    linkedTrait: String = "",
    linkedDisplayName: String = "",
    linkedEnglishName: String = "",
    canAdvanceLifecycle: Bool = false,
    canSetRemainingUses: Bool = false,
    canExpire: Bool = false,
    levelCapability: TraitLevelCapability = .increaseOne,
    rarityCapability: TraitRarityCapability = .setExact,
    removalCapability: TraitRemovalCapability = .singleInstanceForce
) -> CurrentRunTrait {
    CurrentRunTrait(
        generationID: "generation-55",
        runID: "run-table-1",
        instanceID: "4242",
        name: "OmegaExplodeBoon",
        displayName: "爆裂欧米伽",
        englishName: "Omega Explosion",
        family: family,
        sourceID: "Icarus",
        sourceName: "伊卡洛斯",
        sourceEnglishName: "Icarus",
        level: 2,
        rarity: "Rare",
        availableRarities: ["Common", "Rare", "Epic", "Heroic"],
        sameNameCount: 1,
        remainingUses: nil,
        lifecycleState: lifecycleState,
        linkedTrait: linkedTrait,
        linkedDisplayName: linkedDisplayName,
        linkedEnglishName: linkedEnglishName,
        canAdvanceLifecycle: canAdvanceLifecycle,
        canSetRemainingUses: canSetRemainingUses,
        canExpire: canExpire,
        levelCapability: levelCapability,
        levelReason: "",
        rarityCapability: rarityCapability,
        rarityReason: "",
        removalCapability: removalCapability,
        removalReason: "",
        removalScopeAllMatching: false,
        deferredIssue: nil
    )
}

func requireTargetParams(
    _ command: [String: Any],
    expectedFamily: String = "directSpecial",
    expectedTargetLevel: Int? = nil,
    expectedRarity: String? = nil
) {
    guard let params = command["params"] as? [String: Any] else {
        fail("missing params: \(command)")
    }
    check(params["generationId"] as? String == "generation-55", "generation snapshot lost")
    check(params["runId"] as? String == "run-table-1", "run snapshot lost")
    check(params["instanceId"] as? String == "4242", "instance snapshot lost")
    check(params["trait"] as? String == "OmegaExplodeBoon", "trait identity lost")
    check(params["family"] as? String == expectedFamily, "family identity lost")
    check(params["expectedLevel"] as? Int == 2, "expected level lost")
    check(params["expectedRarity"] as? String == "Rare", "expected rarity lost")
    check(params["expectedSameNameCount"] as? Int == 1, "same-name snapshot lost")
    if let expectedTargetLevel {
        check(params["targetLevel"] as? Int == expectedTargetLevel, "requested target level lost")
    } else {
        check(params["targetLevel"] == nil, "unexpected target-level parameter")
    }
    if let expectedRarity {
        check(params["rarity"] as? String == expectedRarity, "requested rarity lost")
    } else {
        check(params["rarity"] == nil, "unexpected rarity parameter")
    }
}

@main
struct Main {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fail("expected python + worker") }
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        try? FileManager.default.removeItem(at: commandLog)

        func waitForWorkerReady(_ url: URL, timeout: TimeInterval = 4.0) {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if FileManager.default.fileExists(atPath: url.path) { return }
                pump(0.02)
            }
            fail("backend worker did not become ready before timeout")
        }

        func waitForCommandCount(_ expected: Int, timeout: TimeInterval = 4.0) {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if commands(at: commandLog).count >= expected { return }
                pump(0.02)
            }
            fail("backend worker did not receive expected command count \(expected): \(commands(at: commandLog))")
        }

        func withModel(
            expectedNewCommands: Int, targetOccupied: Bool = false, _ body: (Hades2TrainerModel) -> Void
        ) throws {
            let ready = worker.deletingPathExtension().appendingPathExtension("ready")
            try? FileManager.default.removeItem(at: ready)
            let before = commands(at: commandLog).count
            let process = BackendProcess(
                executableURL: python,
                argumentsPrefix: ["-u"],
                forceKillDelay: 0.10
            )
            let session = TrainerBackendSession(
                client: BackendClient(process: process),
                acquireTargetOwnership: targetOccupied ? { .occupied(ownerPID: nil) } : nil
            )
            try session.start(
                descriptor: Hades2GameModule.descriptor,
                backendScriptURL: worker,
                applyPayload: { _ in },
                resetGameState: {},
                log: { _ in }
            )
            waitForWorkerReady(ready)
            let model = makeFixtureModel(Hades2GameModule.self, session: session,
                logSink: TrainerLogSink(url: worker.deletingLastPathComponent().appendingPathComponent("model.log"))) {
                Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults())
            }
            model.connected = true
            model.status = "ready"
            model.scene = "run"
            model.capabilities["traitMutation"] = true
            body(model)

            let expectedTotal = before + expectedNewCommands
            if expectedNewCommands > 0 {
                waitForCommandCount(expectedTotal)
            } else {
                // The worker is already proven ready, so this window checks that
                // capability/model guards do not enqueue a command at all.
                pump(0.20)
            }
            check(
                commands(at: commandLog).count == expectedTotal,
                "model flow emitted wrong command count: expected \(expectedTotal), got \(commands(at: commandLog))"
            )
            session.stop()
            pump(0.15)
        }

        try withModel(expectedNewCommands: 0, targetOccupied: true) { model in
            model.connected = false
            check(!model.canEditDesired, "an occupied target offered edits that the session cannot accept")
            check(!model.canDisableAll, "an occupied target left Disable All enabled")
            let originalSpeed = model.gameSpeed
            let originalRarity = model.boonRarityTarget
            let originalMultiplier = model.damageMultiplier
            let originalGathering = model.gatheringProbabilities[.flora]
            let originalChaos = model.chaosGateProbability
            var featureAccepted: Bool?
            var rarityAccepted: Bool?
            var disableAllAccepted: Bool?
            model.feature(.invincibility, value: true, completion: { featureAccepted = $0 })
            model.setGameSpeed("2.0")
            model.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: true,
                                completion: { rarityAccepted = $0 })
            model.setMultiplier("damageMultiplier", text: "5")
            model.setGatheringProbability(.flora, probability: 75)
            model.setChaosGateProbability(50)
            model.disableAll(completion: { disableAllAccepted = $0 })
            model.performShortcut(.disableAll)
            model.performShortcut(.increaseGameSpeed)
            model.performShortcut(.invincibility)
            let rejectedSpeedEdit = model.completeTextEdit(.gameSpeed, text: "2.0", generation: model.editGeneration)
            let rejectedMultiplierEdit = model.completeTextEdit(.multiplier("damageMultiplier"), text: "5", generation: model.editGeneration)
            check(featureAccepted == false && !model.invincibility, "the rejected toggle changed the visible value")
            check(model.gameSpeed == originalSpeed && rejectedSpeedEdit == String(format: "%.1f", originalSpeed),
                  "the rejected speed changed the visible value")
            check(model.damageMultiplier == originalMultiplier && rejectedMultiplierEdit == "1",
                  "the rejected multiplier changed the visible value")
            check(model.gatheringProbabilities[.flora] == originalGathering,
                  "the rejected gathering probability changed the visible value")
            check(model.chaosGateProbability == originalChaos,
                  "the rejected chaos probability changed the visible value")
            check(rarityAccepted == false && model.boonRarityTarget == originalRarity
                && !model.boonForceLegendary && !model.boonForceDuo, "the rejected rarity changed the visible value")
            check(disableAllAccepted == false, "the occupied Disable All call did not fail closed")
        }
        let trait = makeTrait()
        let chaosTrait = makeTrait(
            family: "chaos",
            lifecycleState: "curse",
            linkedTrait: "ChaosHealthBlessing",
            linkedDisplayName: "丰盛",
            linkedEnglishName: "Affluence",
            canAdvanceLifecycle: true
        )
        try withModel(expectedNewCommands: 1) { $0.setTraitLevel(trait, targetLevel: "5") }
        try withModel(expectedNewCommands: 1) { $0.setTraitRarity(trait, rarity: "Epic") }
        try withModel(expectedNewCommands: 1) { $0.removeTrait(trait) }
        try withModel(expectedNewCommands: 1) { $0.advanceTraitLifecycle(chaosTrait) }

        let sent = commands(at: commandLog)
        check(sent.count == 4, "expected exactly four live-trait commands, got \(sent)")
        check(sent[0]["command"] as? String == "set_trait_level", "wrong level command")
        check(sent[1]["command"] as? String == "set_trait_rarity", "wrong rarity command")
        check(sent[2]["command"] as? String == "remove_trait", "wrong removal command")
        check(sent[3]["command"] as? String == "advance_trait_lifecycle", "wrong Chaos lifecycle command")
        requireTargetParams(sent[0], expectedTargetLevel: 5)
        requireTargetParams(sent[1], expectedRarity: "Epic")
        requireTargetParams(sent[2])
        requireTargetParams(sent[3], expectedFamily: "chaos")

        // Trait-specific capability and row semantics fail closed before the
        // backend transport boundary. Presentation scene is deliberately not
        // an independent native-action gate.
        try withModel(expectedNewCommands: 0) { model in
            let blocked = makeTrait(
                levelCapability: .none,
                rarityCapability: .none,
                removalCapability: .none
            )
            model.setTraitLevel(blocked, targetLevel: "5")
            model.setTraitRarity(blocked, rarity: "Epic")
            model.removeTrait(blocked)
            model.advanceTraitLifecycle(blocked)
            model.capabilities["traitMutation"] = false
            model.scene = "loading"
            model.setTraitLevel(trait, targetLevel: "5")
            model.setTraitRarity(trait, rarity: "Heroic")
            model.removeTrait(trait)
            model.advanceTraitLifecycle(chaosTrait)
            model.capabilities["traitMutation"] = true
            model.scene = "run"
            model.setTraitLevel(trait, targetLevel: "2")
            model.setTraitLevel(trait, targetLevel: "1")
            model.setTraitLevel(trait, targetLevel: "not-a-level")
        }
        check(commands(at: commandLog).count == 4, "guarded trait operation reached backend transport")

        // Exact acquisition is a separate catalog surface. Individual exact
        // targets do not leak back into Character Rewards, but their source can
        // still synthesize the native choice entry point.
        let exact = makeBoon(
            id: "trait:CritBonusBoon",
            group: "exact",
            nativeChoice: true,
            acquisitionMode: "direct",
            rarities: ["Common", "Rare", "Epic", "Heroic"],
            supportsLevel: true
        )
        let special = makeBoon(id: "TalentDrop", group: "special", kind: "consumable", sourceID: "Selene")
        let echo = makeBoon(id: "echo:lastRun:ZeusWeaponBoon", group: "exact",
                           sourceID: "Echo", acquisitionMode: "echoLastRunExact")
        try withModel(expectedNewCommands: 1) { model in
            model.capabilities["acquireExactReward"] = true
            model.capabilities["spawnReward"] = false
            model.boons = [exact, special, echo]
            check(model.exactBoonOptions.map(\.id) == [exact.id, echo.id], "exact catalog omitted a native acquisition source")
            check(!model.specialRewardOptions.contains { $0.id == exact.id }, "exact trait leaked into Character Rewards")
            check(model.specialRewardOptions.contains { $0.id == special.id }, "non-boon character reward disappeared")
            check(model.specialRewardOptions.contains { $0.id == "native-choice:Artemis" }, "native character choice entry disappeared")
            model.selectedExactBoon = exact.id
            model.acquisitionLevel = "3"
            check(model.acquireExactBoon(exact.id), "exact acquisition was rejected")
        }
        let afterExact = commands(at: commandLog)
        check(afterExact.count == 5, "exact acquisition did not emit one command: \(afterExact)")
        check(afterExact[4]["command"] as? String == "spawn_reward", "exact acquisition used the wrong command")
        guard let exactParams = afterExact[4]["params"] as? [String: Any] else { fail("exact acquisition params missing") }
        check(exactParams["reward"] as? String == exact.id, "exact acquisition lost reward identity")
        check(exactParams["rarity"] as? String == "Heroic" && exactParams["level"] as? Int == 3,
              "exact acquisition did not forward independent rarity and stack level")

        // Deterministic Chaos acquisition carries both native TraitData identities
        // in one one-shot request; row ids and localized labels never cross the
        // typed Hades request boundary.
        let chaosBlessing = makeBoon(
            id: "chaos:blessing:ChaosHealthBlessing",
            group: "exact",
            sourceID: "Chaos",
            acquisitionMode: "chaosBlessing",
            targetID: "ChaosHealthBlessing",
            rarities: ["Common", "Rare", "Epic"],
            supportsLevel: false
        )
        let chaosCurse = makeBoon(
            id: "chaos:curse:ChaosDamageCurse",
            group: "exact",
            sourceID: "Chaos",
            acquisitionMode: "chaosCurse",
            targetID: "ChaosDamageCurse"
        )
        try withModel(expectedNewCommands: 1) { model in
            model.capabilities["acquireChaosPair"] = true
            model.boons = [chaosBlessing, chaosCurse]
            model.selectedChaosBlessing = chaosBlessing.id
            model.selectedChaosCurse = chaosCurse.id
            model.acquisitionRarity = "Epic"
            check(model.acquireChaosPair(
                blessingReward: chaosBlessing.id,
                curseReward: chaosCurse.id
            ), "Chaos pair acquisition was rejected")
        }
        let afterChaosPair = commands(at: commandLog)
        check(afterChaosPair.count == 6, "Chaos pair acquisition did not emit one command: \(afterChaosPair)")
        check(afterChaosPair[5]["command"] as? String == "acquire_chaos_pair", "Chaos pair used the wrong command")
        guard let chaosParams = afterChaosPair[5]["params"] as? [String: Any] else {
            fail("Chaos pair acquisition params missing")
        }
        check(chaosParams["blessing"] as? String == "ChaosHealthBlessing", "Chaos blessing identity drifted")
        check(chaosParams["curse"] as? String == "ChaosDamageCurse", "Chaos curse identity drifted")
        check(chaosParams["rarity"] as? String == "Epic", "Chaos pair lost selected rarity")
        check(chaosParams["level"] == nil, "nonstackable Chaos pair forwarded a level")
        check(chaosParams["encounters"] == nil, "Chaos pair overrode native duration: \(chaosParams)")

        // The same Core level editor serves multiple native targets. A target
        // change resets its draft; unchanged observations retain the draft.
        try withModel(expectedNewCommands: 0) { model in
            model.boons = [exact, chaosBlessing, chaosCurse]
            model.selectedExactBoon = exact.id
            check(model.activateAcquisition(.exact), "exact target could not activate")
            model.acquisitionLevel = "7"
            model.selectedChaosBlessing = chaosBlessing.id
            model.selectedChaosCurse = chaosCurse.id
            check(model.activateAcquisition(.chaos), "Chaos target could not activate")
            check(model.acquisitionLevel == "1", "Hades II retained another target's draft level")
            model.acquisitionLevel = "4"
            check(model.activateAcquisition(.chaos), "unchanged Chaos target lost its selection")
            check(model.acquisitionLevel == "4", "unchanged Chaos target reset the level draft")
            check(model.activateAcquisition(.exact), "return to exact target refused")
            check(model.acquisitionLevel == "1", "returning to exact reused the Chaos level draft")
        }

        // The shipped model owns decoding and completion on this path. No
        // native view, field editor, window or foreground activation is used.
        let observation = worker.deletingPathExtension().appendingPathExtension("observation.json")
        func writeObservation(speed: Double, pid: Int = 4141) throws {
            let value: [String: Any] = ["connected": true, "status": "ready", "scene": "run",
                "pid": pid,
                "gameSpeed": speed, "capabilities": ["setFeature": true],
                "featureSupport": ["gameSpeed": true, "invincibility": true],
                "desiredFeatures": ["invincibility": false], "activeFeatures": ["invincibility": false]]
            try JSONSerialization.data(withJSONObject: value).write(to: observation)
        }
        try writeObservation(speed: 1.0)
        let observedSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python)))
        let folder = worker.deletingLastPathComponent()
        let logSink = TrainerLogSink(gameID: Hades2GameModule.descriptor.id,
            homeDirectory: folder.appendingPathComponent("isolated-log-home"))
        var target = TrainerTargetObservation(isRunning: true, launchGeneration: 0, processIdentifier: 4141)
        let monitor = TrainerTargetProcessMonitor(snapshot: { target })
        let detached = makeFixtureModel(Hades2GameModule.self, session: observedSession, logSink: logSink) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("detached-run-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        detached.hostTargetLifetimeChanged(observation: target)
        check(!observedSession.isStarted, "a module lifetime notification started the worker")
        // A temporary stand-in for the game's own log; never the real one.
        let runLogFolder = folder.appendingPathComponent("run-log", isDirectory: true)
        try FileManager.default.createDirectory(at: runLogFolder, withIntermediateDirectories: true)
        let runLog = runLogFolder.appendingPathComponent("Hades II.log")
        try Data("seed\n".utf8).write(to: runLog)
        let context = TrainerGameContext<Hades2GameModule>(session: observedSession,
            backendScriptURL: worker, logSink: logSink, targetMonitor: monitor) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: runLogFolder,
                shortcutDefaults: InMemoryDefaults())
        }
        let observedModel = context.model
        func waitFor(_ description: String, _ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !predicate() && Date() < deadline { pump(0.01) }
            check(predicate(), description)
        }
        waitFor("model failed initial observation") { observedModel.backendAvailable && observedModel.connected && !observedModel.busy }
        logSink.flush()
        guard logSink.currentSessionURL() != nil else { fail("startup did not open a target log session") }
        let startupLog = try String(contentsOf: logSink.currentLogURL(), encoding: .utf8)
        check(startupLog.contains("请求 scan · "), "startup request was not recorded in the target session")

        // Runtime refresh is event-driven. A connected, idle model sends no
        // background requests. One observed reset/ready cycle in the game log
        // yields one status refresh, and that refresh waits for the session to
        // become idle instead of being dropped or repeated.
        // Keep the observation window long enough to expose delayed recurring requests.
        let noPollingObservationWindow: TimeInterval = 3.0
        let idleBaseline = commands(at: commandLog).count
        pump(noPollingObservationWindow)
        check(commands(at: commandLog).count == idleBaseline,
              "idle connected model sent background requests: \(Array(commands(at: commandLog).dropFirst(idleBaseline)))")
        let releaseHold = worker.deletingPathExtension().appendingPathExtension("release_hold")
        var holdDone: Bool?
        observedSession.send("hold", operation: "hold", announceSuccess: false, completion: { holdDone = $0 })
        waitFor("held request did not start") { commands(at: commandLog).last?["command"] as? String == "hold" }
        let runLogHandle = try FileHandle(forWritingTo: runLog)
        try runLogHandle.seekToEnd()
        try runLogHandle.write(contentsOf: Data((
            "[MainThread] App.cpp INFO| App.Reset Start\n"
            + "[MainThread] World.cpp INFO| Finished loadScreen onExit (0.25 seconds)\n").utf8))
        try runLogHandle.close()
        waitFor("runtime-ready event was not observed while the session was busy") {
            logSink.flush()
            guard let session = logSink.currentSessionURL() else { return false }
            let runtimeLog = session.appendingPathComponent("runtime.log")
            return ((try? String(contentsOf: runtimeLog, encoding: .utf8)) ?? "").contains("runtime event=runtime_ready")
        }
        check(holdDone == nil && observedModel.busy, "the held request settled before the lifecycle event arrived")
        try Data().write(to: releaseHold)
        waitFor("deferred lifecycle refresh did not run once the session was idle") {
            holdDone != nil && !observedModel.busy
                && commands(at: commandLog).dropFirst(idleBaseline).contains { $0["command"] as? String == "status" }
        }
        pump(noPollingObservationWindow)
        let lifecycleCommands = commands(at: commandLog).dropFirst(idleBaseline).compactMap { $0["command"] as? String }
        check(lifecycleCommands == ["hold", "runtime_reset", "status"],
              "one lifecycle event did not yield exactly one deferred refresh: \(lifecycleCommands)")
        check(observedModel.connected && observedModel.status == "ready",
              "the lifecycle refresh did not restore the observed runtime state")
        let beforeCommit = commands(at: commandLog).count
        let commit = observedModel.completeTextEdit(.gameSpeed, text: "1.7", generation: observedModel.editGeneration)
        check(commit == "1.7", "explicit numeric commit was not normalized")
        waitFor("explicit commit did not finish") { commands(at: commandLog).count == beforeCommit + 1 && !observedModel.busy }
        check(observedModel.gameSpeed == 1.7, "committed observation was not projected")
        let featureBefore = commands(at: commandLog).count
        var featureDone: Bool? = nil
        observedModel.feature(.invincibility, value: true, completion: { featureDone = $0 })
        waitFor("desired/active feature receipt was not delivered") { featureDone != nil && !observedModel.busy }
        check(featureDone == true && observedModel.invincibility && observedModel.activeFeatures["invincibility"] == true,
              "desired state and runtime observation diverged")
        check(!observedModel.isFeatureActivationPending(.invincibility),
              "completed feature intent stayed pending")
        check(commands(at: commandLog).count == featureBefore + 1, "feature intent was replayed")
        // Request-scoped activationPending: while an enable intent is in flight,
        // the presentation is pending; on reply without active confirmation,
        // it flips immediately to mismatch instead of holding a 0.9 s timer.
        let holdFeature = worker.deletingPathExtension().appendingPathExtension("hold_feature")
        let releaseFeature = worker.deletingPathExtension().appendingPathExtension("release_feature")
        let noActivate = worker.deletingPathExtension().appendingPathExtension("no_activate")
        try Data().write(to: holdFeature)
        try Data().write(to: noActivate)
        var unconfirmedDone: Bool? = nil
        observedModel.feature(.infiniteHealth, value: true, completion: { unconfirmedDone = $0 })
        check(observedModel.isFeatureActivationPending(.infiniteHealth),
              "in-flight feature enable did not mark activationPending")
        check(observedModel.featurePresentation(.infiniteHealth, enabled: true).phase == .pending,
              "in-flight feature phase did not resolve to .pending")
        try Data().write(to: releaseFeature)
        waitFor("unconfirmed feature reply did not complete") { unconfirmedDone != nil && !observedModel.busy }
        check(unconfirmedDone == true && !observedModel.isFeatureActivationPending(.infiniteHealth),
              "completed feature intent kept activationPending beyond reply")
        check(observedModel.featurePresentation(.infiniteHealth, enabled: true).phase == .mismatch,
              "unconfirmed feature enable did not immediately enter .mismatch on reply")
        try? FileManager.default.removeItem(at: holdFeature)
        try? FileManager.default.removeItem(at: releaseFeature)
        try? FileManager.default.removeItem(at: noActivate)
        var disableDone: Bool? = nil
        observedModel.feature(.infiniteHealth, value: false, completion: { disableDone = $0 })
        waitFor("feature reset did not complete") { disableDone != nil && !observedModel.busy }
        try writeObservation(speed: 2.3)
        observedModel.refreshFromHost()
        waitFor("external observation did not refresh") { observedModel.gameSpeed == 2.3 && !observedModel.busy }
        let beforeInvalid = commands(at: commandLog).count
        let rejected = observedModel.completeTextEdit(.gameSpeed, text: "invalid", generation: observedModel.editGeneration)
        check(rejected == "2.3" && observedModel.feedbackNotice != nil,
              "invalid explicit edit did not restore observed value and feedback")
        check(commands(at: commandLog).count == beforeInvalid, "invalid edit crossed the transport boundary")
        var receiptKeys: [String] = []
        let notices = observedModel.feedbackCenter.$notice.compactMap { $0?.text.key }.sink { receiptKeys.append($0) }
        var lateDone: Bool?
        observedSession.send("late-observation", operation: "late", announceSuccess: false,
            completion: { lateDone = $0 })
        waitFor("late request did not start") { commands(at: commandLog).last?["command"] as? String == "late-observation" }
        var queuedObservationDone: Bool?
        observedSession.send("queued-observation", operation: "queued", announceSuccess: false,
            completion: { queuedObservationDone = $0 })
        try writeObservation(speed: 2.1, pid: 5151)
        target = .init(isRunning: true, launchGeneration: 1, processIdentifier: 5151)
        monitor.refresh()
        check(!observedModel.connected && observedModel.pid == nil && context.services.targetObservation == target,
              "target replacement retained the previous observation")
        let release = worker.deletingPathExtension().appendingPathExtension("release")
        try Data().write(to: release)
        waitFor("new lifetime was not projected") { observedModel.connected && observedModel.pid == 5151 && !observedModel.busy }
        check(lateDone == true && receiptKeys.contains("hades2.receipt.completed"),
              "target invalidation discarded the late request's verified action receipt")
        check(queuedObservationDone == false,
              "target invalidation did not cancel the previous target's queued request")
        check(!commands(at: commandLog).contains { $0["command"] as? String == "queued-observation" },
              "the previous target's queued request crossed the transport boundary")
        check(observedModel.health != 999, "a sparse reply adopted runtime state from the previous lifetime")
        notices.cancel()

        var mismatchedDone: Bool?
        observedSession.send("stale-pid", operation: "stale", announceSuccess: false,
            completion: { mismatchedDone = $0 })
        waitFor("stale PID reply did not settle") { mismatchedDone != nil && !observedModel.busy }
        check(mismatchedDone == true && observedModel.connected && observedModel.pid == 5151 && observedModel.health != 999,
              "late reply adopted the previous target PID after rapid replacement")

        // Quit freezes automatic work while the already-admitted request
        // settles. The process can exit and be replaced during that drain.
        try FileManager.default.removeItem(at: release)
        var quitReply: Bool?
        observedSession.send("late-observation", operation: "quit-drain", announceSuccess: false,
            completion: { quitReply = $0 })
        waitFor("quit-drain request did not start") { commands(at: commandLog).last?["command"] as? String == "late-observation" }
        context.beginTermination()
        target = .init(isRunning: false, launchGeneration: 1)
        monitor.refresh()
        target = .init(isRunning: true, launchGeneration: 2, processIdentifier: 6161)
        monitor.refresh()
        try Data().write(to: release)
        waitFor("quit did not drain the pending reply") { quitReply != nil && !observedModel.busy }
        check(quitReply == true && observedModel.health != 999,
              "quit admitted the previous target's runtime observation after exit")
        let beforeShutdown = commands(at: commandLog).count
        var shutdownFinished = false
        context.prepareForTermination { shutdownFinished = true }
        waitFor("quit did not finish module cleanup and stop its worker") { shutdownFinished && !observedSession.isStarted }
        let shutdownCommands = commands(at: commandLog).dropFirst(beforeShutdown).compactMap { $0["command"] as? String }
        check(shutdownCommands == ["reset_desired", "disconnect"],
              "quit issued runtime cleanup that could attach the replacement target: \(shutdownCommands)")
        try withModel(expectedNewCommands: 1) { model in
            model.connected = false
            check(model.canEditDesired, "detached edits require ownership, not a connection")
            model.feature(.invincibility, value: true)
        }
        print("hades2_live_trait_model_flow_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-live-trait-model-flow-") as td:
    td = Path(td)
    worker_path = td / "worker.py"
    main_path = td / "main.swift"
    binary = td / "live_trait_model_flow"
    home = td / "home"
    home.mkdir()
    worker_path.write_text(textwrap.dedent(worker.replace("__MGT_MODULE_PROTOCOL__", str(json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"]))), encoding="utf-8")
    main_path.write_text(textwrap.dedent(harness), encoding="utf-8")

    compile_swift_test(
        games=("hades2",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            main_path,
        ],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    env = dict(os.environ)
    env["HOME"] = str(home)
    env["CFFIXED_USER_HOME"] = str(home)
    proc = launch_fixture(
        [str(binary), FixtureWorker(PYTHON), str(worker_path)],
        journey="hades2.live_trait_flow", budgets=JOURNEY_BUDGETS,
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
        print(proc.stdout)
        print(proc.stderr)
        raise SystemExit(proc.returncode)
    assert "hades2_live_trait_model_flow_ok" in proc.stdout, proc.stdout
    print(proc.stdout.strip())
