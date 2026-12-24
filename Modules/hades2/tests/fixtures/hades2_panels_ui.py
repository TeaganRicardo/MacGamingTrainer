"""Synthetic worker and native Chaos Gate, reroll and Gathering journeys."""

import json
import os
import sys
import tempfile
from pathlib import Path

from hades2_panels_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_fixture_layout import SWIFT_CORE_MODULE

MODULE = Path(__file__).resolve().parents[2]
MODULE_PROTOCOL = str(json.loads((MODULE / "module.json").read_text(encoding="utf-8"))["protocolVersion"])

CHAOS_GATE_WORKER = r'''
import argparse, json, pathlib, sys
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
probability = None
trace = pathlib.Path(__file__).with_suffix('.trace')
for line in sys.stdin:
 req = json.loads(line)
 if req["command"] == "hello":
  print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                    "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                    "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                               "game": {"id": args.game}}}), flush=True)
  continue
 with trace.open('a') as out: out.write(json.dumps(req) + '\n')
 if req['command'] == 'set_chaos_gate_desired':
  assert set(req['params']) == {'probability'}
  probability = req['params']['probability']
 state = {'connected': True, 'status': 'ready', 'scene': 'run',
          'chaosGateProbability': probability, 'gatheringProbabilities': {'mining': 25},
          'chaosGateTarget': {'available': True, 'scopeToken': 'observed-chaos'}}
 if req['command'] == 'generate_chaos_gate':
  assert req['params'] == {'scopeToken': 'observed-chaos'}
 if req['command'] == 'status': state.pop('chaosGateProbability')
 if req['command'] == 'reset_desired': probability = None; state['chaosGateProbability'] = None
 print(json.dumps({'type': 'result', 'id': req['id'], 'protocolVersion': 6, 'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
                   'gameID': args.game, 'ok': True, 'result': state}), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

FORCE_REROLLS_WORKER = r'''
import argparse, json, pathlib, sys
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
enabled = False
trace = pathlib.Path(__file__).with_suffix('.trace')
for raw in sys.stdin:
    req = json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    with trace.open('a') as out:
        out.write(json.dumps(req) + '\n')
    if req['command'] == 'set_desired':
        assert req['params'] == {'feature': 'forceEnableRerolls', 'value': (not enabled)}
        enabled = not enabled
    state = {
        'connected': True,
        'status': 'ready',
        'scene': 'run',
        'capabilities': {'setFeature': True},
        'desiredFeatures': {'forceEnableRerolls': enabled},
        'activeFeatures': {'forceEnableRerolls': enabled},
        'featureSupport': {'forceEnableRerolls': True},
        'rerolls': 10,
    }
    reply = {
        'type': 'result',
        'id': req['id'],
        'protocolVersion': 6,
        'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
        'gameID': args.game,
        'ok': True,
        'result': state,
    }
    print(json.dumps(reply), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

GATHERING_WORKER = r'''
import argparse, json, pathlib, sys, time
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
probabilities = {}
generated = None
garden_matured = False
trace = pathlib.Path(__file__).with_suffix('.trace')
offline = pathlib.Path(__file__).stem == "offline-preferences"
offline_scans = 0
for raw in sys.stdin:
 req = json.loads(raw)
 if req["command"] == "hello":
  print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                    "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                    "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                               "game": {"id": args.game}}}), flush=True)
  continue
 with trace.open('a') as out: out.write(json.dumps(req) + '\n')
 state = {'connected': True, 'status': 'ready', 'scene': 'run',
          'capabilities': {'matureGarden': not garden_matured}, 'gatheringProbabilities': probabilities,
          'gardenScopeToken': None if garden_matured else 'observed-garden',
          'gatheringTargets': {name: {'available': True, 'scopeToken': 'observed-' + name} for name in ('flora', 'mining', 'digging', 'shades', 'fishing')}}
 if req['command'] == 'mature_garden':
  assert req['params'] == {'scopeToken': 'observed-garden'}
  garden_matured = True
  state['capabilities']['matureGarden'] = False
  state['gardenScopeToken'] = None
  state['lastAction'] = {'requestId': req['id'], 'command': 'mature_garden', 'outcome': 'completed'}
 elif req['command'] == 'set_gathering_desired':
  family, value = req['params']['family'], req['params']['probability']
  if value is None: probabilities.pop(family, None)
  else: probabilities[family] = value
 elif req['command'] == 'generate_gathering':
  family = req['params']['family']
  assert family in ('flora', 'mining') and req['params']['scopeToken'] == 'observed-' + family
  if family == 'flora':
   generated = req['id']
   state['gatheringTargets']['flora'] = {'available': False, 'reason': 'hades2.gathering.unavailable.existing'}
  state['lastAction'] = {'requestId': req['id'], 'command': 'generate_gathering', 'outcome': 'completed'}
 elif req['command'] == 'status' and generated:
  state['status'] = 'restart_required'
  state['gatheringTargets'] = {}
  state['lastAction'] = {'requestId': generated, 'command': 'generate_gathering', 'outcome': 'outcome_unknown'}
 if offline:
  if req['command'] == 'scan':
   offline_scans += 1
   state = {'connected': False, 'status': 'disconnected'}
   if offline_scans == 1: state['chaosGateProbability'] = 35
   else:
    state.update(pid=6161, warning='verified detached snapshot',
                 resources=[{'id': 'MetaCurrency', 'name': 'Ashes', 'locked': True, 'count': 52},
                            {'id': 'Ore', 'name': 'Ore', 'locked': False, 'count': None}],
                 elements=[{'id': 'Fire', 'name': 'Fire', 'locked': True, 'count': 10},
                           {'id': 'Water', 'name': 'Water', 'locked': False, 'count': None}])
  elif req['command'] == 'core.save.apply_staged':
   state = {'operation': {'applied': False}}
  else:
   release = pathlib.Path(__file__).with_suffix('.release')
   deadline = time.monotonic() + 5
   while not release.exists() and time.monotonic() < deadline:
    time.sleep(0.005)
   state = {'status': 'not_running', 'health': 999, 'gardenScopeToken': 'expired-garden'}
   if req['command'] == 'set_gathering_desired':
    state['gatheringProbabilities'] = probabilities
   elif req['command'] == 'set_chaos_gate_desired':
    state['chaosGateProbability'] = req['params']['probability']
   elif req['command'] == 'load_profile':
    state['desiredLocks'] = {'stats': {'grasp': 30}, 'vitals': {'health': {'current': 60, 'max': 100}},
                             'resources': {'Money': 41, 'MetaCurrency': 52}, 'elements': {'Fire': 10},
                             'rerolls': 3, 'biomeTime': True}
    state.update(healthLocked=True, moneyLocked=True, money=41, rerollsLocked=True, rerolls=3,
                 biomeTimeLocked=True, biomeTime=700, stats={'grasp': {'locked': True, 'target': 30, 'value': 999},
                                                          'dodge': {'locked': False, 'value': 999}},
                 resources=[{'id': 'MetaCurrency', 'name': 'Ashes', 'locked': True, 'count': 52},
                            {'id': 'Ore', 'name': 'Ore', 'locked': False, 'count': 999}],
                 elements=[{'id': 'Fire', 'name': 'Fire', 'locked': True, 'count': 10},
                           {'id': 'Water', 'name': 'Water', 'locked': False, 'count': 999}])
   elif req['command'] == 'diagnostics':
    state = {'checks': [{'name': 'Worker verified', 'ok': True, 'detail': 'fixture'}], 'passed': 1, 'total': 1}
 reply = {'type': 'result', 'id': req['id'], 'protocolVersion': 6, 'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': True, 'result': state}
 if offline:
  if req['command'] in ('scan', 'diagnostics'):
   reply['targetScope'] = {'kind': 'process', 'pid': state['pid']} if 'pid' in state else {'kind': 'observation'}
  else:
   reply['targetScope'] = {'kind': 'process', 'pid': None}  # Prior unverified projection.
 print(json.dumps(reply), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

CHAOS_GATE_SWIFT = Path(__file__).with_name("ChaosGateJourney.swift").read_text(encoding="utf-8").replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

FORCE_REROLLS_SWIFT = Path(__file__).with_name("ForceEnableRerollsJourney.swift").read_text(encoding="utf-8").replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

GATHERING_SWIFT = Path(__file__).with_name("GatheringJourney.swift").read_text(encoding="utf-8").replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

PANEL_RUNNER_SWIFT = Path(__file__).with_name("Hades2PanelsRunner.swift").read_text(encoding="utf-8")


def stage_panel_sources(folder):
    sources = []
    for name, body in (
        ("ChaosGateJourney.swift", CHAOS_GATE_SWIFT),
        ("ForceEnableRerollsJourney.swift", FORCE_REROLLS_SWIFT),
        ("GatheringJourney.swift", GATHERING_SWIFT),
        ("Hades2PanelsRunner.swift", PANEL_RUNNER_SWIFT),
    ):
        path = folder / name
        path.write_text(body, encoding="utf-8")
        sources.append(path)
    return sources


def run_panel_journeys(binary, python):
    failures: list[str] = []
    for subcommand, worker_body, journey in (
        ("chaos-gate", CHAOS_GATE_WORKER, "native.hades2_chaos_gate_frontend"),
        ("force-enable-rerolls", FORCE_REROLLS_WORKER, "native.hades2_force_enable_rerolls_frontend"),
        ("gathering", GATHERING_WORKER, "native.hades2_gathering_frontend"),
    ):
        with tempfile.TemporaryDirectory(prefix=f"mgt-{subcommand}-") as td:
            temp = Path(td)
            worker = temp / "worker.py"
            home = temp / "home"
            home.mkdir()
            worker.write_text(worker_body, encoding="utf-8")
            try:
                proc = launch_fixture(
                    [str(binary), subcommand, FixtureWorker(python), str(worker), "native_panels"],
                    env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                    capture_output=True,
                    text=True,
                    journey=journey,
                    budgets=JOURNEY_BUDGETS,
                )
                if proc.stdout:
                    print(proc.stdout.strip())
                if proc.returncode != 0:
                    if proc.stderr:
                        print(proc.stderr, file=sys.stderr)
                    raise RuntimeError(f"{journey} exited with status {proc.returncode}")
            except (Exception, SystemExit) as exc:
                print(f"FAILED {journey}: {exc}", file=sys.stderr, flush=True)
                failures.append(f"{journey}: {exc}")
    return failures
