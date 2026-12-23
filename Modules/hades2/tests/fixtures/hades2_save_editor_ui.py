"""Native Hades II Save Editor with a simulated worker."""

import os
import sys
import textwrap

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

HARNESS = r'''
import Foundation
import SwiftUI
import AppKit
import Combine

func recordPhase(_ name: String, line: UInt = #line) {
    let phase = "\(ProcessInfo.processInfo.systemUptime) \(name) line=\(line)"
    let worker = URL(fileURLWithPath: CommandLine.arguments[2])
    try? phase.write(to: worker.deletingPathExtension().appendingPathExtension("phase"),
                     atomically: true, encoding: .utf8)
    FileHandle.standardError.write(Data("save_editor_frontend_phase: \(phase)\n".utf8))
}

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\\n", stderr)
    exit(1)
}

private func pump(_ seconds: TimeInterval, line: UInt = #line) {
    recordPhase("pump \(seconds)s start", line: line)
    defer { recordPhase("pump complete", line: line) }
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let event = NSApp.nextEvent(matching: .any,
            until: min(deadline, Date().addingTimeInterval(0.01)), inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }
}

func pumpUntil(
    timeout: TimeInterval = 2.0,
    nativeEvents: Bool = false,
    line: UInt = #line,
    _ condition: () -> Bool
) {
    recordPhase("wait \(timeout)s start", line: line)
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        if nativeEvents {
            // Positive UI readiness replaces a fixed pump without changing
            // its event delivery. Timed absence checks still use pump(_:).
            if let event = NSApp.nextEvent(matching: .any,
                until: min(deadline, Date().addingTimeInterval(0.01)), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
        } else {
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.02)))
        }
    }
    if !condition() {
        fail("pumpUntil timed out at harness line \(line)")
    }
    recordPhase("wait complete", line: line)
}

private func commands(at url: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

final class SaveUnstageAction: NSObject {
    let model: Hades2SaveEditorModel
    let entryID: String
    var presses = 0

    init(model: Hades2SaveEditorModel, entryID: String) {
        self.model = model
        self.entryID = entryID
    }

    @MainActor
    @objc(removeClicked:) func clicked(_ sender: Any?) {
        presses += 1
        model.unstage(entryID: entryID, baseline: model.baselineGeneration!)
    }
}

@MainActor
final class QuitProbeApp: NSApplication {
    weak var quitDelegate: AppDelegate?
    var replies: [Bool] = []

    override func terminate(_ sender: Any?) {
        if let quitDelegate { _ = quitDelegate.applicationShouldTerminate(self) }
        else { super.terminate(sender) }
    }
    override func reply(toApplicationShouldTerminate shouldTerminate: Bool) {
        if quitDelegate != nil { replies.append(shouldTerminate) }
        else { super.reply(toApplicationShouldTerminate: shouldTerminate) }
    }
}

enum Hades2SaveEditorUI {
    @MainActor
    static func run(_ args: [String]) throws {
        guard args.count == 3 else { fail("expected python + worker") }
        recordPhase("typed values and entity grouping")
        for input in [#"{"luaType":"number","value":9007199254740993}"#,
                      #"{"luaType":"table","entries":[{"key":{"luaType":"number","value":9.007199254740993e15},"value":{"luaType":"nil"}}]}"#] {
            if Hades2SaveTypedValue(text: input) != nil { fail("typed JSON silently rounded an integral input") }
        }
        let zeroInputs = [#"{"luaType":"number","value":-0.0}"#,
                          #"{"luaType":"table","entries":[{"key":{"luaType":"string","value":"zero"},"value":{"luaType":"number","value":-0.0}}]}"#]
        for input in zeroInputs {
            guard let value = Hades2SaveTypedValue(text: input),
                  let wire = try? JSONSerialization.data(withJSONObject: value.object),
                  let json = String(data: wire, encoding: .utf8), json.contains("0000000000000080") else {
                fail("typed scalar/nested negative zero was lost through JSON serialization")
            }
        }
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let workerStem = worker.deletingPathExtension()
        let commandLog = workerStem.appendingPathExtension("commands.jsonl")
        func replyGate(for command: String) -> URL {
            workerStem.appendingPathExtension("hold-" + command)
        }
        func holdReply(_ command: String) throws {
            try Data().write(to: replyGate(for: command), options: .atomic)
        }
        func releaseReply(_ command: String) throws {
            try FileManager.default.removeItem(at: replyGate(for: command))
        }

        let process = BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10)
        let session = TrainerBackendSession(client: BackendClient(process: process))
        try session.start(
            descriptor: Hades2GameModule.descriptor,
            backendScriptURL: worker,
            applyPayload: { _ in },
            resetGameState: {},
            log: { _ in }
        )

        let model = Hades2SaveEditorModel(session: session)

        // The workbench groups known linked native owners without creating a
        // parallel edit identity; each original descriptor remains selectable.
        func sample(
            _ id: String, _ domain: String, _ rawID: String, _ name: String,
            group: String? = nil, entityID: String? = nil,
            entityName: String? = nil, baseline: String = ""
        ) -> Hades2SaveEditorEntry {
            Hades2SaveEditorEntry(
                id: id, domain: domain, rawID: rawID, path: [],
                displayName: name, englishName: name, value: AnyHashable(1),
                valueType: "integer", editable: true, mutationKinds: ["set"],
                group: group, entityID: entityID, entityName: entityName,
                choices: [], choiceNames: [:], constraints: nil,
                childCount: nil, pathAmbiguous: false, investigationStatus: nil,
                investigationSnippet: nil, investigationSourceStatus: nil,
                investigationReason: nil, discoveryState: nil,
                discoveryReasonCode: nil, discoveryReason: nil,
                baselineGeneration: baseline
            )
        }
        let grouped = Hades2SaveEditorEntityGrouping.entities(from: [
            sample("interaction:Nemesis", "relationships", "Nemesis", "Interactions · Nemesis",
                   group: "Character interactions",
                   entityID: "person:Nemesis", entityName: "Nemesis"),
            sample("gift:Nemesis:Nectar", "relationships", "Nemesis / Nectar", "Nemesis · Nectar",
                   group: "Gift quantities",
                   entityID: "person:Nemesis", entityName: "Nemesis"),
            sample("investigate:NemesisPostTrueEnding01", "investigate",
                   "NemesisPostTrueEnding01", "Nemesis · NemesisPostTrueEnding01",
                   group: "Dialogue",
                   entityID: "person:Nemesis", entityName: "Nemesis"),
            sample("card:ChanneledCast:Unlocked", "progression", "ChanneledCast",
                   "Sorceress · Unlocked", entityID: "arcana:ChanneledCast", entityName: "Sorceress"),
            sample("card:ChanneledCast:Level", "progression", "ChanneledCast",
                   "Sorceress · Level", entityID: "arcana:ChanneledCast", entityName: "Sorceress"),
            sample("card:ManaOverTime:Unlocked", "progression", "ManaOverTime",
                   "Arcana · ManaOverTime · Unlocked",
                   entityID: "arcana:ManaOverTime", entityName: "Arcana · ManaOverTime"),
            sample("card:ManaOverTime:Level", "progression", "ManaOverTime",
                   "Arcana · ManaOverTime · Level",
                   entityID: "arcana:ManaOverTime", entityName: "Arcana · ManaOverTime"),
            sample("resource:MetaCurrency", "resources", "MetaCurrency", "Ashes"),
        ])
        if grouped.count != 4
            || grouped[0].title != "Nemesis" || grouped[0].entries.count != 3
            || grouped[1].title != "Sorceress" || grouped[1].entries.count != 2
            || grouped[2].title != "Arcana · ManaOverTime" || grouped[2].entries.count != 2
            || grouped[3].title != "Ashes" || grouped[3].entries.count != 1 {
            fail("Save Editor entity grouping lost physical edit descriptors")
        }
        let sections = Hades2SaveEditorEntityGrouping.sections(from: grouped)
        if sections.map(\.id) != ["characters", "resources", "arcana"]
            || sections[0].entities.map(\.id) != ["person:Nemesis"]
            || Hades2SaveEditorEntityGrouping.fields(in: grouped[0]).map(\.title)
                != ["Character interactions", "Gift quantities", "Dialogue"] {
            fail("Save Editor headings mixed categories or physical field owners")
        }
        var hub = sample("interaction:NPC_Artemis_01", "relationships", "NPC_Artemis_01",
                         "Conversations · Artemis", entityID: "person:Artemis", entityName: "Artemis")
        hub.hostID = "NPC_Artemis_01"; hub.hostName = "Crossroads"
        var field = sample("interaction:NPC_Artemis_Field_01", "relationships", "NPC_Artemis_Field_01",
                           "Conversations · Artemis", entityID: "person:Artemis", entityName: "Artemis")
        field.hostID = "NPC_Artemis_Field_01"; field.hostName = "Boon encounter"
        let hostGroups = Hades2SaveEditorEntityGrouping.fields(in:
            Hades2SaveEditorEntityGrouping.entities(from: [hub, field])[0])
        if hostGroups.count != 2 || hostGroups[0].id == hostGroups[1].id
            || hostGroups.map(\.title) != ["Crossroads", "Boon encounter"] {
            fail("native hosts with identical labels have no distinct context headings")
        }
        let englishWeapons = Hades2SaveEditorEntityGrouping.entities(from: [
            sample("weapon:WeaponDagger", "weapons", "WeaponDagger", "Sister Blades",
                   entityID: "weapon:WeaponDagger", entityName: "Sister Blades"),
            sample("aspect:DaggerBackstabAspect", "weapons", "DaggerBackstabAspect",
                   "Sister Blades · Aspect of Melinoe · Rank",
                   entityID: "weapon:WeaponDagger", entityName: "Sister Blades"),
            sample("weapon:WeaponTorch", "weapons", "WeaponTorch", "Sister Blades",
                   entityID: "weapon:WeaponTorch", entityName: "Sister Blades"),
        ])
        let chineseWeapons = Hades2SaveEditorEntityGrouping.entities(from: [
            sample("weapon:WeaponDagger", "weapons", "WeaponDagger", "姊妹双刃",
                   entityID: "weapon:WeaponDagger", entityName: "姊妹双刃"),
            sample("aspect:DaggerBackstabAspect", "weapons", "DaggerBackstabAspect",
                   "姊妹双刃 · 墨利诺厄形态 · 等级",
                   entityID: "weapon:WeaponDagger", entityName: "姊妹双刃"),
            sample("weapon:WeaponTorch", "weapons", "WeaponTorch", "姊妹双刃",
                   entityID: "weapon:WeaponTorch", entityName: "姊妹双刃"),
        ])
        let selectedWeaponID = englishWeapons[0].id
        if englishWeapons.count != 2 || chineseWeapons.count != 2
            || englishWeapons[0].entries.count != 2
            || !chineseWeapons.contains(where: { $0.id == selectedWeaponID })
            || englishWeapons[0].title == chineseWeapons[0].title {
            fail("Weapon selection changed identity across language or collided on a label")
        }
        let defaults = InMemoryDefaults()
        defaults.set(
            TrainerPresentationLanguage.en.rawValue,
            forKey: TrainerLocalizationStore.userDefaultsKey
        )
        let localization = TrainerLocalizationStore(defaults: defaults)
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let app = QuitProbeApp.shared
        recordPhase("native window and initial document")
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        enableNativeAccessibility()
        let toolWindows = TrainerToolWindowStore()
        let window = toolWindows.open(id: "save-editor", title: "Save Editor", localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !model.busy }, onClose: model.close) {
                Hades2SaveEditorView(model: model)
            }
        }
        pumpUntil(timeout: 4.0) {
            model.profile == "Profile1" && !model.querying
                && model.total == 2 && model.items.count == 2
        }

        if model.profile != "Profile1" {
            fail("Save Editor independent window did not mount the editor model")
        }
        if model.relativePath != "Profile1.sav" { fail("relative path was not decoded") }
        if model.availableDomains != Hades2SaveEditorDomain.allCases {
            fail("Save Editor domain contract was not preserved: \(model.availableDomains)")
        }
        if model.selectedDomain != .entities { fail("Save Editor did not open on entity results") }
        if model.total != 2 || model.items.count != 2 || model.entityResults.count != 2 { fail("initial entity page was not loaded") }
        if model.items[0].rawID != "MetaCurrency" || model.items[0].displayName != "Ashes" {
            fail("discovery resource row was not decoded")
        }
        if model.items[0].discoveryState != "observed"
            || model.items[0].discoveryReasonCode != "editable" {
            fail("discovery state/reason was not decoded")
        }
        if model.coverage.count != 7
            || model.coverage.first(where: { $0.id == "playerHistory" })?.write != "partial" {
            fail("Save Editor coverage map was not decoded")
        }
        let sourceHeading = localization.localized("host.saveEditor.currentSource")
        let shaLine = "SHA-256 · " + model.sourceSHA256
        pumpUntil {
            namedNativeControl(window.contentView!, role: "AXStaticText", name: sourceHeading) != nil
                && namedNativeControl(window.contentView!, role: "AXStaticText", name: shaLine) != nil
        }
        func scopeControls(_ root: NSView) -> [NativeAccessibilityControl] {
            nativeAccessibilityControls(root).filter {
                $0.role == "AXButton" && $0.identifier?.hasPrefix("hades2.saveEditor.scope.") == true
            }
        }
        guard scopeControls(window.contentView!).count == Hades2SaveWorkbenchSection.allCases.count,
              scopeControls(window.contentView!).allSatisfy(\.enabled) else {
            fail("The Save rail must expose all six enabled scopes")
        }

        func chooseScope(_ id: String) {
            guard let control = scopeControls(window.contentView!).first(where: {
                $0.identifier == "hades2.saveEditor.scope." + id
            }), control.enabled, control.press() else {
                fail("Save scope did not dispatch \(id)")
            }
        }
        func assertScope(_ id: String) {
            let selected = scopeControls(window.contentView!).filter(\.selected)
            let expected = localization.string("hades2.saveEditor.workbench.section." + id)
            if selected.count != 1 || selected.first?.label != expected
                || selected.first?.identifier != "hades2.saveEditor.scope." + id {
                fail("Expected only \(expected) selected, got \(selected.map { $0.label ?? "-" })")
            }
        }

        // Primary Save editing must be possible directly from the first result.
        // No category expansion, entity selection or inspector activation is needed.
        func inlineField(_ value: String) -> NSTextField? {
            NSApp.windows.compactMap(\.contentView).flatMap(fields).first { field in
                field.isEditable && field.isEnabled && field.stringValue == value
            }
        }
        func inlineValueField() -> NSTextField? { inlineField("123") }
        pumpUntil(timeout: 2.0) { inlineValueField() != nil }
        if inlineValueField() == nil {
            fail("The initial Save result requires an extra entity selection before editing")
        }
        if inlineValueField()?.accessibilityLabel() != "Ashes" {
            fail("The inline Save input is named only by its generic value placeholder")
        }

        let sent = commands(at: commandLog)
        if sent.map({ $0["command"] as? String }) != ["save_editor_inventory", "save_editor_open", "save_editor_query"] {
            fail("unexpected command sequence: \(sent)")
        }
        guard let params = sent.last?["params"] as? [String: Any] else { fail("missing query params") }
        if params["workspaceId"] as? String != "fixture-workspace" {
            fail("query was not bound to the opened document")
        }
        if params["domain"] as? String != "entities" || params["scope"] as? String != "all" || params["language"] as? String != "en" {
            fail("query did not use initial unified discovery domain / live language")
        }
        if params["offset"] as? Int != 0 || params["limit"] as? Int != 100 {
            fail("query page contract drifted")
        }

        recordPhase("choose Resources through the real scope rail")
        let beforeSelectResources = commands(at: commandLog).count
        chooseScope("resources")
        pumpUntil(nativeEvents: true) {
            !model.querying && model.selectedScope == "resources"
                && commands(at: commandLog).count == beforeSelectResources + 1
        }
        assertScope("resources")
        if (commands(at: commandLog).last?["params"] as? [String: Any])?["scope"] as? String != "resources" {
            fail("Selecting Resources did not query that scope")
        }

        recordPhase("draft validation and stage")
        var draft = "123"
        let entry = model.items[0]
        let fieldHost = NSHostingView(rootView: TrainerTextField(
            title: "Value", text: Binding(get: { draft }, set: { draft = $0 }), onCommit: { edit in
                model.completeTextEdit(entry, text: edit.text, changed: edit.changed)
            }
        ))
        let editorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        editorWindow.contentView = fieldHost; fieldHost.layoutSubtreeIfNeeded(); pump(0.1)
        guard let field = fields(fieldHost).first(where: { $0.isEditable }),
              editorWindow.makeFirstResponder(field), let fieldEditor = field.currentEditor() as? NSTextView else {
            fail("could not focus the shared staged Save Editor field")
        }
        fieldEditor.selectAll(nil); fieldEditor.insertText("3.5", replacementRange: fieldEditor.selectedRange())
        editorWindow.makeFirstResponder(nil); pump(0.1)
        if model.pendingCount != 0 || model.editFailures[entry.id]?.key != "hades2.saveEditor.invalidDraft" || draft != "3.5" {
            fail("invalid Save draft was truncated/staged or lost its correction feedback")
        }
        guard editorWindow.makeFirstResponder(field), let fieldEditor = field.currentEditor() as? NSTextView else {
            fail("could not refocus the shared staged Save Editor field")
        }
        fieldEditor.selectAll(nil); fieldEditor.insertText("500", replacementRange: fieldEditor.selectedRange())
        pump(0.4)
        if commands(at: commandLog).contains(where: { $0["command"] as? String == "save_editor_stage" }) {
            fail("Save Editor typing staged an unfinished draft")
        }
        editorWindow.makeFirstResponder(nil)
        pumpUntil { model.pendingCount == 1 && !model.busy }
        editorWindow.close()
        if model.pendingCount != 1 || model.pendingActions.count != 1 {
            fail("staged action was not projected into review state")
        }
        if model.editFailures[entry.id] != nil {
            fail("Correcting a Save field left its earlier rejection attached")
        }
        let action = model.pendingActions[0]
        if action.name != "Ashes" {
            fail("review lost the semantic name for a staged action")
        }
        if action.entryID != "resource:MetaCurrency"
            || action.rawID != "MetaCurrency"
            || action.operation != "set"
            || action.before != AnyHashable(123)
            || action.after != AnyHashable(500) {
            fail("staged before/after action was decoded incorrectly: \(action)")
        }
        if model.items[0].value != AnyHashable(123) {
            fail("staging mutated the loaded source row before Apply")
        }
        window.contentView?.layoutSubtreeIfNeeded();pump(0.3)
        let browseControls = nativeAccessibilityControls(window.contentView!)
        guard !browseControls.contains(where: { $0.identifier == "hades2.saveEditor.remove." + action.entryID }),
              let reviewButton = browseControls.first(where: { $0.identifier == "hades2.saveEditor.reviewToggle" }),
              reviewButton.enabled, reviewButton.press() else {
            fail("First edit must stay in Browse with a working review button")
        }
        pump(0.15)
        guard let remove = nativeAccessibilityControls(window.contentView!).first(where: {
            $0.identifier == "hades2.saveEditor.remove." + action.entryID
        }), remove.label == "Remove change for Ashes" else {
            fail("Review Remove did not name the staged Ashes field")
        }
        let applyTitle = localization.string("hades2.saveEditor.apply")
        guard let applyControl = namedNativeControl(window.contentView!, role: "AXButton", name: applyTitle) else {
            fail("revealed review drawer has no native Apply control")
        }
        let windowBounds = window.convertToScreen(window.contentView!.bounds).insetBy(dx: -1, dy: -1)
        if applyControl.frame.width <= 0 || !windowBounds.contains(applyControl.frame) {
            fail("review reveal clipped its native Apply control")
        }

        let stagedCommands = commands(at: commandLog)
        if stagedCommands.map({ $0["command"] as? String }) != [
            "save_editor_inventory", "save_editor_open", "save_editor_query", "save_editor_query", "save_editor_stage"
        ] {
            fail("unexpected stage command sequence: \(stagedCommands)")
        }
        guard let stageParams = stagedCommands.last?["params"] as? [String: Any] else {
            fail("missing stage params")
        }
        if stageParams["entryId"] as? String != "resource:MetaCurrency"
            || stageParams["operation"] as? String != "set"
            || stageParams["value"] as? Int != 500 {
            fail("stage params drifted: \(stageParams)")
        }

        recordPhase("review and cancellation")
        model.review()
        pump(0.20)
        if model.pendingCount != 1 || model.pendingActions.first?.after != AnyHashable(500) {
            fail("explicit review did not restore authoritative pending action")
        }
        let reviewedCommands = commands(at: commandLog)
        if reviewedCommands.last?["command"] as? String != "save_editor_review" {
            fail("review did not cross the Save Editor Host command seam")
        }

        let reviewInputs = fields(window.contentView!).filter { $0.isEditable && $0.accessibilityLabel() == "Ashes" }
        guard reviewInputs.count == 1, let reviewInput = reviewInputs.first, reviewInput.isEnabled else {
            fail("Review must mount one editable Ashes input, without a hidden duplicate")
        }
        try holdReply("save_editor_cancel")
        model.cancel(baseline: model.baselineGeneration)
        pumpUntil { model.busy && !reviewInput.isEnabled }
        try releaseReply("save_editor_cancel")
        pumpUntil(nativeEvents: true) {
            !model.busy && model.pendingCount == 0 && inlineField("7")?.window === window
        }
        if model.pendingCount != 0 || !model.pendingActions.isEmpty {
            fail("cancel did not clear the authoritative pending batch")
        }
        if commands(at: commandLog).last?["command"] as? String != "save_editor_cancel" {
            fail("cancel did not cross the Save Editor Host command seam")
        }

        // Keep an unrelated invalid draft in a second actual Save row. Removing
        // the last staged action below must preserve this correction in place.
        guard let unrelatedDraftField = inlineField("7"),
              let unrelatedDraftWindow = unrelatedDraftField.window,
              unrelatedDraftWindow.makeFirstResponder(unrelatedDraftField),
              let unrelatedDraftEditor = unrelatedDraftField.currentEditor() as? NSTextView else {
            fail("Could not edit the unrelated Save field")
        }
        unrelatedDraftEditor.selectAll(nil)
        unrelatedDraftEditor.insertText("3.5", replacementRange: unrelatedDraftEditor.selectedRange())
        unrelatedDraftWindow.makeFirstResponder(nil)
        pump(0.15)
        if model.pendingCount != 0
            || model.editFailures["resource:GiftPoints"]?.key != "hades2.saveEditor.invalidDraft"
            || unrelatedDraftField.stringValue != "3.5" {
            fail("Unrelated invalid draft was not retained before per-item removal")
        }
        let nectarCorrection = "Nectar: " + localization.string("hades2.saveEditor.invalidDraft")
        if namedNativeControl(window.contentView!, role: "AXStaticText", name: nectarCorrection) == nil {
            let observed = nativeAccessibilityControls(window.contentView!).filter {
                $0.text?.contains("Nectar") == true || $0.text?.contains("valid") == true
            }.map { "\($0.role ?? "nil"): \($0.text ?? "nil")" }
            fail("The invalid Save draft has no correction feedback at its owning control: \(observed)")
        }
        if (unrelatedDraftField as? TrainerTextField.Field)?.presentation != .invalid
            || (unrelatedDraftField as? TrainerTextField.Field)?.validationMessage != localization.string("hades2.saveEditor.invalidDraft") {
            fail("Invalid inline Save field did not report TrainerTextField .invalid state")
        }

        // Edit the actual initially rendered Save result, not a detached
        // field harness. Blur alone must stage the change; no entity selection
        // or additional per-field button is involved.
        guard let inPlace = inlineValueField(), let sheet = inPlace.window,
              sheet.makeFirstResponder(inPlace),
              let editor = inPlace.currentEditor() as? NSTextView else {
            fail("Could not directly edit the first Save result in its sheet")
        }
        editor.selectAll(nil)
        editor.insertText("430", replacementRange: editor.selectedRange())
        sheet.makeFirstResponder(nil)
        pumpUntil { model.pendingActions.first?.after == AnyHashable(430) && !model.busy }
        if model.pendingActions.first?.after != AnyHashable(430) ||
            commands(at: commandLog).last?["command"] as? String != "save_editor_stage" {
            fail("Direct Save result editing did not stage on blur")
        }
        if namedNativeControl(window.contentView!, role: "AXStaticText", name: nectarCorrection) == nil {
            fail("An unrelated successful Save edit cleared the retained invalid draft's correction feedback")
        }

        // A backend-refused but syntactically valid edit must not strand the
        // real inline field on an unacknowledged local value.
        guard sheet.makeFirstResponder(inPlace),
              let rejectedEditor = inPlace.currentEditor() as? NSTextView else {
            fail("Could not refocus inline Save field for stage-refusal coverage")
        }
        rejectedEditor.selectAll(nil)
        rejectedEditor.insertText("445", replacementRange: rejectedEditor.selectedRange())
        sheet.makeFirstResponder(nil)
        pumpUntil {
            !model.busy
                && model.editFailures[entry.id]?.key == "hades2.saveEditor.error.invalidMutation"
                && inPlace.stringValue == "430"
        }
        if model.pendingActions.first?.after != AnyHashable(430)
            || inPlace.stringValue != "430" {
            fail("Rejected stage left a misleading inline value or changed pending intent")
        }

        // Exercise the same basket action data through real native controls.
        // TrainerTextField owns edit completion; NSButton owns the explicit
        // per-action removal click, and both cross the Host command seam.
        guard let basketAction = model.pendingActions.first else {
            fail("Changes basket did not expose the staged action")
        }
        var basketDraft = String(describing: basketAction.after?.base ?? "")
        let basketHost = NSHostingView(rootView: TrainerTextField(
            title: "Value",
            text: Binding(
                get: { basketDraft },
                set: { basketDraft = $0 }
            ),
            onCommit: { edit in
                model.completeTextEdit(
                    basketAction.editorEntry,
                    text: edit.text,
                    changed: edit.changed
                )
            }
        ))
        let basketWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 80),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        basketWindow.contentView = basketHost
        basketWindow.orderFront(nil)
        pumpUntil { fields(basketHost).first?.stringValue == "430" }
        guard let basketField = fields(basketHost).first,
              basketWindow.makeFirstResponder(basketField),
              let basketEditor = basketField.currentEditor() as? NSTextView else {
            fail("Staged action was not editable through the native basket field")
        }
        basketEditor.selectAll(nil)
        basketEditor.insertText("440", replacementRange: basketEditor.selectedRange())
        basketWindow.makeFirstResponder(nil)
        pumpUntil {
            model.pendingActions.first?.after == AnyHashable(440) && !model.busy
        }
        basketWindow.close()
        if model.pendingActions.first?.after != AnyHashable(440)
            || commands(at: commandLog).last?["command"] as? String != "save_editor_stage" {
            fail("Native basket field did not revise the authoritative staged action")
        }

        recordPhase("entry lock and review collapse")
        let removeTarget = SaveUnstageAction(
            model: model,
            entryID: "resource:MetaCurrency"
        )
        let removeButton = NSButton(
            title: "Remove change",
            target: removeTarget,
            action: NSSelectorFromString("removeClicked:")
        )
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        pump(0.1)
        guard let retainedDraft = inlineField("3.5"),
              window.makeFirstResponder(retainedDraft),
              retainedDraft.currentEditor() != nil else {
            fail("could not retain a focused correction through review collapse")
        }
        let retainedEditor = window.firstResponder
        func retainedDraftGeometry() -> [String: Any] {
            var result: [String: Any] = [
                "fieldBounds": NSStringFromRect(retainedDraft.bounds),
                "fieldVisibleRect": NSStringFromRect(retainedDraft.visibleRect),
                "fieldWindowFrame": NSStringFromRect(retainedDraft.convert(retainedDraft.bounds, to: nil)),
                "windowFrame": NSStringFromRect(window.frame),
                "contentBounds": NSStringFromRect(window.contentView!.bounds)]
            if let scroll = retainedDraft.enclosingScrollView {
                result["scrollFrame"] = NSStringFromRect(scroll.frame)
                result["clipBounds"] = NSStringFromRect(scroll.contentView.bounds)
                if let document = scroll.documentView {
                    result["documentFrame"] = NSStringFromRect(document.frame)
                    result["fieldDocumentFrame"] = NSStringFromRect(retainedDraft.convert(retainedDraft.bounds, to: document))
                }
            }
            return result
        }
        var beforeCollapseGeometry = retainedDraftGeometry()
        beforeCollapseGeometry["editorText"] = retainedDraft.currentEditor()?.string ?? "<none>"
        beforeCollapseGeometry["editorDelegateIsField"] = retainedDraft.currentEditor()?.delegate as? NSTextField === retainedDraft
        beforeCollapseGeometry["fieldWindowIsOwner"] = retainedDraft.window === window
        beforeCollapseGeometry["busy"] = model.busy
        let affectedFields = fields(window.contentView!).filter {
            $0.isEditable && $0.accessibilityLabel() == "Ashes"
        }
        guard affectedFields.count == 1 else {
            fail("Browse must mount one inline input without a hidden Review input")
        }
        let beforeReviewCollapse = commands(at: commandLog).count
        try holdReply("save_editor_unstage")
        removeButton.performClick(nil)
        pumpUntil {
            model.busy && affectedFields.allSatisfy { !$0.isEnabled }
                && commands(at: commandLog).count == beforeReviewCollapse + 1
        }
        if !model.busy || toolWindows.canCloseAll || affectedFields.contains(where: { $0.isEnabled })
            || window.firstResponder !== retainedEditor || retainedDraft.currentEditor()?.string != "3.5" {
            fail("pending unstage did not lock its entry while retaining the unrelated native editor")
        }
        _ = model.completeTextEdit(entry, text: "999")
        if model.editFailures[entry.id]?.key != "hades2.saveEditor.unavailableDraft"
            || commands(at: commandLog).count != beforeReviewCollapse + 1 {
            fail("a busy edit completion bypassed command admission")
        }
        try releaseReply("save_editor_unstage")
        pumpUntil { model.pendingCount == 0 && !model.busy }
        if removeTarget.presses != 1
            || !model.pendingActions.isEmpty
            || commands(at: commandLog).last?["command"] as? String != "save_editor_unstage" {
            fail("Native per-action remove control did not unstage exactly one action")
        }
        pump(0.3)
        let retainedFirstResponder = window.firstResponder === retainedEditor
        let retainedEditorText = retainedDraft.currentEditor()?.string
        let retainedVisible = retainedDraft.visibleRect.contains(retainedDraft.bounds)
        if !retainedFirstResponder || retainedEditorText != "3.5" || !retainedVisible {
            // Freeze the original predicate first. In particular, reading the
            // NSTextField/stringValue here would validate a live native edit.
            let diagnostic: [String: Any] = [
                "sameFirstResponder": retainedFirstResponder,
                "editorText": retainedEditorText ?? "<none>",
                "fullyVisible": retainedVisible,
                "sameMountedField": fields(window.contentView!).contains { $0 === retainedDraft },
                "editorDelegateIsField": retainedDraft.currentEditor()?.delegate as? NSTextField === retainedDraft,
                "fieldEnabled": retainedDraft.isEnabled,
                "fieldWindowIsOwner": retainedDraft.window === window,
                "active": app.isActive, "key": window.isKeyWindow, "busy": model.busy,
                "pendingCount": model.pendingCount,
                "before": beforeCollapseGeometry, "after": retainedDraftGeometry(),
                "commandDelta": Array(commands(at: commandLog).dropFirst(beforeReviewCollapse))]
            let data = try! JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys])
            FileHandle.standardError.write(Data("save_review_collapse_failure=".utf8) + data + Data("\n".utf8))
            fail("review collapse lost a focused draft or pushed it outside the result viewport")
        }
        if namedNativeControl(window.contentView!, role: "AXButton", name: applyTitle)?.enabled != false
            || commands(at: commandLog).count != beforeReviewCollapse + 1 {
            fail("An empty batch enabled Apply or its transition emitted another mutation")
        }
        window.makeFirstResponder(nil);pump(0.05)
        if inlineField("3.5") == nil {
            fail("Removing the last staged action discarded an unrelated invalid field draft")
        }
        if namedNativeControl(window.contentView!, role: "AXStaticText", name: nectarCorrection) == nil {
            fail("Removing an unrelated action cleared the invalid draft's correction feedback")
        }

        recordPhase("stage lock across row remount")
        let previousBaseline = model.baselineGeneration!
        let previousEntry = model.items.first!
        guard window.makeFirstResponder(retainedDraft),
              let stageRetainedEditor = retainedDraft.currentEditor() else {
            fail("could not refocus the retained correction before staging another entry")
        }
        func liveStageFields() -> [NSTextField] {
            fields(window.contentView!).filter {
                $0.window === window && $0.isEditable && $0.accessibilityLabel() == entry.displayName
            }
        }
        guard let resultsScroll = retainedDraft.enclosingScrollView else {
            fail("stage-lock fixture lost the result viewport")
        }
        pumpUntil {
            let current = liveStageFields()
            return current.count == 1 && current[0].enclosingScrollView === resultsScroll && current[0].isEnabled
        }
        let originalStageField = liveStageFields()[0]

        // The queued refresh changes only Ashes' visual group. Its entry ID,
        // baseline, and the focused Nectar row survive the result update.
        try Data().write(to: workerStem.appendingPathExtension("remount-ashes"), options: .atomic)
        try holdReply("save_editor_query")
        try holdReply("save_editor_stage")
        let beforeRefresh = commands(at: commandLog).count
        model.query(offset: model.offset)
        pumpUntil {
            let sent = commands(at: commandLog)
            return model.querying && sent.count == beforeRefresh + 1
                && sent.last?["command"] as? String == "save_editor_query"
        }
        let beforeHeldStage = beforeRefresh + 1
        func stageWasSentOnce() -> Bool {
            let sent = commands(at: commandLog)
            return sent.count == beforeHeldStage + 1 && sent.last?["command"] as? String == "save_editor_stage"
        }
        model.stage(entryID: entry.id, operation: "set", value: 500, baseline: previousBaseline)
        pumpUntil {
            model.busy && originalStageField.window === window && !originalStageField.isEnabled
        }
        try releaseReply("save_editor_query")
        pumpUntil {
            let current = liveStageFields()
            return model.busy && !model.querying && originalStageField.window == nil
                && current.count == 1 && current[0].enclosingScrollView === resultsScroll && !current[0].isEnabled
                && stageWasSentOnce()
        }
        if model.pendingCount != 0 || toolWindows.canCloseAll
            || window.firstResponder !== stageRetainedEditor || retainedDraft.currentEditor()?.string != "3.5" {
            fail("pending stage retired an unrelated draft or unlocked mutation controls")
        }
        try releaseReply("save_editor_stage")
        pumpUntil {
            let current = liveStageFields()
            return !model.busy && model.pendingCount == 1 && current.count == 1
                && current.filter { $0.enclosingScrollView === resultsScroll }.count == 1
                && current.allSatisfy { $0.isEnabled }
        }
        if !toolWindows.canCloseAll || !stageWasSentOnce() {
            fail("stage acknowledgment did not release the close lock or sent another command")
        }
        window.makeFirstResponder(nil)
        guard let sameActionDraft = liveStageFields().first(where: {
            $0.enclosingScrollView === resultsScroll
        }),
              window.makeFirstResponder(sameActionDraft),
              let sameActionEditor = sameActionDraft.currentEditor() as? NSTextView else {
            fail("Could not retain a later invalid draft on an acknowledged action's field")
        }
        sameActionEditor.selectAll(nil)
        sameActionEditor.insertText("3.5", replacementRange: sameActionEditor.selectedRange())
        window.makeFirstResponder(nil); pump(0.10)
        guard window.makeFirstResponder(retainedDraft), retainedDraft.currentEditor()?.string == "3.5" else {
            fail("could not focus an existing correction before the authority-changing Apply")
        }
        let applyFields = fields(window.contentView!).filter {
            $0.isEditable && ["Ashes", "Nectar"].contains($0.accessibilityLabel() ?? "")
        }
        let capturedDraftIDs = Set(model.textDrafts.keys)
            .union(model.typedDrafts.keys).union(model.membershipDrafts.keys)
        recordPhase("apply lock and retained drafts")
        let beforeHeldApply = commands(at: commandLog).count
        try holdReply("save_editor_apply")
        model.apply(baseline: model.baselineGeneration)
        pumpUntil {
            model.busy && applyFields.allSatisfy { !$0.isEnabled }
                && commands(at: commandLog).count == beforeHeldApply + 1
        }
        guard model.busy, !toolWindows.canCloseAll, !applyFields.isEmpty,
              applyFields.allSatisfy({ !$0.isEnabled }),
              let applyParams = commands(at: commandLog).last?["params"] as? [String: Any],
              let appliedDraftIDs = applyParams["draftEntryIds"] as? [String],
              Set(appliedDraftIDs) == capturedDraftIDs else {
            fail("Apply unlocked native input/closure or changed its captured draft set while busy")
        }
        try releaseReply("save_editor_apply")
        pumpUntil(nativeEvents: true) {
            !model.busy && !model.querying && model.pendingCount == 0 && model.lastApplyReceipt != nil
                && inlineField("3.5")?.window === window
                && namedNativeControl(window.contentView!, role: "AXStaticText", name: nectarCorrection) != nil
                && fields(window.contentView!).contains(where: {
                    $0.isEditable && $0.isEnabled && $0.accessibilityLabel() == "Ashes" && $0.stringValue == "3.5"
                })
        }
        if model.pendingCount != 0 || !model.pendingActions.isEmpty {
            fail("successful Apply did not clear the committed batch")
        }
        if model.items.first?.value != AnyHashable(500) {
            fail("successful Apply did not reload the installed page")
        }
        if inlineField("3.5") == nil
            || namedNativeControl(window.contentView!, role: "AXStaticText", name: nectarCorrection) == nil {
            fail("Applying unrelated acknowledged changes discarded an invalid Save draft or its correction feedback")
        }
        if model.editFailures["resource:MetaCurrency"]?.key != "hades2.saveEditor.invalidDraft"
            || !fields(window.contentView!).contains(where: {
                $0.isEditable && $0.accessibilityLabel() == "Ashes" && $0.stringValue == "3.5"
            }) {
            fail("Applying an acknowledged action erased a later invalid draft on the same field")
        }
        let beforeStaleControls = commands(at: commandLog).count
        _ = model.completeTextEdit(previousEntry, text: "987")
        model.stage(entryID: previousEntry.id, operation: "set", value: 987, baseline: previousBaseline)
        model.unstage(entryID: previousEntry.id, baseline: previousBaseline)
        model.cancel(baseline: previousBaseline)
        model.apply(baseline: previousBaseline)
        pump(0.05)
        if commands(at: commandLog).count != beforeStaleControls { fail("old baseline control reached a replacement document") }
        guard let hotReceipt = model.lastApplyReceipt else {
            fail("hot Apply did not expose its backend receipt")
        }
        if hotReceipt.source != "main/Profile1.sav"
            || hotReceipt.target != "main/Profile1.sav"
            || !hotReceipt.hot
            || hotReceipt.runtimeReloaded
            || hotReceipt.previousSnapshotID != "snapshot-hot"
            || hotReceipt.fileCount != 1 {
            fail("hot Apply receipt was not decoded faithfully: \(hotReceipt)")
        }
        let installedSHA = String(repeating: "0", count: 63) + "1"
        window.contentView?.layoutSubtreeIfNeeded()
        if model.sourceSHA256 != installedSHA
            || namedNativeControl(window.contentView!, role: "AXStaticText", name: "SHA-256 · " + installedSHA) == nil {
            fail("header kept the digest from before Apply: \(model.sourceSHA256)")
        }
        let appliedCommands = commands(at: commandLog)
        if appliedCommands.suffix(2).compactMap({ $0["command"] as? String }) != [
            "save_editor_apply", "save_editor_query"
        ] {
            fail("Apply did not verify by re-querying the installed workspace: \(appliedCommands)")
        }

        recordPhase("scoped Apply preserves scope and restores All as a read")
        assertScope("resources")
        guard let reappliedQuery = appliedCommands.last?["params"] as? [String: Any],
              reappliedQuery["domain"] as? String == "entities",
              reappliedQuery["scope"] as? String == "resources",
              reappliedQuery["path"] as? [String] == [],
              reappliedQuery["offset"] as? Int == 0,
              model.selectedScope == "resources" else {
            fail("Scoped Apply did not re-query the chosen entity scope")
        }
        let beforeReturnToAll = commands(at: commandLog).count
        chooseScope("all")
        pumpUntil(nativeEvents: true) {
            !model.querying && model.selectedScope == "all"
                && commands(at: commandLog).count > beforeReturnToAll
        }
        assertScope("all")
        let returnToAll = Array(commands(at: commandLog).dropFirst(beforeReturnToAll))
        guard returnToAll.count == 1, returnToAll[0]["command"] as? String == "save_editor_query",
              let allQuery = returnToAll[0]["params"] as? [String: Any],
              allQuery["domain"] as? String == "entities", allQuery["scope"] as? String == "all",
              allQuery["path"] as? [String] == [], allQuery["offset"] as? Int == 0 else {
            fail("Returning to All Content sent more than one read or used the wrong scope")
        }

        model.stage(entryID: "resource:MetaCurrency", operation: "set", value: 550, baseline: model.baselineGeneration!)
        pumpUntil { !model.busy && model.pendingCount == 1 }
        model.apply(baseline: model.baselineGeneration)
        pumpUntil(nativeEvents: true) {
            !model.busy && !model.querying && model.pendingCount == 0 && model.lastApplyReceipt != nil
        }
        guard let coldReceipt = model.lastApplyReceipt else {
            fail("cold Apply did not expose its backend receipt")
        }
        if coldReceipt.hot
            || coldReceipt.runtimeReloaded
            || coldReceipt.previousSnapshotID != "snapshot-cold"
            || coldReceipt.source != "main/Profile1.sav"
            || coldReceipt.target != "main/Profile1.sav" {
            fail("cold Apply receipt was not decoded faithfully: \(coldReceipt)")
        }
        if model.items.first?.value != AnyHashable(550) {
            fail("cold Apply did not reload the installed page")
        }

        recordPhase("direct hot Apply")
        let runningFlag = worker.deletingPathExtension().appendingPathExtension("running")
        FileManager.default.createFile(atPath: runningFlag.path, contents: Data())
        model.stage(entryID: "resource:MetaCurrency", operation: "set", value: 571,
                    baseline: model.baselineGeneration!)
        pumpUntil { !model.busy && model.canApply }
        let beforeHot = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count
        model.apply(baseline: model.baselineGeneration)
        pumpUntil { !model.busy && model.lastApplyReceipt?.hot == true }
        if commands(at: commandLog).filter({ $0["command"] as? String == "save_editor_apply" }).count != beforeHot + 1 {
            fail("hot Apply sent more than one request")
        }
        try? FileManager.default.removeItem(at: runningFlag)

        model.stage(entryID: "resource:MetaCurrency", operation: "set", value: 600, baseline: model.baselineGeneration!)
        pumpUntil { !model.busy && model.pendingCount == 1 }
        model.apply(baseline: model.baselineGeneration)
        pumpUntil(nativeEvents: true) { !model.busy && model.operationFailures[.saveEditorApply] != nil }
        if model.pendingCount != 1
            || model.operationFailures[.saveEditorApply]?.key != "host.save.error.rollbackFailed"
            || model.operationFailures[.saveEditorApply]?.arguments != ["/tmp/mgt-recovery/save-600"] {
            fail("Save Editor lost rollback failure/recovery context")
        }
        model.review()
        pumpUntil(nativeEvents: true) { model.operationFailures[.saveEditorReview] != nil }
        if model.operationFailures[.saveEditorReview]?.key != "hades2.saveEditor.error.invalidResponse"
            || model.operationFailures[.saveEditorApply]?.arguments != ["/tmp/mgt-recovery/save-600"] {
            fail("A second failed operation replaced Apply recovery evidence")
        }
        model.review()
        pumpUntil(nativeEvents: true) { model.operationFailures[.saveEditorReview] == nil }
        if model.operationFailures[.saveEditorReview] != nil
            || model.operationFailures[.saveEditorApply]?.key != "host.save.error.rollbackFailed"
            || model.operationFailures[.saveEditorApply]?.arguments != ["/tmp/mgt-recovery/save-600"] {
            fail("An unrelated successful Changes refresh cleared Apply recovery evidence")
        }
        // The third Apply was the last one written; the fourth rolled back.
        let lastInstalledSHA = String(repeating: "0", count: 63) + "3"
        if model.sourceSHA256 != lastInstalledSHA { fail("a failed Apply changed the header digest: \(model.sourceSHA256)") }
        model.selectTarget("main/Profile2.sav")
        pumpUntil { !model.busy && model.selectedTargetID == "main/Profile2.sav" }
        if model.sourceSHA256 != lastInstalledSHA { fail("retargeting replaced the header digest: \(model.sourceSHA256)") }
        guard let recovery = model.operationFailures[.saveEditorApply],
              namedNativeControl(window.contentView!, role: "AXStaticText", name: localization.string(recovery)) != nil else {
            fail("A successful target change hid the native Apply recovery notice")
        }
        if model.recoveryUnresolved || !model.canApply {
            fail("Recovery for the previous target blocked Apply to an unrelated target")
        }
        model.selectTarget("main/Profile1.sav")
        pumpUntil { !model.busy && model.selectedTargetID == "main/Profile1.sav" }
        model.cancel(baseline: model.baselineGeneration)
        pumpUntil { model.pendingCount == 0 && !model.busy }
        if !model.editFailures.isEmpty || inlineField("3.5") != nil {
            fail("Explicitly discarding Save changes retained an abandoned draft or its correction feedback")
        }
        if model.operationFailures[.saveEditorApply]?.arguments != ["/tmp/mgt-recovery/save-600"] {
            fail("Discarding requested edits erased a failed disk transaction's recovery path")
        }

        recordPhase("structural apply and retired drafts")
        // This Apply replaces structural identities while an unrelated scalar
        // retains its editable correction. Detail finishes before Apply; captured
        // controls from that old baseline cannot submit afterward.
        model.selectDomain(.resources)
        pumpUntil { !model.querying }
        model.search = "retire-fixture"
        model.submitSearch()
        pumpUntil { !model.querying && model.items.contains { $0.id == "advanced:retire-typed" } }
        guard let retiredInline = model.items.first(where: { $0.id == "advanced:retire-inline" }),
              let retiredTyped = model.items.first(where: { $0.id == "advanced:retire-typed" }),
              let unrelatedDraft = model.items.first(where: { $0.id == "resource:GiftPoints" }) else {
            fail("retired-draft fixture page did not load")
        }
        model.stage(entryID: "resource:MetaCurrency", operation: "set", value: 777, baseline: model.baselineGeneration!)
        pumpUntil { !model.busy && model.pendingCount == 1 }
        func inspect(_ entry: Hades2SaveEditorEntry) {
            guard let owner = model.entityResults.first(where: { $0.entries.contains { $0.id == entry.id } }),
                  let button = nativeAccessibilityControls(window.contentView!).first(where: {
                      $0.identifier == "hades2.saveEditor.entity." + owner.id
                  }), button.enabled, button.press() else {
                fail("Could not select the entity for " + entry.displayName)
            }
            pumpUntil {
                fields(window.contentView!).contains { $0.isEditable && $0.accessibilityLabel() == entry.displayName }
            }
        }
        func enterRetirementDraft(_ entry: Hades2SaveEditorEntry, text: String) {
            inspect(entry)
            guard let input = fields(window.contentView!).first(where: {
                $0.isEditable && $0.accessibilityLabel() == entry.displayName
            }), window.makeFirstResponder(input), let editor = input.currentEditor() as? NSTextView else {
                fail("retirement fixture has no native input: \(entry.displayName)")
            }
            editor.selectAll(nil); editor.insertText(text, replacementRange: editor.selectedRange())
            window.makeFirstResponder(nil); pump(0.05)
        }
        enterRetirementDraft(retiredInline, text: "3.5")
        enterRetirementDraft(unrelatedDraft, text: "4.5")
        _ = model.completeTypedEdit(retiredTyped, text: "unfinished typed structure")
        model.retainMembershipDraft(Hades2SaveAdvancedMembershipDraft(keyType: "string",
            key: "unfinished member key", value: "unfinished member value"),
            for: retiredTyped.id, baseline: retiredTyped.baselineGeneration)
        var initialDetailCompleted = false
        model.loadAdvancedValue(retiredTyped, language: .en) { detail, error in
            if detail == nil || error != nil { fail("initial structural detail did not complete normally") }
            initialDetailCompleted = true
        }
        pumpUntil { initialDetailCompleted }
        if !initialDetailCompleted { fail("detail must complete before the serialized Apply request") }
        let retiredBaseline = model.baselineGeneration
        model.apply(baseline: retiredBaseline)
        pumpUntil { !model.busy && !model.querying && model.baselineGeneration != retiredBaseline }
        let beforeObsoleteControls = commands(at: commandLog).count
        var obsoleteDetailWasConsumed = false
        model.loadAdvancedValue(retiredTyped, language: .en) { _, _ in obsoleteDetailWasConsumed = true }
        _ = model.completeTypedEdit(retiredTyped, text: "obsolete typed input")
        _ = model.completeTextEdit(retiredInline, text: "987")
        model.retainMembershipDraft(Hades2SaveAdvancedMembershipDraft(key: "obsolete member"),
            for: retiredTyped.id, baseline: retiredTyped.baselineGeneration)
        model.stage(entryID: retiredInline.id, operation: "set", value: 987,
            baseline: retiredInline.baselineGeneration)
        pump(0.05)
        if commands(at: commandLog).count != beforeObsoleteControls || obsoleteDetailWasConsumed {
            fail("captured controls from the old baseline submitted a request or invoked detail completion")
        }
        let archived = model.retiredDrafts.map(\.text)
        if !archived.contains("3.5") || !archived.contains("unfinished typed structure")
            || !archived.contains(where: { $0.contains("unfinished member key") && $0.contains("unfinished member value") }) {
            fail("structural Apply silently lost copyable inline/typed/membership draft text")
        }
        window.contentView?.layoutSubtreeIfNeeded(); pump(0.10)
        if nativeAccessibilityControls(window.contentView!).contains(where: { $0.role == "AXDisclosureTriangle" }) {
            fail("retiredDrafts still renders an isolated AXDisclosureTriangle instead of TrainerDisclosureButton")
        }
        let retiredTitle = localization.string("hades2.saveEditor.retiredDrafts")
        guard namedNativeControl(window.contentView!, role: "AXStaticText", name: retiredTitle) != nil else {
            fail("Caption for retiredDrafts missing")
        }
        guard let retiredToggle = nativeAccessibilityControls(window.contentView!).first(where: {
            $0.role == "AXButton"
                && $0.identifier == "hades2.saveEditor.retiredDraftsDisclosure"
                && $0.label == localization.string("hades2.section.expand")
        }), retiredToggle.press() else {
            fail("Concise Expand TrainerDisclosureButton for retiredDrafts missing")
        }
        pump(0.20)
        if model.textDrafts[retiredInline.id] != nil || model.typedDrafts[retiredTyped.id] != nil
            || model.membershipDrafts[retiredTyped.id] != nil || model.editFailures[retiredInline.id] != nil
            || model.editFailures[retiredTyped.id] != nil || obsoleteDetailWasConsumed {
            fail("old structural draft, error, or captured detail control rebound to the new baseline")
        }
        inspect(retiredInline)
        guard let replacementInput = fields(window.contentView!).first(where: {
                  $0.isEditable && $0.accessibilityLabel() == retiredInline.displayName
              }), replacementInput.stringValue == "44" else {
            fail("The replacement control inherited an obsolete draft")
        }
        inspect(unrelatedDraft)
        guard let continuedInput = fields(window.contentView!).first(where: {
                  $0.isEditable && $0.accessibilityLabel() == unrelatedDraft.displayName
              }), continuedInput.stringValue == "4.5",
              model.textDrafts[unrelatedDraft.id] == "4.5", model.editFailures[unrelatedDraft.id] != nil else {
            fail("Navigating to the unrelated control lost its editable correction")
        }
        model.cancel(baseline: model.baselineGeneration)
        pumpUntil { !model.busy }

        recordPhase("entity scopes and narrative evidence")
        model.selectScope("all")
        pumpUntil(nativeEvents: true) { !model.querying }
        model.search = "Nemesis"
        model.submitSearch()
        pumpUntil { model.entityResults.first?.entries.count == 2 && !model.querying }
        guard let nemesis = model.entityResults.first,
              nemesis.id == "person:Nemesis",
              nemesis.entries.count == 2,
              nemesis.entries.contains(where: { $0.id == "interaction:NPC_Nemesis_01" }),
              nemesis.entries.contains(where: { $0.id == "investigate:NemesisPostTrueEnding01" }) else {
            fail("Entity lookup split Nemesis interaction from native dialogue context")
        }
        model.selectScope("story")
        pumpUntil { model.selectedScope == "story" && !model.querying }
        if model.search != "Nemesis" || model.entityResults.first?.id != "person:Nemesis" {
            fail("Scope switch lost the typed search or semantic entity identity")
        }
        model.inspect(nemesis.entries[1])
        pumpUntil { model.investigationDetail != nil }
        if model.investigationDetail?.scene != "NemesisPostTrueEnding01" {
            fail("Entity-native authored details did not open on demand")
        }
        model.search = "Sorceress"
        model.selectScope("growth")
        pumpUntil { model.entityResults.first?.id == "arcana:ChanneledCast" && !model.querying }
        if model.entityResults.first?.entries.count != 2
            || model.entityResults.first?.entries.filter({ $0.editable }).count != 2 {
            fail("Arcana was not a complete, immediately editable multi-field entity")
        }
        pump(0.10)
        guard let content = window.contentView,
              let unlocked = model.items.first(where: { $0.valueType == "boolean" }),
              namedNativeControl(content, role: "AXCheckBox", name: unlocked.displayName) != nil else {
            fail("The actual inline Save switch has no owning field name")
        }
        model.selectScope("all")
        pumpUntil { !model.querying }
        if model.search != "Sorceress" {
            fail("Global scope cleared search")
        }

        model.search = "ash"
        model.submitSearch()
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let searchParams = commands(at: commandLog).last?["params"] as? [String: Any],
              searchParams["search"] as? String == "ash" else {
            fail("search was not delegated to the backend query")
        }

        // Raw/unknown data is an explicit read-only diagnostic fallback.
        model.selectDomain(.discover)
        pumpUntil(nativeEvents: true) { !model.querying }
        model.search = "MysteryCounter"
        model.submitSearch()
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let unknown = model.items.first,
              unknown.domain == "advanced",
              unknown.discoveryState == "unknown",
              unknown.discoveryReasonCode == "unknownRaw" else {
            fail("unknown raw discovery row was not decoded")
        }
        model.openDiscoveryEntry(unknown)
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.selectedDomain != .advanced
            || model.advancedPath != [.string("GameState"), .string("UnknownFutureField")]
            || model.search != "MysteryCounter" {
            fail("discovery result did not navigate to its Advanced owner")
        }

        model.selectDomain(.discover)
        pumpUntil(nativeEvents: true) { !model.querying }
        model.setDiscoveryFilter("absent")
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let discoveryFilterCommand = commands(at: commandLog).last(where: {
                  $0["command"] as? String == "save_editor_query"
              }),
              let discoveryFilterParams = discoveryFilterCommand["params"] as? [String: Any],
              discoveryFilterParams["domain"] as? String == "discover",
              discoveryFilterParams["stateFilter"] as? String == "absent" else {
            fail("discovery state filter did not reach Save Workspace")
        }
        model.setDiscoveryFilter("unsupported")
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let unsupportedFilterCommand = commands(at: commandLog).last(where: {
                  $0["command"] as? String == "save_editor_query"
              }),
              let unsupportedFilterParams = unsupportedFilterCommand["params"] as? [String: Any],
              unsupportedFilterParams["stateFilter"] as? String == "unsupported" else {
            fail("unsupported discovery filter did not reach Save Workspace")
        }

        model.selectDomain(.investigate)
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.items.count != 1 || model.items[0].investigationStatus != "recorded"
            || model.items[0].investigationSnippet != "I still remember" {
            fail("searchable narrative entry was not projected to the player model")
        }
        model.inspect(model.items[0])
        pumpUntil(nativeEvents: true) { model.investigationDetail != nil || model.detailFailure != nil }
        guard let nativeDetail = model.investigationDetail else {
            fail("on-demand narrative detail did not cross Host command boundary")
        }
        if nativeDetail.scene != "NemesisPostTrueEnding01"
            || nativeDetail.definitions.count != 1
            || nativeDetail.definitions.first?.requirements.count != 1
            || nativeDetail.definitions.first?.requirements.first?.tree.children.first?.evidence != "unknown"
            || nativeDetail.lines.first?.chinese != ["我从未忘记"]
            || nativeDetail.futureEligibility != "unknown" {
            fail("native source, bilingual line or future-eligibility evidence was lost")
        }
        model.setInvestigationFilter("notRecorded")
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let filtering = commands(at: commandLog).last(where: { $0["command"] as? String == "save_editor_query" }),
              let filteringParams = filtering["params"] as? [String: Any],
              filteringParams["stateFilter"] as? String == "notRecorded" else {
            fail("narrative filter did not reach Save Workspace")
        }
        model.setLanguage(.zhCN)
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.items.first?.investigationSnippet != "我从未忘记" {
            fail("narrative evidence did not follow active UI language")
        }

        recordPhase("typed scalar preservation and refusal")
        model.selectDomain(.playerStats)
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.items.first?.id != "playerStat:GameplayTime"
            || model.items.first?.valueType != "number"
            || model.items.first?.constraints?.minimum != 0
            || model.items.first?.constraints?.integer != false {
            fail("playerStats descriptor row was not decoded")
        }
        model.search = "negative-zero-fixture"
        model.submitSearch()
        pumpUntil { !model.querying }
        pump(0.10)
        guard let negativeZero = model.items.first,
              let negativeZeroValue = negativeZero.value?.base as? Double,
              negativeZeroValue.bitPattern == (-0.0 as Double).bitPattern,
              let negativeZeroInput = inlineField("-0"),
              negativeZeroInput.accessibilityLabel() == negativeZero.displayName,
              let parsedNegativeZero = model.parsedTextDraft(for: negativeZero, text: negativeZeroInput.stringValue) as? Double,
              parsedNegativeZero.bitPattern == (-0.0 as Double).bitPattern,
              let negativeZeroOwner = negativeZeroInput.window,
              negativeZeroOwner.makeFirstResponder(negativeZeroInput),
              let negativeZeroEditor = negativeZeroInput.currentEditor() as? NSTextView else {
            fail("negative-zero scalar lost its sign or could not round-trip its actual inline prefill")
        }
        let beforeNegativeZeroTyping = commands(at: commandLog).count
        negativeZeroEditor.selectAll(nil)
        negativeZeroEditor.insertText("-0.0", replacementRange: negativeZeroEditor.selectedRange())
        model.query()
        pumpUntil { !model.querying }
        pump(0.10)
        if negativeZeroInput.stringValue != "-0.0"
            || (model.items.first?.value?.base as? Double)?.bitPattern != (-0.0 as Double).bitPattern
            || (model.parsedTextDraft(for: negativeZero, text: negativeZeroInput.stringValue) as? Double)?.bitPattern
                != (-0.0 as Double).bitPattern {
            fail("negative-zero native input or observation sign changed across refresh")
        }
        negativeZeroEditor.selectAll(nil)
        negativeZeroEditor.insertText("-0", replacementRange: negativeZeroEditor.selectedRange())
        negativeZeroOwner.makeFirstResponder(nil)
        pump(0.10)
        if commands(at: commandLog).dropFirst(beforeNegativeZeroTyping).contains(where: {
            $0["command"] as? String == "save_editor_stage"
        }) {
            fail("restoring the original negative-zero prefill staged an unchanged field")
        }

        // Completion text must remain valid while an asynchronous Stage is
        // refused, even for a native caller retaining its own correction draft.
        var largeScalarDraft = "1267650600228229401496703205376"
        let largeScalarHost = NSHostingView(rootView: TrainerTextField(
            title: "Large scalar", text: Binding(get: { largeScalarDraft }, set: { largeScalarDraft = $0 }),
            onCommit: { edit in
                model.completeTextEdit(negativeZero, text: edit.text, changed: edit.changed)
            }
        ))
        let largeScalarWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 40),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        largeScalarWindow.contentView = largeScalarHost
        largeScalarHost.layoutSubtreeIfNeeded()
        pump(0.10)
        guard let largeScalarInput = fields(largeScalarHost).first(where: { $0.isEditable }),
              largeScalarWindow.makeFirstResponder(largeScalarInput),
              let largeScalarEditor = largeScalarInput.currentEditor() as? NSTextView else {
            fail("could not focus the native large-number completion field")
        }
        let beforeLargeScalarRetry = commands(at: commandLog).count
        largeScalarEditor.selectAll(nil)
        largeScalarEditor.insertText("2535301200456458802993406410752", replacementRange: largeScalarEditor.selectedRange())
        largeScalarWindow.makeFirstResponder(nil)
        pumpUntil { !model.busy && model.editFailures[negativeZero.id] != nil }
        guard model.pendingCount == 0,
              model.editFailures[negativeZero.id]?.key == "hades2.saveEditor.error.invalidMutation",
              largeScalarInput.stringValue == "2535301200456458802993406410752",
              let retryValue = model.parsedTextDraft(for: negativeZero, text: largeScalarInput.stringValue) as? Double,
              retryValue == Double(sign: .plus, exponent: 101, significand: 1),
              largeScalarWindow.makeFirstResponder(largeScalarInput),
              let largeScalarRetryEditor = largeScalarInput.currentEditor() as? NSTextView else {
            fail("asynchronous Stage refusal retained an unparseable large-number correction")
        }
        largeScalarRetryEditor.selectAll(nil)
        largeScalarRetryEditor.insertText(largeScalarInput.stringValue + ".0", replacementRange: largeScalarRetryEditor.selectedRange())
        largeScalarWindow.makeFirstResponder(nil)
        pumpUntil { !model.busy && model.pendingCount == 1 }
        let largeScalarRetryStages = commands(at: commandLog).dropFirst(beforeLargeScalarRetry).filter {
            $0["command"] as? String == "save_editor_stage"
        }
        if model.pendingActions.first?.after != AnyHashable(Double(sign: .plus, exponent: 101, significand: 1))
            || model.editFailures[negativeZero.id] != nil
            || model.parsedTextDraft(for: negativeZero, text: largeScalarInput.stringValue) == nil
            || largeScalarRetryStages.count != 2 {
            fail("the actual large-number correction could not retry after asynchronous Stage refusal")
        }
        model.cancel(baseline: model.baselineGeneration)
        pumpUntil { !model.busy && model.pendingCount == 0 }
        largeScalarWindow.close()

        if Hades2SaveWorkbenchSection.growth.rawValue != "growth"
            || Hades2SaveWorkbenchSection.story.rawValue != "story" {
            fail("Workbench navigation resolves the wrong entity browse scope")
        }
        model.selectDomain(.quests)
        pumpUntil {
            !model.querying && model.items.map(\.id) == ["quest:QuestHelpDora"]
        }
        if model.items.map(\.id) != ["quest:QuestHelpDora"] {
            fail("Quest navigation included unrelated progression data")
        }
        model.selectDomain(.arcana)
        pumpUntil {
            !model.querying && model.items.map(\.id) == ["card:ChanneledCast:Level"]
        }
        if model.items.map(\.id) != ["card:ChanneledCast:Level"] {
            fail("Growth navigation included unrelated quest progress")
        }

        model.selectDomain(.weapons)
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let selector = model.items.first else { fail("equipment selector is missing") }
        if selector.id != "aspectSelection:WeaponDagger"
            || selector.valueType != "enum"
            || selector.value != AnyHashable("")
            || selector.choices != ["", "DaggerBlockAspect"]
            || selector.choiceNames[""] != "Default aspect"
            || selector.choiceNames["DaggerBlockAspect"] != "Aspect of Artemis"
            || selector.group != "Weapon aspects" {
            fail("localized equipment selection contract was not decoded")
        }
        let chosenWeaponID = Hades2SaveEditorEntityGrouping.entities(from: model.items).first?.id
        let chineseWeaponName = model.items.first?.entityName
        pump(0.10)
        if namedNativeControl(content, role: "AXPopUpButton", name: selector.displayName) == nil {
            fail("The actual Save enum control is named only by its generic value label")
        }
        model.setLanguage(.en)
        pumpUntil(nativeEvents: true) { !model.querying }
        let localizedWeapon = Hades2SaveEditorEntityGrouping.entities(from: model.items).first
        if chosenWeaponID != "weapon:WeaponDagger"
            || localizedWeapon?.id != chosenWeaponID
            || chineseWeaponName == localizedWeapon?.title
            || localizedWeapon?.title != "Sister Blades" {
            fail("Selection did not survive a real model language reload")
        }
        pump(0.10)
        if namedNativeControl(content, role: "AXPopUpButton", name: model.items[0].displayName) == nil {
            fail("The Save enum control kept its old native name after a language reload")
        }

        recordPhase("native pagination and search authority")
        // Return from the direct, legacy Weapons domain to the public browse scope.
        chooseScope("all")
        pumpUntil { !model.querying && model.selectedDomain == .entities }
        model.search = "pagination-fixture"
        model.submitSearch()
        pumpUntil { !model.querying && model.total == 205 }
        func pageQueries() -> [[String: Any]] {
            commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            // A changed language re-queries the page from the view's next
            // update. Paging stays unavailable until that query replies.
            pumpUntil {
                !model.querying && model.total == 205
                    && (pageQueries().last?["params"] as? [String: Any])?["language"] as? String == language.rawValue
            }
            pump(0.10)
            assertScope(model.selectedScope)
            let previousName = localization.string("hades2.saveEditor.previousPage")
            let nextName = localization.string("hades2.saveEditor.nextPage")
            guard let next = namedNativeControl(content, role: "AXButton", name: nextName),
                  let previous = namedNativeControl(content, role: "AXButton", name: previousName),
                  next.enabled, !previous.enabled,
                  next.help == nextName,
                  previous.help == previousName,
                  next.press() else {
                fail("Save page actions have missing names/help or incorrect initial availability")
            }
            pumpUntil { !model.querying && model.offset == 100 }
            guard let currentPrevious = namedNativeControl(content, role: "AXButton", name: previousName),
                  currentPrevious.enabled,
                  currentPrevious.press() else {
                fail("The named previous-page action did not become available")
            }
            pumpUntil { !model.querying && model.offset == 0 }
            let refreshRowsName = localization.string("hades2.saveEditor.refreshRows")
            let beforeRowsRefresh = pageQueries().count
            guard let refreshRows = namedNativeControl(content, role: "AXButton", name: refreshRowsName),
                  refreshRows.enabled,
                  refreshRows.help == refreshRowsName,
                  refreshRows.press() else {
                fail("Hades II Save Editor workbench refresh action missing")
            }
            pumpUntil { !model.querying && pageQueries().count > beforeRowsRefresh }
        }
        localization.language = .en
        model.setLanguage(.en)
        pumpUntil { !model.querying }
        model.nextPage()
        pumpUntil { !model.querying && model.offset == 100 }
        guard let retainedPageEntry = model.items.first, model.items.count == 100 else {
            fail("multi-page browse did not return a complete second page")
        }
        model.retainTextDraft("unfinished page draft", for: retainedPageEntry)
        let beforePageSearch = pageQueries().count
        try holdReply("save_editor_query")
        model.search = "pagination-fixture-interim"
        model.searchChanged()
        model.nextPage()
        model.previousPage()
        model.search = "pagination-fixture-short"
        model.searchChanged()
        if model.canNextPage || model.canPreviousPage { fail("new search retained the previous page's authority") }
        model.nextPage()
        model.previousPage()
        pump(0.05)
        for key in ["hades2.saveEditor.previousPage", "hades2.saveEditor.nextPage"] {
            guard let action = namedNativeControl(content, role: "AXButton", name: localization.string(key)),
                  !action.enabled else { fail("native page action remained enabled during search debounce") }
        }
        if pageQueries().count != beforePageSearch { fail("a stale page action cancelled the search debounce") }
        pumpUntil { pageQueries().count == beforePageSearch + 1 }
        guard let pendingPageParams = pageQueries().last?["params"] as? [String: Any],
              pendingPageParams["search"] as? String == "pagination-fixture-short",
              pendingPageParams["offset"] as? Int == 0 else {
            fail("debounced search inherited a stale page offset or an intermediate term")
        }
        try releaseReply("save_editor_query")
        pumpUntil { !model.querying && model.offset == 0 && model.total == 1 }
        if model.items.map(\.id) != ["pagination:204"] || model.canPreviousPage || model.canNextPage
            || model.textDrafts[retainedPageEntry.id] != "unfinished page draft" {
            fail("short search lost its result, paging state, or unrelated draft")
        }
        pump(0.05)
        if namedNativeControl(content, role: "AXButton", name: localization.string("hades2.saveEditor.nextPage")) != nil {
            fail("short search retained a paging bar for the preceding result set")
        }

        model.search = "pagination-fixture"
        model.submitSearch()
        pumpUntil { !model.querying && model.total == 205 }
        model.nextPage()
        pumpUntil { !model.querying && model.offset == 100 }
        let beforePageRefresh = pageQueries().count
        model.search = "pagination-fixture-short"
        model.searchChanged()
        model.query(offset: model.offset)
        pumpUntil { !model.querying && model.total == 1 && model.offset == 0 }
        pump(0.30)
        let refreshedPages = Array(pageQueries().dropFirst(beforePageRefresh))
        if refreshedPages.count != 1
            || (refreshedPages[0]["params"] as? [String: Any])?["offset"] as? Int != 0 {
            fail("refresh racing search debounce used the old offset or left a duplicate query")
        }

        model.search = "pagination-fixture"
        model.submitSearch()
        pumpUntil { !model.querying && model.total == 205 }
        model.nextPage()
        pumpUntil { !model.querying && model.offset == 100 }
        let beforeShortenedRefresh = pageQueries().count
        try Data().write(to: workerStem.appendingPathExtension("shorten-page"), options: .atomic)
        model.query(offset: model.offset)
        pumpUntil { !model.querying && model.offset == 0 && model.total == 1 }
        let shortenedOffsets = pageQueries().dropFirst(beforeShortenedRefresh).compactMap {
            ($0["params"] as? [String: Any])?["offset"] as? Int
        }
        if shortenedOffsets != [100, 0] || model.items.map(\.id) != ["pagination:204"] {
            fail("a shortened result set stranded the editor on an empty later page")
        }
        try FileManager.default.removeItem(at: workerStem.appendingPathExtension("shorten-page"))
        model.search = "ash"
        model.submitSearch()
        pumpUntil { !model.querying }

        recordPhase("advanced navigation and evidence warnings")
        chooseScope("advanced")
        pumpUntil(nativeEvents: true) { !model.querying && model.selectedDomain == .advanced }
        assertScope("advanced")
        let upTitle = localization.string("hades2.saveEditor.up")
        if namedNativeControl(window.contentView!, role: "AXButton", name: upTitle) != nil {
            fail("Advanced root offered Up with an empty path")
        }
        if model.advancedPath != [] || model.items.first?.rawID != "GameState"
            || model.items.first?.editable != false || model.items.first?.childCount != 2 {
            fail("Advanced root did not load as a lazy read-only page")
        }
        guard let advancedRoot = model.items.first else { fail("Advanced root row missing") }
        model.enterAdvanced(advancedRoot)
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.advancedPath != [.string("GameState")] || model.items.first?.rawID != "Resources" {
            fail("Advanced navigation did not load only the requested child path")
        }
        guard let advancedParams = commands(at: commandLog).last?["params"] as? [String: Any],
              let advancedPath = advancedParams["path"] as? [String],
              advancedPath == ["GameState"] else {
            fail("Advanced query did not carry the lazy path")
        }
        guard let resourcesNode = model.items.first else { fail("Advanced resource table missing") }
        model.enterAdvanced(resourcesNode)
        pumpUntil(nativeEvents: true) { !model.querying }
        guard let numericNode = model.items.first else { fail("Advanced numeric key missing") }
        if numericNode.path.last != .integer(1) {
            fail("Advanced numeric key 1 was decoded as a boolean")
        }
        model.enterAdvanced(numericNode)
        pumpUntil(nativeEvents: true) { !model.querying }
        let rawCommands = try String(contentsOf: commandLog, encoding: .utf8)
        if !rawCommands.contains(#""path": ["GameState", "Resources", 1]"#) {
            fail("Advanced numeric key 1 was sent to the backend as a boolean")
        }

        model.search = "invalid-offset"
        model.submitSearch()
        pumpUntil(nativeEvents: true) { !model.querying }
        if model.queryFailure == nil {
            fail("A boolean query offset was accepted as a numeric offset")
        }

        guard let up = namedNativeControl(window.contentView!, role: "AXButton", name: upTitle),
              up.press() else { fail("Nested Advanced path lost its native Up action") }
        pumpUntil(nativeEvents: true) { !model.querying && model.advancedPath == [.string("GameState"), .string("Resources")] }
        assertScope("advanced")
        let upParams = commands(at: commandLog).last?["params"] as? [String: Any]
        if upParams?["domain"] as? String != "advanced"
            || upParams?["path"] as? [String] != ["GameState", "Resources"] {
            fail("Advanced Up did not query the parent path")
        }

        chooseScope("all")
        pumpUntil(nativeEvents: true) { !model.querying && model.selectedDomain == .entities }
        assertScope("all")
        if !model.advancedPath.isEmpty || namedNativeControl(window.contentView!, role: "AXButton", name: upTitle) != nil {
            fail("All Content retained Advanced path or Up")
        }
        model.search = "missing-evidence-fixture"
        model.submitSearch()
        pumpUntil { !model.querying }
        guard model.queryFailure?.key == "hades2.saveEditor.error.evidenceUnavailable",
              !model.items.isEmpty, model.items[0].editable else {
            fail("Unavailable native evidence hid parsed Save rows or lost its specific warning")
        }
        model.search = ""
        model.submitSearch()
        pumpUntil { !model.querying }
        if model.queryFailure != nil {
            fail("Restored source evidence left a stale query warning")
        }

        // A scene found by the all-content search must open authored details
        // directly, without bouncing through a separate investigation mode.
        model.selectDomain(.discover)
        pumpUntil(nativeEvents: true) { !model.querying }
        let discoveredScene = sample(
            "investigate:NemesisPostTrueEnding01", "investigate",
            "NemesisPostTrueEnding01", "Nemesis", baseline: model.baselineGeneration!
        )
        model.inspect(discoveredScene)
        pumpUntil(nativeEvents: true) { model.investigationDetail != nil || model.detailFailure != nil }
        if model.investigationDetail?.scene != "NemesisPostTrueEnding01" {
            fail("All-content discovery could not inspect narrative evidence")
        }

        recordPhase("detail request ownership races")
        // Non-occupying detail reads must remain owned by the exact request,
        // language, workspace and baseline captured when the entry was read.
        model.selectScope("all")
        model.setLanguage(.en)
        pumpUntil(timeout: 1.0) { !model.querying && !model.busy }
        let raceDetail = sample(
            "investigate:DetailRace", "investigate", "DetailRace", "Detail race",
            baseline: model.baselineGeneration!
        )

        model.inspect(raceDetail)
        model.inspect(raceDetail)
        pump(0.24)
        if model.investigationDetail != nil {
            fail("Superseded detail reply was accepted before the newer request completed")
        }
        pumpUntil(timeout: 1.0) {
            model.investigationDetail?.lines.first?.english == ["detail reply 2"]
        }
        if model.investigationDetail?.lines.first?.english != ["detail reply 2"] {
            fail("Newest detail request did not win after an overlapping request")
        }

        model.search = "detail-race"
        model.inspect(raceDetail)
        model.setLanguage(.zhCN)
        pump(0.24)
        if model.investigationDetail != nil {
            fail("Old-language detail reply was accepted after language changed")
        }
        pumpUntil(timeout: 1.2) { !model.querying }
        model.setLanguage(.en)
        model.search = ""
        model.submitSearch()
        pumpUntil(timeout: 1.0) { !model.querying }

        model.inspect(raceDetail)
        model.requestSourceChange("main/Profile3.sav")
        // Earlier journey phases intentionally leave copyable draft evidence.
        if model.pendingExit == .read("main/Profile3.sav") { model.discardAndContinue() }
        pump(0.24)
        if model.investigationDetail != nil {
            fail("Old-workspace detail reply was accepted during source transition")
        }
        pumpUntil(timeout: 1.5) {
            model.sourceRelativePath == "Profile3.sav" && !model.busy && !model.querying
        }
        model.requestSourceChange("main/Profile1.sav")
        pumpUntil(timeout: 1.5) {
            model.sourceRelativePath == "Profile1.sav" && !model.busy && !model.querying
        }

        // The visible source picker loads a new source in one selection when
        // no changes are staged. The pinned target remains independent.
        pumpUntil { !model.busy }
        let oldWorkspace = model.workspaceID
        model.requestSourceChange("main/Profile3.sav")
        pumpUntil(timeout: 2.0) {
            model.workspaceID != oldWorkspace && model.sourceRelativePath == "Profile3.sav"
                && !model.busy && !model.querying
        }
        guard model.workspaceID != oldWorkspace,
              model.sourceRelativePath == "Profile3.sav",
              model.selectedTargetID == "main/Profile1.sav",
              let sourceRead = commands(at: commandLog).last(where: {
                  $0["command"] as? String == "save_editor_open"
              }),
              let readParams = sourceRead["params"] as? [String: Any],
              let readSource = readParams["source"] as? [String: String],
              readSource["relativePath"] == "Profile3.sav" else {
            fail("A source selection did not load the pinned document in one action")
        }

        recordPhase("manual source selection and pinned inventory")
        // An inventory can offer selectable files without a default profile.
        // This must open through the mounted workbench's first source change,
        // while the ordinary default above still opens exactly once.
        let manualModel = Hades2SaveEditorModel(session: session, snapshotID: "manual-selection")
        let beforeManual = commands(at: commandLog).count
        let manualWindow = toolWindows.open(id: "manual-editor", title: "Manual", localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !manualModel.busy }, onClose: manualModel.close) {
                Hades2SaveEditorView(model: manualModel)
            }
        }
        pumpUntil {
            !manualModel.busy && manualModel.sourceFiles.count == 2
        }
        if manualModel.workspaceID != nil || manualModel.selectedSourceID != ""
            || manualModel.sourceFiles.count != 2 {
            fail("No-default inventory implicitly opened or selected a source")
        }
        let choosePrompt = localization.string("hades2.saveEditor.source.choose")
        pumpUntil {
            guard let content = manualWindow.contentView else { return false }
            content.layoutSubtreeIfNeeded()
            return namedNativeControl(content, role: "AXStaticText", name: choosePrompt) != nil
        }
        let initialManualCommands = Array(commands(at: commandLog).dropFirst(beforeManual))
        if initialManualCommands.compactMap({ $0["command"] as? String }) != ["save_editor_inventory"] {
            fail("No-default inventory issued an unexpected open: \(initialManualCommands)")
        }

        manualModel.requestSourceChange("main/Profile2_Archive.sav")
        pumpUntil {
            manualModel.workspaceID != nil && !manualModel.busy && !manualModel.querying
                && manualModel.total == 2 && manualModel.items.count == 2
        }
        guard let manualWorkspace = manualModel.workspaceID,
              manualModel.sourceRelativePath == "Profile2_Archive.sav",
              commands(at: commandLog).dropFirst(beforeManual).filter({
                  $0["command"] as? String == "save_editor_open"
              }).count == 1 else {
            fail("First visible source selection did not open the selected file exactly once")
        }

        manualModel.search = "fixture-no-matching-entries"
        manualModel.submitSearch()
        let noMatchesPrompt = localization.string("hades2.saveEditor.empty")
        pumpUntil {
            guard let content = manualWindow.contentView else { return false }
            content.layoutSubtreeIfNeeded()
            return !manualModel.querying && manualModel.items.isEmpty
                && namedNativeControl(content, role: "AXStaticText", name: noMatchesPrompt) != nil
        }
        if manualModel.workspaceID != manualWorkspace || manualModel.canPreviousPage || manualModel.canNextPage {
            fail("empty search lost the open document or kept stale paging controls")
        }

        // Inventory refresh must leave the loaded bytes and selected write
        // destination pinned, even when neither is returned by the new list.
        manualModel.selectTarget("main/Profile1.sav")
        pumpUntil { !manualModel.busy && manualModel.hasWriteTarget }
        let beforeInventoryRefresh = commands(at: commandLog).count
        manualModel.refreshFiles()
        pumpUntil {
            !manualModel.busy && commands(at: commandLog).count > beforeInventoryRefresh
        }
        let refreshCommands = Array(commands(at: commandLog).dropFirst(beforeInventoryRefresh))
        if refreshCommands.compactMap({ $0["command"] as? String }) != ["save_editor_inventory"]
            || manualModel.workspaceID != manualWorkspace
            || manualModel.sourceRelativePath != "Profile2_Archive.sav"
            || manualModel.selectedSourceID != "main/Profile2_Archive.sav"
            || manualModel.selectedTargetID != "main/Profile1.sav"
            || manualModel.sourceFiles.contains(where: { $0.id == manualModel.selectedSourceID })
            || !manualModel.sourceFiles.contains(where: { $0.id == "main/Profile2_New.sav" })
            || manualModel.writeTargets.contains(where: { $0.id == manualModel.selectedTargetID }) {
            fail("Inventory refresh re-opened the document or lost missing pinned identities")
        }
        manualWindow.close()
        pumpUntil {
            commands(at: commandLog).contains { row in
                row["command"] as? String == "save_editor_close"
                    && (row["params"] as? [String: Any])?["workspaceId"] as? String == manualWorkspace
            }
        }

        recordPhase("managed backup source and target ownership")
        // A managed backup uses the same session and semantic model. Source
        // selection remains an explicit proposal in an unmounted model; targets
        // are independent.
        let backupModel = Hades2SaveEditorModel(session: session, snapshotID: "verified-backup")
        let beforeBackup = commands(at: commandLog).count
        backupModel.open(language: .en)
        pumpUntil {
            !backupModel.busy && !backupModel.querying
                && backupModel.total == 2 && backupModel.items.count == 2
        }
        guard let backupWorkspace = backupModel.workspaceID else { fail("backup workbench did not open") }
        if backupModel.sourceRootID != "main" || backupModel.sourceRelativePath != "Profile2_Temp.sav"
            || backupModel.sourceSHA256 != String(repeating: "a", count: 64)
            || backupModel.items.first?.value != AnyHashable(901)
            || backupModel.hasWriteTarget {
            fail("backup source identity, supported Temp bytes or independent target was lost")
        }
        let backupCommands = Array(commands(at: commandLog).dropFirst(beforeBackup))
        if backupCommands.compactMap({ $0["command"] as? String }) != [
            "save_editor_inventory", "save_editor_open", "save_editor_query"
        ] || (backupCommands[1]["params"] as? [String: Any])?["snapshotId"] as? String != "verified-backup" {
            fail("backup entry bypassed the shared backend session/workbench")
        }
        backupModel.stage(entryID: "resource:MetaCurrency", operation: "set", value: 800, baseline: backupModel.baselineGeneration!)
        pumpUntil { !backupModel.busy && backupModel.pendingCount == 1 }
        let beforeNoTarget = commands(at: commandLog).count
        backupModel.apply(baseline: backupModel.baselineGeneration)
        pump(0.05)
        if commands(at: commandLog).count != beforeNoTarget { fail("Apply ran without a selected target") }
        backupModel.selectTarget("main/Profile1.sav")
        pumpUntil { !backupModel.busy && backupModel.hasWriteTarget }
        if backupModel.workspaceID != backupWorkspace || backupModel.selectedTargetID != "main/Profile1.sav"
            || backupModel.sourceRelativePath != "Profile2_Temp.sav" || backupModel.pendingCount != 1
            || backupModel.items.first?.value != AnyHashable(901) {
            fail("target selection replaced the source document or cleared staging")
        }
        backupModel.refreshFiles()
        pumpUntil { !backupModel.busy }
        if backupModel.writeTargets.contains(where: { $0.id == "main/Profile1.sav" })
            || backupModel.selectedTargetID != "main/Profile1.sav"
            || backupModel.workspaceID != backupWorkspace || backupModel.pendingCount != 1 {
            fail("inventory refresh changed the captured source/target owner")
        }
        let beforeSourceProposal = commands(at: commandLog).count
        backupModel.requestSourceChange("main/Profile2_Archive.sav")
        pump(0.05)
        if commands(at: commandLog).count != beforeSourceProposal
            || backupModel.sourceRelativePath != "Profile2_Temp.sav" || backupModel.pendingCount != 1 {
            fail("choosing a source silently read/rebased the loaded document")
        }
        if backupModel.pendingExit != .read("main/Profile2_Archive.sav") {
            fail("snapshot picker did not request a discard decision")
        }
        backupModel.discardAndContinue()
        // Opening the document clears the old rows, then starts an independent,
        // nonblocking query. Wait for its projection before asserting replacement.
        pumpUntil { !backupModel.busy && !backupModel.querying
            && backupModel.workspaceID != backupWorkspace && !backupModel.items.isEmpty }
        guard let reRead = commands(at: commandLog).last(where: { $0["command"] as? String == "save_editor_open" }),
              let reReadParams = reRead["params"] as? [String: Any],
              let reReadTarget = reReadParams["target"] as? [String: String],
              reReadTarget == ["rootId": "main", "relativePath": "Profile1.sav"] else {
            fail("missing inventory target silently fell back to the source path")
        }
        if backupModel.pendingCount != 0 || backupModel.sourceRelativePath != "Profile2_Archive.sav"
            || backupModel.sourceSHA256 != String(repeating: "b", count: 64)
            || backupModel.items.first?.value != AnyHashable(902) {
            fail("explicit read did not replace the document and reset its staged batch")
        }

        recordPhase("source switching and close reopen races")
        // A pending query must not retain ownership after a confirmed source
        // switch. While the document is loading, the picker cannot switch again.
        guard let preRaceEntry = backupModel.items.first else { fail("race fixture has no entry") }
        let preRaceBaseline = preRaceEntry.baselineGeneration
        backupModel.retainTextDraft("unfinished source draft", for: preRaceEntry)
        backupModel.search = "detail-race"
        let previousQueryCount = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count
        backupModel.query()
        pumpUntil {
            commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count > previousQueryCount
        }
        backupModel.requestSourceChange("main/Profile2_Temp.sav")
        if backupModel.pendingExit != .read("main/Profile2_Temp.sav") {
            fail("source switch did not protect an unfinished draft")
        }
        backupModel.discardAndContinue()
        backupModel.requestSourceChange("main/Profile2_Archive.sav")
        backupModel.search = ""
        pumpUntil(timeout: 4.0) {
            !backupModel.busy && !backupModel.querying && backupModel.sourceRelativePath == "Profile2_Temp.sav"
        }
        backupModel.requestSourceChange("main/Profile2_Archive.sav")
        pumpUntil(timeout: 4.0) {
            !backupModel.busy && !backupModel.querying
                && backupModel.sourceRelativePath == "Profile2_Archive.sav"
                && backupModel.items.first?.value == AnyHashable(902)
                && backupModel.baselineGeneration != preRaceBaseline
        }
        if backupModel.selectedTargetID != "main/Profile1.sav"
            || backupModel.items.first?.value != AnyHashable(902)
            || !backupModel.textDrafts.isEmpty || !backupModel.typedDrafts.isEmpty {
            fail("rapid source switching kept a superseded query or redirected old draft ownership")
        }
        let afterRead = commands(at: commandLog)
        let beforeOldStage = afterRead.filter { $0["command"] as? String == "save_editor_stage" }.count
        backupModel.stage(entryID: preRaceEntry.id, operation: "set", value: 990,
                          baseline: preRaceEntry.baselineGeneration)
        pump(0.05)
        if commands(at: commandLog).filter({ $0["command"] as? String == "save_editor_stage" }).count != beforeOldStage {
            fail("stale row staged against a newly opened source")
        }

        // Closing before a pending query returns must prevent the old reply
        // from mutating the same model reopened on a fresh baseline.
        let closingWorkspace = backupModel.workspaceID
        backupModel.search = "detail-race"
        let beforeCloseQuery = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count
        backupModel.query()
        pumpUntil {
            commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count > beforeCloseQuery
        }
        backupModel.close()
        backupModel.search = ""
        backupModel.open(language: .en)
        pumpUntil(timeout: 4.0) {
            backupModel.workspaceID != nil && backupModel.workspaceID != closingWorkspace
                && !backupModel.busy && !backupModel.querying && !backupModel.items.isEmpty
        }
        if backupModel.sourceRelativePath != "Profile2_Temp.sav"
            || backupModel.items.first?.value != AnyHashable(901) {
            fail("close/reopen accepted a delayed query from the retired workspace")
        }

        let finalWorkspace = model.workspaceID
        let backupOwnerBeforeClose = backupModel.workspaceID
        let beforeFocus = commands(at: commandLog).count
        let reused = toolWindows.open(id: "save-editor", title: "Save Editor", localization: localization, theme: .standard) {
            fail("opening an existing editor recreated its model")
        }
        pump(0.05)
        if reused !== window || commands(at: commandLog).count != beforeFocus {
            fail("focusing an existing editor re-read its document")
        }
        window.performClose(nil)
        pumpUntil {
            commands(at: commandLog).contains { row in
                row["command"] as? String == "save_editor_close"
                    && (row["params"] as? [String: Any])?["workspaceId"] as? String == finalWorkspace
            }
        }
        if model.workspaceID != nil || backupModel.workspaceID != backupOwnerBeforeClose {
            fail("closing one editor released another document")
        }
        backupModel.close()
        pump(0.05)

        // Verify backup documentContext, disabled saveScopePicker items when
        // Advanced is unavailable, and read-only membership field gating.
        let restrictedModel = Hades2SaveEditorModel(session: session, snapshotID: "restricted-domains")
        let restrictedWindow = toolWindows.open(id: "restricted-editor", title: "Restricted", localization: localization, theme: .standard) {
            TrainerToolWindowContent(canClose: { !restrictedModel.busy }, onClose: restrictedModel.close) {
                Hades2SaveEditorView(model: restrictedModel)
            }
        }
        pumpUntil { !restrictedModel.busy && !restrictedModel.querying && restrictedModel.workspaceID != nil }
        guard let restrictedRoot = restrictedWindow.contentView else { fail("restricted editor view missing") }
        let backupLabel = localization.localized("host.saveEditor.backupSource")
        pumpUntil { namedNativeControl(restrictedRoot, role: "AXStaticText", name: backupLabel) != nil }
        let advancedScopeTitle = localization.string("hades2.saveEditor.workbench.section.advanced")
        guard let advanced = scopeControls(restrictedRoot).first(where: {
            $0.identifier == "hades2.saveEditor.scope.advanced"
        }), advanced.label == advancedScopeTitle, !advanced.enabled else {
            fail("Save rail did not disable unavailable Advanced domain item")
        }
        let readOnlyEntry = Hades2SaveEditorEntry(
            id: "advanced:read-only-member", domain: "advanced", rawID: "ReadOnlyMember",
            path: [.string("ReadOnlyMember")], displayName: "ReadOnlyMember", englishName: "ReadOnlyMember",
            value: nil, valueType: "table", editable: false,
            mutationKinds: ["addMembership", "removeMembership"],
            group: nil, entityID: nil, entityName: nil, choices: [], choiceNames: [:],
            constraints: nil, childCount: 0, pathAmbiguous: false,
            investigationStatus: nil, investigationSnippet: nil,
            investigationSourceStatus: nil, investigationReason: nil,
            discoveryState: nil, discoveryReasonCode: nil, discoveryReason: nil,
            baselineGeneration: restrictedModel.baselineGeneration!
        )
        let advancedHost = NSHostingView(
            rootView: Hades2SaveAdvancedValueView(model: restrictedModel, entry: readOnlyEntry)
                .environmentObject(localization)
        )
        let advancedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        advancedWindow.isReleasedWhenClosed = false
        advancedWindow.contentView = advancedHost
        pumpUntil {
            advancedHost.layoutSubtreeIfNeeded()
            return namedNativeControl(advancedHost, role: "AXStaticText", name: "Fixture read-only table") != nil
        }
        let keyField = fields(advancedHost).first { $0.placeholderString == localization.string("hades2.saveEditor.advanced.key") }
        let memberField = fields(advancedHost).first { $0.placeholderString == localization.string("hades2.saveEditor.advanced.memberValue") }
        guard let keyField, let memberField, !keyField.isEnabled, !memberField.isEnabled else {
            fail("read-only membership inputs remained enabled in Hades2SaveAdvancedValueView")
        }
        if keyField.accessibilityHelp() != "Fixture read-only table"
            || memberField.accessibilityHelp() != "Fixture read-only table" {
            fail("read-only membership inputs did not expose readOnlyReason via accessibilityHelp")
        }
        if namedNativeControl(advancedHost, role: "AXStaticText", name: localization.string("hades2.saveEditor.advanced.keyType")) != nil {
            fail("keyType picker exposed redundant label in Hades2SaveAdvancedValueView")
        }
        advancedWindow.close()
        restrictedWindow.performClose(nil)
        pumpUntil { restrictedModel.workspaceID == nil }

        recordPhase("worker replacement and lost apply reply")
        let fixtureGeneration = session.lifecycleID
        session.restart()
        pumpUntil { session.currentStatus.backendAvailable && !session.currentStatus.busy && session.lifecycleID != fixtureGeneration }
        func expiredWorkbench(_ document: Hades2SaveEditorModel, id: String) -> NSWindow {
            toolWindows.open(id: id, title: id, localization: localization, theme: .standard) {
                TrainerToolWindowContent(canClose: { !document.busy }, onClose: document.close) {
                    Hades2SaveEditorView(model: document)
                }
            }
        }
        let firstDocument = Hades2SaveEditorModel(session: session)
        let secondDocument = Hades2SaveEditorModel(session: session)
        let thirdDocument = Hades2SaveEditorModel(session: session)
        let enumWindow = expiredWorkbench(firstDocument, id: "expiry-enum")
        pumpUntil { firstDocument.documentCurrent && !firstDocument.busy && !firstDocument.querying &&
            !firstDocument.items.isEmpty }
        firstDocument.stage(entryID: "resource:MetaCurrency", operation: "set", value: 875, baseline: firstDocument.baselineGeneration!)
        pumpUntil { !firstDocument.busy && firstDocument.pendingCount == 1 }
        firstDocument.apply(baseline: firstDocument.baselineGeneration)
        pumpUntil { !firstDocument.busy && firstDocument.lastApplyReceipt != nil && !firstDocument.querying }
        let confirmed = firstDocument.lastApplyReceipt
        let retainedSource = firstDocument.sourceSHA256
        firstDocument.selectDomain(.weapons)
        pumpUntil { !firstDocument.querying && firstDocument.items.first?.valueType == "enum" }
        let enumName = firstDocument.items[0].displayName

        let toggleWindow = expiredWorkbench(secondDocument, id: "expiry-toggle")
        pumpUntil { secondDocument.documentCurrent && !secondDocument.busy && !secondDocument.querying
            && !secondDocument.items.isEmpty }
        let retainedEntry = secondDocument.items[0]
        secondDocument.retainTextDraft("unfinished document draft", for: retainedEntry)
        secondDocument.search = "Sorceress"
        secondDocument.selectScope("growth")
        pumpUntil { !secondDocument.querying && secondDocument.items.contains { $0.valueType == "boolean" } }
        let toggleName = secondDocument.items.first { $0.valueType == "boolean" }!.displayName

        let editWindow = expiredWorkbench(thirdDocument, id: "expiry-advanced")
        pumpUntil { thirdDocument.documentCurrent && !thirdDocument.busy && !thirdDocument.querying }
        thirdDocument.selectDomain(.advanced)
        pumpUntil { !thirdDocument.querying && thirdDocument.items.first?.rawID == "GameState" }
        thirdDocument.search = "expiry-fixture"
        thirdDocument.submitSearch()
        pumpUntil { !thirdDocument.querying && thirdDocument.items.first?.id == "advanced:expiry-fixture" }
        let advancedEntry = thirdDocument.items[0]
        let editName = localization.string("hades2.saveEditor.advanced.editValueNamed", arguments: [advancedEntry.displayName])
        func control(_ window: NSWindow, _ role: String, _ name: String) -> NativeAccessibilityControl? {
            guard let host = window.contentView else { return nil }
            host.layoutSubtreeIfNeeded()
            return namedNativeControl(host, role: role, name: name)
        }
        pumpUntil {
            control(enumWindow, "AXPopUpButton", enumName)?.enabled == true
                && control(toggleWindow, "AXCheckBox", toggleName)?.enabled == true
                && control(editWindow, "AXButton", editName)?.enabled == true
        }
        let expiredSheetHost = NSHostingView(rootView:
            Hades2SaveAdvancedValueView(model: thirdDocument, entry: advancedEntry)
                .environmentObject(localization).trainerTheme(.standard))
        let expiredSheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        expiredSheetWindow.isReleasedWhenClosed = false
        expiredSheetWindow.contentView = expiredSheetHost
        pumpUntil {
            expiredSheetHost.layoutSubtreeIfNeeded()
            return commands(at: commandLog).contains {
                $0["command"] as? String == "save_editor_detail"
                    && ($0["params"] as? [String: Any])?["entryId"] as? String == advancedEntry.id
            }
        }
        let oldGeneration = session.lifecycleID
        session.restart()
        pumpUntil { session.currentStatus.backendAvailable && !session.currentStatus.busy && session.lifecycleID != oldGeneration }
        if firstDocument.documentCurrent || secondDocument.canEditText(retainedEntry)
            || firstDocument.busy || secondDocument.busy
            || firstDocument.lastApplyReceipt != confirmed || confirmed == nil
            || firstDocument.sourceSHA256 != retainedSource
            || secondDocument.textDrafts[retainedEntry.id] != "unfinished document draft" {
            fail("worker replacement lost document evidence or retained stale writing authority")
        }
        let expiredMessage = localization.string("host.save.error.workspaceExpired")
        pumpUntil {
            control(expiredSheetWindow, "AXStaticText", expiredMessage) != nil
                && control(enumWindow, "AXPopUpButton", enumName)?.enabled == false
                && control(toggleWindow, "AXCheckBox", toggleName)?.enabled == false
                && control(editWindow, "AXButton", editName)?.enabled == false
        }
        let stillLoading = nativeAccessibilityControls(expiredSheetHost).contains {
            $0.label == localization.string("host.operation.inProgress")
        }
        if stillLoading { fail("the retired advanced detail still shows progress") }

        let beforeExpiredRequests = commands(at: commandLog).count
        _ = control(toggleWindow, "AXCheckBox", toggleName)?.press()
        _ = control(editWindow, "AXButton", editName)?.press()
        secondDocument.stage(entryID: retainedEntry.id, operation: "set", value: 900, baseline: retainedEntry.baselineGeneration)
        toggleWindow.close()
        expiredSheetWindow.close()
        editWindow.close()
        pump(0.05)
        if commands(at: commandLog).count != beforeExpiredRequests { fail("expired entry or close reached a new worker") }
        firstDocument.requestReadCurrentSource()
        pumpUntil { firstDocument.documentCurrent && !firstDocument.busy && !firstDocument.querying }
        firstDocument.stage(entryID: "resource:MetaCurrency", operation: "set", value: 876, baseline: firstDocument.baselineGeneration!)
        pumpUntil { !firstDocument.busy && firstDocument.pendingCount == 1 }
        try "drop".write(to: worker.deletingPathExtension().appendingPathExtension("drop-apply"), atomically: true, encoding: .utf8)
        firstDocument.apply(baseline: firstDocument.baselineGeneration)
        pumpUntil { !firstDocument.busy && firstDocument.operationFailures[.saveEditorApply]?.key == "host.save.error.applyUnconfirmed"
            && session.currentStatus.backendAvailable && !session.currentStatus.busy }
        let installedEvidence = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("applied-evidence"), encoding: .utf8)
        if installedEvidence != "876" || firstDocument.documentCurrent || firstDocument.lastApplyReceipt != nil
            || firstDocument.pendingCount != 1 { fail("lost Apply result became success or silently replayable edits") }
        enumWindow.close()

        recordPhase("unverified and malformed Apply receipts retain draft and digest")
        for (index, defect) in ["unverified", "numeric-verification", "missing-verification", "malformed-sha"].enumerated() {
            let invalid = Hades2SaveEditorModel(session: session)
            invalid.open(language: .en)
            pumpUntil { invalid.documentCurrent && !invalid.busy && !invalid.querying }
            invalid.selectDomain(.resources)
            pumpUntil { !invalid.querying && invalid.items.contains { $0.id == "resource:MetaCurrency" } }
            guard let edited = invalid.items.first(where: { $0.id == "resource:MetaCurrency" }),
                  let baseline = invalid.baselineGeneration,
                  !invalid.loadedSourceID.isEmpty, invalid.loadedSourceID == invalid.selectedTargetID else {
                fail("invalid receipt fixture did not select its own live source")
            }
            invalid.stage(entryID: edited.id, operation: "set", value: 765 + index, baseline: baseline)
            pumpUntil { !invalid.busy && invalid.pendingCount == 1 }
            invalid.retainTextDraft("unfinished " + defect, for: edited)
            let sourceDigest = invalid.sourceSHA256
            let drafts = invalid.textDrafts
            let receiptFile = worker.deletingPathExtension().appendingPathExtension("bad-apply-receipt")
            try defect.write(to: receiptFile, atomically: true, encoding: .utf8)
            invalid.apply(baseline: baseline)
            pumpUntil { !invalid.busy && !invalid.querying }
            if FileManager.default.fileExists(atPath: receiptFile.path)
                || invalid.operationFailures[.saveEditorApply]?.key != "host.save.error.applyUnconfirmed"
                || invalid.documentCurrent || invalid.lastApplyReceipt != nil || invalid.pendingCount != 1
                || drafts[edited.id] != "unfinished " + defect || invalid.textDrafts != drafts
                || invalid.baselineGeneration != baseline || invalid.sourceSHA256 != sourceDigest
                || !invalid.retiredDrafts.isEmpty {
                fail("invalid Apply receipt replaced the baseline, digest or drafts: \(defect)")
            }
            invalid.close()
        }

        recordPhase("restore source selection after transport failure")
        let sourceFailureModel = Hades2SaveEditorModel(session: session)
        sourceFailureModel.open(language: .en)
        pumpUntil { sourceFailureModel.documentCurrent && !sourceFailureModel.busy && !sourceFailureModel.querying
            && sourceFailureModel.sourceRelativePath == "Profile1.sav" }
        let beforeFailedRead = session.lifecycleID
        try "drop".write(to: worker.deletingPathExtension().appendingPathExtension("drop-open"), atomically: true, encoding: .utf8)
        sourceFailureModel.requestSourceChange("main/Profile3.sav")
        pumpUntil { !sourceFailureModel.busy && session.currentStatus.backendAvailable
            && !session.currentStatus.busy && session.lifecycleID != beforeFailedRead }
        if sourceFailureModel.selectedSourceID != "main/Profile1.sav"
            || sourceFailureModel.sourceRelativePath != "Profile1.sav" {
            fail("source picker kept the failed choice rather than the loaded source after transport interruption")
        }
        sourceFailureModel.requestSourceChange("main/Profile3.sav")
        pumpUntil { sourceFailureModel.documentCurrent && !sourceFailureModel.busy && !sourceFailureModel.querying
            && sourceFailureModel.sourceRelativePath == "Profile3.sav" }
        recordPhase("target changes retain source browse intent")
        // No mounted view can submit the search again and hide a dropped request.
        guard let alternateTarget = sourceFailureModel.writeTargets.first(where: {
            $0.id != sourceFailureModel.selectedTargetID
        }) else { fail("retarget fixture has no alternate destination") }
        let beforeDebouncedTarget = commands(at: commandLog).count
        var debounceStart: UInt64?
        let duringAcknowledgement = sourceFailureModel.$selectedTargetID.sink { selected in
            guard selected == alternateTarget.id, debounceStart == nil else { return }
            debounceStart = DispatchTime.now().uptimeNanoseconds
            sourceFailureModel.search = "fixture-no-matching-entries"
            sourceFailureModel.searchChanged()
        }
        sourceFailureModel.selectTarget(alternateTarget.id)
        pumpUntil {
            !sourceFailureModel.busy && sourceFailureModel.selectedTargetID == alternateTarget.id
                && !sourceFailureModel.querying && sourceFailureModel.items.isEmpty
                && commands(at: commandLog).count == beforeDebouncedTarget + 2
        }
        duringAcknowledgement.cancel()
        let debouncedTarget = commands(at: commandLog).dropFirst(beforeDebouncedTarget)
        guard let debounceStart, DispatchTime.now().uptimeNanoseconds - debounceStart >= 280_000_000,
              debouncedTarget.compactMap({ $0["command"] as? String }) == ["save_editor_target", "save_editor_query"],
              (debouncedTarget.last?["params"] as? [String: Any])?["search"] as? String == "fixture-no-matching-entries",
              sourceFailureModel.sourceRelativePath == "Profile3.sav"
        else { fail("retarget skipped debounce, duplicated a request, or changed the source") }

        guard let nextTarget = sourceFailureModel.writeTargets.first(where: {
            $0.id != sourceFailureModel.selectedTargetID
        }) else { fail("retarget fixture has no second destination") }
        let beforeTargetRace = commands(at: commandLog).count
        try holdReply("save_editor_target")
        sourceFailureModel.selectTarget(nextTarget.id)
        pumpUntil { sourceFailureModel.busy && commands(at: commandLog).count == beforeTargetRace + 1 }
        sourceFailureModel.search = "Ashes"
        sourceFailureModel.submitSearch()
        try releaseReply("save_editor_target")
        pumpUntil { !sourceFailureModel.busy && sourceFailureModel.selectedTargetID == nextTarget.id }
        if !sourceFailureModel.querying && sourceFailureModel.items.isEmpty {
            fail("target acknowledgement retired the source search without replacing it")
        }
        pumpUntil { !sourceFailureModel.querying && sourceFailureModel.items.map(\.id) == ["resource:MetaCurrency"] }
        let targetRace = commands(at: commandLog).dropFirst(beforeTargetRace)
        if targetRace.compactMap({ $0["command"] as? String }) !=
            ["save_editor_target", "save_editor_query", "save_editor_query"]
            || !targetRace.dropFirst().allSatisfy({
                ($0["params"] as? [String: Any])?["search"] as? String == "Ashes"
            }) {
            fail("target acknowledgement replayed more than the retired source read")
        }
        let beforeIdleTarget = commands(at: commandLog).count
        sourceFailureModel.selectTarget(alternateTarget.id)
        pumpUntil { !sourceFailureModel.busy && sourceFailureModel.selectedTargetID == alternateTarget.id }
        if commands(at: commandLog).dropFirst(beforeIdleTarget).compactMap({ $0["command"] as? String }) !=
            ["save_editor_target"] {
            fail("idle retarget sent an unexpected read or write")
        }
        sourceFailureModel.close()

        recordPhase("draft loss protection")
        do {
            let guardedModel = Hades2SaveEditorModel(session: session, snapshotID: "guarded-backup")
            let guardedWindow = toolWindows.open(id: "save-editor-loss-protection", title: "Loss protection",
                                                 localization: localization, theme: .standard) {
                Hades2SaveEditorView.windowContent(guardedModel)
            }
            guard let guardedHost = guardedWindow.contentView else { fail("guarded window did not mount") }
            pumpUntil {
                guardedModel.documentCurrent && !guardedModel.busy && !guardedModel.querying && !guardedModel.items.isEmpty
            }
            guard let entry = guardedModel.items.first else { fail("guarded document did not load") }
            let original = guardedModel.workspaceID
            let source = guardedModel.selectedSourceID
            let target = "main/Profile1.sav"
            guardedModel.selectTarget(target)
            pumpUntil { guardedModel.selectedTargetID == target && !guardedModel.busy }
            guardedWindow.makeKeyAndOrderFront(nil)

            func press(_ name: String) {
                pumpUntil { namedNativeControl(guardedHost, role: "AXButton", name: name)?.enabled == true }
                guard namedNativeControl(guardedHost, role: "AXButton", name: name)?.press() == true else {
                    fail("could not press Save Editor button: " + name)
                }
            }
            func decision(_ name: String) {
                func button(in view: NSView) -> NSButton? {
                    if let candidate = view as? NSButton, candidate.title == name { return candidate }
                    return view.subviews.lazy.compactMap { button(in: $0) }.first
                }
                func button() -> NSButton? {
                    var front = guardedWindow
                    while let next = front.attachedSheet { front = next }
                    guard front !== guardedWindow, let content = front.contentView else { return nil }
                    return button(in: content)
                }
                pumpUntil { button()?.isEnabled == true }
                guard let choice = button(), choice.isEnabled else { fail("could not find discard choice " + name) }
                guard let prompt = choice.window else { fail("discard prompt has no native window") }
                choice.performClick(nil)
                pumpUntil { prompt.sheetParent == nil && guardedModel.pendingExit == nil }
            }
            let keep = localization.string("host.saveEditor.discardPrompt.keep")
            let discard = localization.string("host.saveEditor.discardPrompt.discard")
            let baseline = commands(at: commandLog).count
            guard let field = fields(guardedHost).first(where: { $0.accessibilityLabel() == entry.displayName }),
                  guardedWindow.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView
            else { fail("could not focus original Save Editor field") }
            editor.selectAll(nil)
            editor.insertText("not an integer", replacementRange: editor.selectedRange())
            guard guardedModel.textDrafts[entry.id] == "not an integer" && guardedModel.pendingCount == 0 else {
                fail("native typing did not retain an uncommitted draft")
            }
            let selectedText = NSRange(location: 4, length: 3)
            editor.setSelectedRange(selectedText)
            press(localization.localized("host.done"))
            pumpUntil { guardedModel.pendingExit == .close }
            guard guardedModel.workspaceID == original && guardedModel.textDrafts[entry.id] == "not an integer" else {
                fail("Done silently discarded an unstaged invalid draft")
            }
            decision(keep)
            pumpUntil { guardedModel.pendingExit == nil && field.currentEditor() != nil }
            if field.currentEditor()?.selectedRange != selectedText
                || guardedModel.selectedSourceID != source || guardedModel.selectedTargetID != target {
                fail("Keep Editing lost native field focus or source/target")
            }

            // A valid draft after a previous cancellation must also remain
            // unsubmitted and keep its exact editor/selection on cancel.
            guard let current = field.currentEditor() as? NSTextView else { fail("first Keep Editing lost focus") }
            current.selectAll(nil)
            current.insertText("1002", replacementRange: current.selectedRange())
            let validSelection = NSRange(location: 1, length: 2)
            current.setSelectedRange(validSelection)
            press(localization.localized("host.done"))
            pumpUntil { guardedModel.pendingExit == .close }
            decision(keep)
            pumpUntil { field.currentEditor()?.selectedRange == validSelection }
            if guardedModel.pendingCount != 0 || guardedModel.textDrafts[entry.id] != "1002" {
                fail("second Keep Editing staged or lost a valid draft")
            }
            guard let second = field.currentEditor() as? NSTextView else { fail("second Keep Editing lost focus") }
            second.selectAll(nil)
            second.insertText("not an integer", replacementRange: second.selectedRange())

            guardedWindow.performClose(nil)
            pumpUntil { guardedModel.pendingExit == .close }
            decision(keep)
            pumpUntil { guardedModel.pendingExit == nil }
            press(localization.string("hades2.saveEditor.source.read"))
            pumpUntil { guardedModel.pendingExit == .read(source) }
            decision(keep)
            pumpUntil { guardedModel.pendingExit == nil }
            let alternate = "main/Profile2_Archive.sav"
            guardedModel.requestSourceChange(alternate)
            pumpUntil { guardedModel.pendingExit == .read(alternate) }
            decision(keep)
            pumpUntil { guardedModel.pendingExit == nil }
            if commands(at: commandLog).count != baseline || guardedModel.workspaceID != original
                || guardedModel.selectedSourceID != source || guardedModel.selectedTargetID != target
                || guardedModel.textDrafts[entry.id] != "not an integer" {
                fail("cancelling a native close, re-read or snapshot source change altered the workspace")
            }

            let openFailure = workerStem.appendingPathExtension("refuse-open")
            try Data().write(to: openFailure)
            guardedModel.requestReadCurrentSource()
            pumpUntil { guardedModel.pendingExit == .read(source) }
            decision(discard)
            pumpUntil { !guardedModel.busy && guardedModel.operationFailures[.saveEditorOpen] != nil }
            if guardedModel.workspaceID != original || guardedModel.textDrafts[entry.id] != "not an integer" {
                fail("failed read discarded the draft before a replacement was available")
            }
            try Data().write(to: openFailure)
            guardedModel.requestSourceChange(alternate)
            pumpUntil { guardedModel.pendingExit == .read(alternate) }
            decision(discard)
            pumpUntil { !guardedModel.busy && guardedModel.pendingExit == nil }
            if guardedModel.workspaceID != original || guardedModel.selectedSourceID != source
                || guardedModel.textDrafts[entry.id] != "not an integer" {
                fail("failed source open replaced the original document or draft")
            }

            guardedWindow.makeFirstResponder(nil)
            guardedModel.stage(entryID: entry.id, operation: "set", value: 1001, baseline: entry.baselineGeneration)
            pumpUntil { !guardedModel.busy && guardedModel.pendingCount == 1 }
            guardedModel.refreshFiles()
            pumpUntil { !guardedModel.busy }
            if guardedModel.pendingExit != nil || guardedModel.pendingCount != 1 || guardedModel.workspaceID != original {
                fail("rescan prompted or cleared a retained document")
            }
            guardedModel.requestSourceChange(alternate)
            pumpUntil { guardedModel.pendingExit == .read(alternate) }
            decision(discard)
            pumpUntil { !guardedModel.busy && !guardedModel.querying && guardedModel.selectedSourceID == alternate }
            if guardedModel.workspaceID == original || guardedModel.selectedTargetID != target
                || guardedModel.pendingCount != 0 || !guardedModel.textDrafts.isEmpty {
                fail("explicit discard did not replace the selected snapshot document while preserving its target")
            }
            if commands(at: commandLog).dropFirst(baseline).contains(where: { $0["command"] as? String == "save_editor_apply" }) {
                fail("discard performed a write")
            }
            guardedModel.selectDomain(.advanced)
            guardedModel.search = "draft-advanced"
            guardedModel.submitSearch()
            pumpUntil { !guardedModel.querying && guardedModel.items.first?.id == "advanced:draft-advanced" }
            guard let table = guardedModel.items.first else { fail("Advanced draft fixture was missing") }
            press(localization.string("hades2.saveEditor.advanced.editValueNamed", arguments: [table.displayName]))
            let label = table.displayName + " · " + localization.string("hades2.saveEditor.advanced.typedValue")
            func advancedInput() -> NSTextField? {
                app.windows.compactMap(\.contentView).flatMap(fields)
                    .first { $0.accessibilityLabel() == label && $0.isEditable }
            }
            pumpUntil { advancedInput() != nil }
            guard let typedField = advancedInput(), let sheetWindow = typedField.window,
                  sheetWindow.makeFirstResponder(typedField), let typedEditor = typedField.currentEditor() as? NSTextView
            else { fail("could not focus Advanced typed draft") }
            typedEditor.selectAll(nil)
            typedEditor.insertText("{unfinished", replacementRange: typedEditor.selectedRange())
            guard guardedModel.typedDrafts[table.id] == "{unfinished" && guardedModel.pendingCount == 0,
                  !toolWindows.windowShouldClose(guardedWindow) else { fail("open Advanced JSON did not block document exit") }
            pumpUntil { guardedModel.pendingExit == .close }
            decision(keep)
            pumpUntil { guardedModel.pendingExit == nil && typedField.currentEditor() != nil }
            if typedField.currentEditor() == nil || guardedModel.typedDrafts[table.id] != "{unfinished" {
                fail("Keep Editing closed the Advanced draft or lost its focus")
            }
            _ = toolWindows.windowShouldClose(guardedWindow)
            pumpUntil { guardedModel.pendingExit == .close }
            decision(discard)
            pumpUntil { guardedModel.workspaceID == nil }
            if guardedModel.workspaceID != nil || !guardedModel.typedDrafts.isEmpty {
                fail("explicitly discarding an Advanced draft did not close the editor")
            }
            if commands(at: commandLog).dropFirst(baseline).contains(where: { $0["command"] as? String == "save_editor_apply" }) {
                fail("closing the Advanced draft wrote data")
            }

            let cleanModel = Hades2SaveEditorModel(session: session)
            let cleanWindow = toolWindows.open(id: "save-editor-clean-close", title: "Clean",
                                               localization: localization, theme: .standard) {
                Hades2SaveEditorView.windowContent(cleanModel)
            }
            pumpUntil { cleanModel.workspaceID != nil && !cleanModel.busy && !cleanModel.querying }
            cleanWindow.performClose(nil)
            pumpUntil { cleanModel.workspaceID == nil }
            if cleanModel.workspaceID != nil { fail("clean native close was interrupted") }
        }

        recordPhase("no source files")
        do {
            let noFilesModel = Hades2SaveEditorModel(session: session, snapshotID: "fixture-empty-inventory")
            let noFilesWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 780),
                                         styleMask: [.titled], backing: .buffered, defer: false)
            noFilesWindow.isReleasedWhenClosed = false
            let noFilesHost = NSHostingView(rootView: Hades2SaveEditorView(model: noFilesModel)
                .environmentObject(localization).trainerTheme(.standard))
            noFilesWindow.contentView = noFilesHost
            defer { noFilesWindow.close() }
            let afterStart = commands(at: commandLog).count
            pumpUntil {
                noFilesHost.layoutSubtreeIfNeeded()
                return !noFilesModel.busy && commands(at: commandLog).count > afterStart
            }
            for (language, expected) in [
                (TrainerPresentationLanguage.en, "No Hades II source files are listed. Refresh the file list."),
                (.zhCN, "列表中没有《哈迪斯 II》存档。请刷新文件列表。"),
            ] {
                localization.language = language
                pumpUntil {
                    noFilesHost.layoutSubtreeIfNeeded()
                    return namedNativeControl(noFilesHost, role: "AXStaticText", name: expected) != nil
                }
            }
            let refreshTitle = localization.string("hades2.saveEditor.source.refreshFiles")
            guard let refresh = namedNativeControl(noFilesHost, role: "AXButton", name: refreshTitle),
                  refresh.enabled, refresh.press() else {
                fail("Refresh Files was not available with an empty inventory")
            }
            pumpUntil { !noFilesModel.busy && commands(at: commandLog).count >= afterStart + 2 }
            let sent = commands(at: commandLog).dropFirst(afterStart).compactMap { $0["command"] as? String }
            if Array(sent) != ["save_editor_inventory", "save_editor_inventory"] {
                fail("an empty inventory sent a document or write request: \(sent)")
            }
            let checksum = localization.string("hades2.saveEditor.error.checksumMismatch")
            pumpUntil {
                namedNativeControl(noFilesHost, role: "AXStaticText", name: checksum) != nil
            }
        }
        recordPhase("damaged slot recovery review")
        do {
            let editor = Hades2SaveEditorModel(session: session, snapshotID: "fixture-recovery")
            let repairWindow = toolWindows.open(id: "slot-recovery", title: "Save recovery",
                                                 localization: localization, theme: .standard) {
                Hades2SaveEditorView.windowContent(editor)
            }
            guard let host = repairWindow.contentView else { fail("recovery editor did not mount") }
            func text(_ key: String, _ arguments: [String] = []) -> String {
                localization.string("hades2.saveEditor.recovery." + key, arguments: arguments)
            }
            func press(_ key: String, in root: NSView) {
                pumpUntil { namedNativeControl(root, role: "AXButton", name: text(key))?.enabled == true }
                guard namedNativeControl(root, role: "AXButton", name: text(key))?.press() == true else {
                    fail("could not press recovery " + key)
                }
            }
            pumpUntil { !editor.busy && editor.repairTargets.count == 1 && editor.sourceFiles.count == 2 }
            for issue in ["checksumMismatch", "unsupportedVersion"] {
                let message = localization.string("hades2.saveEditor.error." + issue)
                pumpUntil { namedNativeControl(host, role: "AXStaticText", name: message) != nil }
            }
            if editor.workspaceID != nil || editor.sourceFiles.contains(where: { $0.relativePath == "Profile9.sav" }) {
                fail("a damaged backup member became a normal or automatic source")
            }
            let before = commands(at: commandLog).count
            press("title", in: host)
            pumpUntil { repairWindow.attachedSheet?.contentView != nil }
            guard let sheet = repairWindow.attachedSheet?.contentView else { fail("repair sheet missing") }
            if !editor.repairSourceID.isEmpty || !editor.repairTargetID.isEmpty || editor.canPreviewRepair {
                fail("recovery did not require both explicit selections")
            }
            editor.selectRepairSource("main/Profile2_Temp.sav")
            if editor.canPreviewRepair { fail("source allowed recovery without a target") }
            editor.selectRepairTarget("main/Profile9.sav")
            editor.confirmRepair()
            if !editor.canPreviewRepair || commands(at: commandLog).count != before {
                fail("selecting a recovery target or skipping preview sent a request")
            }
            press("preview", in: sheet)
            pumpUntil { !editor.busy && editor.repairPlan != nil }
            for (key, argument) in [("sourceLine", "main/Profile2_Temp.sav"), ("targetLine", "main/Profile9.sav"),
                                    ("snapshot", "fixture-recovery")] {
                pumpUntil { namedNativeControl(sheet, role: "AXStaticText", name: text(key, [argument])) != nil }
            }
            if commands(at: commandLog).dropFirst(before).contains(where: { $0["command"] as? String == "save_editor_confirm_recovery" }) {
                fail("preview sent a write before explicit confirmation")
            }
            press("changeSelection", in: sheet)
            editor.selectRepairSource("main/Profile2_Archive.sav")
            let beforeInvalid = commands(at: commandLog).count
            editor.confirmRepair()
            if editor.repairPlan != nil || commands(at: commandLog).count != beforeInvalid {
                fail("changing a selection left the old confirmation usable")
            }
            press("preview", in: sheet)
            pumpUntil { !editor.busy && editor.repairPlan != nil }
            press("confirm", in: sheet)
            pumpUntil { !editor.busy && editor.repairFailure?.key == "host.save.error.recoveryTargetChanged" }
            if editor.repairPlan != nil || editor.repairReceipt != nil {
                fail("refused recovery retained its confirmation or presented success")
            }
            press("preview", in: sheet)
            pumpUntil { !editor.busy && editor.repairPlan != nil }
            press("confirm", in: sheet)
            pumpUntil { !editor.busy && editor.repairReceipt != nil }
            for receipt in [
                text("backupReceipt", ["fixture-protected-backup"]), text("wholeSetRestore"),
                localization.localized("host.save.warning.maintenance"), localization.localized("host.save.warning.providerName")
            ] {
                pumpUntil { namedNativeControl(sheet, role: "AXStaticText", name: receipt) != nil }
            }
            let sent = Array(commands(at: commandLog).dropFirst(before))
            let route = sent.compactMap { $0["command"] as? String }
            if route != ["save_editor_preview_recovery", "save_editor_preview_recovery", "save_editor_confirm_recovery",
                         "save_editor_preview_recovery", "save_editor_confirm_recovery"] {
                fail("recovery called the wrong backend entry points: \(route)")
            }
            guard let request = sent.first?["params"] as? [String: Any],
                  let requestedSource = request["source"] as? [String: String],
                  let requestedTarget = request["target"] as? [String: String],
                  request["snapshotId"] as? String == "fixture-recovery",
                  requestedSource["relativePath"] == "Profile2_Temp.sav",
                  requestedTarget["relativePath"] == "Profile9.sav",
                  let failed = sent[2]["params"] as? [String: Any],
                  let succeeded = sent[4]["params"] as? [String: Any],
                  Set(succeeded.keys) == ["confirmationId", "language"],
                  failed["confirmationId"] as? String != succeeded["confirmationId"] as? String else {
                fail("recovery did not pin both identities then confirm only the fresh preview")
            }
            let done = localization.localized("host.done")
            guard namedNativeControl(sheet, role: "AXButton", name: done)?.press() == true else {
                fail("could not dismiss the verified recovery receipt")
            }
            pumpUntil(nativeEvents: true) { repairWindow.attachedSheet == nil && !editor.busy }
            repairWindow.performClose(nil)
        }

        session.stop()
        pump(0.10)
        recordPhase("unconfirmed recovery survives closing its tool and worker")
        do {
            let recoverySession = TrainerBackendSession(client: BackendClient(
                process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
            let context = TrainerGameContext<Hades2GameModule>(
                session: recoverySession, backendScriptURL: worker,
                logSink: TrainerLogSink(url: workerStem.appendingPathExtension("recovery.log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
                makeModel: { Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults()) }
            )
            let outcomePath = workerStem.appendingPathExtension("repair-outcome")
            func text(_ key: String, _ arguments: [String] = []) -> String {
                localization.string("hades2.saveEditor.recovery." + key, arguments: arguments)
            }
            func press(_ label: String, in view: NSView) {
                pumpUntil { namedNativeControl(view, role: "AXButton", name: label)?.enabled == true }
                guard namedNativeControl(view, role: "AXButton", name: label)?.press() == true else {
                    fail("could not press " + label)
                }
            }
            func editorWindow(_ id: String) -> (Hades2SaveEditorModel, NSWindow) {
                let editor = context.model.makeSaveEditorModel(snapshotID: "fixture-recovery")
                let window = toolWindows.open(id: id, title: id, localization: localization, theme: .standard) {
                    Hades2SaveEditorView.windowContent(editor)
                }
                pumpUntil { !editor.busy && editor.sourceFiles.count == 2 }
                return (editor, window)
            }
            func present(_ window: NSWindow) -> NSView {
                press(text("title"), in: window.contentView!)
                pumpUntil(nativeEvents: true) { window.attachedSheet?.contentView != nil }
                return window.attachedSheet!.contentView!
            }
            func preview(_ editor: Hades2SaveEditorModel, sheet: NSView) {
                editor.selectRepairSource("main/Profile2_Temp.sav")
                editor.selectRepairTarget("main/Profile9.sav")
                press(text("preview"), in: sheet)
                pumpUntil { !editor.busy && editor.repairPlan != nil }
            }
            func dismiss(_ window: NSWindow, sheet: NSView) {
                recordPhase("dismiss recovery sheet in " + window.title)
                guard let presented = window.attachedSheet, presented.contentView === sheet else {
                    fail("Recovery Cancel did not belong to the active sheet")
                }
                press(localization.localized("host.cancel"), in: sheet)
                pumpUntil(nativeEvents: true) {
                    window.attachedSheet == nil && presented.sheetParent == nil && !presented.isVisible
                }
            }

            func reopen(_ window: NSWindow) -> NSView {
                // Use a new mouse event in the fixture window. The AX node can
                // outlive the preceding sheet's dismissal animation.
                guard let button = namedNativeControl(window.contentView!, role: "AXButton", name: text("title")),
                      button.enabled, window.isVisible else { fail("Recovery opener not available") }
                let center = window.convertPoint(fromScreen: NSPoint(x: button.frame.midX, y: button.frame.midY))
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let click = NSEvent.mouseEvent(with: kind, location: center, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(click, atStart: false)
                }
                pumpUntil(nativeEvents: true) { window.attachedSheet?.contentView != nil }
                return window.attachedSheet!.contentView!
            }

            func noRetry(_ editor: Hades2SaveEditorModel, sheet: NSView) {
                let before = commands(at: commandLog).count
                editor.selectRepairSource("main/Profile2_Temp.sav")
                editor.selectRepairTarget("main/Profile9.sav")
                editor.previewRepair()
                editor.confirmRepair()
                if !editor.repairUnconfirmed || editor.repairPlan != nil || editor.repairReceipt != nil
                    || editor.canPreviewRepair || commands(at: commandLog).count != before {
                    fail("unconfirmed recovery was cleared or could send another write")
                }
                for key in ["preview", "confirm", "verified"] {
                    if namedNativeControl(sheet, role: "AXButton", name: text(key))?.enabled == true
                        || namedNativeControl(sheet, role: "AXStaticText", name: text(key)) != nil {
                        fail("unconfirmed recovery offered " + key)
                    }
                }
            }

            for outcome in ["malformed", "explicit", "lost"] {
                recordPhase("unconfirmed " + outcome)
                let earlier: (Hades2SaveEditorModel, NSWindow)?
                if outcome == "malformed" {
                    let (older, olderWindow) = editorWindow("earlier-recovery-preview")
                    older.beginRepair()
                    older.selectRepairSource("main/Profile2_Temp.sav")
                    older.selectRepairTarget("main/Profile9.sav")
                    older.previewRepair()
                    pumpUntil { !older.busy && older.repairPlan != nil }
                    earlier = (older, olderWindow)
                } else {
                    earlier = nil
                }
                let (editor, window) = editorWindow("recovery-" + outcome)
                let initial = present(window)
                preview(editor, sheet: initial)
                let lifecycle = recoverySession.lifecycleID
                try outcome.write(to: outcomePath, atomically: true, encoding: .utf8)
                press(text("confirm"), in: initial)
                pumpUntil { !editor.busy && editor.repairUnconfirmed }
                if outcome == "lost" {
                    pumpUntil(timeout: 4.0) {
                        recoverySession.lifecycleID != lifecycle && recoverySession.currentStatus.backendAvailable
                            && !recoverySession.currentStatus.busy
                    }
                }
                dismiss(window, sheet: initial)
                let sameEditor = reopen(window)
                noRetry(editor, sheet: sameEditor)
                dismiss(window, sheet: sameEditor)
                window.performClose(nil)
                pumpUntil { !window.isVisible }

                let (reopened, reopenedWindow) = editorWindow("recovery-" + outcome + "-reopened")
                if !reopened.repairUnconfirmed || (outcome == "lost" && !reopened.repairTargets.isEmpty) {
                    fail("fresh editor lost the unconfirmed outcome after " + outcome)
                }
                let latest = present(reopenedWindow)
                noRetry(reopened, sheet: latest)
                for evidence in [text("unconfirmed"), text("targetLine", ["main/Profile9.sav"]),
                                 text("expectedDigest", [String(repeating: "a", count: 64)])] {
                    pumpUntil { namedNativeControl(latest, role: "AXStaticText", name: evidence) != nil }
                }
                press(text("acknowledgeReview"), in: latest)
                pumpUntil { !reopened.busy && !reopened.repairUnconfirmed }
                if reopened.repairReceipt != nil || reopened.repairPlan != nil || reopened.canPreviewRepair
                    || !reopened.repairSourceID.isEmpty || !reopened.repairTargetID.isEmpty {
                    fail("manual check claimed verification or reused a past selection")
                }
                if let (older, olderWindow) = earlier {
                    let before = commands(at: commandLog).count
                    older.confirmRepair()
                    if older.repairUnconfirmed || older.repairPlan != nil || older.busy
                        || commands(at: commandLog).count != before {
                        fail("manual review re-enabled another window's earlier confirmation")
                    }
                    olderWindow.performClose(nil)
                    pumpUntil { !olderWindow.isVisible }
                }
                if outcome != "lost" {
                    preview(reopened, sheet: latest)
                }
                dismiss(reopenedWindow, sheet: latest)
                reopenedWindow.performClose(nil)
                pumpUntil { !reopenedWindow.isVisible }
            }
            recoverySession.stop()
        }

        recordPhase("app quit draft preflight")
        do {
            let quitSession = TrainerBackendSession(client: BackendClient(
                process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
            let context = TrainerGameContext<Hades2GameModule>(
                session: quitSession, backendScriptURL: worker,
                logSink: TrainerLogSink(url: workerStem.appendingPathExtension("quit.log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
                makeModel: { Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults()) }
            )
            let quitLocalization = TrainerLocalizationStore(defaults: defaults)
            let coordinator = TrainerApplicationCoordinator(
                contexts: [AnyTrainerGameContext(context)], localization: quitLocalization)

            let delegate = AppDelegate()
            delegate.application = coordinator
            guard let quitApp = NSApp as? QuitProbeApp else { fail("application is not the quit probe") }
            quitApp.quitDelegate = delegate
            let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 350),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            main.delegate = delegate
            main.isReleasedWhenClosed = false
            main.makeKeyAndOrderFront(nil)

            func open(_ id: String) -> (Hades2SaveEditorModel, NSWindow) {
                let editor = Hades2SaveEditorModel(session: quitSession)
                let window = context.toolWindows.open(id: id, title: id, localization: quitLocalization, theme: .standard) {
                    Hades2SaveEditorView.windowContent(editor)
                }
                pumpUntil { editor.documentCurrent && !editor.busy && !editor.querying && !editor.items.isEmpty }
                editor.retainTextDraft("unfinished " + id, for: editor.items[0])
                return (editor, window)
            }
            let (first, firstWindow) = open("quit-1")
            let (second, secondWindow) = open("quit-2")
            var ordinaryToolClosed = false
            let ordinary = context.toolWindows.open(id: "quit-3", title: "Other tool", localization: quitLocalization, theme: .standard) {
                TrainerToolWindowContent(onClose: { ordinaryToolClosed = true }) { Text("Other tool") }
            }
            let lifecycle = quitSession.lifecycleID
            func stillRunning() {
                if !quitSession.isStarted || quitSession.lifecycleID != lifecycle
                    || coordinator.terminationRequested || !context.toolWindows.interactionEnabled
                    || !firstWindow.isVisible || !secondWindow.isVisible || !ordinary.isVisible || ordinaryToolClosed
                    || first.textDrafts.values.first != "unfinished quit-1"
                    || second.textDrafts.values.first != "unfinished quit-2" {
                    fail("quit affected a tool, draft or backend before every window accepted")
                }
            }
            func choose(_ key: String, in window: NSWindow) {
                func button(in view: NSView, title: String) -> NSButton? {
                    if let button = view as? NSButton, button.title == title { return button }
                    return view.subviews.lazy.compactMap { button(in: $0, title: title) }.first
                }
                let label = quitLocalization.string(key)
                pumpUntil { window.attachedSheet?.contentView.flatMap { button(in: $0, title: label) } != nil }
                guard let sheet = window.attachedSheet, let content = sheet.contentView,
                      let choice = button(in: content, title: label) else { fail("quit decision not shown") }
                choice.performClick(nil)
                pumpUntil { sheet.sheetParent == nil }
            }
            let discard = "host.saveEditor.discardPrompt.discard"
            let keep = "host.saveEditor.discardPrompt.keep"

            // The red button enters AppKit's terminate delegate; approving one
            // window is not permission to close it before its sibling decides.
            main.performClose(nil)
            stillRunning()
            choose(discard, in: firstWindow)
            stillRunning()
            choose(keep, in: secondWindow)
            pumpUntil { quitApp.replies == [false] }
            stillRunning()
            if !main.isVisible { fail("cancelled quit closed the main window") }

            let inventoryBefore = commands(at: commandLog).count
            first.refreshFiles()
            pumpUntil { !first.busy && commands(at: commandLog).count > inventoryBefore }
            stillRunning()

            // A second Quit must re-ask the first window, while an already
            // visible independent close prompt is reused without closing early.
            firstWindow.performClose(nil)
            pumpUntil { firstWindow.attachedSheet != nil }
            let existingPrompt = firstWindow.attachedSheet
            quitApp.terminate(nil)
            quitApp.terminate(nil)
            stillRunning()
            if firstWindow.attachedSheet !== existingPrompt || secondWindow.attachedSheet != nil {
                fail("repeated quit duplicated or skipped the current decision")
            }
            choose(discard, in: firstWindow)
            stillRunning()
            pumpUntil { second.pendingExit == .close && secondWindow.attachedSheet != nil }
            recordPhase("refresh approvals after native draft and new window")
            let (third, thirdWindow) = open("quit-4")
            firstWindow.makeKeyAndOrderFront(nil)
            guard let entry = first.items.first, let view = firstWindow.contentView,
                  let field = fields(view).first(where: { $0.accessibilityLabel() == entry.displayName && $0.isEditable }),
                  firstWindow.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                fail("could not edit the approved window while its sibling asks for approval")
            }
            editor.selectAll(nil)
            editor.insertText("1007", replacementRange: editor.selectedRange())
            pumpUntil { first.textDrafts[entry.id] == "1007" }
            if first.pendingCount != 0 || first.pendingExit != nil || quitApp.replies != [false] {
                fail("replacement input was not an unstaged draft under the earlier approval")
            }
            choose(discard, in: secondWindow)
            pumpUntil { quitApp.replies.count == 2 || first.pendingExit == .close }
            if quitApp.replies != [false] || coordinator.terminationRequested || !quitSession.isStarted
                || first.textDrafts[entry.id] != "1007" || second.pendingExit != nil {
                fail("quit discarded new native input or repeated an unchanged approval")
            }
            choose(discard, in: firstWindow)
            pumpUntil { quitApp.replies.count == 2 || third.pendingExit == .close }
            if quitApp.replies != [false] || coordinator.terminationRequested || !quitSession.isStarted
                || second.pendingExit != nil || first.pendingExit != nil || third.textDrafts.values.first != "unfinished quit-4" {
                fail("quit skipped the newly opened document or repeated an unchanged approval")
            }
            choose(discard, in: thirdWindow)
            pumpUntil { quitApp.replies == [false, true] && !quitSession.isStarted }
            if first.workspaceID != nil || second.workspaceID != nil || third.workspaceID != nil
                || !ordinaryToolClosed || ordinary.isVisible {
                fail("unanimous quit did not close the tools after shutdown")
            }
            main.close()
        }

        recordPhase("complete")
        print("hades2_save_editor_frontend_ok")
    }
}
'''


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
