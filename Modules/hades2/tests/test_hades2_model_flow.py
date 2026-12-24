# mgt-test: macos
"""Hades II model, native panels and Save Editor with simulated workers."""


import json
import os
import shutil
import sys
import tempfile
import textwrap
from pathlib import Path
sys.path[:0] = [str(Path(__file__).resolve().parents[3] / "tests"), str(Path(__file__).parent / "fixtures")]
from macos_fixture_policy import launch_fixture, FixtureWorker
from hades2_flow_journey_budgets import JOURNEY_BUDGETS
from swiftpm_offline_fixture import build_offline_fixture
from hades2_panels_ui import run_panel_journeys, stage_panel_sources
from hades2_save_editor_ui import run_save_editor_ui, stage_save_editor_sources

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
attached = True
for raw in sys.stdin:
    req=json.loads(raw)
    with log_path.open('a', encoding='utf-8') as handle:
        handle.write(json.dumps(req, sort_keys=True) + '\n')
    observation = pathlib.Path(__file__).with_suffix('.observation.json')
    result = json.loads(observation.read_text()) if observation.exists() else {'connected':True}
    if req['command'] == 'scan':
        hold = pathlib.Path(__file__).with_suffix('.hold_discovery_scan')
        deadline = time.monotonic() + 5
        while hold.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
    if req['command'] == 'status' and pathlib.Path(__file__).with_suffix('.hold_status').exists():
        result['money'] = 999
        release = pathlib.Path(__file__).with_suffix('.release_status')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
    if req['command'] == 'status' and pathlib.Path(__file__).with_suffix('.reject_foreground_probe').exists():
        print(json.dumps({
            'type': 'result', 'id': req['id'], 'protocolVersion': 6,
            'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': False,
            'targetScope': {'kind': 'process', 'pid': result['pid']},
            'error': {'code': 'fixture_foreground_failed', 'presentation': 'fixture.foreground.failed',
                      'presentationArguments': []},
        }), flush=True)
        continue
    for command, fixture in [('status', 'foreground_probe'), ('spawn_reward', 'foreground_follower')]:
        if req['command'] == command and pathlib.Path(__file__).with_suffix('.hold_' + fixture).exists():
            release = pathlib.Path(__file__).with_suffix('.release_' + fixture)
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
            assert release.exists(), fixture
    if req['command'] == 'runtime_reset':
        release = pathlib.Path(__file__).with_suffix('.release_runtime_reset')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        if attached:
            result.update(status='waiting', scene='loading', capabilities={'diagnostics': True})
        else:
            result = {'connected': False, 'status': 'disconnected'}
    if req['command'] == 'set_resource':
        assert req['params']['resource'] == 'Money'
        amount = req['params']['amount']
        if amount in (224, 777):
            # Hold the active edit for the detach race. A stale edit that is
            # dispatched incorrectly must not hide the stale status frame.
            release = pathlib.Path(__file__).with_suffix('.release_resource')
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
        result['money'] = amount
        observation.write_text(json.dumps(result))
    if req['command'] == 'disconnect' and observation.exists():
        attached = False
        result = {'connected': False, 'status': 'disconnected', 'pid': result['pid']}
    if req['command'] == 'connect':
        attached = True
    if req['command'] == 'fixture.log-burst-b':
        print(f"MGT-REQUEST {req['id']} same-target-marker-B", file=sys.stderr, flush=True)
    if req['command'] == 'fixture.wrong-pid-failure':
        pid = req['params'].get('pid')
        print(json.dumps({
            'type': 'result', 'id': req['id'], 'protocolVersion': 6,
            'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': False,
            'state': {'connected': True, 'pid': pid} if pid is not None else {'profiles': []},
            'targetScope': {'kind': 'process', 'pid': pid} if pid is not None else {'kind': 'independent'},
            'error': {'code': 'fixture_failure', 'presentation': 'fixture.failure',
                      'diagnostic': 'wrong-PID-failure-marker' if pid is not None else 'retired-independent-marker'},
        }), flush=True)
        continue
    if req['command'] == 'fixture.log-unterminated':
        print(f"MGT-REQUEST {req['id']} final-unterminated-marker", file=sys.stderr, end='', flush=True)
        break
    if req['command'] == 'diagnostics':
        hold = pathlib.Path(__file__).with_suffix('.hold_diagnostics')
        if hold.exists():
            print(f"MGT-REQUEST {req['id']} request-A-buffered", file=sys.stderr, flush=True)
            pathlib.Path(__file__).with_suffix('.captured_diagnostics').touch()
            release = pathlib.Path(__file__).with_suffix('.release_diagnostics')
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
            print(f"MGT-REQUEST {req['id']} request-A-late", file=sys.stderr, flush=True)
        else:
            print("worker-unscoped-marker", file=sys.stderr, flush=True)
            print(f"MGT-REQUEST {req['id']} diagnostic-marker-{result.get('pid')}", file=sys.stderr, flush=True)
        connected = result.get('connected') is True
        checks = [{
            'id': 'process', 'name': 'hades2.diagnostics.check.process',
            'detail': str(result.get('pid', 'unavailable')), 'ok': connected,
            'status': 'passed' if connected else 'unknown',
        }]
        if connected:
            result['runtimeDiagnostics'] = {'gameSpeedAppliedValue': 1.75}
            if pathlib.Path(__file__).with_suffix('.diagnostics_speed_error').exists():
                result['featureErrorPresentations'] = {'gameSpeed': 'fixture.speed.error'}
            checks.append({'id': 'featureSupport.gameSpeed', 'name': 'fixture.speed.check',
                           'detail': 'fixture.speed.available', 'ok': True, 'status': 'passed'})
        result = {'state': result, 'checks': checks}
    if req['command'] == 'late-observation':
        release = pathlib.Path(__file__).with_suffix('.release')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        result = {'health': 999, 'lastAction': {
            'requestId': req['id'], 'command': 'remove_trait', 'outcome': 'completed',
        }, 'currentRunTraits': [{'generationId': 'retired-generation', 'runId': 'retired-run',
                                 'instanceId': '4242', 'name': 'OmegaExplodeBoon'}],
            'worldActions': {'exits': [], 'occurrence': {'target': 'npc:Nemesis', 'leaseToken': 'retired-occurrence'}}}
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
    scope = {'kind': 'observation'}
    state = result.get('state', result)
    if isinstance(state.get('pid'), int):
        scope = {'kind': 'process', 'pid': state['pid']}
    print(json.dumps({
        'type':'result','id':req['id'],'protocolVersion':6,
        'moduleProtocolVersion':__MGT_MODULE_PROTOCOL__,'gameID':args.game,'ok':True,
        'result':result,'targetScope':scope,
    }), flush=True)
    if req['command'] == 'fixture.log-burst-a':
        release = pathlib.Path(__file__).with_suffix('.release_burst_a')
        deadline = time.monotonic() + 5
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert release.exists(), 'Host did not enter the first reply callback'
        print(f"MGT-REQUEST {req['id']} same-target-marker-A", file=sys.stderr, flush=True)
        pathlib.Path(__file__).with_suffix('.burst_a_written').touch()
'''

FEEDBACK_AND_EDIT_WORKER = r'''
import argparse, json, pathlib, sys, time
p = argparse.ArgumentParser()
p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
count = 0
status_count = 0
state = {
    'connected': True, 'status': 'ready', 'scene': 'run', 'health': 73,
    'capabilities': {
        'sellTraits': True, 'setResource': True, 'setHealth': True, 'setMana': True,
        'setArmor': True, 'setRerolls': True, 'setSpellCharge': True, 'setStats': True,
        'setElements': True, 'setBiomeTime': True,
    },
    'featureSupport': {'gameSpeed': True},
    'money': 123, 'maxHealth': 120, 'mana': 44, 'maxMana': 60,
    'armor': 7, 'spellCharge': 12, 'biomeTime': 300, 'rerolls': 3,
    'damageMultiplier': 2, 'moneyMultiplier': 3, 'resourceMultiplier': 4, 'gameSpeed': 1,
    'gatheringProbabilities': {'mining': 25}, 'chaosGateProbability': 50,
    'gatheringTargets': {'mining': {'available': True, 'scopeToken': 'fixture-mining'}},
    'resources': [{'id': 'MetaCurrency', 'name': 'Ashes', 'englishName': 'Ashes', 'count': 17, 'locked': False}],
    'elements': [{'id': 'Fire', 'name': 'Fire', 'count': 18, 'locked': False}],
    'statSupport': {'moveSpeed': True}, 'statAvailable': {'moveSpeed': True},
    'stats': {'dodge': {'value': 19, 'locked': True}, 'crit': {'value': 20, 'locked': False}, 'grasp': {'value': 21, 'locked': True},
              'moveSpeed': {'value': 100, 'observedPercent': 130, 'locked': False}},
}
for raw in sys.stdin:
    req = json.loads(raw)
    with pathlib.Path(__file__).with_suffix('.commands.jsonl').open('a', encoding='utf-8') as log:
        log.write(json.dumps(req) + '\n')
    payload = json.loads(json.dumps(state))
    issues_path = pathlib.Path(__file__).with_name('issues.json')
    if issues_path.exists():
        payload.update(json.loads(issues_path.read_text(encoding='utf-8')))
    reply = {'type': 'result', 'id': req['id'], 'protocolVersion': 6,
             'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': True}
    cmd = req['command']
    params = req.get('params', {})
    if cmd == 'open_sell_traits':
        outcomes = ['accepted', 'opened', 'completed', 'completed', 'failed', 'completed', 'failed', 'outcome_unknown']
        ack_loss = 'ack_loss_' in pathlib.Path(__file__).name
        observation_failure = 'observation_failure_' in pathlib.Path(__file__).name
        outcome = ('accepted' if 'accepted' in pathlib.Path(__file__).name else 'completed') if ack_loss or observation_failure else outcomes[count]
        count += 1
        payload['lastAction'] = {'requestId': req['id'], 'command': cmd,
                                 'outcome': outcome, 'duplicate': False}
        if outcome in ('failed', 'outcome_unknown'):
            reply['ok'] = False
            reply['error'] = {'code': outcome, 'presentation': 'hades2.error.exactNotEligible'}
            if outcome == 'outcome_unknown':
                payload['status'] = 'restart_required'
        if ack_loss:
            reply['ok'] = False
            reply['error'] = {'code': 'restart_required',
                              'presentation': 'hades2.error.commandResultConnectionLost'}
            payload.update(connected=False, status='restart_required', capabilities={'sellTraits': False})
        if observation_failure:
            reply['ok'] = False
            reply['error'] = {'code': 'action_observation_failed',
                              'presentation': 'hades2.error.actionObservationFailed'}
    elif cmd == 'observe_status':
        payload = {'connected': False, 'status': 'restart_required', 'scene': 'unknown',
                   'hasCurrentRuntimeObservations': False, 'recovery': {'outcome': 'unknown'}}
    elif cmd == 'status':
        status_count += 1
        hold_material = pathlib.Path(__file__).with_suffix('.hold_material_refresh')
        if hold_material.exists():
            release = pathlib.Path(__file__).with_suffix('.release_material_refresh')
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
            assert release.exists()
            count = int(hold_material.read_text())
            state['resources'][0]['count'] = count
            payload['resources'][0]['count'] = count
        if status_count == 1 and not issues_path.exists() and 'status_error' in pathlib.Path(__file__).name:
            reply['ok'] = False
            reply['error'] = {'code': 'unrelated_failure', 'presentation': 'hades2.error.exactNotEligible'}
    elif cmd == 'set_resource':
        if params['resource'] == 'Money':
            state['money'] = params['amount']
        else:
            state['resources'][0]['count'] = params['amount']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_rerolls':
        state['rerolls'] = params['amount']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_counter':
        state[params['counter']] = params['value']
        payload = json.loads(json.dumps(state))
    elif cmd == 'lock_biome_time':
        state['biomeTimeLocked'] = params['locked']
        payload = json.loads(json.dumps(state))
    elif cmd == 'lock_vital':
        state['healthLocked'] = params['locked']
        payload = json.loads(json.dumps(state))
    elif cmd == 'load_profile':
        state['money'] = 200
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_element':
        state['elements'][0]['count'] = params['amount']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_stat':
        prev = state['stats'].get(params['stat'], {})
        state['stats'][params['stat']] = {
            'value': params.get('value', prev.get('value')),
            'locked': params.get('locked', prev.get('locked', False)),
        }
        if params['stat'] == 'moveSpeed':
            row = state['stats']['moveSpeed']
            if params.get('locked') is False and not params.get('preserveValue'):
                row['value'] = 100
            row['observedPercent'] = {100: 130, 130: 169, 150: 195}[row['value']]
            if row['locked']:
                row['target'] = row['value']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_desired':
        hold_material = pathlib.Path(__file__).with_suffix('.hold_material_mutation')
        if params['feature'] == 'resourceMultiplierEnabled' and hold_material.exists():
            release = pathlib.Path(__file__).with_suffix('.release_material_mutation')
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.005)
            assert release.exists()
            state['resources'][0]['count'] = int(hold_material.read_text())
        state[params['feature']] = params['value']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_gathering_desired':
        state['gatheringProbabilities'][params['family']] = params['probability']
        payload = json.loads(json.dumps(state))
    elif cmd == 'set_chaos_gate_desired':
        state['chaosGateProbability'] = params['probability']
        payload = json.loads(json.dumps(state))
    elif cmd == 'disconnect':
        state['connected'] = False
        payload = json.loads(json.dumps(state))
    elif cmd == 'reset_desired':
        payload = {'connected': False, 'status': 'restart_required', 'damageMultiplier': 1}
    reply['result' if reply['ok'] else 'state'] = payload
    print(json.dumps(reply), flush=True)
    if cmd == 'open_sell_traits' and 'protocol_fault' in pathlib.Path(__file__).name:
        time.sleep(0.05)
        print('{malformed-json', flush=True)
'''

harness = r'''
import AppKit
import Combine
import Foundation
import Observation
import SwiftUI

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

private func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

private func commands(at url: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

@MainActor
private struct ForegroundActionProbe: View {
    let model: Hades2TrainerModel
    let reward: String
    let mounted: (UUID) -> Void
    @State private var identity = UUID()

    var body: some View {
        VStack {
            TrainerSecondaryActionButton(
                title: "Fixture reward",
                enabled: model.canSpawnBoon(reward, for: .presentation)
            ) {
                model.spawnBoon(reward)
            }
            .onAppear { mounted(identity) }
            TrainerSecondaryActionButton(
                title: "Fixture occurrence",
                enabled: model.occurrenceActionUnavailable(for: .presentation) == nil
            ) {
                _ = model.toggleNextOccurrence()
            }
        }
        .environment(\.trainerActionPause, model.settingPause)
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
    generationID: String = "generation-55",
    runID: String = "run-table-1",
    level: Int = 2,
    displayName: String = "爆裂欧米伽",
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
        generationID: generationID,
        runID: runID,
        instanceID: "4242",
        name: "OmegaExplodeBoon",
        displayName: displayName,
        englishName: "Omega Explosion",
        family: family,
        sourceID: "Icarus",
        sourceName: "伊卡洛斯",
        sourceEnglishName: "Icarus",
        level: level,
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
        switch args.last {
        case "native_panels":
            try Hades2PanelsRunner.run(Array(args.dropLast()))
            return
        case "native_save_editor":
            try Hades2SaveEditorUI.run(Array(args.dropLast()))
            return
        default:
            break
        }
        do {
            let values = Hades2Values()
            values.applyObservation(Hades2StatePatch(["health": 42, "healthLocked": true]))
            values.applyObservation(Hades2StatePatch(["money": 15]))
            check(values.health == 42 && values.healthLocked && values.money == 15,
                  "A sparse values patch erased an unrelated observation")
            values.applyObservation(Hades2StatePatch(["health": NSNull()]))
            check(values.health == nil && values.money == 15, "Explicit null did not retire just the health value")
            let catalog = Hades2BoonCatalog()
            catalog.exactBoonSearch = "Zeus"
            catalog.acquisitionLevel = "4"
            catalog.retireLiveCatalog()
            check(catalog.exactBoonSearch == "Zeus" && catalog.acquisitionLevel == "4",
                  "Losing a catalog owner erased the browser draft")
            check(Hades2ConnectionPresentation.title(status: "ready", scene: "run", exiting: false, startFailed: true)
                    == TrainerTextToken(key: "hades2.status.backendStopped"),
                  "A startup failure must outrank an older ready scene")
            let profileSection = Hades2ProfileSection()
            profileSection.applyShortcutResult(.storageUnavailable)
            check(profileSection.warning?.key == "host.hotkeys.layoutUnavailable",
                  "Profile storage refusal warning was not projected")
        }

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

        try withModel(expectedNewCommands: 0) { model in
            let store = TrainerLocalizationStore(defaults: InMemoryDefaults())
            store.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
                Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            check(model.canEditDesired, "fixture must admit ordinary desired edits")
            model.settings.featureSupport["invincibility"] = false
            let reason = TrainerTextToken(key: "hades2.workbench.unsupported")
            let row = model.featurePresentation(.invincibility, enabled: false)
                .trainerControlState(using: .standard, localization: store)
            let entry = Hades2WorkbenchCatalog.entries.first { $0.shortcut == .invincibility }!
            let result = Hades2GameModule.workbenchSearch(model: model)?
                .search(store.string(entry.titleKey), store).first { $0.id == entry.id }
            check(!row.isInteractive && row.helpText == store.string(reason)
                && result?.isAvailable == false && result?.unavailableReason == row.helpText,
                "unsupported row and search result disagree")
            model.performShortcut(.invincibility)
            check(model.feedbackCenter.notice?.text == reason, "shortcut did not explain unsupported feature")
            var accepted: Bool?
            model.feature(.invincibility, value: true) { accepted = $0 }
            check(accepted == false && !model.settings.invincibility && !model.isFeatureActivationPending(.invincibility),
                  "unsupported feature staged a desired edit")
        }

        try withModel(expectedNewCommands: 0, targetOccupied: true) { model in
            model.connected = false
            check(!model.canEditDesired, "an occupied target offered edits that the session cannot accept")
            check(
                model.desiredEditUnavailableReason == TrainerTextToken(key: "host.liveSession.occupied")
                    && model.desiredEditUnavailableReason
                        == model.backendStatus.admissionIssue(for: Hades2Command.setDesired, connected: false),
                "an occupied target did not explain desired edits with Core's admission"
            )
            let occupiedLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            occupiedLocalization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
                Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let occupiedReason = occupiedLocalization.string(TrainerTextToken(key: "host.liveSession.occupied"))
            let occupiedSearch = Hades2GameModule.workbenchSearch(model: model)!
            check(
                ["hades2.chaosGate.probability", "hades2.feature.damageMultiplier"].allSatisfy { key in
                    occupiedSearch.search(occupiedLocalization.string(key), occupiedLocalization)
                        .first { $0.id == key }
                        .map { !$0.isAvailable && $0.unavailableReason == occupiedReason } == true
                },
                "occupied-target search did not give its controls' ownership reason"
            )
            check(!model.canDisableAll, "an occupied target left Disable All enabled")
            let originalSpeed = model.settings.gameSpeed
            let originalRarity = model.settings.boonRarityTarget
            let originalMultiplier = model.settings.damageMultiplier
            let originalGathering = model.rooms.gatheringProbabilities[.flora]
            let originalChaos = model.rooms.chaosGateProbability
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
            let rejectedSpeedEdit = model.completeTextEdit(.gameSpeed, text: "200%", generation: model.editGeneration)
            let rejectedMultiplierEdit = model.completeTextEdit(.multiplier("damageMultiplier"), text: "500%", generation: model.editGeneration)
            check(featureAccepted == false && !model.settings.invincibility, "the rejected toggle changed the visible value")
            check(model.settings.gameSpeed == originalSpeed && rejectedSpeedEdit == TrainerPercentField.gameSpeed.editable(originalSpeed),
                  "the rejected speed changed the visible value")
            check(model.settings.damageMultiplier == originalMultiplier && rejectedMultiplierEdit == "100",
                  "the rejected multiplier changed the visible value")
            check(model.rooms.gatheringProbabilities[.flora] == originalGathering,
                  "the rejected gathering probability changed the visible value")
            check(model.rooms.chaosGateProbability == originalChaos,
                  "the rejected chaos probability changed the visible value")
            check(rarityAccepted == false && model.settings.boonRarityTarget == originalRarity
                && !model.settings.boonForceLegendary && !model.settings.boonForceDuo, "the rejected rarity changed the visible value")
            check(disableAllAccepted == false, "the occupied Disable All call did not fail closed")

            model.applyBackendPayload([
                "connected": true, "capabilities": ["setResource": true],
                "money": 100, "resources": [["id": "MetaCurrency", "name": "Ashes", "count": 17]],
            ])
            let resourceCoreIssue = model.backendStatus.admissionIssue(for: Hades2Command.setResource, connected: true)
            check(resourceCoreIssue?.key == "host.liveSession.occupied" && !model.canEditRunGold && !model.canUseMaterialEditor,
                  "occupied live resource controls disagree with Core admission")
            check(["hades2.vital.runGold", "hades2.resource.materials"].allSatisfy { key in
                occupiedSearch.search(occupiedLocalization.string(key), occupiedLocalization)
                    .first { $0.id == key }
                    .map { !$0.isAvailable && $0.unavailableReason == occupiedReason } == true
            }, "occupied live resource search disagrees with destination controls")
            model.setResource("Money", amount: "101")
            model.lockResource("Money", locked: true)
            check(model.backendStatus.errorCode != "target_ownership_unavailable",
                  "a blocked gold edit still attempted a Core send")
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
        // An old row must not be submitted after the same instance ID is
        // replaced in a new generation/run, or after its observed value changes.
        for current in [makeTrait(generationID: "generation-56"), makeTrait(runID: "run-table-2"),
                        makeTrait(level: 3)] {
            try withModel(expectedNewCommands: 0) { model in
                model.traits.currentRunTraits = [current]
                model.setTraitLevel(trait, targetLevel: "5")
            }
        }
        try withModel(expectedNewCommands: 0) { model in
            model.traits.currentRunTraits = [makeTrait(generationID: "generation-e\u{0301}")]
            model.removeTrait(makeTrait(generationID: "generation-\u{00e9}"))
        }
        try withModel(expectedNewCommands: 0) { $0.removeTrait(trait) }  // Already absent.
        try withModel(expectedNewCommands: 1) { model in
            model.traits.currentRunTraits = [trait]
            model.setTraitLevel(trait, targetLevel: "5")
        }
        try withModel(expectedNewCommands: 1) { model in
            model.traits.currentRunTraits = [makeTrait(displayName: "Omega Explosion")]
            model.setTraitRarity(trait, rarity: "Epic")
        }
        try withModel(expectedNewCommands: 1) { model in
            model.traits.currentRunTraits = [trait]
            model.removeTrait(trait)
        }
        try withModel(expectedNewCommands: 1) { model in
            model.traits.currentRunTraits = [chaosTrait]
            model.advanceTraitLifecycle(chaosTrait)
        }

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
            model.traits.currentRunTraits = [blocked]
            model.setTraitLevel(blocked, targetLevel: "5")
            model.setTraitRarity(blocked, rarity: "Epic")
            model.removeTrait(blocked)
            model.advanceTraitLifecycle(blocked)
            model.traits.currentRunTraits = [trait, chaosTrait]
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
        var echo = makeBoon(id: "echo:lastRun:ZeusWeaponBoon", group: "exact",
                            sourceID: "Echo", acquisitionMode: "echoLastRunExact")
        echo.sourceGroup = .init(id: "native:EchoChoiceMenu_LastRun",
                                 title: "上局祝福", englishTitle: "Boons from Last Night")
        try withModel(expectedNewCommands: 0) { model in
            model.capabilities["acquireExactReward"] = true
            model.boonCatalog.boons = [exact, special, echo]
            model.boonCatalog.selectedExactBoon = echo.id
            for query in [" Echo  last night ", "Echo 上局祝福"] {
                model.boonCatalog.exactBoonSearch = query
                check(model.filteredExactBoonOptions.map(\.id) == [echo.id]
                        && model.visibleExactBoon?.id == echo.id && model.canAcquireSelectedExactBoon,
                      "source plus native title search lost the exact visible/authorized row")
            }
            model.boonCatalog.exactBoonSearch = "Artemis last night"
            check(model.filteredExactBoonOptions.isEmpty && model.visibleExactBoon == nil
                    && !model.canAcquireSelectedExactBoon && model.boonCatalog.selectedExactBoon == echo.id,
                  "search combined terms across entries or replaced the player's selection")
        }
        try withModel(expectedNewCommands: 1) { model in
            model.capabilities["acquireExactReward"] = true
            model.capabilities["spawnReward"] = false
            model.boonCatalog.boons = [exact, special, echo]
            check(model.exactBoonOptions.map(\.id) == [exact.id, echo.id], "exact catalog omitted a native acquisition source")
            check(!model.specialRewardOptions.contains { $0.id == exact.id }, "exact trait leaked into Character Rewards")
            check(model.specialRewardOptions.contains { $0.id == special.id }, "non-boon character reward disappeared")
            check(model.specialRewardOptions.contains { $0.id == "native-choice:Artemis" }, "native character choice entry disappeared")
            model.boonCatalog.selectedExactBoon = exact.id
            model.boonCatalog.acquisitionLevel = "3"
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
            model.boonCatalog.boons = [chaosBlessing, chaosCurse]
            model.boonCatalog.selectedChaosBlessing = chaosBlessing.id
            model.boonCatalog.selectedChaosCurse = chaosCurse.id
            model.boonCatalog.acquisitionRarity = "Epic"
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

        func traitStatus(_ pid: Int, generation: String? = nil, connected: Bool = true) -> [String: Any] {
            var status: [String: Any] = ["pid": pid, "connected": connected, "status": connected ? "ready" : "disconnected",
                                         "scene": "run", "capabilities": ["traitMutation": true]]
            if let generation {
                status["currentRunTraits"] = [["generationId": generation, "runId": "run-table-1",
                                               "instanceId": "4242", "name": "OmegaExplodeBoon",
                                               "level": 2, "rarity": "Rare", "levelCapability": "increaseOne"]]
                status["currentRunTraitIdentityScope"] = generation + "-scope"
                status["currentRunTraitIdentityPersistent"] = true
            }
            return status
        }
        try withModel(expectedNewCommands: 0) { model in
            model.applyBackendPayload(traitStatus(4141, generation: "generation-55"))
            guard let old = model.traits.currentRunTraits.first else { fail("initial trait was not decoded") }
            model.traits.selectedManagedTraitID = old.id
            model.applyBackendPayload(traitStatus(4141))
            check(model.traits.selectedManagedTrait == old && model.traits.currentRunTraitScope.identityScope == "generation-55-scope",
                  "same-owner sparse status cleared a valid trait observation")
            model.applyBackendPayload(traitStatus(5151))
            model.setTraitLevel(old, targetLevel: "5")
            check(model.traits.currentRunTraits.isEmpty && model.traits.currentRunTraitScope == .currentRun
                  && model.traits.selectedManagedTraitID.isEmpty, "replacement kept the earlier process's trait owner")
        }
        try withModel(expectedNewCommands: 0) { model in
            model.applyBackendPayload(traitStatus(4141, generation: "generation-55"))
            guard let old = model.traits.currentRunTraits.first else { fail("initial trait was not decoded") }
            model.traits.selectedManagedTraitID = old.id
            // The worker may echo decoded counters and traits when it retires
            // the connection, but explicitly marks those observations stale.
            var disconnected = traitStatus(4141, generation: "generation-55", connected: false)
            disconnected["hasCurrentRuntimeObservations"] = false
            model.applyBackendPayload(disconnected)
            check(model.traits.currentRunTraits.isEmpty && model.traits.currentRunTraitScope == .currentRun
                  && model.traits.selectedManagedTraitID.isEmpty, "disconnected reply restored its echoed trait observation")
            model.applyBackendPayload(traitStatus(4141))
            model.setTraitLevel(old, targetLevel: "5")
        }
        try withModel(expectedNewCommands: 1) { model in
            model.applyBackendPayload(traitStatus(4141, generation: "generation-55"))
            model.traits.selectedManagedTraitID = model.traits.currentRunTraits.first?.id ?? ""
            model.applyBackendPayload(traitStatus(5151, generation: "generation-56"))
            guard let fresh = model.traits.currentRunTraits.first else { fail("replacement trait was not decoded") }
            check(fresh.generationID == "generation-56" && model.traits.selectedManagedTraitID.isEmpty
                  && model.traits.currentRunTraitScope.identityScope == "generation-56-scope",
                  "the replacement packet did not supply its own trait observation")
            model.setTraitLevel(fresh, targetLevel: "5")
        }
        let freshEdit = commands(at: commandLog).last
        check(freshEdit?["command"] as? String == "set_trait_level"
              && (freshEdit?["params"] as? [String: Any])?["generationId"] as? String == "generation-56",
              "replacement dispatched the wrong trait owner")

        // The same Core level editor serves multiple native targets. A target
        // change resets its draft; unchanged observations retain the draft.
        try withModel(expectedNewCommands: 0) { model in
            model.boonCatalog.boons = [exact, chaosBlessing, chaosCurse]
            model.boonCatalog.selectedExactBoon = exact.id
            check(model.activateAcquisition(.exact), "exact target could not activate")
            model.boonCatalog.acquisitionLevel = "7"
            model.boonCatalog.selectedChaosBlessing = chaosBlessing.id
            model.boonCatalog.selectedChaosCurse = chaosCurse.id
            check(model.activateAcquisition(.chaos), "Chaos target could not activate")
            check(model.boonCatalog.acquisitionLevel == "1", "Hades II retained another target's draft level")
            model.boonCatalog.acquisitionLevel = "4"
            check(model.activateAcquisition(.chaos), "unchanged Chaos target lost its selection")
            check(model.boonCatalog.acquisitionLevel == "4", "unchanged Chaos target reset the level draft")
            check(model.activateAcquisition(.exact), "return to exact target refused")
            check(model.boonCatalog.acquisitionLevel == "1", "returning to exact reused the Chaos level draft")
        }

        func roomReport(_ pid: Int, scope: String? = nil) -> [String: Any] {
            var report: [String: Any] = ["pid": pid, "connected": true, "status": "ready", "scene": "run",
                "capabilities": ["matureGarden": true, "worldActions": true]]
            if let scope {
                report["gardenScopeToken"] = scope + "-garden"
                report["gatheringTargets"] = ["flora": ["available": true, "scopeToken": scope + "-gather"]]
                report["chaosGateTarget"] = ["available": true, "scopeToken": scope + "-chaos"]
                report["facilityOptions"] = [["id": "well", "labelKey": "hades2.facility.title",
                                               "scopeToken": scope + "-facility"]]
                report["worldActions"] = ["exits": [["doorToken": scope + "-exit", "objectId": 17, "ordinal": 1,
                                                   "targets": [["kind": "roomCategory", "id": "story"]]]],
                                          "occurrence": ["target": "story", "leaseToken": scope + "-occurrence"]]
                report["occurrenceTargets"] = [["id": "story", "kind": "story", "sourceId": "fixture"]]
                report["gatheringProbabilities"] = ["flora": 45]
            }
            return report
        }
        try withModel(expectedNewCommands: 0) { model in
            model.applyBackendPayload(roomReport(4141, scope: "old"))
            check(model.canMatureGarden, "old room report did not arm the control")
            model.applyBackendPayload(roomReport(5151))
            _ = model.matureGarden()
        }
        try withModel(expectedNewCommands: 0) { model in
            model.applyBackendPayload(roomReport(4141, scope: "old"))
            model.applyBackendPayload(roomReport(4141))
            check(model.canMatureGarden && model.canGenerateGathering(.flora) && model.canGenerateChaosGate
                  && model.canGenerateFacility && model.canApplyWorldExit && model.occurrenceActionAvailable,
                  "same-owner sparse report dropped current room targets")
            model.applyBackendPayload(roomReport(5151))
            check(!model.canMatureGarden && !model.canGenerateGathering(.flora) && !model.canGenerateChaosGate
                  && !model.canGenerateFacility && !model.canApplyWorldExit && !model.occurrenceActionAvailable,
                  "replacement report inherited old room targets or leases")
            check(model.rooms.selectedWorldExitToken.isEmpty && model.rooms.selectedWorldExitTarget.isEmpty
                  && model.rooms.selectedNextOccurrenceTarget.isEmpty && model.rooms.selectedFacilityID.isEmpty,
                  "replacement report kept an old room selection")
            check(model.rooms.gatheringProbabilities[.flora] == 45, "replacement report discarded durable gathering intent")
            model.applyBackendPayload(roomReport(5151, scope: "fresh"))
            check(model.canMatureGarden && model.rooms.gardenScopeToken == "fresh-garden"
                  && model.rooms.selectedWorldExitToken == "fresh-exit" && model.occurrenceActionAvailable,
                  "replacement owner's own room observation did not re-enable actions")
        }

        try withModel(expectedNewCommands: 1) { model in
            model.applyBackendPayload(roomReport(4141, scope: "old"))
            model.applyBackendPayload(roomReport(5151, scope: "fresh"))
            check(model.matureGarden(), "fresh room scope in the replacement report was discarded")
        }
        let garden = commands(at: commandLog).last
        check(garden?["command"] as? String == "mature_garden"
              && (garden?["params"] as? [String: Any])?["scopeToken"] as? String == "fresh-garden",
              "room action carried the wrong owner's scope")

        // A disconnected worker echoes the last snapshot with its observation
        // flag withdrawn. The old occurrence lease is not a cancellable target.
        func withdrawnRoom(connected: Bool, observations: Bool?) -> [String: Any] {
            var report = roomReport(4141, scope: "old")
            report["status"] = connected ? "waiting" : "disconnected"
            report["scene"] = connected ? "loading" : "unknown"
            report["connected"] = connected
            report["hasCurrentRuntimeObservations"] = observations
            report["capabilities"] = ["worldActions": false, "matureGarden": false]
            report["gardenScopeToken"] = NSNull()
            report["gatheringTargets"] = [String: Any]()
            return report
        }
        try withModel(expectedNewCommands: 0) { model in
            model.applyBackendPayload(roomReport(4141, scope: "old"))
            model.applyBackendPayload(withdrawnRoom(connected: false, observations: false))
            model.applyBackendPayload(roomReport(4141))
            _ = model.toggleNextOccurrence()
        }
        try withModel(expectedNewCommands: 0) { model in
            for withdrawn in [withdrawnRoom(connected: false, observations: nil),
                              withdrawnRoom(connected: true, observations: false)] {
                model.applyBackendPayload(roomReport(4141, scope: "old"))
                model.applyBackendPayload(withdrawn)
                model.applyBackendPayload(roomReport(4141))
                check(!model.canApplyWorldExit && !model.occurrenceActionAvailable
                      && !model.canGenerateFacility && !model.canGenerateChaosGate,
                      "a sparse reconnect re-armed an echoed room target")
                model.applyBackendPayload(roomReport(4141, scope: "fresh"))
                check(model.rooms.selectedWorldExitToken == "fresh-exit" && model.occurrenceActionAvailable
                      && model.canGenerateFacility && model.canGenerateChaosGate,
                      "verified room targets did not recover")
            }
        }

        // The shipped model owns decoding and completion on this path. No
        // native view, field editor, window or foreground activation is used.
        let observation = worker.deletingPathExtension().appendingPathExtension("observation.json")
        func writeObservation(speed: Double, pid: Int = 4141, money: Int = 123) throws {
            let value: [String: Any] = ["connected": true, "status": "ready", "scene": "run",
                "pid": pid, "money": money, "damageMultiplier": 2.0,
                "gameSpeed": speed, "capabilities": ["setFeature": true, "setResource": true],
                "featureSupport": ["gameSpeed": true, "invincibility": true],
                "desiredFeatures": ["invincibility": false], "activeFeatures": ["invincibility": false]]
            try JSONSerialization.data(withJSONObject: value).write(to: observation)
        }
        try writeObservation(speed: 1.0)
        let observedSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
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

        @MainActor final class ConnectionInvalidation { var occurred = false }
        func track(_ read: () -> Hades2Presentation.Text) -> ConnectionInvalidation {
            let invalidation = ConnectionInvalidation()
            _ = withObservationTracking(read) {
                MainActor.assumeIsolated { invalidation.occurred = true }
            }
            return invalidation
        }
        let disconnectedTitle = track { detached.statusTitle }
        detached.scene = "loading"
        check(!disconnectedTitle.occurred, "a disconnected connection title observed scene changes")
        let undetectedVersion = track { detached.connectionDetailText }
        detached.pid = 4141
        check(!undetectedVersion.occurred, "a connection detail without a version observed PID changes")
        detached.status = "waiting"
        detached.version = "fixture"
        check(disconnectedTitle.occurred && undetectedVersion.occurred,
              "connection presentation did not observe a status or version change")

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
        check(startupLog.contains("request scan · "), "startup request was not recorded in the target session")

        // A held foreground status (one-shot not yet consumed by the game)
        // keeps unrelated controls mounted and usable while protecting a stale lease.
        do {
            let reward = "foreground-fixture-reward"
            let originalObservation = try Data(contentsOf: observation)
            guard let original = try JSONSerialization.jsonObject(with: originalObservation) as? [String: Any] else {
                fail("missing original fixture observation")
            }
            var previous = roomReport(4141, scope: "foreground-old")
            previous.merge(traitStatus(4141, generation: "foreground-trait")) { existing, _ in existing }
            previous["capabilities"] = [
                "worldActions": true, "spawnReward": true, "matureGarden": true, "traitMutation": true
            ]
            observedModel.applyBackendPayload(previous)
            guard let trait = observedModel.traits.currentRunTraits.first else { fail("missing scoped trait fixture") }
            observedModel.traits.selectedManagedTraitID = trait.id
            observedModel.boonCatalog.boons = [makeBoon(id: reward, group: "pickup")]
            var current = previous
            current["worldActions"] = roomReport(4141, scope: "foreground-fresh")["worldActions"]
            try JSONSerialization.data(withJSONObject: current).write(to: observation)

            NSApplication.shared.setActivationPolicy(.prohibited)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            enableNativeAccessibility()
            var mounts: [UUID] = []
            let host = NSHostingView(rootView: ForegroundActionProbe(
                model: observedModel, reward: reward, mounted: { mounts.append($0) }
            ).trainerTheme(.standard))
            window.contentView = host
            func enabled(_ label: String) -> Bool? {
                host.layoutSubtreeIfNeeded()
                return namedNativeControl(host, role: "AXButton", name: label)?.enabled
            }
            waitFor("foreground fixture controls did not mount") {
                enabled("Fixture reward") == true && enabled("Fixture occurrence") == true && mounts.count == 1
            }
            check(observedModel.canMatureGarden && observedModel.canSelectWorldExitTarget
                    && observedModel.canSelectFacility && observedModel.canGenerateFacility
                    && observedModel.canGenerateGathering(.flora) && observedModel.canGenerateChaosGate
                    && observedModel.canSelectManagedTrait && observedModel.canMutateTraits,
                  "foreground fixture did not arm each scoped control")
            let selectedFacility = observedModel.rooms.selectedFacilityID
            let pauseIdentity = observedModel.settingPause
            let probeHold = worker.deletingPathExtension().appendingPathExtension("hold_foreground_probe")
            let probeRelease = worker.deletingPathExtension().appendingPathExtension("release_foreground_probe")
            let writeHold = worker.deletingPathExtension().appendingPathExtension("hold_foreground_follower")
            let writeRelease = worker.deletingPathExtension().appendingPathExtension("release_foreground_follower")
            try Data().write(to: probeHold)
            try Data().write(to: writeHold)
            let before = commands(at: commandLog).count
            func sent() -> [String] {
                commands(at: commandLog).dropFirst(before).compactMap { $0["command"] as? String }
            }

            observedModel.hostDidBecomeActive()
            waitFor("foreground didn't send the held status or separate its control states") {
                sent() == ["status"] && observedModel.busy
                    && enabled("Fixture reward") == true && enabled("Fixture occurrence") == false
            }
            check(mounts.count == 1 && observedModel.settingPause === pauseIdentity && !pauseIdentity.visiblyBlocked,
                  "foreground status remounted or dimmed the unrelated control")
            check(!observedModel.toggleNextOccurrence() && !observedModel.toggleSelectedWorldExit()
                    && !observedModel.matureGarden() && !observedModel.canSelectWorldExitTarget,
                  "a scoped action or selector accepted stale foreground state")
            observedModel.hostDidBecomeActive()
            var writeResult: Bool?
            check(observedModel.spawnBoon(reward, completion: { writeResult = $0 }),
                  "an unrelated mutation could not reserve the existing FIFO")
            pump(0.03)
            check(sent() == ["status"] && observedModel.backendStatus.operation.key == "hades2.op.probeScene",
                  "the queued write or a repeated activation overtook the status receipt")
            check(!observedModel.canAcceptRuntimeAction, "a real queued write did not reserve its barrier")

            try Data().write(to: probeRelease)
            waitFor("status did not apply its fresh occurrence before dispatching the queued write") {
                sent() == ["status", "spawn_reward"]
                    && observedModel.rooms.worldOccurrence?.leaseToken == "foreground-fresh-occurrence"
                    && observedModel.busy && writeResult == nil
            }
            check(!observedModel.toggleNextOccurrence(), "the in-flight write did not keep its barrier")
            try Data().write(to: writeRelease)
            waitFor("foreground follower did not settle and re-enable scoped actions") {
                writeResult == true && !observedModel.busy
                    && enabled("Fixture reward") == true && enabled("Fixture occurrence") == true
            }
            check(mounts.count == 1 && observedModel.settingPause === pauseIdentity,
                  "the observation/write cycle remounted the unrelated control")
            for url in [probeHold, probeRelease, writeHold, writeRelease] {
                try FileManager.default.removeItem(at: url)
            }
            let rejected = worker.deletingPathExtension().appendingPathExtension("reject_foreground_probe")
            try Data().write(to: rejected)
            observedModel.hostDidBecomeActive()
            waitFor("failed foreground status did not settle") {
                sent() == ["status", "spawn_reward", "status"] && !observedModel.busy
                    && observedModel.backendStatus.errorCode == "fixture_foreground_failed"
            }
            check(observedModel.waitingForForegroundScene(.world) && observedModel.canSpawnBoon(reward)
                    && !observedModel.toggleNextOccurrence() && !observedModel.canSelectWorldExitTarget,
                  "a failed status exposed the old lease or blocked the unrelated action")
            try FileManager.default.removeItem(at: rejected)

            var sparse = current
            sparse.removeValue(forKey: "worldActions")
            try JSONSerialization.data(withJSONObject: sparse).write(to: observation)
            observedModel.hostDidBecomeActive()
            waitFor("foreground retry with sparse results did not settle") {
                sent() == ["status", "spawn_reward", "status", "status"] && !observedModel.busy
            }
            check(observedModel.waitingForForegroundScene(.world) && observedModel.canSpawnBoon(reward)
                    && observedModel.rooms.worldOccurrence?.leaseToken == "foreground-fresh-occurrence"
                    && !observedModel.toggleNextOccurrence() && !observedModel.canSelectWorldExitTarget,
                  "a sparse status treated the old lease as a fresh observation")
            check(observedModel.canMatureGarden && observedModel.canGenerateFacility && observedModel.canSelectManagedTrait,
                  "sparse world evidence blocked other domains that actually received fresh fields")

            var recovered = current
            guard var freshWorld = recovered["worldActions"] as? [String: Any] else {
                fail("missing replacement world snapshot")
            }
            freshWorld.removeValue(forKey: "occurrence")
            recovered["worldActions"] = freshWorld
            var worldOnly = recovered
            for key in ["gardenScopeToken", "facilityOptions", "gatheringTargets", "chaosGateTarget", "currentRunTraits"] {
                worldOnly.removeValue(forKey: key)
            }
            try JSONSerialization.data(withJSONObject: worldOnly).write(to: observation)
            observedModel.hostDidBecomeActive()
            let worldOnlyCommands = ["status", "spawn_reward", "status", "status", "status"]
            waitFor("a world-only status did not reopen the world selectors") {
                sent() == worldOnlyCommands && !observedModel.busy
                    && !observedModel.waitingForForegroundScene(.world) && observedModel.canSelectWorldExitTarget
                    && observedModel.canSelectWorldOccurrenceTarget && observedModel.rooms.worldOccurrence == nil
            }
            check(!observedModel.canSelectFacility && !observedModel.generateChamberFacility()
                    && !observedModel.matureGarden() && !observedModel.generateGathering(.flora)
                    && !observedModel.generateChaosGate() && !observedModel.canSelectManagedTrait
                    && !observedModel.canMutateTraits && observedModel.canSpawnBoon(reward),
                  "a fresh world snapshot re-enabled a different domain with stale scope")
            check(observedModel.rooms.selectedFacilityID == selectedFacility
                    && observedModel.traits.selectedManagedTraitID == trait.id,
                  "an omitted domain erased a local selection")
            observedModel.setTraitLevel(trait, targetLevel: "3")

            // Presence/read-only status may replay full cached state. It must
            // not be accepted as a fresh observation of any of its scopes.
            try JSONSerialization.data(withJSONObject: recovered).write(to: observation)
            observedModel.send(.observeStatus, title: "host.refreshStatus", announceSuccess: false)
            let cacheReplayCommands = worldOnlyCommands + ["observe_status"]
            waitFor("cached presence status did not settle") {
                sent() == cacheReplayCommands && !observedModel.busy
            }
            check(!observedModel.canMatureGarden && !observedModel.canSelectFacility
                    && !observedModel.canSelectManagedTrait && observedModel.canSpawnBoon(reward),
                  "cached presence status incorrectly refreshed scoped controls")

            var facilityOnly = worldOnly
            facilityOnly.removeValue(forKey: "worldActions")
            facilityOnly["facilityOptions"] = recovered["facilityOptions"]
            try JSONSerialization.data(withJSONObject: facilityOnly).write(to: observation)
            observedModel.refreshFromHost()
            waitFor("a facility-only status did not reopen its own controls") {
                sent() == cacheReplayCommands + ["status"] && !observedModel.busy
                    && observedModel.canSelectFacility && observedModel.canGenerateFacility
            }
            check(!observedModel.canMatureGarden && !observedModel.canSelectManagedTrait
                    && observedModel.canSelectWorldExitTarget,
                  "a facility snapshot unlocked another domain or retired the verified world")

            try JSONSerialization.data(withJSONObject: recovered).write(to: observation)
            observedModel.refreshFromHost()
            waitFor("a full status did not reopen remaining scoped controls") {
                sent() == cacheReplayCommands + ["status", "status"] && !observedModel.busy
                    && observedModel.canMatureGarden && observedModel.canGenerateGathering(.flora)
                    && observedModel.canGenerateChaosGate && observedModel.canSelectManagedTrait
                    && observedModel.canMutateTraits
            }
            check(mounts.count == 1 && observedModel.settingPause === pauseIdentity,
                  "retry or recovery remounted the unrelated control")
            try originalObservation.write(to: observation)
            observedModel.applyBackendPayload(original)
            observedModel.rooms.retireTargets()
            observedModel.traits.retire()
            observedModel.boonCatalog.retireLiveCatalog()
        }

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
        // Control: the same resource edit reaches the current owner before a reset.
        observedModel.setResource("Money", amount: "124")
        waitFor("pre-reset edit did not reach the current owner") {
            observedModel.values.money == 124 && !observedModel.busy
        }
        let catalogRows: [[String: Any]] = [
            ["id": "BrowseStatic", "name": "Browse Static", "kind": "loot", "group": "pickup"],
            ["id": "RetiredTalent", "name": "Retired Talent", "kind": "trait", "group": "exact",
             "acquisitionMode": "seleneTalent"],
        ]
        observedModel.applyBackendPayload(["boons": catalogRows])
        check(observedModel.browsableBoons.map(\.id) == ["BrowseStatic", "RetiredTalent"],
              "the connected fixture did not expose its live-only catalog row")
        let resetBaseline = commands(at: commandLog).count
        let workerStem = worker.deletingPathExtension()
        let holdStatus = workerStem.appendingPathExtension("hold_status")
        let releaseStatus = workerStem.appendingPathExtension("release_status")
        let releaseRuntimeReset = workerStem.appendingPathExtension("release_runtime_reset")
        try Data().write(to: holdStatus)
        observedModel.refreshFromHost()
        waitFor("held status did not start") { commands(at: commandLog).count == resetBaseline + 1 }
        observedModel.setResource("Money", amount: "777")
        let sameProcessAcknowledgedSpeed = observedModel.settings.gameSpeed
        observedModel.performShortcut(.increaseGameSpeed)
        check(observedModel.settings.gameSpeed > sameProcessAcknowledgedSpeed
              && commands(at: commandLog).count == resetBaseline + 1,
              "speed step was not pending on the old runtime observation")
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
        check(observedModel.busy && observedModel.status == "waiting" && !observedModel.canEditRunGold,
              "the reset did not immediately withdraw ownership while the old status was held")
        check(observedModel.settings.gameSpeed == sameProcessAcknowledgedSpeed,
              "same-process reset left the retired speed intent visible while its command awaited cancellation")
        check(observedModel.boonCatalog.boons.isEmpty && observedModel.browsableBoons.map(\.id) == ["BrowseStatic"],
              "same-PID reset left a retired native offer browsable while status was held")
        try FileManager.default.removeItem(at: holdStatus)
        try Data().write(to: releaseStatus)
        waitFor("worker did not take the next request after the held status") {
            commands(at: commandLog).count >= resetBaseline + 2
        }
        // The next reply is held. Check both the intermediate frame and the
        // operation dispatched after the old status was released.
        let resetCommands = commands(at: commandLog).dropFirst(resetBaseline).compactMap { $0["command"] as? String }
        check(observedModel.status == "waiting" && !observedModel.canEditRunGold
              && observedModel.values.money != 999 && resetCommands == ["status", "runtime_reset"],
              "retired runtime reopened controls or dispatched an old edit: \(observedModel.status), "
                + "editable=\(observedModel.canEditRunGold), money=\(String(describing: observedModel.values.money)), \(resetCommands)")
        check(observedModel.boonCatalog.boons.isEmpty && observedModel.browsableBoons.map(\.id) == ["BrowseStatic"],
              "old reply repopulated browsable native offers before the reset acknowledgement")
        check(observedModel.settings.damageMultiplier == 2.0, "native reset erased durable desired intent")
        try writeObservation(speed: 1.0, money: 222)
        try Data().write(to: releaseRuntimeReset)
        waitFor("deferred lifecycle refresh did not verify the same PID's new owner") {
            observedModel.connected && observedModel.pid == 4141 && observedModel.status == "ready"
                && observedModel.canEditRunGold && observedModel.values.money == 222 && !observedModel.busy
        }
        pump(noPollingObservationWindow)
        let lifecycleCommands = commands(at: commandLog).dropFirst(resetBaseline).compactMap { $0["command"] as? String }
        check(lifecycleCommands == ["status", "runtime_reset", "status"],
              "one lifecycle event did not yield exactly one deferred refresh: \(lifecycleCommands)")
        observedModel.setResource("Money", amount: "223")
        waitFor("new runtime owner rejected a fresh edit") { observedModel.values.money == 223 && !observedModel.busy }
        // Manual detach belongs to the process, even if admitted before the
        // next Lua reset. Its verified reply must settle before reset replies.
        try FileManager.default.removeItem(at: releaseRuntimeReset)
        let detachBaseline = commands(at: commandLog).count
        observedModel.setResource("Money", amount: "224")
        waitFor("held edit did not start") { commands(at: commandLog).count == detachBaseline + 1 }
        check(observedModel.hostActionsEnabled, "manual detach could not be queued behind a live edit")
        context.performConnectionAction()
        let beforeDetachReset = observedModel.editGeneration
        let secondRunLogHandle = try FileHandle(forWritingTo: runLog)
        try secondRunLogHandle.seekToEnd()
        try secondRunLogHandle.write(contentsOf: Data("App.Reset Start\n".utf8))
        try secondRunLogHandle.close()
        waitFor("reset did not reach the queued detach") { observedModel.editGeneration != beforeDetachReset }
        try Data().write(to: workerStem.appendingPathExtension("release_resource"))
        waitFor("worker did not start recording the second reset") {
            commands(at: commandLog).last?["command"] as? String == "runtime_reset"
        }
        let detachCommands = commands(at: commandLog).dropFirst(detachBaseline).compactMap { $0["command"] as? String }
        check(detachCommands == ["set_resource", "disconnect", "runtime_reset"]
              && !observedModel.connected && observedModel.status == "disconnected",
              "same-process detach did not settle across reset: \(detachCommands), \(observedModel.status)")
        try Data().write(to: releaseRuntimeReset)
        waitFor("manual detach did not remain disconnected") { !observedModel.connected && !observedModel.busy }
        context.performConnectionAction()
        waitFor("model could not reconnect after ordinary disconnect") { observedModel.connected && !observedModel.busy }
        observedModel.applyBackendPayload(["boons": catalogRows])
        check(observedModel.browsableBoons.map(\.id) == ["BrowseStatic", "RetiredTalent"],
              "reconnect did not permit a newly observed native offer")
        // A menu marker can arrive on its own, with an old status still
        // in flight and a Hero-owned edit waiting behind it.
        try FileManager.default.removeItem(at: releaseStatus)
        try Data().write(to: holdStatus)
        let menuBaseline = commands(at: commandLog).count
        observedModel.refreshFromHost()
        waitFor("held pre-menu status did not dispatch") {
            commands(at: commandLog).count == menuBaseline + 1
        }
        observedModel.setResource("Money", amount: "777")
        let menuHandle = try FileHandle(forWritingTo: runLog)
        try menuHandle.seekToEnd()
        try menuHandle.write(contentsOf: Data("Loading package: MainMenu.pkg\n".utf8))
        try menuHandle.close()
        waitFor("native main-menu event was not observed") {
            observedModel.connected && observedModel.scene == "main_menu"
        }
        check(observedModel.boonCatalog.boons.isEmpty && observedModel.browsableBoons.map(\.id) == ["BrowseStatic"],
              "main menu retired the runtime controls but not the runtime-only catalog")
        try FileManager.default.removeItem(at: holdStatus)
        try Data().write(to: releaseStatus)
        waitFor("pre-menu status did not settle") { !observedModel.busy }
        let menuCommands = commands(at: commandLog).dropFirst(menuBaseline).compactMap { $0["command"] as? String }
        check(observedModel.scene == "main_menu" && !observedModel.canEditRunGold
              && observedModel.values.money != 999 && menuCommands == ["status"],
              "pre-menu observations or edits crossed the menu boundary: \(menuCommands), "
              + "scene=\(observedModel.scene), money=\(String(describing: observedModel.values.money))")
        try writeObservation(speed: 1.0, money: 225)
        observedModel.refreshFromHost()
        waitFor("model could not observe a ready owner after main menu") {
            observedModel.connected && observedModel.status == "ready" && observedModel.canEditRunGold
                && observedModel.values.money == 225 && !observedModel.busy
        }
        let beforeCommit = commands(at: commandLog).count
        let commit = observedModel.completeTextEdit(.gameSpeed, text: "170%", generation: observedModel.editGeneration)
        check(commit == "170", "explicit numeric commit was not normalized")
        waitFor("explicit commit did not finish") { commands(at: commandLog).count == beforeCommit + 1 && !observedModel.busy }
        check(observedModel.settings.gameSpeed == 1.7, "committed observation was not projected")
        let featureBefore = commands(at: commandLog).count
        var featureDone: Bool? = nil
        observedModel.feature(.invincibility, value: true, completion: { featureDone = $0 })
        waitFor("desired/active feature receipt was not delivered") { featureDone != nil && !observedModel.busy }
        check(featureDone == true && observedModel.settings.invincibility && observedModel.settings.activeFeatures["invincibility"] == true,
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
        waitFor("external observation did not refresh") { observedModel.settings.gameSpeed == 2.3 && !observedModel.busy }
        let beforeInvalid = commands(at: commandLog).count
        let rejected = observedModel.completeTextEdit(.gameSpeed, text: "invalid", generation: observedModel.editGeneration)
        check(rejected == "230" && observedModel.feedbackNotice != nil,
              "invalid explicit edit did not restore observed value and feedback")
        check(commands(at: commandLog).count == beforeInvalid, "invalid edit crossed the transport boundary")
        var receiptKeys: [String] = []
        let notices = observedModel.feedbackCenter.$notice.compactMap { $0?.text.key }.sink { receiptKeys.append($0) }
        var lateDone: Bool?
        observedSession.send("late-observation", operation: "late", announceSuccess: false,
            completion: { success in
                // Check before the next status can retire these rows again.
                check(observedModel.traits.currentRunTraits.isEmpty && observedModel.rooms.worldOccurrence == nil,
                      "an old target's partial reply re-established retired action owners")
                lateDone = success
            })
        waitFor("late request did not start") { commands(at: commandLog).last?["command"] as? String == "late-observation" }
        var queuedObservationDone: Bool?
        observedSession.send("queued-observation", operation: "queued", announceSuccess: false,
            completion: { queuedObservationDone = $0 })
        var queuedDisconnectDone: Bool?
        let beforeReplacement = commands(at: commandLog).count
        Hades2API(session: observedSession).request(.disconnect, operation: "queued-disconnect",
            announceSuccess: false, completion: { queuedDisconnectDone = $0 })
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
        check(queuedDisconnectDone == false
              && !commands(at: commandLog).dropFirst(beforeReplacement).contains { $0["command"] as? String == "disconnect" },
              "the previous process's queued detach crossed the target replacement")
        check(observedModel.values.health != 999, "a sparse reply adopted runtime state from the previous lifetime")
        notices.cancel()

        var mismatchedDone: Bool?
        observedSession.send("stale-pid", operation: "stale", announceSuccess: false,
            completion: { mismatchedDone = $0 })
        waitFor("stale PID reply did not settle") { mismatchedDone != nil && !observedModel.busy }
        check(mismatchedDone == true && observedModel.connected && observedModel.pid == 5151 && observedModel.values.health != 999,
              "late reply adopted the previous target PID after rapid replacement")

        // A queued speed step is retired with the current target. The first
        // detached step must start from the acknowledged preference, not from
        // a live request that Core will cancel before it reaches the worker.
        try FileManager.default.removeItem(at: release)
        let speedBaseline = commands(at: commandLog).count
        let acknowledgedSpeed = observedModel.settings.gameSpeed
        let expectedDetachedSpeed = (acknowledgedSpeed * 10 + 1).rounded() / 10
        observedSession.send("late-observation", operation: "speed-owner-drain", announceSuccess: false)
        waitFor("speed owner fixture did not hold the queue") {
            commands(at: commandLog).last?["command"] as? String == "late-observation"
        }
        observedModel.performShortcut(.increaseGameSpeed)
        check(observedModel.settings.gameSpeed == expectedDetachedSpeed && commands(at: commandLog).count == speedBaseline + 1,
              "the old owner's step did not stay queued")
        try JSONSerialization.data(withJSONObject: ["connected": false, "status": "disconnected",
                                                   "gameSpeed": acknowledgedSpeed]).write(to: observation)
        target = .init(isRunning: false, launchGeneration: 1)
        monitor.refresh()
        check(!observedModel.connected && observedModel.canEditDesired, "exit did not admit durable settings")
        observedModel.performShortcut(.increaseGameSpeed)
        try Data().write(to: release)
        func detachedSpeedWrites() -> [Double] {
            commands(at: commandLog).dropFirst(speedBaseline).compactMap { row in
                guard row["command"] as? String == "set_desired",
                      let params = row["params"] as? [String: Any], params["feature"] as? String == "gameSpeed"
                else { return nil }
                return params["value"] as? Double
            }
        }
        waitFor("fresh detached step did not settle") { !observedModel.busy && !detachedSpeedWrites().isEmpty }
        check(detachedSpeedWrites() == [expectedDetachedSpeed] && observedModel.settings.gameSpeed == expectedDetachedSpeed,
              "the canceled speed step changed the first detached input: \(detachedSpeedWrites())")
        try JSONSerialization.data(withJSONObject: ["connected": false, "status": "disconnected",
                                                   "pid": 5151, "gameSpeed": expectedDetachedSpeed]).write(to: observation)
        target = .init(isRunning: true, launchGeneration: 2, processIdentifier: 5151)
        monitor.refresh()
        waitFor("replacement lifetime did not settle") { !observedModel.busy && observedModel.hostActionsEnabled }
        try writeObservation(speed: expectedDetachedSpeed, pid: 5151)
        context.performConnectionAction()
        waitFor("speed owner fixture did not regain a verified target") {
            observedModel.connected && observedModel.pid == 5151 && !observedModel.busy
        }

        // Quit freezes automatic work while the already-admitted request
        // settles. The process can exit and be replaced during that drain.
        try FileManager.default.removeItem(at: release)
        var quitReply: Bool?
        observedSession.send("late-observation", operation: "quit-drain", announceSuccess: false,
            completion: { quitReply = $0 })
        waitFor("quit-drain request did not start") { commands(at: commandLog).last?["command"] as? String == "late-observation" }
        context.beginTermination()
        target = .init(isRunning: false, launchGeneration: 2)
        monitor.refresh()
        target = .init(isRunning: true, launchGeneration: 3, processIdentifier: 6161)
        monitor.refresh()
        try Data().write(to: release)
        waitFor("quit did not drain the pending reply") { quitReply != nil && !observedModel.busy }
        check(quitReply == true && observedModel.values.health != 999,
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

        // Start a clean detached Host with no retained exit refresh. Block
        // any redundant discovery scan to exercise the first manual click.
        let discoveryWorker = folder.appendingPathComponent("external_discovery_worker.py")
        try FileManager.default.copyItem(at: worker, to: discoveryWorker)
        let discoveryStem = discoveryWorker.deletingPathExtension()
        let discoveryObservation = discoveryStem.appendingPathExtension("observation.json")
        let discoveryCommandLog = discoveryStem.appendingPathExtension("commands.jsonl")
        let holdDiscoveryScan = discoveryStem.appendingPathExtension("hold_discovery_scan")
        try Data(#"{"connected":false,"status":"disconnected"}"#.utf8).write(to: discoveryObservation)
        var discoveryTarget = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        let discoveryMonitor = TrainerTargetProcessMonitor(snapshot: { discoveryTarget })
        let discoverySession = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
        let discoveryLogSink = TrainerLogSink(gameID: Hades2GameModule.descriptor.id,
            homeDirectory: folder.appendingPathComponent("discovery-log-home"))
        let discoveryContext = TrainerGameContext<Hades2GameModule>(session: discoverySession, backendScriptURL: discoveryWorker,
            logSink: discoveryLogSink,
            targetMonitor: discoveryMonitor) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: runLogFolder, shortcutDefaults: InMemoryDefaults())
        }
        let discoveryModel = discoveryContext.model
        waitFor("detached discovery fixture did not complete startup") {
            discoveryModel.backendAvailable && !discoveryModel.busy && discoveryModel.hostActionsEnabled
                && commands(at: discoveryCommandLog).contains { $0["command"] as? String == "scan" }
        }
        var exportedDiagnostics: [[String: Any]] = []
        let captureDiagnostics: TrainerDiagnosticsService.ExportSaveHandler = { data, _, finish in
            exportedDiagnostics.append((try! JSONSerialization.jsonObject(with: data)) as! [String: Any])
            finish(.cancelled)
        }
        discoveryModel.exportDiagnostics(saveHandler: captureDiagnostics)
        waitFor("detached diagnostic did not export") {
            !discoveryModel.busy && exportedDiagnostics.count == 1 && discoveryModel.management.diagnostics.first?.status == .unknown
        }
        let discoveryBaseline = commands(at: discoveryCommandLog).count
        try Data().write(to: holdDiscoveryScan)
        try Data(#"{"connected":true,"status":"ready","pid":6161}"#.utf8).write(to: discoveryObservation)
        discoveryTarget = .init(isRunning: true, launchGeneration: 0, processIdentifier: 6161)
        discoveryMonitor.refresh()
        var discoveryNotificationDrained = false
        DispatchQueue.main.async { discoveryNotificationDrained = true }
        waitFor("target observation did not settle") { discoveryNotificationDrained }
        check(discoveryModel.hostActionsEnabled,
              "external game discovery submitted a blocking scan before Connect")
        discoveryContext.performConnectionAction()
        waitFor("the first manual Connect after discovery did not complete") {
            discoveryModel.connected && discoveryModel.pid == 6161 && !discoveryModel.busy
        }
        let discoveryCommands = commands(at: discoveryCommandLog).dropFirst(discoveryBaseline)
        check(discoveryCommands.compactMap { $0["command"] as? String } == ["connect"],
              "manual Connect was not the first request after external discovery")
        let holdDiagnostics = discoveryStem.appendingPathExtension("hold_diagnostics")
        try Data().write(to: holdDiagnostics)
        discoveryModel.exportDiagnostics(saveHandler: captureDiagnostics)
        let capturedDiagnostics = discoveryStem.appendingPathExtension("captured_diagnostics")
        let oldBundle = discoveryLogSink.currentSessionURL()!
        // Hold main-queue delivery until the worker has flushed A's stderr:
        // the sentinel is created after writing to the actual pipe.
        let bufferedDeadline = Date(timeIntervalSinceNow: 2)
        while !FileManager.default.fileExists(atPath: capturedDiagnostics.path), Date() < bufferedDeadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        check(FileManager.default.fileExists(atPath: capturedDiagnostics.path),
              "worker did not buffer stderr for PID 6161")
        try Data(#"{"connected":true,"status":"ready","pid":7171}"#.utf8).write(to: discoveryObservation)
        discoveryTarget = .init(isRunning: true, launchGeneration: 1, processIdentifier: 7171)
        discoveryMonitor.refresh()
        discoveryLogSink.append("replacement diagnostic scope H2")
        try Data().write(to: discoveryStem.appendingPathExtension("release_diagnostics"))
        waitFor("retired diagnostic report settled") { !discoveryModel.busy }
        check(!discoveryModel.management.diagnostics.contains { $0.detail.key == "6161" } && exportedDiagnostics.count == 1,
              "diagnostics from a retired PID reached the current sheet or export")
        try FileManager.default.removeItem(at: holdDiagnostics)
        discoveryModel.exportDiagnostics(saveHandler: captureDiagnostics)
        waitFor("current diagnostics exported") { !discoveryModel.busy && exportedDiagnostics.count == 2 }
        let freshReport = exportedDiagnostics[1]
        check((freshReport["state"] as? [String: Any])?["pid"] as? Int == 7171
              && (freshReport["logs"] as? [String: String])?["host.log"]?.contains("replacement diagnostic scope H2") == true
              && discoveryModel.management.diagnostics.first?.detail.key == "7171",
              "the current diagnostic omitted its report or matching log scope")
        let speedDetail = discoveryModel.management.diagnostics.first { $0.id == "featureSupport.gameSpeed" }?.detail
        check(speedDetail?.key == "hades2.diagnostics.detail.speedApplied" && speedDetail?.arguments == ["175%"],
              "typed diagnostics with nonempty state did not install the applied speed receipt")
        let freshState = freshReport["state"] as? [String: Any]
        let runtimeDiagnostics = freshState?["runtimeDiagnostics"] as? [String: Any]
        check(runtimeDiagnostics?["gameSpeedAppliedValue"] as? Double == 1.75,
              "typed Diagnostics lost opaque export fields")
        let speedError = discoveryStem.appendingPathExtension("diagnostics_speed_error")
        try Data().write(to: speedError)
        discoveryModel.runDiagnostics()
        waitFor("typed diagnostics speed error settled") { !discoveryModel.busy }
        check(discoveryModel.management.diagnostics.first { $0.id == "featureSupport.gameSpeed" }?.detail.key ==
              "fixture.speed.available", "typed diagnostics displayed a cached applied speed despite an error")
        try FileManager.default.removeItem(at: speedError)
        let targetLogs = freshReport["logs"] as! [String: String]
        let targetManifest = try JSONSerialization.jsonObject(with: Data(targetLogs["manifest.json"]!.utf8)) as! [String: Any]
        let bufferedA = try String(contentsOf: oldBundle.appendingPathComponent("backend.log"), encoding: .utf8)
        check(bufferedA.contains("request-A-buffered") && !bufferedA.contains("request-A-late"),
              "pending stderr did not settle into A before rotation")
        check(targetManifest["targetPID"] as? Int == 7171
              && targetLogs["backend.log"]?.contains("diagnostic-marker-7171") == true
              && !String(describing: targetLogs).contains("request-A-")
              && !String(describing: targetLogs).contains("worker-unscoped-marker"),
              "retired or unscoped worker bytes leaked into B’s diagnostic export")
        let unscopedURL = oldBundle.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("trainer-host.log")
        let unscoped = try String(contentsOf: unscopedURL, encoding: .utf8)
        check(unscoped.contains("request-A-late") && unscoped.contains("worker-unscoped-marker"),
              "late and unscoped worker output should remain available outside the target bundle")

        // The worker writes A's marker while the main queue is still in A's
        // receipt callback. B dispatches synchronously before A's queued
        // stderr callback can run. The physical PID/observation stays fixed.
        let releaseBurst = discoveryStem.appendingPathExtension("release_burst_a")
        let burstWritten = discoveryStem.appendingPathExtension("burst_a_written")
        var bDone = false
        discoverySession.send("fixture.log-burst-a", operation: "fixture.burstA", requiresTrustedTarget: false,
                              reply: { _ in
            try! Data().write(to: releaseBurst)
            let deadline = Date(timeIntervalSinceNow: 2)
            while !FileManager.default.fileExists(atPath: burstWritten.path), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.001)
            }
            check(FileManager.default.fileExists(atPath: burstWritten.path), "A's pipe marker was not written")
        })
        discoverySession.send("fixture.log-burst-b", operation: "fixture.burstB", requiresTrustedTarget: false,
                              completion: { bDone = $0 })
        waitFor("queued request B did not settle") { bDone }
        func currentBackendLog() -> String {
            discoverySession.flushDiagnostics()
            return discoveryLogSink.exportSnapshot().logs["backend.log"] ?? ""
        }
        let burstLog = currentBackendLog()
        check(burstLog.contains("same-target-marker-A") && burstLog.contains("same-target-marker-B"),
              "the next request demoted the preceding same-observation stderr marker")

        var wrongPIDDone: Bool?
        discoverySession.send("fixture.wrong-pid-failure", params: ["pid": 6161],
                              operation: "fixture.wrongPID", requiresTrustedTarget: false,
                              completion: { wrongPIDDone = $0 })
        waitFor("the wrong-PID refusal did not settle") { wrongPIDDone != nil }
        var independentDone: Bool?
        discoverySession.send("fixture.wrong-pid-failure", operation: "fixture.independentFailure",
                              requiresTrustedTarget: false,
                              started: { discoverySession.invalidateTargetObservation() },
                              completion: { independentDone = $0 })
        waitFor("the retired independent refusal did not settle") { independentDone != nil }
        let failures = currentBackendLog()
        let unscopedFailures = try String(contentsOf: unscopedURL, encoding: .utf8)
        check(wrongPIDDone == false && independentDone == false
              && !failures.contains("wrong-PID-failure-marker") && !failures.contains("retired-independent-marker")
              && unscopedFailures.contains("wrong-PID-failure-marker") && unscopedFailures.contains("retired-independent-marker"),
              "a wrong-PID or retired failure contaminated the current target's report logs")

        var eofDone: Bool?
        discoverySession.send("fixture.log-unterminated", operation: "fixture.unterminated",
                              requiresTrustedTarget: false, completion: { eofDone = $0 })
        waitFor("worker did not terminate after emitting its final stderr fragment") { eofDone != nil }
        let eofLog = currentBackendLog()
        check(eofLog.contains("final-unterminated-marker"), "worker termination dropped the final stderr fragment")
        discoverySession.stop(suppressTerminationError: true)

        // Headless feedback receipts, unknown-outcome non-replay, ACK loss,
        // observation failure, and structured currentIssues projection.
        try exerciseFeedbackAndRecoveryContracts(python: python, folder: folder)
        // Headless numeric command families, lockStat/lockBiomeTime, and
        // capability-scoped workbenchSearch availability.
        try exerciseNumericCompletionAndSearchContracts(python: python, folder: folder)

        print("hades2_live_trait_model_flow_ok")
    }

    @MainActor
    static func exerciseFeedbackAndRecoveryContracts(python: URL, folder: URL) throws {
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let worker = folder.appendingPathComponent("status_error_feedback_worker.py")
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10
        )))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("feedback-trainer.log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("feedback-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        func waitFeedback(_ msg: String, timeout: TimeInterval = 4.0, _ cond: () -> Bool) {
            let deadline = Date().addingTimeInterval(timeout)
            while !cond() && Date() < deadline { pump(0.02) }
            check(cond(), msg)
        }
        waitFeedback("initial feedback notice") { model.backendAvailable && !model.busy && model.feedbackNotice != nil }
        model.dismissFeedback(model.feedbackNotice!.id)
        check(model.currentIssues.isEmpty, "routine success became a retained issue")
        model.showFeedbackDetails()
        check(!model.feedbackDetailsPresented, "details opened with no unresolved owner state")

        var feedbackEvents: [UUID] = []
        let observation = model.feedbackCenter.$notice.compactMap { $0 }.sink { feedbackEvents.append($0.id) }
        func nextNotice(_ expectedKey: String) -> TrainerFeedbackNotice {
            let previousID = model.feedbackNotice?.id
            let eventCount = feedbackEvents.count
            check(model.openSellTraits(), "openSellTraits was rejected for \(expectedKey)")
            waitFeedback("missing \(expectedKey)") {
                !model.busy && model.feedbackNotice?.id != previousID && model.feedbackNotice != nil
            }
            let notice = model.feedbackNotice!
            check(notice.text.key == expectedKey, "receipt meaning changed: \(notice.text.key)")
            check(feedbackEvents.count == eventCount + 1, "one reply produced duplicate feedback events")
            return notice
        }
        let accepted = nextNotice("hades2.receipt.accepted")
        model.refreshFromHost()
        waitFeedback("unrelated backend failure after accepted") { !model.busy && model.feedbackNotice?.id != accepted.id }
        check(model.feedbackNotice?.text.key == "hades2.error.exactNotEligible",
              "receipt suppression hid a later unrelated backend failure")
        let opened = nextNotice("hades2.receipt.opened")
        model.dismissFeedback(accepted.id)
        check(model.feedbackNotice?.id == opened.id, "stale dismissal removed newer receipt")
        let completed = nextNotice("hades2.receipt.completed")
        let repeated = nextNotice("hades2.receipt.completed")
        check(repeated.id != completed.id, "identical completion text reused notice identity")
        let failed = nextNotice("hades2.receipt.failed")
        model.dismissFeedback(failed.id)
        check(model.feedbackNotice == nil && !model.errorText.key.isEmpty && !model.currentIssues.isEmpty,
              "dismissing overlay erased retained failure")
        model.showFeedbackDetails(for: failed.id)
        check(!model.feedbackDetailsPresented, "stale notice opened details after collapse")

        model.applyBackendPayload(["desiredLocks": ["rerolls": 20]])
        check(model.rerollLockAwaitingEffect && !model.moneyLockAwaitingEffect,
              "a pending fixed reroll target must not recolor unrelated numeric locks")
        _ = nextNotice("hades2.receipt.completed")
        check(model.errorText.key.isEmpty && !model.currentIssues.contains { $0.id == "operation" },
              "successful action retained a previous known refusal in Current Issues")
        check(model.currentIssues.contains { $0.id == "pendingLock.rerolls" },
              "successful action erased unrelated pending lock state")

        _ = nextNotice("hades2.receipt.failed")
        model.refreshFromHost()
        waitFeedback("successful refresh clears backend refusal") { !model.busy && model.backendStatus.error.isEmpty }
        check(model.errorText.key.isEmpty && !model.currentIssues.contains { $0.id == "operation" },
              "successful refresh retained a previous known refusal in Current Issues")
        let unknown = nextNotice("hades2.receipt.outcomeUnknown")
        check(model.currentIssues.contains { $0.id == "recovery" }, "outcome-unknown omitted restart requirement")
        let originalLanguage = localization.language
        let uncertainMessages = [unknown.text] + [
            "hades2.error.outcomeUnknownEmpty", "hades2.error.outcomeUnknownGeneric",
            "hades2.error.outcomeUnknownRuntime", "hades2.error.outcomeUnknownTransport",
            "hades2.error.outcomeUnknownUnreadable", "hades2.error.restartRequired",
        ].map { TrainerTextToken(key: $0, arguments: ["fixture diagnostic"]) }
        for language in [TrainerPresentationLanguage.zhCN, .en] {
            localization.language = language
            let required = language == .en
                ? ["may have executed", "Do not repeat", "Inspect the game state", "restart Hades II", "before reconnecting"]
                : ["可能已执行", "请勿重复", "检查游戏状态", "重新启动 Hades II", "后再连接"]
            for token in uncertainMessages {
                let rendered = localization.string(token)
                check(required.allSatisfy { rendered.contains($0) },
                      "unknown-action feedback conflicts with restart recovery in \(language): \(rendered)")
            }
            // The Host's own warning for the same lost result names the action too.
            let hostWarning = localization.string(model.backendErrorText)
            check(hostWarning.hasPrefix(language == .en ? "Open Pool of Purging: " : "打开净化之池："),
                  "the Host's unknown result does not name its action: \(hostWarning)")
            check(localization.string(model.statusTitle).contains(language == .en ? "Restarted" : "重启"),
                  "terminal session status lost restart meaning")
            check(model.currentIssues.contains { $0.id == "operation" && $0.text == unknown.text },
                  "retained details lost the uncertain action receipt")
            check(!localization.string(completed.text).contains(language == .en ? "restart" : "重启")
                    && !localization.string(failed.text).contains(language == .en ? "restart" : "重启"),
                  "completed or ordinary failed receipts acquired terminal recovery instructions")
        }
        localization.language = originalLanguage
        model.dismissFeedback(unknown.id)
        check(model.feedbackNotice == nil, "dismissing overlay did not clear active unknown notice")

        check(model.canRefreshFromHost && !model.hostActionsEnabled
                && model.connected && !model.canDisableAll
                && model.backendStatus.admissionIssue(for: Hades2Command.disableAll, connected: true) != nil,
              "unknown outcome did not keep live Disable All blocked while permitting refresh")
        check(model.values.health == 73, "fixture did not start with a previous runtime observation")
        model.refreshFromHost()
        waitFeedback("read-only refresh projects recovery") {
            !model.busy && model.recoveryText?.key == "hades2.error.restartRequired"
        }
        check(model.status == "restart_required" && !model.hostActionsEnabled && model.feedbackNotice == nil,
              "read-only refresh released recovery or announced a successful operation")
        check(model.values.health == nil, "unverified process identity retained a previous runtime observation")
        check(model.currentIssues.contains { $0.id == "operation" && $0.text == unknown.text }
                && model.currentIssues.contains { $0.id == "pendingLock.rerolls" },
              "successful read-only observation erased an unknown receipt or pending lock")
        let feedbackCommands = commands(at: commandLog).compactMap { $0["command"] as? String }
        check(feedbackCommands.last == "observe_status"
                && feedbackCommands.filter { $0 == "open_sell_traits" }.count == 8,
              "read-only observation replayed an action")
        check(!model.connected && model.backendStatus.requiresTargetRestart
                && model.backendStatus.admissionIssue(for: Hades2Command.resetDesired, connected: false) == nil,
              "the fixture did not reach detached-owner recovery with offline reset admitted")
        check(model.canDisableAll, "detached Disable All blocked a Core-admitted offline reset")
        let disableAllEntry = Hades2GameModule.workbenchSearch(model: model)?
            .search(localization.string("host.disableAll"), localization)
            .first { $0.id == "shortcut.disableAll" }
        check(disableAllEntry?.isAvailable == true, "search did not reflect the available offline reset")
        let beforeReset = commands(at: commandLog).count
        var resetAccepted: Bool?
        model.disableAll(completion: { resetAccepted = $0 })
        waitFeedback("detached durable reset completed") { resetAccepted != nil && !model.busy }
        let resetCommands = commands(at: commandLog).dropFirst(beforeReset).compactMap { $0["command"] as? String }
        check(resetAccepted == true && resetCommands == ["reset_desired"] && model.settings.damageMultiplier == 1
                && model.backendStatus.requiresTargetRestart && !model.hostActionsEnabled,
              "detached durable reset touched runtime or cleared target recovery: \(resetCommands)")
        model.applyBackendPayload(["desiredLocks": [String: Any]()])

        model.hostTargetLifetimeChanged(observation: .init(isRunning: true, launchGeneration: 1))
        session.targetLifetimeChanged()
        waitFeedback("replacement target restores healthy state") { model.backendAvailable && !model.busy }
        check(model.status == "disconnected" && model.recoveryText == nil && model.hostActionsEnabled,
              "replacement process did not release recovery")

        let issues = folder.appendingPathComponent("issues.json")
        try JSONSerialization.data(withJSONObject: [
            "warnings": ["host.backend.error.unavailable"],
            "featureErrors": ["invincibility": "runtime refusal"],
            "featureErrorPresentations": [
                "gameSpeed": ["presentation": "host.timeWarp.error.setFailed", "arguments": [-7]],
            ],
        ]).write(to: issues)
        model.backendWillRestart()
        session.restart()
        waitFeedback("worker restart ready") { model.backendAvailable && !model.busy }
        model.refreshFromHost()
        waitFeedback("structured runtime issues reached currentIssues") {
            !model.busy && model.currentIssues.contains { $0.id == "runtime.gameSpeed" }
        }
        let speedIssue = model.currentIssues.first { $0.id == "runtime.gameSpeed" }
        check(speedIssue?.text.arguments == ["-7"] && speedIssue?.title != nil,
              "details flattened Host error arguments or lost feature title")
        check(model.currentIssues.contains { $0.id == "warning" }, "details omitted current warnings")
        model.showFeedbackDetails()
        try JSONSerialization.data(withJSONObject: [
            "warnings": [String](), "featureErrors": [String: String](),
            "featureErrorPresentations": [String: Any](),
        ]).write(to: issues)
        model.refreshFromHost()
        waitFeedback("resolved issues clear details") {
            !model.busy && model.currentIssues.isEmpty && !model.feedbackDetailsPresented
        }
        model.status = "incompatible"
        check(model.currentIssues.map(\.id) == ["compatibility"], "details omitted incompatible target")
        model.status = "ready"
        check(model.currentIssues.isEmpty, "resolved compatibility remained as issue history")
        session.stop(suppressTerminationError: true)
        observation.cancel()
        try? FileManager.default.removeItem(at: issues)

        // Protocol fault after accepted triggers asynchronous backend recovery without duplicating receipt.
        let faultWorker = folder.appendingPathComponent("protocol_fault_worker.py")
        try FileManager.default.copyItem(at: worker, to: faultWorker)
        let faultSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10
        )))
        let faultModel = makeFixtureModel(Hades2GameModule.self, session: faultSession,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("fault.log")),
            backendScriptURL: faultWorker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("fault-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        var faultEvents: [String] = []
        let faultObservation = faultModel.feedbackCenter.$notice.compactMap { $0 }.sink { faultEvents.append($0.text.key) }
        waitFeedback("fault model ready") { faultModel.backendAvailable && !faultModel.busy }
        faultModel.openSellTraits()
        waitFeedback("protocol fault recovering") { faultEvents.contains("host.backend.notice.recovering") }
        check(faultEvents.filter { $0 == "hades2.receipt.accepted" }.count == 1,
              "accepted receipt was duplicated before asynchronous recovery")
        waitFeedback("protocol fault recovered") { faultEvents.contains("host.backend.notice.recovered") }
        faultSession.stop(suppressTerminationError: true)
        faultObservation.cancel()

        // ACK loss after completed/accepted receipt preserves receipt + restart requirement.
        for outcome in ["completed", "accepted"] {
            let ackWorker = folder.appendingPathComponent("ack_loss_\(outcome)_worker.py")
            try FileManager.default.copyItem(at: worker, to: ackWorker)
            let ackSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
                executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10
            )))
            let ackModel = makeFixtureModel(Hades2GameModule.self, session: ackSession,
                logSink: TrainerLogSink(url: folder.appendingPathComponent("ack-\(outcome).log")),
                backendScriptURL: ackWorker) {
                Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("ack-\(outcome)-game-log"),
                    shortcutDefaults: InMemoryDefaults())
            }
            waitFeedback("ack model ready") { ackModel.backendAvailable && !ackModel.busy }
            ackModel.openSellTraits()
            waitFeedback("known receipt surfaced commandResultConnectionLost") {
                !ackModel.busy && ackModel.feedbackNotice?.text.key == "hades2.error.commandResultConnectionLost"
            }
            check(ackModel.noticeText.key == "hades2.receipt.\(outcome)"
                    && ackModel.feedbackNotice?.tone == .warning && !ackModel.connected
                    && ackModel.status == "restart_required" && !ackModel.canOpenSellTraits,
                  "ACK failure lost receipt or kept mutation controls")
            check(ackModel.currentIssues.contains { $0.id == "result" && $0.text == ackModel.noticeText }
                    && ackModel.currentIssues.contains { $0.id == "recovery" }
                    && ackModel.currentIssues.contains { $0.text.key == "hades2.error.commandResultConnectionLost" },
                  "ACK recovery details incomplete")
            let feedback = ackModel.feedbackNotice!
            let previousLang = localization.language
            localization.language = .en
            let renderedAck = localization.string(feedback.text)
            localization.language = previousLang
            check(renderedAck.contains("result was received")
                    && renderedAck.contains("Restart the game and the trainer")
                    && renderedAck.contains("do not repeat"),
                  "ACK recovery guidance implied a retry or an unknown action: \(renderedAck)")
            ackModel.showFeedbackDetails(for: feedback.id)
            check(ackModel.feedbackDetailsPresented, "ACK recovery details unreachable")
            ackModel.dismissFeedback(feedback.id)
            check(ackModel.currentIssues.contains { $0.id == "result" } && ackModel.status == "restart_required",
                  "dismissing ACK feedback erased result or recovery")
            ackSession.stop(suppressTerminationError: true)
        }

        // Observation failure after completed action keeps session ready and receipt intact.
        let obsWorker = folder.appendingPathComponent("observation_failure_completed_worker.py")
        try FileManager.default.copyItem(at: worker, to: obsWorker)
        let obsSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10
        )))
        let obsModel = makeFixtureModel(Hades2GameModule.self, session: obsSession,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("obs-failure.log")),
            backendScriptURL: obsWorker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("obs-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        waitFeedback("obs model ready") { obsModel.backendAvailable && !obsModel.busy }
        obsModel.openSellTraits()
        waitFeedback("observation failure surfaced") {
            !obsModel.busy && obsModel.feedbackNotice?.text.key == "hades2.error.actionObservationFailed"
        }
        check(obsModel.currentIssues.contains { $0.id == "result" && $0.text.key == "hades2.receipt.completed" }
                && obsModel.connected && obsModel.status == "ready" && obsModel.canOpenSellTraits,
              "observation failure with known result demanded unnecessary restart or erased receipt")

        // "Do not repeat it" is only useful when the message says which action it means.
        for (command, english, chinese) in [
            ("generate_chaos_gate", "Generate Chaos Gate", "生成混沌之门"),
            ("generate_gathering", "Generate Gathering Point", "生成采集点"),
        ] {
            obsModel.presentActionReceipt(Hades2ActionReceipt(
                requestID: command, command: command, outcome: .outcomeUnknown, error: nil))
            for (language, name) in [(TrainerPresentationLanguage.en, english), (.zhCN, chinese)] {
                localization.language = language
                let rendered = localization.string(obsModel.errorText)
                check(rendered.contains(name), "unknown result does not name its action: \(rendered)")
            }
        }
        localization.language = originalLanguage
        obsSession.stop(suppressTerminationError: true)
        try? FileManager.default.removeItem(at: commandLog)
    }

    @MainActor
    static func exerciseNumericCompletionAndSearchContracts(python: URL, folder: URL) throws {
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let worker = folder.appendingPathComponent("edit_worker.py")
        try FileManager.default.copyItem(at: folder.appendingPathComponent("status_error_feedback_worker.py"), to: worker)
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        try? FileManager.default.removeItem(at: commandLog)
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10
        )))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("edit-trainer.log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("edit-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        func waitEdit(_ msg: String, _ cond: () -> Bool) {
            let deadline = Date().addingTimeInterval(4.0)
            while !cond() && Date() < deadline { pump(0.02) }
            check(cond(), msg)
        }
        func sent(_ command: String) -> [[String: Any]] {
            commands(at: commandLog).filter { $0["command"] as? String == command }
        }
        waitEdit("edit model ready") { model.canSetResource && !model.busy }

        let draftWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 450),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        draftWindow.isReleasedWhenClosed = false
        enableNativeAccessibility()
        model.values.numericControlsExpanded = true
        let values = NSHostingView(rootView: Hades2ValuesSection(model: model)
            .environmentObject(localization).trainerTheme(.standard))
        draftWindow.contentView = values
        func hasEditableAmount(_ view: NSView, _ title: String) -> Bool {
            if let field = view as? NSTextField, field.accessibilityLabel() == title {
                return field.isEnabled && field.isEditable
            }
            return view.subviews.contains { hasEditableAmount($0, title) }
        }
        for (locked, infinite) in [(true, false), (false, true), (false, false)] {
            model.applyBackendPayload(["moneyLocked": locked, "rerollsLocked": locked,
                "desiredFeatures": ["infiniteMoney": infinite, "infiniteRerolls": infinite]])
            for key in ["hades2.vital.runGold", "hades2.metric.rerolls"] {
                let title = localization.string(key)
                let button = localization.localized(locked ? "host.unlockValue" : "host.lockValue", arguments: [title])
                waitEdit("Expected \(button), enabled=\(!infinite)") {
                    values.layoutSubtreeIfNeeded()
                    return namedNativeControl(values, role: "AXButton", name: button)?.enabled == !infinite
                }
                waitEdit("Expected editable field: " + title) {
                    hasEditableAmount(values, title)
                }
            }
        }
        model.values.numericControlsExpanded = false
        let draftHost = NSHostingView(rootView: Hades2ResourcesSection(model: model)
            .environmentObject(localization).trainerTheme(.standard))
        draftWindow.contentView = draftHost
        func materialField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.placeholderString == localization.string("host.amount") {
                return field
            }
            return view.subviews.lazy.compactMap { materialField(in: $0) }.first
        }
        waitEdit("native Hades II material field ready") {
            draftHost.layoutSubtreeIfNeeded()
            return materialField(in: draftHost)?.stringValue == "17"
        }
        let field = materialField(in: draftHost)!
        field.selectText(nil)
        guard let nativeEditor = field.currentEditor() as? NSTextView else { fail("material editor did not acquire focus") }
        nativeEditor.insertText("345", replacementRange: NSRange(location: 0, length: nativeEditor.string.count))
        let holdMaterial = worker.deletingPathExtension().appendingPathExtension("hold_material_refresh")
        let releaseMaterial = worker.deletingPathExtension().appendingPathExtension("release_material_refresh")
        let beforeStatus = sent("status").count
        let beforeMaterialWrites = sent("set_resource").count
        try Data("18".utf8).write(to: holdMaterial)
        model.refreshFromHost()
        waitEdit("material status held") { model.busy && sent("status").count == beforeStatus + 1 }
        draftHost.layoutSubtreeIfNeeded()
        let blockedDuringMaterialRefresh = !field.isEnabled
        let beforeMaterialLocks = sent("lock_resource").count
        model.lockResource("MetaCurrency", locked: true)
        try Data().write(to: releaseMaterial)
        waitEdit("material status changed its observation") {
            !model.busy && model.materials.resources.first(where: { $0.id == "MetaCurrency" })?.count == 18
        }
        try FileManager.default.removeItem(at: holdMaterial)
        try FileManager.default.removeItem(at: releaseMaterial)
        draftHost.layoutSubtreeIfNeeded()
        let materialDraft = field.currentEditor()?.string ?? field.stringValue
        check(blockedDuringMaterialRefresh && field.isEnabled && materialDraft == "345",
              "material refresh UI did not match admission or retain 345: blocked=\(blockedDuringMaterialRefresh), draft=\(materialDraft)")
        check(sent("set_resource").count == beforeMaterialWrites && sent("lock_resource").count == beforeMaterialLocks,
              "a material mutation escaped the held status request")
        check(draftWindow.makeFirstResponder(field), "could not refocus the retained material draft")
        check(field.currentEditor()?.string == "345" && draftWindow.makeFirstResponder(nil),
              "could not complete the retained Hades II material draft")
        waitEdit("retained Hades II material draft committed once") {
            !model.busy && sent("set_resource").count == beforeMaterialWrites + 1
                && model.materials.resources.first(where: { $0.id == "MetaCurrency" })?.count == 345
        }
        check(draftWindow.makeFirstResponder(field), "replacement control could not focus the material field")
        guard let retiredEditor = field.currentEditor() as? NSTextView else { fail("missing replacement-control editor") }
        retiredEditor.insertText("456", replacementRange: NSRange(location: 0, length: retiredEditor.string.count))
        let beforeSecondStatus = sent("status").count
        try Data("19".utf8).write(to: holdMaterial)
        model.refreshFromHost()
        waitEdit("replacement control status held") {
            draftHost.layoutSubtreeIfNeeded()
            return model.busy && !field.isEnabled && field.currentEditor() == nil
                && sent("status").count == beforeSecondStatus + 1
        }
        try Data().write(to: releaseMaterial)
        waitEdit("replacement control still had a paused draft") {
            draftHost.layoutSubtreeIfNeeded()
            return !model.busy && field.isEnabled && field.currentEditor() == nil && field.stringValue == "456"
                && model.materials.resources.first(where: { $0.id == "MetaCurrency" })?.count == 19
        }
        try FileManager.default.removeItem(at: holdMaterial)
        try FileManager.default.removeItem(at: releaseMaterial)
        model.applyBackendPayload(["connected": true, "pid": 6100])
        waitEdit("replacement retired the amount and paused draft pending its first material observation") {
            draftHost.layoutSubtreeIfNeeded()
            guard let current = materialField(in: draftHost) else { return false }
            return model.materials.resources.isEmpty && !current.isEnabled
                && current.currentEditor() == nil && current.stringValue.isEmpty
        }
        check(sent("set_resource").count == beforeMaterialWrites + 1,
              "retired material draft wrote to its replacement")

        model.refreshFromHost()
        waitEdit("the replacement material observation enabled its field") {
            draftHost.layoutSubtreeIfNeeded()
            guard let current = materialField(in: draftHost) else { return false }
            return !model.busy && current.isEnabled && current.stringValue == "19"
                && model.materials.resources.first(where: { $0.id == "MetaCurrency" })?.count == 19
        }
        let replacementField = materialField(in: draftHost)!
        check(draftWindow.makeFirstResponder(replacementField) && draftWindow.makeFirstResponder(nil),
              "could not focus and leave the fresh material observation")
        check(sent("set_resource").count == beforeMaterialWrites + 1,
              "leaving the fresh observation resubmitted the old draft")
        check(draftWindow.makeFirstResponder(replacementField), "mutation control could not focus the material field")
        guard let mutationEditor = replacementField.currentEditor() as? NSTextView else { fail("missing mutation-control editor") }
        mutationEditor.insertText("555", replacementRange: NSRange(location: 0, length: mutationEditor.string.count))
        let holdMutation = worker.deletingPathExtension().appendingPathExtension("hold_material_mutation")
        let releaseMutation = worker.deletingPathExtension().appendingPathExtension("release_material_mutation")
        let beforeMutation = sent("set_desired").count
        try Data("20".utf8).write(to: holdMutation)
        model.performShortcut(.resourceMultiplierEnabled)
        waitEdit("material mutation shortcut dispatched") {
            draftHost.layoutSubtreeIfNeeded()
            return model.busy && !replacementField.isEnabled && sent("set_desired").count == beforeMutation + 1
        }
        try Data().write(to: releaseMutation)
        waitEdit("material mutation returned a new observation") {
            draftHost.layoutSubtreeIfNeeded()
            return !model.busy && replacementField.isEnabled
                && model.materials.resources.first(where: { $0.id == "MetaCurrency" })?.count == 20
        }
        check(draftWindow.makeFirstResponder(replacementField) && draftWindow.makeFirstResponder(nil),
              "could not focus and leave the material field after mutation")
        check(replacementField.stringValue == "20" && sent("set_resource").count == beforeMaterialWrites + 1,
              "mutating shortcut retained or wrote the stale material draft")

        // Constant-height + non-reflowing feedback regression checks on
        // Hades2CurrentRunEffectsPanel, Hades2RoomsSection, and Hades2BoonAcquisitionPanel.
        do {
            let priorCapabilities = model.capabilities
            let priorTraits = model.traits.currentRunTraits
            let priorSelectedTrait = model.traits.selectedManagedTraitID
            let priorBoons = model.boonCatalog.boons
            let priorSelectedExact = model.boonCatalog.selectedExactBoon
            let priorExactSearch = model.boonCatalog.exactBoonSearch
            let priorChaosBlessing = model.boonCatalog.selectedChaosBlessing
            let priorChaosCurse = model.boonCatalog.selectedChaosCurse
            let priorAcqLevel = model.boonCatalog.acquisitionLevel
            let priorAcqRarity = model.boonCatalog.acquisitionRarity
            let priorOccurrenceTargets = model.rooms.occurrenceTargets
            let priorLanguage = localization.language
            let uiWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 1200),
                                    styleMask: [.titled], backing: .buffered, defer: false)
            uiWindow.isReleasedWhenClosed = false
            defer {
                uiWindow.contentView = nil
                uiWindow.close()
                localization.language = priorLanguage
                model.capabilities = priorCapabilities
                model.traits.currentRunTraits = priorTraits
                model.traits.selectedManagedTraitID = priorSelectedTrait
                model.boonCatalog.boons = priorBoons
                model.boonCatalog.selectedExactBoon = priorSelectedExact
                model.boonCatalog.exactBoonSearch = priorExactSearch
                model.boonCatalog.selectedChaosBlessing = priorChaosBlessing
                model.boonCatalog.selectedChaosCurse = priorChaosCurse
                model.boonCatalog.acquisitionLevel = priorAcqLevel
                model.boonCatalog.acquisitionRarity = priorAcqRarity
                model.rooms.occurrenceTargets = priorOccurrenceTargets
                if let notice = model.feedbackNotice { model.dismissFeedback(notice.id) }
            }
            func uiPopup(in view: NSView, _ id: String) -> NSPopUpButton? {
                if let popup = view as? NSPopUpButton, popup.accessibilityIdentifier() == id { return popup }
                return view.subviews.lazy.compactMap { uiPopup(in: $0, id) }.first
            }
            func uiFields(in view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(uiFields(in:))
            }

            // 1) Hades2CurrentRunEffectsPanel limitation tooltips & constant height.
            model.capabilities["traitMutation"] = true
            let editablePayload: [String: Any] = [
                "generationId": "ui-gen", "runId": "ui-run", "instanceId": "edit-1",
                "name": "FixtureEditable", "englishName": "Editable Effect", "displayName": "可编辑效果",
                "sourceGroup": ["id": "fixture-source", "title": "来源", "englishTitle": "Source"],
                "level": 2, "rarity": "Common", "availableRarities": ["Common", "Rare"],
                "levelCapability": "increaseOne", "levelReason": "",
                "rarityCapability": "setExact", "rarityReason": "",
                "removalCapability": "singleInstanceForce", "removalReason": "",
            ]
            let limitedPayload: [String: Any] = [
                "generationId": "ui-gen", "runId": "ui-run", "instanceId": "limit-1",
                "name": "FixtureLimited", "englishName": "Limited Effect", "displayName": "受限效果",
                "sourceGroup": ["id": "fixture-source", "title": "来源", "englishTitle": "Source"],
                "level": 1, "rarity": "", "availableRarities": [],
                "levelCapability": "none", "levelReason": "ownerSpecificLifecycle",
                "rarityCapability": "none", "rarityReason": "notMeaningful",
                "removalCapability": "none", "removalReason": "permanentProgressionOwned",
            ]
            let pair = Hades2StatePatch(["currentRunTraits": [editablePayload, limitedPayload]]).currentRunTraits ?? []
            check(pair.count == 2, "UI check failed to decode editable and limited traits")
            model.traits.currentRunTraits = pair
            let effectsHost = NSHostingView(rootView: Hades2CurrentRunEffectsPanel(model: model)
                .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
            uiWindow.contentView = effectsHost
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                model.traits.selectedManagedTraitID = pair[0].id
                waitEdit("effectsHost editable trait did not render") {
                    effectsHost.layoutSubtreeIfNeeded()
                    return uiPopup(in: effectsHost, "hades2.traits.targetRarity")?.isEnabled == true
                }
                let editableHeight = effectsHost.fittingSize.height
                model.traits.selectedManagedTraitID = pair[1].id
                let levelHelp = localization.string("hades2.traits.limitation.ownerSpecificLifecycle")
                let rarityHelp = localization.string("hades2.traits.limitation.notMeaningful")
                let removalHelp = localization.string("hades2.traits.limitation.permanentProgressionOwned")
                waitEdit("effectsHost limited trait did not update controls") {
                    effectsHost.layoutSubtreeIfNeeded()
                    return uiPopup(in: effectsHost, "hades2.traits.targetRarity")?.isEnabled == false
                        && uiPopup(in: effectsHost, "hades2.traits.targetRarity")?.accessibilityHelp() == rarityHelp
                }
                check(abs(effectsHost.fittingSize.height - editableHeight) <= 1,
                      "Hades2CurrentRunEffectsPanel changed height under trait limitations")
                let controls = nativeAccessibilityControls(effectsHost)
                check(!controls.contains { node in
                    node.role == "AXStaticText" && [levelHelp, rarityHelp, removalHelp].contains(where: { node.text?.contains($0) == true })
                }, "Hades2CurrentRunEffectsPanel rendered an inline limitation caption")
                let levelField = uiFields(in: effectsHost).first {
                    $0.accessibilityLabel() == localization.string("hades2.traits.targetLevel")
                }
                check(levelField?.isEnabled == false && levelField?.accessibilityHelp() == levelHelp && levelField?.toolTip == levelHelp,
                      "disabled level field missed trait limitation tooltip")
                check(controls.first { $0.role == "AXButton" && $0.label == localization.string("hades2.traits.applyLevel") }.map { !$0.enabled && $0.help == levelHelp } == true,
                      "disabled Set Level button missed trait limitation help")
                check(controls.first { $0.role == "AXButton" && $0.label == localization.string("hades2.traits.applyRarity") }.map { !$0.enabled && $0.help == rarityHelp } == true,
                      "disabled Set Rarity button missed trait limitation help")
                let removeBtn = controls.first { $0.identifier == "hades2.traits.remove" }
                check(removeBtn?.enabled == false && removeBtn?.help == removalHelp && (removeBtn?.frame.width ?? 0) > 0,
                      "disabled Remove button missed trait limitation help or layout width")
            }

            // 2) Hades2RoomsSection nextOccurrencePanel muted badge + constant height.
            model.capabilities["worldActions"] = true
            let roomsHost = NSHostingView(rootView: Hades2RoomsSection(model: model)
                .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
            uiWindow.contentView = roomsHost
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                model.applyBackendPayload([
                    "occurrenceTargets": [["id": "shop:Charon", "kind": "shop", "sourceId": "Charon"]],
                    "worldActions": ["exits": []],
                ])
                waitEdit("roomsHost idle occurrence did not render") {
                    roomsHost.layoutSubtreeIfNeeded()
                    return uiPopup(in: roomsHost, "hades2.occurrence.target")?.isEnabled == true
                }
                let idleHeight = roomsHost.fittingSize.height
                let cases: [(String, String, String, Bool)] = [
                    ("waiting", "hades2.occurrence.badge.waiting", "hades2.occurrence.status.waiting", false),
                    ("selected", "hades2.occurrence.badge.selected", "hades2.occurrence.status.selected", false),
                    ("incompatible", "hades2.occurrence.badge.incompatible", "hades2.occurrence.status.incompatible", true),
                    ("required_progression", "hades2.occurrence.badge.requiredProgression", "hades2.occurrence.status.requiredProgression", true),
                ]
                for (reason, badgeKey, statusKey, isWarning) in cases {
                    model.applyBackendPayload([
                        "occurrenceTargets": [["id": "shop:Charon", "kind": "shop", "sourceId": "Charon"]],
                        "worldActions": [
                            "exits": [],
                            "occurrence": ["target": "shop:Charon", "leaseToken": "tok-\(reason)", "reason": reason],
                        ],
                    ])
                    let statusText = localization.string(statusKey)
                    let badgeText = (isWarning ? "⚠︎ " : "") + localization.string(badgeKey)
                    waitEdit("roomsHost occurrence \(reason) badge/help did not update") {
                        roomsHost.layoutSubtreeIfNeeded()
                        return uiPopup(in: roomsHost, "hades2.occurrence.target")?.accessibilityHelp() == statusText
                    }
                    check(abs(roomsHost.fittingSize.height - idleHeight) <= 1,
                          "Hades2RoomsSection changed height for occurrence reason \(reason)")
                    check(!nativeAccessibilityControls(roomsHost).contains { $0.role == "AXStaticText" && $0.text == statusText },
                          "nextOccurrencePanel rendered an inline status caption for \(reason)")
                    let occPopup = uiPopup(in: roomsHost, "hades2.occurrence.target")!
                    let attrTitle = (occPopup.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle
                    let charonTitle = localization.string("hades2.occurrence.target.Charon")
                    check(attrTitle?.string.hasPrefix(charonTitle + " · ") == true
                          && attrTitle?.string.hasSuffix(" · " + badgeText) == true,
                          "occurrence closed title '\(attrTitle?.string ?? "nil")' missing '\(badgeText)'")
                    let suffixColor = attrTitle?.attribute(.foregroundColor, at: charonTitle.utf16.count, effectiveRange: nil) as? NSColor
                    check(suffixColor == .secondaryLabelColor || suffixColor == .tertiaryLabelColor,
                          "occurrence badge suffix was not muted: \(String(describing: suffixColor))")
                }
            }
            model.applyBackendPayload(["occurrenceTargets": [], "worldActions": ["exits": []]])

            // 3) Hades2BoonAcquisitionPanel review feedback without height-shifting notice.
            localization.language = .en
            model.capabilities["acquireExactReward"] = true
            model.capabilities["acquireChaosPair"] = true
            model.boonCatalog.boons = [
                makeBoon(id: "trait:ExactTestBoon", group: "exact", acquisitionMode: "boon",
                         rarities: ["Common", "Rare", "Epic", "Heroic"], supportsLevel: true),
                makeBoon(id: "ChaosBless", group: "exact", acquisitionMode: "chaosBlessing",
                         rarities: ["Common", "Rare"], supportsLevel: false),
                makeBoon(id: "ChaosCurse", group: "exact", acquisitionMode: "chaosCurse",
                         rarities: ["Common"], supportsLevel: false),
            ]
            model.boonCatalog.selectedExactBoon = "trait:ExactTestBoon"
            model.boonCatalog.exactBoonSearch = ""
            model.boonCatalog.selectedChaosBlessing = "ChaosBless"
            model.boonCatalog.selectedChaosCurse = "ChaosCurse"
            check(model.activateAcquisition(.chaos), "UI check failed to activate .chaos target")
            let acqHost = NSHostingView(rootView: Hades2BoonAcquisitionPanel(model: model)
                .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
            uiWindow.contentView = acqHost
            waitEdit("BoonAcquisitionPanel did not render Acquire buttons") {
                acqHost.layoutSubtreeIfNeeded()
                return nativeAccessibilityControls(acqHost).contains {
                    $0.role == "AXButton" && $0.label == localization.string("hades2.spawn.acquire") && $0.enabled
                }
            }
            let preReviewHeight = acqHost.fittingSize.height
            model.boonCatalog.acquisitionLevel = "7"
            check(!model.acquireExactBoon("trait:ExactTestBoon"), "acquisition bypassed review")
            check(model.boonCatalog.acquisitionReviewAction == .exact, "did not enter .exact review")
            let reviewText = localization.string("hades2.acquisition.reviewChanged")
            waitEdit("Confirm button did not appear for .exact review") {
                acqHost.layoutSubtreeIfNeeded()
                return namedNativeControl(acqHost, role: "AXButton",
                                        name: localization.string("hades2.acquisition.confirm"))?.enabled == true
            }
            check(abs(acqHost.fittingSize.height - preReviewHeight) <= 1,
                  "Hades2BoonAcquisitionPanel height shifted when entering .exact review")
            check(namedNativeControl(acqHost, role: "AXStaticText", name: reviewText) == nil
                  && !nativeAccessibilityControls(acqHost).contains(where: { $0.identifier == "hades2.acquisition.review" }),
                  "inline review notice rendered inside BoonAcquisitionPanel")
            check(model.feedbackNotice?.text.key == "hades2.acquisition.reviewChanged"
                  && model.feedbackNotice?.tone == .warning,
                  "entering .exact review did not emit warning toast feedback")
            check(namedNativeControl(acqHost, role: "AXButton",
                                   name: localization.string("hades2.acquisition.confirm"))?.help == reviewText,
                  "Confirm button missing reviewChanged tooltip")
        }

        draftWindow.close()

        // Capability-scoped workbenchSearch availability.
        guard let searchCatalog = Hades2GameModule.workbenchSearch(model: model) else {
            fail("Hades II workbench search catalog is missing")
        }
        func searchResult(_ key: String, id: String? = nil) -> TrainerWorkbenchSearchCatalog.Result? {
            searchCatalog.search(localization.string(key), localization).first { $0.id == (id ?? key) }
        }
        check(searchResult("hades2.stat.dashInterval")?.isAvailable == false
                && searchResult("hades2.stat.dashInterval")?.unavailableReason == localization.string("hades2.stat.dashIntervalUnavailable"),
              "dash interval search did not explain its unavailable metric")
        model.values.statSupport = ["dashInterval": true]
        model.values.statAvailable = ["dashInterval": true]
        check(searchResult("hades2.stat.dashInterval")?.isAvailable == true && searchResult("hades2.stat.dashInterval")?.unavailableReason == nil,
              "search retained refusal for available dash")
        model.capabilities["spawnReward"] = true
        model.capabilities["specialChoice"] = false
        model.capabilities["traitMutation"] = true
        model.applyBackendPayload([
            "boons": [
                ["id": "choice", "name": "Choice", "group": "special", "kind": "native_choice"],
                ["id": "drop", "name": "Drop", "group": "special", "kind": "loot"],
            ],
            "currentRunTraits": [
                ["generationId": "g", "runId": "r", "instanceId": "fixed", "name": "Fixed", "levelReason": "permanentProgressionOwned"],
                ["generationId": "g", "runId": "r", "instanceId": "editable", "name": "Editable",
                 "levelCapability": "increaseOne", "removalCapability": "singleInstanceForce"],
            ],
            "chaosGateProbability": 50.0,
        ])
        model.boonCatalog.selectedSpecialReward = "choice"
        check(searchResult("hades2.spawn.characterRewards", id: "shortcut.spawnSpecial")?.isAvailable == false,
              "search used wrong character reward capability")
        model.boonCatalog.selectedSpecialReward = "drop"
        check(searchResult("hades2.spawn.characterRewards", id: "shortcut.spawnSpecial")?.isAvailable == true,
              "search refused spawnable reward")
        model.traits.selectedManagedTraitID = "g:r:fixed"
        check(searchResult("hades2.traits.remove")?.isAvailable == false
                && searchResult("hades2.traits.targetLevel")?.unavailableReason == localization.string("hades2.traits.limitation.permanentProgressionOwned"),
              "search used wrong trait capability or limitation")
        model.traits.selectedManagedTraitID = "g:r:editable"
        check(searchResult("hades2.traits.remove")?.isAvailable == true && searchResult("hades2.traits.targetLevel")?.isAvailable == true,
              "search refused editable/removable trait")
        check(searchResult("hades2.gathering.restoreNative", id: "hades2.chaosGate.restoreNative")?.isAvailable == true,
              "search omitted Chaos Gate reset")

        // Numeric command families, biomeTime seconds & unlock without live observation, lockStat lifecycle.
        func complete(_ edit: Hades2RuntimeTextEdit, _ draft: String, command: String) {
            let before = sent(command).count
            _ = model.completeTextEdit(edit, text: draft, generation: model.editGeneration)
            waitEdit("command \(command) sent") { sent(command).count == before + 1 && !model.busy }
        }
        complete(.resource("MetaCurrency"), "23", command: "set_resource")
        complete(.rerolls, "24", command: "set_rerolls")
        complete(.counter("spellCharge"), "25.5", command: "set_counter")
        complete(.biomeTime, "06:30", command: "set_counter")
        check((sent("set_counter").last?["params"] as? [String: Any])?["value"] as? Double == 390 && model.values.biomeTime == 390,
              "biomeTime did not normalize 06:30 to 390 seconds")
        model.applyBackendPayload(["biomeTime": NSNull(), "biomeTimeLocked": true])
        model.lockBiomeTime(false)
        waitEdit("unlock unavailable biome timer") { !model.values.biomeTimeLocked && !model.busy && sent("lock_biome_time").count == 1 }
        model.applyBackendPayload(["health": NSNull(), "maxHealth": 80, "healthLocked": true])
        check(model.values.health == nil && model.values.maxHealth == 80 && model.values.healthLocked && model.canSetVital("health"),
              "vital state lost maxHealth or unlock readiness when current health became unavailable")
        model.lockVital("health", locked: false)
        waitEdit("unlock active vital lock without current sample") {
            !model.values.healthLocked && !model.busy && sent("lock_vital").count == 1
        }
        let vitalUnlock = sent("lock_vital").last?["params"] as? [String: Any]
        check(vitalUnlock?["vital"] as? String == "health" && vitalUnlock?["locked"] as? Bool == false,
              "vital unlock with missing current sample sent wrong parameters")
        complete(.element("Fire"), "26", command: "set_element")
        complete(.stat("dodge"), "27.5", command: "set_stat")

        // Movement already has a native 30% bonus. Entering 130 must compare against
        // the Trainer's 100%, even though 130 is exactly the observed percentage.
        check(model.statValue("moveSpeed") == 100 && model.values.observedStatPercents["moveSpeed"] == 130,
              "native movement bonus was confused with a Trainer target")
        complete(.stat("moveSpeed"), "130%", command: "set_stat")
        check(model.statValue("moveSpeed") == 130 && model.values.observedStatPercents["moveSpeed"] == 169,
              "matching the observed speed dropped a real edit")
        complete(.stat("moveSpeed"), "１５０％", command: "set_stat")
        let beforeMoveLock = sent("set_stat").count
        model.lockStat("moveSpeed", locked: true)
        waitEdit("lock movement without copying game reading") {
            sent("set_stat").count == beforeMoveLock + 1 && !model.busy && model.isStatLocked("moveSpeed")
        }
        let moveLock = sent("set_stat").last?["params"] as? [String: Any]
        check(moveLock?["value"] == nil && model.values.observedStatTargets["moveSpeed"] == 150
              && model.values.observedStatPercents["moveSpeed"] == 195, "movement target became the game reading")
        model.lockStat("moveSpeed", locked: false)
        waitEdit("keep movement on unlock") { sent("set_stat").count == beforeMoveLock + 2 && !model.busy }
        check(model.statValue("moveSpeed") == 150 && model.values.observedStatPercents["moveSpeed"] == 195,
              "preserving unlock lost movement layer")
        model.clearRelativeStat("moveSpeed")
        waitEdit("clear movement layer") { sent("set_stat").count == beforeMoveLock + 3 && !model.busy }
        check(model.statValue("moveSpeed") == 100 && model.values.observedStatPercents["moveSpeed"] == 130,
              "clear did not restore native movement")
        model.applyBackendPayload(["stats": ["moveSpeed": ["locked": false]]])
        check(model.values.observedStatPercents.isEmpty && !model.canLockStat("moveSpeed"),
              "missing measurement retained an old speed or allowed a new lock")

        model.values.critValue = nil
        model.values.critLocked = false
        let statCountBeforeNil = sent("set_stat").count
        check(!model.canLockStat("crit"), "unedited crit should not allow locking")
        model.lockStat("crit", locked: true)
        pump(0.10)
        check(sent("set_stat").count == statCountBeforeNil, "locking unedited crit sent set_stat")
        complete(.stat("crit"), "28", command: "set_stat")
        check((sent("set_stat").last?["params"] as? [String: Any])?["locked"] == nil && !model.values.critLocked && model.values.critValue == 28,
              "unlocked stat edit must not engage lock")
        check(model.canLockStat("crit"), "edited crit should allow locking")
        let beforeCritLock = sent("set_stat").count
        model.lockStat("crit", locked: true)
        waitEdit("lock crit") { sent("set_stat").count == beforeCritLock + 1 && !model.busy && model.values.critLocked }
        model.lockStat("crit", locked: false)
        waitEdit("unlock crit preserves value") { sent("set_stat").count == beforeCritLock + 2 && !model.busy }
        let unlockParams = sent("set_stat").last?["params"] as? [String: Any]
        check(!model.values.critLocked && model.values.critValue == 28 && unlockParams?["preserveValue"] as? Bool == true,
              "unlocking crit did not preserve value or clear lock")

        check(model.completeTextEdit(.stat("grasp"), text: "21.5", generation: model.editGeneration) == "21",
              "integer stat silently truncated")
        for (feature, percent, factor) in [("damageMultiplier", "200.0001%", 2.000001),
                                           ("moneyMultiplier", "650%", 6.5), ("resourceMultiplier", "750%", 7.5)] {
            complete(.multiplier(feature), percent, command: "set_desired")
            let params = sent("set_desired").last?["params"] as? [String: Any]
            check(params?["feature"] as? String == feature && params?["value"] as? Double == factor,
                  "multiplier completion misrouted or rounded the value")
        }
        let speedCount = sent("set_desired").count
        check(model.completeTextEdit(.gameSpeed, text: "1004%", generation: model.editGeneration) == "100",
              "out-of-range speed rounded into range")
        pump(0.15)
        check(sent("set_desired").count == speedCount, "invalid speed submitted")
        complete(.gameSpeed, "236%", command: "set_desired")
        check(model.settings.gameSpeed == 2.36, "typed percent lost precision")

        // The same click can finish editing the probability and activate Generate.
        let beforeGathering = commands(at: commandLog).count
        _ = model.completeTextEdit(.gathering(.mining), text: "35.5", generation: model.editGeneration)
        check(model.busy, "gathering edit did not start before Generate")
        var generated: Bool?
        check(model.generateGathering(.mining) { generated = $0 }, "Generate refused a just-completed edit")
        check(!model.generateGathering(.mining), "a second Generate was admitted while one was queued")
        waitEdit("gathering edit and Generate completed") { generated != nil && !model.busy }
        let gatheringCommands = commands(at: commandLog).dropFirst(beforeGathering).compactMap { $0["command"] as? String }
        check(generated == true && model.rooms.gatheringProbabilities[.mining] == 35.5
                && gatheringCommands == ["set_gathering_desired", "generate_gathering"],
              "Generate must follow the completed edit exactly once: \(gatheringCommands)")

        complete(.chaosGate, "65.5", command: "set_chaos_gate_desired")

        // Queued lock/unlock order + disconnected live-vs-desired gating.
        let beforeLocks = sent("set_stat").count
        model.refreshFromHost()
        model.setStat("dodge", text: "33.3")
        model.lockStat("dodge", locked: true)
        model.lockStat("dodge", locked: false)
        model.setStat("dodge", text: "44.4")
        model.lockStat("dodge", locked: true)
        waitEdit("queued stat locks ordered") { sent("set_stat").count == beforeLocks + 5 && !model.busy }
        let locks = sent("set_stat").suffix(5).compactMap { $0["params"] as? [String: Any] }
        check(locks.map { $0["locked"] as? Bool } == [nil, true, false, nil, true] && model.values.dodgeLocked && model.values.dodgeValue == 44.4,
              "queued lock/unlock/lock changed order or dropped final intent")

        let preProfileGeneration = model.editGeneration
        let moneyBeforeProfileBarrier = sent("set_resource").count
        model.loadProfile("fixture-replacement")
        waitEdit("replacement profile loaded") {
            !model.busy && model.values.money == 200 && model.editGeneration != preProfileGeneration
        }
        check(model.completeTextEdit(.resource("Money"), text: "444", generation: preProfileGeneration) == "200",
              "stale profile edit returned wrong restored value")
        pump(0.10)
        check(model.values.money == 200 && sent("set_resource").count == moneyBeforeProfileBarrier,
              "stale profile generation edit affected replacement profile")

        model.disconnectFromHost()
        waitEdit("disconnected") { !model.connected && !model.busy }
        let moneyBeforeDisconnect = sent("set_resource").count
        check(model.completeTextEdit(.resource("Money"), text: "999", generation: model.editGeneration) == "200",
              "disconnected direct edit did not restore current state")
        pump(0.10)
        check(sent("set_resource").count == moneyBeforeDisconnect, "disconnected runtime edit submitted")
        let desiredBeforeDisconnect = sent("set_desired").count
        _ = model.completeTextEdit(.multiplier("damageMultiplier"), text: "800%", generation: model.editGeneration)
        waitEdit("detached desired accepted") { sent("set_desired").count == desiredBeforeDisconnect + 1 && !model.busy }
        check(!model.connected && model.settings.damageMultiplier == 8, "detached desired configuration rejected")
        session.stop(suppressTerminationError: true)
        try? FileManager.default.removeItem(at: commandLog)
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-live-trait-model-flow-") as td:
    td = Path(td)
    for language in ("en", "zh-CN"):
        destination = td / f"{language}.lproj"
        destination.mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj/Host.strings", destination / "Host.strings")
    worker_path = td / "worker.py"
    feedback_worker_path = td / "status_error_feedback_worker.py"
    main_path = td / "main.swift"
    binary = td / "live_trait_model_flow"
    home = td / "home"
    home.mkdir()
    proto = str(json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"])
    worker_path.write_text(textwrap.dedent(worker.replace("__MGT_MODULE_PROTOCOL__", proto)), encoding="utf-8")
    feedback_worker_path.write_text(textwrap.dedent(FEEDBACK_AND_EDIT_WORKER.replace("__MGT_MODULE_PROTOCOL__", proto)), encoding="utf-8")
    main_path.write_text(textwrap.dedent(harness), encoding="utf-8")

    build_offline_fixture("hades2_model_flow",
        games=("hades2",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            main_path,
            *stage_panel_sources(td),
            *stage_save_editor_sources(td, ROOT),
        ],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    env = dict(os.environ)
    env["HOME"] = str(home)
    env["CFFIXED_USER_HOME"] = str(home)
    failures = []
    try:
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
            raise RuntimeError(f"model flow exited with status {proc.returncode}")
        assert "hades2_live_trait_model_flow_ok" in proc.stdout, proc.stdout
        print(proc.stdout.strip())
    except (Exception, SystemExit) as exc:
        failures.append(f"hades2.live_trait_flow: {exc}")
    failures.extend(run_panel_journeys(binary, PYTHON))
    try:
        run_save_editor_ui(binary, td / "native-save-editor", ROOT, proto)
    except (Exception, SystemExit) as exc:
        failures.append(f"hades2.save_editor: {exc}")
    if failures:
        raise SystemExit("Failed Hades II frontend journeys: " + "; ".join(failures))
