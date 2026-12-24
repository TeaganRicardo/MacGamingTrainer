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
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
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
        report = {'state': result, 'checks': checks}
        if pathlib.Path(__file__).with_suffix('.diagnostics_canonical').exists():
            report.update(schemaVersion=1, protocolVersion=6, moduleProtocolVersion=__MGT_MODULE_PROTOCOL__,
                          backendVersion='fixture', gameID=args.game, generatedAt='2026-01-01T00:00:00Z',
                          supportedBuild={'steamBuildID': 'fixture'}, passed=sum(check['ok'] for check in checks),
                          total=len(checks))
            if connected and not result.get('featureErrorPresentations', {}).get('gameSpeed'):
                checks[-1]['detailPresentation'] = {
                    'key': 'hades2.diagnostics.detail.speedApplied',
                    'arguments': [{'kind': 'factor', 'number': 1.75}],
                }
            result = {'diagnostics': report}
        else:
            result = report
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
    state = result.get('diagnostics', result).get('state', result)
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
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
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

harness = (Path(__file__).parent / "fixtures/Hades2ModelFlow.swift").read_text(encoding="utf-8")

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
            ROOT / "Sources/Backend/State/BackendLogTail.swift",
            ROOT / "Modules/hades2/worker/Hades2RunLogWatcher.swift",
            ROOT / "Modules/hades2/tests/fixtures/FixtureHades2Lifecycle.swift",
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
