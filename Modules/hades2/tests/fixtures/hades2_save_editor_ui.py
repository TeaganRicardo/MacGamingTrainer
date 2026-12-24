"""Native Hades II Save Editor with a simulated worker."""

import os
import sys
import textwrap
from pathlib import Path

from hades2_save_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture

WORKER = r'''
import argparse, json, pathlib, sys, time
p = argparse.ArgumentParser(); p.add_argument('--game', required=True); args = p.parse_args()
worker_path = pathlib.Path(__file__)
log_path = worker_path.with_suffix('.commands.jsonl')
progress_path = worker_path.with_suffix('.progress.jsonl')
remount_ashes = worker_path.with_suffix('.remount-ashes')
resource_value = 123
pending_value = None
pending_entry_id = None
pending_operation = None
opened_summary = None
workspace_number = 0
omit_first_target = False
manual_inventory_count = 0
apply_count = 0
baseline_generation = 0
retired_fixture_applied = False
detail_counts = {}
refused_recovery_review = False
refused_large_scalar = False
repair_preview = None
repair_epoch = 0
repair_refused = False

def progress(phase):
    with progress_path.open('a', encoding='utf-8') as handle:
        handle.write(json.dumps({'time': time.monotonic(), 'phase': phase,
                                 'command': req['command'], 'id': req['id']}) + '\n')

def respond(reply):
    print(json.dumps(reply), flush=True)
    progress('replied')

def staged_result():
    if pending_value is None or pending_entry_id is None or pending_operation is None:
        return {
            'count': 0, 'changes': [],
            'actionCount': 0, 'effectCount': 0, 'physicalChangeCount': 0,
            'actions': [],
        }
    change = {
        'id': pending_entry_id,
        'domain': 'resources',
        'rawId': 'MetaCurrency',
        'operation': pending_operation,
        'before': resource_value,
        'after': pending_value,
    }
    return {
        'count': 1,
        'changes': [change],
        'actionCount': 1,
        'effectCount': 0,
        'physicalChangeCount': 1,
        'actions': [{
            'id': pending_entry_id,
            'entryId': pending_entry_id,
            'entityId': 'entry:' + pending_entry_id,
            'entityName': 'Ashes',
            'domain': 'resources',
            'rawId': 'MetaCurrency',
            'name': 'Ashes',
            'englishName': 'Ashes',
            'operation': pending_operation,
            'before': resource_value,
            'after': pending_value,
            'valueType': 'integer',
            'mutationKinds': ['set'],
            'constraints': {'min': 0, 'max': 999999, 'integer': True},
            'choices': [],
            'choiceNames': {},
            'effects': [],
        }],
    }

for raw in sys.stdin:
    req = json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": args.game}}}), flush=True)
        continue
    with log_path.open('a', encoding='utf-8') as handle:
        handle.write(json.dumps(req, sort_keys=True) + '\\n')
    command = req['command']
    progress('received')
    reply_gate = worker_path.with_suffix('.hold-' + command)
    if reply_gate.exists():
        progress('reply-held')
    deadline = time.monotonic() + 5
    while reply_gate.exists():
        if time.monotonic() >= deadline:
            raise SystemExit('Save fixture did not release the held ' + command + ' reply')
        time.sleep(0.005)
    if command == 'save_editor_inventory':
        if req['params'].get('snapshotId') == 'fixture-empty-inventory':
            respond({
                'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game,
                'ok': True, 'result': {'sources': [], 'targets': [], 'defaultSource': None,
                       'sourceIssues': [{'rootId': 'main', 'relativePath': 'Profile2.sav',
                                         'code': 'save_checksum_mismatch',
                                         'presentation': 'hades2.saveEditor.error.checksumMismatch'}]},
            })
            continue
        backup = req['params'].get('snapshotId') is not None
        sources = [
            {'rootId': 'main', 'relativePath': path, 'profile': 'Profile2' if backup else 'Profile1', 'variant': variant}
            for path, variant in ([('Profile2_Temp.sav', 'temp'), ('Profile2_Archive.sav', 'variant')]
                if backup else [('Profile1.sav', 'profile'), ('Profile3.sav', 'profile')])
        ]
        manual_selection = req['params'].get('snapshotId') == 'manual-selection'
        if manual_selection:
            manual_inventory_count += 1
            if manual_inventory_count > 1:
                sources = sources[:1] + [
                    {'rootId': 'main', 'relativePath': 'Profile2_New.sav', 'profile': 'Profile2', 'variant': 'profile'},
                ]
        if req['params'].get('snapshotId') == 'fixture-recovery':
            if worker_path.with_suffix('.repair-target-healthy').exists():
                result = {'sources': sources, 'targets': [], 'defaultSource': None,
                          'sourceIssues': [], 'recoveryTargets': []}
                respond({'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                         'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game,
                         'ok': True, 'result': result})
                continue
            respond({'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                     'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': True,
                     'result': {'sources': sources, 'targets': [], 'defaultSource': None,
                                'sourceIssues': [
                                    {'rootId': 'main', 'relativePath': 'Profile9.sav',
                                     'code': 'save_checksum_mismatch', 'presentation': 'hades2.saveEditor.error.checksumMismatch'},
                                    {'rootId': 'main', 'relativePath': 'Profile8.sav',
                                     'code': 'save_unsupported_format', 'presentation': 'hades2.saveEditor.error.unsupportedVersion'},
                                ],
                                'recoveryTargets': [{'rootId': 'main', 'relativePath': 'Profile9.sav',
                                                     'profile': 'Profile9', 'variant': 'profile'}]}})
            continue
        result = {
            'sources': sources,
            'targets': [
                {'rootId': 'main', 'relativePath': path, 'profile': profile, 'variant': 'profile'}
                for path, profile in [('Profile1.sav', 'Profile1'), ('Profile2.sav', 'Profile2')]
                if not ((omit_first_target or (manual_selection and manual_inventory_count > 1))
                        and path == 'Profile1.sav')
            ],
            'defaultSource': None if manual_selection else {key: sources[0][key] for key in ('rootId', 'relativePath')},
        }
    elif command == 'save_editor_preview_recovery':
        params = req['params']
        repair_epoch += 1
        repair_preview = {
            'confirmationId': 'fixture-repair-' + str(repair_epoch),
            'source': dict(params['source'], kind='managedBackup', snapshotId=params['snapshotId']),
            'target': params['target'],
            'sourceSHA256': 'a' * 64,
            'targetSHA256': 'b' * 64,
        }
        result = repair_preview
    elif command == 'save_editor_confirm_recovery':
        assert req['params']['confirmationId'] == repair_preview['confirmationId']
        outcome_path = worker_path.with_suffix('.repair-outcome')
        if outcome_path.exists():
            outcome = outcome_path.read_text(encoding='utf-8')
            outcome_path.unlink()
            if outcome == 'lost':
                worker_path.with_suffix('.repair-target-healthy').touch()
                raise SystemExit(1)
            reply = {'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                     'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game}
            if outcome == 'explicit':
                respond(dict(reply, ok=False, error={'code': 'fixture_ambiguous_commit', 'outcomeUnknown': True,
                                                     'presentation': 'host.save.error.incomplete'}))
            else:
                respond(dict(reply, ok=True, result=dict(repair_preview, recovered=True, verified=True,
                                                          installedSHA256='c' * 64)))
            repair_preview = None
            continue
        if not repair_refused:
            repair_refused = True
            repair_preview = None
            respond({'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                     'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': False,
                     'error': {'code': 'save_target_changed', 'presentation': 'host.save.error.recoveryTargetChanged'}})
            continue
        result = dict(repair_preview, recovered=True, verified=True, installedSHA256='a' * 64,
                      previousSnapshotId='fixture-protected-backup',
                      maintenanceWarning='rollback_cleanup_failed', namingWarning='provider_invalid')
        repair_preview = None
    elif command == 'save_editor_open':
        refusal = worker_path.with_suffix('.refuse-open')
        if refusal.exists():
            refusal.unlink()
            respond({'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                     'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game,
                     'ok': False, 'error': {'code': 'not_found', 'presentation': 'hades2.saveEditor.error.invalidResponse'}})
            continue
        workspace_number += 1
        baseline_generation += 1
        snapshot = req['params'].get('snapshotId')
        source = dict(req['params']['source'])
        if source.get('relativePath') == 'Profile3.sav':
            drop_open = worker_path.with_suffix('.drop-open')
            if drop_open.exists():
                drop_open.unlink()
                raise SystemExit(1)
            time.sleep(0.25)
        source['kind'] = 'managedBackup' if snapshot else 'currentFile'
        if snapshot:
            source['snapshotId'] = snapshot
            resource_value = 901 if source['relativePath'].endswith('_Temp.sav') else 902
        pending_value = None
        result = {
            'profile': 'Profile2' if snapshot else 'Profile1',
            'workspaceId': 'fixture-workspace' if workspace_number == 1 else 'fixture-workspace-' + str(workspace_number),
            'relativePath': req['params'].get('target', source)['relativePath'],
            'source': source,
            'sourceSHA256': ('a' if source['relativePath'].endswith('_Temp.sav') else 'b') * 64 if snapshot else '0' * 64,
            'target': req['params'].get('target'),
            'domains': ['entities'] if snapshot == 'restricted-domains' else [
                'entities', 'overview', 'discover', 'resources', 'playerStats', 'progression',
                'quests', 'arcana', 'investigate', 'dialogue',
                'flags', 'relationships', 'weapons', 'advanced',
            ],
            'pendingCount': 0,
            'coverage': [
                {'id': 'resources', 'discoverability': 'supported', 'understanding': 'supported', 'write': 'supported', 'reasonCode': 'verifiedDescriptors'},
                {'id': 'playerHistory', 'discoverability': 'partial', 'understanding': 'partial', 'write': 'partial', 'reasonCode': 'playerHistoryPartial'},
                {'id': 'narrative', 'discoverability': 'supported', 'understanding': 'partial', 'write': 'partial', 'reasonCode': 'narrativePartial'},
                {'id': 'relationships', 'discoverability': 'supported', 'understanding': 'partial', 'write': 'partial', 'reasonCode': 'relationshipsPartial'},
                {'id': 'progression', 'discoverability': 'supported', 'understanding': 'partial', 'write': 'partial', 'reasonCode': 'progressionPartial'},
                {'id': 'equipment', 'discoverability': 'supported', 'understanding': 'partial', 'write': 'partial', 'reasonCode': 'equipmentPartial'},
                {'id': 'unknown', 'discoverability': 'supported', 'understanding': 'readOnly', 'write': 'readOnly', 'reasonCode': 'unknownReadOnly'},
            ],
        }
        opened_summary = result
    elif command == 'save_editor_target':
        opened_summary['target'] = req['params']['target']
        opened_summary['relativePath'] = req['params']['target']['relativePath']
        opened_summary['pendingCount'] = int(pending_value is not None)
        result = opened_summary
        if opened_summary['source'].get('snapshotId') not in (None, 'manual-selection'):
            omit_first_target = True
    elif command == 'save_editor_query':
        domain = req['params']['domain']
        path = req['params']['path']
        if domain == 'entities' and req['params'].get('search') == 'detail-race':
            time.sleep(0.25)
        if domain == 'entities':
            scope = req['params'].get('scope', 'all')
            term = req['params']['search'].lower()
            items = []
            if scope in ('all', 'resources') and (
                    not term or 'ash' in term or term in ('invalid-offset', 'missing-evidence-fixture')):
                items = [{
                    'id': 'resource:MetaCurrency', 'domain': 'resources',
                    'rawId': 'MetaCurrency',
                    'path': ['GameState', 'Resources', 'MetaCurrency'],
                    'name': 'Ashes', 'englishName': 'Ashes',
                    'value': resource_value, 'valueType': 'integer',
                    'editable': True, 'mutationKinds': ['set'],
                    'constraints': {'min': 0, 'max': 999999, 'integer': True},
                    'state': 'observed', 'reasonCode': 'editable',
                }]
                if not term:
                    if remount_ashes.exists():
                        items[0]['entityId'] = 'fixture:remounted-ashes'
                        remount_ashes.unlink()
                    items.append({
                        'id': 'resource:GiftPoints', 'domain': 'resources',
                        'rawId': 'GiftPoints',
                        'path': ['GameState', 'Resources', 'GiftPoints'],
                        'name': 'Nectar', 'englishName': 'Nectar',
                        'value': 7, 'valueType': 'integer',
                        'editable': True, 'mutationKinds': ['set'],
                        'constraints': {'min': 0, 'max': 999999, 'integer': True},
                        'state': 'observed', 'reasonCode': 'editable',
                    })
            elif scope in ('all', 'story') and ('nemesis' in term or '复仇' in term):
                items = [{
                    'id': 'interaction:NPC_Nemesis_01', 'domain': 'relationships',
                    'rawId': 'NPC_Nemesis_01',
                    'path': ['GameState', 'NPCInteractions', 'NPC_Nemesis_01'],
                    'name': 'Interactions · Nemesis', 'englishName': 'Interactions · Nemesis',
                    'entityId': 'person:Nemesis', 'entityName': 'Nemesis',
                    'value': 3, 'valueType': 'integer',
                    'editable': True, 'mutationKinds': ['set'],
                    'constraints': {'min': 0, 'max': 9999, 'integer': True},
                }, {
                    'id': 'investigate:NemesisPostTrueEnding01', 'domain': 'investigate',
                    'rawId': 'NemesisPostTrueEnding01',
                    'path': ['GameState', 'TextLinesRecord', 'NemesisPostTrueEnding01'],
                    'name': 'Nemesis · NemesisPostTrueEnding01',
                    'englishName': 'Nemesis · NemesisPostTrueEnding01',
                    'entityId': 'person:Nemesis', 'entityName': 'Nemesis',
                    'value': True, 'valueType': 'boolean',
                    'editable': False, 'mutationKinds': [],
                    'status': 'recorded', 'sourceStatus': 'available',
                    'snippet': 'I still remember',
                }]
            elif scope in ('all', 'growth') and ('sorceress' in term or '女巫' in term):
                items = [{
                    'id': 'card:ChanneledCast:Level', 'domain': 'progression',
                    'rawId': 'ChanneledCast',
                    'path': ['GameState', 'MetaUpgradeState', 'ChanneledCast', 'Level'],
                    'name': 'Sorceress · Level', 'englishName': 'Sorceress · Level',
                    'entityId': 'arcana:ChanneledCast', 'entityName': 'Sorceress',
                    'value': 2, 'valueType': 'integer',
                    'editable': True, 'mutationKinds': ['set'],
                    'constraints': {'min': 1, 'max': 3, 'integer': True},
                }, {
                    'id': 'card:ChanneledCast:Unlocked', 'domain': 'progression',
                    'rawId': 'ChanneledCast',
                    'path': ['GameState', 'MetaUpgradeState', 'ChanneledCast', 'Unlocked'],
                    'name': 'Sorceress · Unlocked', 'englishName': 'Sorceress · Unlocked',
                    'entityId': 'arcana:ChanneledCast', 'entityName': 'Sorceress',
                    'value': True, 'valueType': 'boolean',
                    'editable': True, 'mutationKinds': ['set'],
                }]
            elif scope == 'records':
                items = [{
                    'id': 'playerStat:GameplayTime', 'domain': 'playerStats',
                    'rawId': 'GameplayTime',
                    'path': ['GameState', 'GameplayTime'],
                    'name': 'Gameplay Time (seconds)', 'englishName': 'Gameplay Time (seconds)',
                    'value': 900.5, 'valueType': 'number',
                    'editable': True, 'mutationKinds': ['set'],
                    'constraints': {'min': 0, 'integer': False},
                }]
        elif domain == 'discover':
            if req['params']['search'] == 'MysteryCounter':
                items = [{
                    'id': 'advanced:["GameState","UnknownFutureField","MysteryCounter"]:0',
                    'domain': 'advanced',
                    'rawId': 'MysteryCounter',
                    'path': ['GameState', 'UnknownFutureField', 'MysteryCounter'],
                    'name': 'MysteryCounter',
                    'englishName': 'MysteryCounter',
                    'value': 7,
                    'valueType': 'number',
                    'editable': False,
                    'mutationKinds': [],
                    'state': 'unknown',
                    'reasonCode': 'unknownRaw',
                    'reason': 'Unknown save data is preserved and available read-only in Advanced.',
                }]
            else:
                items = [{
                    'id': 'resource:MetaCurrency',
                    'domain': 'resources',
                    'rawId': 'MetaCurrency',
                    'path': ['GameState', 'Resources', 'MetaCurrency'],
                    'name': 'Ashes',
                    'englishName': 'Ashes',
                    'value': resource_value,
                    'valueType': 'integer',
                    'editable': True,
                    'mutationKinds': ['set'],
                    'constraints': {'min': 0, 'max': 999999, 'integer': True},
                    'state': 'observed',
                    'reasonCode': 'editable',
                    'reason': 'Observed with verified native ownership; supported for editing.',
                }]
        elif domain == 'quests':
            items = [{
                'id': 'quest:QuestHelpDora', 'domain': 'progression',
                'rawId': 'QuestHelpDora',
                'path': ['GameState', 'QuestStatus', 'QuestHelpDora'],
                'name': 'Dora quest', 'englishName': 'Dora quest',
                'value': 'Complete', 'valueType': 'enum',
                'editable': False, 'mutationKinds': [],
            }]
        elif domain == 'arcana':
            items = [{
                'id': 'card:ChanneledCast:Level', 'domain': 'progression',
                'rawId': 'ChanneledCast',
                'path': ['GameState', 'MetaUpgradeState', 'ChanneledCast', 'Level'],
                'name': 'Sorceress', 'englishName': 'Sorceress',
                'entityId': 'arcana:ChanneledCast', 'entityName': 'Sorceress',
                'value': 2, 'valueType': 'integer',
                'editable': True, 'mutationKinds': ['set'],
                'constraints': {'min': 1, 'max': 3, 'integer': True},
            }]
        elif domain == 'investigate':
            lang = req['params']['language']
            items = [{
                'id': 'investigate:NemesisPostTrueEnding01',
                'domain': 'investigate',
                'rawId': 'NemesisPostTrueEnding01',
                'path': ['GameState', 'TextLinesRecord', 'NemesisPostTrueEnding01'],
                'name': 'Nemesis · NemesisPostTrueEnding01',
                'englishName': 'Nemesis · NemesisPostTrueEnding01',
                'value': True,
                'valueType': 'boolean',
                'editable': False,
                'mutationKinds': [],
                'status': 'recorded',
                'sourceStatus': 'available',
                'snippet': '我从未忘记' if lang == 'zh-CN' else 'I still remember',
            }]
        elif domain == 'weapons':
            name = '姊妹双刃' if req['params']['language'] == 'zh-CN' else 'Sister Blades'
            items = [{
                'id': 'aspectSelection:WeaponDagger',
                'domain': 'weapons',
                'rawId': 'WeaponDagger',
                'path': ['GameState', 'LastWeaponUpgradeName', 'WeaponDagger'],
                'name': name + (' · 当前形态' if req['params']['language'] == 'zh-CN' else ' · Selected aspect'),
                'englishName': 'Sister Blades · Selected aspect',
                'entityId': 'weapon:WeaponDagger',
                'entityName': name,
                'value': '',
                'valueType': 'enum',
                'editable': True,
                'mutationKinds': ['setEnum'],
                'group': 'Weapon aspects',
                'choices': ['', 'DaggerBlockAspect'],
                'choiceNames': {
                    '': 'Default aspect',
                    'DaggerBlockAspect': 'Aspect of Artemis',
                },
            }]
        elif domain == 'playerStats':
            items = [{
                'id': 'playerStat:GameplayTime',
                'domain': 'playerStats',
                'rawId': 'GameplayTime',
                'path': ['GameState', 'GameplayTime'],
                'name': 'Gameplay Time (seconds)',
                'englishName': 'Gameplay Time (seconds)',
                'value': -0.0 if req['params']['search'] == 'negative-zero-fixture' else 900.5,
                'valueType': 'number',
                'editable': True,
                'mutationKinds': ['set'],
                'constraints': {'min': 0, 'integer': False},
            }]
        elif domain == 'advanced':
            if req['params']['search'] == 'draft-advanced':
                items = [{
                    'id': 'advanced:draft-advanced', 'domain': 'advanced',
                    'rawId': 'DraftTable', 'path': ['DraftTable'],
                    'name': 'Draft Table', 'englishName': 'Draft Table',
                    'value': None, 'valueType': 'table', 'childCount': 0,
                    'typedValue': {'luaType': 'table', 'entries': []},
                    'editable': True, 'mutationKinds': ['set', 'addMembership', 'removeMembership'],
                }]
            elif req['params']['search'] == 'expiry-fixture':
                items = [{
                    'id': 'advanced:expiry-fixture', 'domain': 'advanced',
                    'rawId': 'ExpiryTable', 'path': ['ExpiryTable'],
                    'name': 'Expiry Table', 'englishName': 'Expiry Table',
                    'value': None, 'valueType': 'table', 'childCount': 0,
                    'editable': True, 'mutationKinds': ['set'],
                }]
            elif path == ['GameState', 'UnknownFutureField']:
                items = [{
                    'id': 'advanced:unknown/MysteryCounter',
                    'domain': 'advanced',
                    'rawId': 'MysteryCounter',
                    'path': ['GameState', 'UnknownFutureField', 'MysteryCounter'],
                    'name': 'MysteryCounter',
                    'englishName': 'MysteryCounter',
                    'value': 7,
                    'valueType': 'number',
                    'editable': False,
                    'mutationKinds': [],
                }]
            elif path == ['GameState', 'Resources']:
                items = [{
                    'id': 'advanced:GameState/Resources/1',
                    'domain': 'advanced',
                    'rawId': '1',
                    'path': ['GameState', 'Resources', 1],
                    'name': '1',
                    'englishName': '1',
                    'value': None,
                    'valueType': 'table',
                    'editable': False,
                    'mutationKinds': [],
                    'childCount': 1,
                }]
            elif path == []:
                items = [{
                    'id': 'advanced:GameState',
                    'domain': 'advanced',
                    'rawId': 'GameState',
                    'path': ['GameState'],
                    'name': 'GameState',
                    'englishName': 'GameState',
                    'value': None,
                    'valueType': 'table',
                    'editable': False,
                    'mutationKinds': [],
                    'childCount': 2,
                }]
            else:
                items = [{
                    'id': 'advanced:GameState/Resources',
                    'domain': 'advanced',
                    'rawId': 'Resources',
                    'path': ['GameState', 'Resources'],
                    'name': 'Resources',
                    'englishName': 'Resources',
                    'value': None,
                    'valueType': 'table',
                    'editable': False,
                    'mutationKinds': [],
                    'childCount': 1,
                }]
        else:
            items = [{
                'id': 'resource:MetaCurrency',
                'domain': 'resources',
                'rawId': 'MetaCurrency',
                'path': ['GameState', 'Resources', 'MetaCurrency'],
                'name': 'Ashes',
                'englishName': 'Ashes',
                'value': resource_value,
                'valueType': 'integer',
                'editable': True,
                'mutationKinds': ['set'],
                'constraints': {'min': 0, 'max': 999999, 'integer': True},
            }, {
                'id': 'resource:GiftPoints',
                'domain': 'resources',
                'rawId': 'GiftPoints',
                'path': ['GameState', 'Resources', 'GiftPoints'],
                'name': 'Zero resource',
                'englishName': 'Zero resource',
                'value': 0,
                'valueType': 'integer',
                'editable': True,
                'mutationKinds': ['set'],
                'constraints': {'min': 0, 'max': 999999, 'integer': True},
            }, {
                'id': 'resource:CardUpgradePoints',
                'domain': 'resources',
                'rawId': 'CardUpgradePoints',
                'path': ['GameState', 'Resources', 'CardUpgradePoints'],
                'name': 'One resource',
                'englishName': 'One resource',
                'value': 1,
                'valueType': 'integer',
                'editable': True,
                'mutationKinds': ['set'],
                'constraints': {'min': 0, 'max': 999999, 'integer': True},
            }]
        if req['params']['search'] == 'retire-fixture':
            items = [
                {'id': 'advanced:retire-inline', 'domain': 'advanced', 'rawId': 'RetireInline',
                 'path': ['Retire', 'Inline'], 'name': 'Retired inline value', 'englishName': 'Retired inline value',
                 'value': 44 if retired_fixture_applied else 3, 'valueType': 'integer',
                 'editable': True, 'mutationKinds': ['set'], 'constraints': {'integer': True}},
                {'id': 'advanced:retire-typed', 'domain': 'advanced', 'rawId': 'RetireTyped',
                 'path': ['Retire', 'Typed'], 'name': 'Retired structure', 'englishName': 'Retired structure',
                 'value': None, 'valueType': 'table', 'childCount': 0,
                 'editable': True, 'mutationKinds': ['set', 'addMembership', 'removeMembership']},
                {'id': 'resource:GiftPoints', 'domain': 'resources', 'rawId': 'GiftPoints',
                 'path': ['GameState', 'Resources', 'GiftPoints'],
                 'name': 'Unrelated correction', 'englishName': 'Unrelated correction',
                 'value': 7, 'valueType': 'integer', 'editable': True,
                 'mutationKinds': ['set'], 'constraints': {'integer': True}},
            ]
        pagination_total = None
        if req['params']['search'].startswith('pagination-fixture'):
            shortened = (req['params']['search'] == 'pagination-fixture-short'
                         or worker_path.with_suffix('.shorten-page').exists())
            page_rows = [{
                'id': 'pagination:' + str(index), 'domain': 'resources', 'rawId': str(index),
                'path': ['Fixture', index], 'name': 'Page row ' + str(index),
                'englishName': 'Page row ' + str(index), 'value': index,
                'valueType': 'integer', 'editable': False, 'mutationKinds': [],
            } for index in (range(204, 205) if shortened else range(205))]
            pagination_total = len(page_rows)
            start = req['params']['offset']
            items = page_rows[start:start + req['params']['limit']]
        groups = {}
        if domain == 'entities':
            for row in items:
                key = row.get('entityId') or 'entry:' + row['id']
                if key not in groups:
                    groups[key] = {'id': key, 'name': row.get('entityName') or row['name'],
                                   'items': []}
                groups[key]['items'].append(row)
        result = {
            'profile': 'Profile1',
            'relativePath': 'Profile1.sav',
            'domain': domain,
            'offset': True if req['params']['search'] == 'invalid-offset' else req['params']['offset'],
            'limit': req['params']['limit'],
            'total': pagination_total if pagination_total is not None else (len(groups) if domain == 'entities' else len(items)),
            'items': [] if domain == 'entities' else items,
            'entities': list(groups.values()) if domain == 'entities' else [],
            'sourceStatus': 'available' if domain == 'investigate' else None,
            'nativeEvidenceUnavailable': req['params']['search'] == 'missing-evidence-fixture',
        }
        if domain == 'entities':
            result['scope'] = req['params']['scope']
    elif command == 'save_editor_detail':
        if req['params']['entryId'] == 'advanced:expiry-fixture':
            # The fixture replaces this worker while the detail is pending.
            time.sleep(8)
            result = {'domain': 'advanced', 'entryId': 'advanced:expiry-fixture',
                      'typedValue': {'luaType': 'table', 'entries': []},
                      'editable': True, 'mutationKinds': ['set']}
        elif req['params']['entryId'] == 'advanced:retire-typed':
            result = {'domain': 'advanced', 'entryId': 'advanced:retire-typed',
                      'typedValue': {'luaType': 'table', 'entries': []},
                      'editable': True, 'mutationKinds': ['set']}
        elif req['params']['entryId'] == 'advanced:read-only-member':
            result = {'domain': 'advanced', 'entryId': 'advanced:read-only-member',
                      'typedValue': {'luaType': 'table', 'entries': []},
                      'editable': False,
                      'readOnlyReason': 'Fixture read-only table',
                      'mutationKinds': ['addMembership', 'removeMembership']}
        else:
            scene = req['params']['entryId'].removeprefix('investigate:')
            detail_counts[scene] = detail_counts.get(scene, 0) + 1
            if scene == 'DetailRace':
                time.sleep(0.20)
                line_text = 'detail reply ' + str(detail_counts[scene])
            else:
                line_text = 'I still remember'
            result = {
                'scene': scene, 'status': 'recorded', 'sourceStatus': 'available',
                'reason': 'Recorded; owner verified.', 'canStage': True,
                'stageID': 'dialogue:' + scene, 'character': 'Nemesis',
                'sourceResolution': 'resolved', 'futureEligibility': 'unknown',
                'definitions': [{
                    'file': 'NPCData_Nemesis.lua', 'line': 42, 'partner': False,
                    'requirements': [{
                        'line': 43, 'scope': 'scene',
                        'tree': {'kind': 'and', 'text': 'AND', 'evidence': 'unknown', 'children': [
                            {'kind': 'path', 'text': 'CurrentRun.TextLinesRecord.TrueEndingFinale01',
                             'evidence': 'unknown', 'children': []},
                        ]},
                    }],
                    'cueIDs': ['Nemesis_0407'],
                }],
                'lines': [{
                    'cueId': 'Nemesis_0407', 'speaker': 'Nemesis', 'events': [scene],
                    'en': [line_text], 'zhCN': ['我从未忘记'],
                }],
            }
    elif command == 'save_editor_stage':
        refuse_large_scalar = (req['params']['entryId'] == 'playerStat:GameplayTime'
                               and req['params']['value'] == 2**101 and not refused_large_scalar)
        if refuse_large_scalar:
            refused_large_scalar = True
            time.sleep(0.10)
        if req['params']['value'] == 445 or refuse_large_scalar:
            respond({
                'type': 'result',
                'id': req['id'],
                'protocolVersion': 6,
                'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
                'gameID': args.game,
                'ok': False,
                'error': {
                    'code': 'invalid_request',
                    'presentation': 'hades2.saveEditor.error.invalidMutation',
                    'arguments': [],
                },
            })
            continue
        pending_entry_id = req['params']['entryId']
        pending_operation = req['params']['operation']
        pending_value = req['params']['value']
        result = staged_result()
    elif command == 'save_editor_unstage':
        if req['params']['entryId'] == pending_entry_id:
            pending_value = None
            pending_entry_id = None
            pending_operation = None
        result = staged_result()
    elif command == 'save_editor_review':
        if pending_value == 600 and not refused_recovery_review:
            refused_recovery_review = True
            respond({
                'type': 'result', 'id': req['id'], 'protocolVersion': 6,
                'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': False,
                'error': {'code': 'invalid_request',
                          'presentation': 'hades2.saveEditor.error.invalidResponse', 'arguments': []},
            })
            continue
        result = staged_result()
    elif command == 'save_editor_cancel':
        pending_value = None
        pending_entry_id = None
        pending_operation = None
        result = staged_result()
    elif command == 'save_editor_apply' and pathlib.Path(__file__).with_suffix('.running').exists() and not req['params'].get('allowRunning', True):
        respond({
            'type': 'result', 'id': req['id'], 'protocolVersion': 6,
            'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': False,
            'error': {'code': 'save_target_running', 'presentation': 'host.save.error.targetRunning', 'arguments': []},
        })
        continue
    elif command == 'save_editor_apply':
        apply_count += 1
        if pending_value == 600:
            respond({
                'type': 'result',
                'id': req['id'],
                'protocolVersion': 6,
                'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
                'gameID': args.game,
                'ok': False,
                'error': {
                    'code': 'rollback_failed',
                    'presentation': 'host.save.error.rollbackFailed',
                    'arguments': ['/tmp/mgt-recovery/save-600'],
                    'recoveryPath': '/tmp/mgt-recovery/save-600',
                },
            })
            continue
        baseline_generation += 1
        retired_fixture_applied = pending_value == 777
        resource_value = pending_value
        pending_value = None
        pending_entry_id = None
        pending_operation = None
        result = {
            'applied': True,
            'verified': True,
            'changeCount': 1,
            'fileCount': 1,
            'relativePath': 'Profile1.sav',
            'hot': apply_count == 1 or pathlib.Path(__file__).with_suffix('.running').exists(),
            'runtimeReloaded': False,
            'previousSnapshotId': 'snapshot-hot' if apply_count == 1 else 'snapshot-cold',
            'installedSHA256': format(apply_count, '064x'),
        }
        # Like the real worker, later target replies carry the hash this Apply left in its own live source.
        edited, destination = opened_summary['source'], opened_summary['target']
        if edited.get('snapshotId') is None and destination and edited['relativePath'] == destination['relativePath']:
            opened_summary['sourceSHA256'] = result['installedSHA256']
    else:
        result = {}
    if command.startswith('save_editor_') and command not in ('save_editor_inventory', 'save_editor_close'):
        result['baselineGeneration'] = str(baseline_generation)
    if command == 'save_editor_apply':
        result['continuousDraftEntryIds'] = [entry for entry in req['params']['draftEntryIds']
            if not retired_fixture_applied or not entry.startswith('advanced:retire-')]
        bad_receipt = pathlib.Path(__file__).with_suffix('.bad-apply-receipt')
        if bad_receipt.exists():
            defect = bad_receipt.read_text()
            bad_receipt.unlink()
            if defect == 'unverified':
                result['verified'] = False
            elif defect == 'numeric-verification':
                result['verified'] = 1
            elif defect == 'missing-verification':
                del result['verified']
            else:
                assert defect == 'malformed-sha'
                result['installedSHA256'] = 'F' * 64
        drop_reply = pathlib.Path(__file__).with_suffix('.drop-apply')
        if drop_reply.exists():
            pathlib.Path(__file__).with_suffix('.applied-evidence').write_text(str(resource_value))
            drop_reply.unlink()
            sys.exit(7)
    respond({
        'type': 'result',
        'id': req['id'],
        'protocolVersion': 6,
        'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
        'gameID': args.game,
        'ok': True,
        'result': result,
    })
'''

HARNESS = Path(__file__).with_name("Hades2SaveEditorUI.swift").read_text(encoding="utf-8")


def stage_save_editor_sources(folder, root):
    source = folder / "Hades2SaveEditorUI.swift"
    source.write_text(textwrap.dedent(HARNESS), encoding="utf-8")
    app_delegate = folder / "AppDelegate.swift"
    # Compile the production AppKit delegate without the separate @main scene.
    app_source = (root / "Sources/App.swift").read_text(encoding="utf-8")
    app_delegate.write_text(app_source.split("private struct WindowCloseBridge", 1)[0], encoding="utf-8")
    return [app_delegate, source]


def run_save_editor_ui(binary, folder, root, protocol):
    view_source = (root / "Modules/hades2/frontend/Views/Hades2SaveEditorView.swift").read_text(encoding="utf-8")
    if "coldApplyNotice" in view_source:
        raise SystemExit("Save Editor still exposes the stopped-only apply notice")
    for locale in ("hades2.en.json", "hades2.zh-CN.json"):
        localization = (root / "Modules/hades2/frontend/Presentation/Localization" / locale).read_text(encoding="utf-8")
        if '"hades2.saveEditor.applyOutcome.title"' not in localization:
            raise SystemExit(f"missing Save Editor apply outcome localization: {locale}")
    folder.mkdir()
    worker = folder / "worker.py"
    home = folder / "home"
    home.mkdir()
    worker.write_text(textwrap.dedent(WORKER.replace("__MGT_MODULE_PROTOCOL__", protocol)), encoding="utf-8")
    proc = launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(worker), "native_save_editor"],
        journey="hades2.save_editor", budgets=JOURNEY_BUDGETS,
        phase_file=worker.with_suffix(".phase"),
        diagnostics=(worker.with_suffix(".progress.jsonl"),),
        cwd=root,
        env={**os.environ, "HOME": str(home)},
        text=True,
        capture_output=True,
    )
    if proc.returncode or "hades2_save_editor_frontend_ok" not in proc.stdout.splitlines():
        print(proc.stdout)
        print(proc.stderr)
        raise RuntimeError(f"native Save Editor missing completion (status {proc.returncode})")
    print(proc.stderr, end="")
    print(proc.stdout.strip())
