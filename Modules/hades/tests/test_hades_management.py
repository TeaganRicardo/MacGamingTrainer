"""Hades feature-profile persistence, native reconciliation and diagnostic truth."""

from contextlib import ExitStack
from dataclasses import replace
import json
import logging
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.adapter import AdapterError, GameAdapterContext
from core.module_manifest import SaveRootSpec
from core.protocol import JsonlRequestRouter
from games.hades import config as hades_config
from games.hades.adapter import HadesAdapter
from games.hades.client import HadesRuntimeClient
from games.hades.cheats import to_runtime_features
from games.hades.preferences import HadesPreferenceStore
from games.hades.profiles import HadesProfileStore
from games.hades.recovery import HadesRecoveryJournal
from games.hades.schema import DEFAULT_FEATURES, DEFAULT_PREFERENCES, PREFERENCE_SCHEMA_VERSION


def patched_environment(root, *, installed=True, lldb_ok=True, python_ok=True, rosetta_ok=True, mailbox_ok=True,
                        build_mismatch=False):
    stack = ExitStack()
    fake_app = root / 'Hades/Game.macOS.app'
    fake_exe = fake_app / 'Contents/MacOS/Game.macOS'
    fake_saves = root / 'Saves'
    if installed:
        fake_saves.mkdir(parents=True, exist_ok=True)
        (fake_saves / 'Profile1.sav').write_bytes(b'stub')
    install_report = {
        'gameApp': fake_app,
        'executable': fake_exe,
        'manifestPath': root / 'appmanifest_1145360.acf',
        'installed': installed,
        'version': hades_config.SUPPORTED_BUILD['contentBuildInfo'] if installed else '',
        'steamBuild': hades_config.SUPPORTED_BUILD['steamBuildID'] if installed else '',
        'uuid': hades_config.SUPPORTED_BUILD['uuid'] if installed else None,
        'compatible': installed and not build_mismatch,
        'warnings': ['uuid_mismatch'] if build_mismatch else [] if installed else ['not_installed'],
        'releaseMetadataWarnings': [],
    }
    stack.enter_context(patch.object(hades_config, 'inspect_install', return_value=install_report))
    stack.enter_context(patch.object(hades_config, 'probe_lldb', return_value=(lldb_ok, '/usr/bin/lldb' if lldb_ok else 'missing')))
    stack.enter_context(patch.object(hades_config, 'probe_lldb_python', return_value=(python_ok, "<class 'lldb.SBDebugger'>" if python_ok else 'missing')))
    stack.enter_context(patch.object(hades_config, 'probe_rosetta', return_value=(rosetta_ok, 'x86_64')))
    stack.enter_context(patch.object(hades_config, 'probe_native_mailbox', return_value=(mailbox_ok, 'lldb', 'lldb · DEADBEEF' if mailbox_ok else 'missing')))
    return stack


def failed_check_ids(report):
    return {
        check['id'] for check in report['checks']
        if check.get('status', 'passed' if check['ok'] else 'failed') == 'failed'
    }


class Runtime:
    def __init__(self):
        self.connected = False
        self.calls = []
        self.speed = 1.0
        self.features = dict(DEFAULT_FEATURES)
        self.unknown = False

    def status(self):
        self.calls.append(('status',))
        return {'connected': self.connected, 'pid': 42 if self.connected else None,
                'heroReady': self.connected, 'status': 'ready' if self.connected else 'disconnected',
                'scene': 'run' if self.connected else 'unknown',
                'roomName': 'A_Combat01' if self.connected else None,
                'runtimeRevision': 'abc123def456' if self.connected else None,
                'target': {'heroId': 'run:hero:1'} if self.connected else None,
                'features': dict(self.features), 'health': 50, 'money': 25}

    def connect(self, pid, executable, features):
        self.calls.append(('connect', dict(features)))
        self.connected = True
        self.features = dict(features)
        return self.status()

    def command(self, command, params):
        self.calls.append((command, params))
        assert command == 'configure'
        if self.unknown:
            self.connected = False
            raise AdapterError('outcome_unknown', 'hades.error.outcomeUnknown')
        self.features = dict(params['features'])
        return self.status()

    def current_game_speed(self):
        self.calls.append(('current_game_speed',))
        return self.speed

    def set_game_speed(self, value):
        self.calls.append(('set_game_speed', value))
        self.speed = value
        return value


def rejected(code, action):
    try:
        action()
    except AdapterError as error:
        assert error.code == code, (error.code, code)
    else:
        raise AssertionError('Invalid profile operation succeeded')


with tempfile.TemporaryDirectory(prefix='mgt-hades-management-') as directory:
    root = Path(directory)
    context = GameAdapterContext.from_manifest(hades_config.MODULE_MANIFEST, home=root)
    spec = replace(context.save_management, roots=(SaveRootSpec('main', str(root / 'Saves'), ('Profile*.sav',)),))
    context = replace(context, module_protocol_version=2, save_management=spec)
    preferences = HadesPreferenceStore(root / 'hades/preferences.json')
    runtime = Runtime()
    adapter = HadesAdapter(context, runtime=runtime, preferences=preferences,
                           locate_process=lambda: (42, '/tmp/Hades/Game.macOS'))
    desired = {**DEFAULT_PREFERENCES, 'invincibility': True, 'damageMultiplier': 3, 'gameSpeed': 2}
    preferences.save(desired)
    assert adapter.dispatch('list_profiles', {}, 'list') == {'profiles': []}
    rejected('profile_invalid', lambda: adapter.dispatch('save_profile', {'name': '../escape'}, 'invalid'))
    with patch.object(adapter.profiles._store, 'list', wraps=adapter.profiles._store.list) as profile_scan:
        assert adapter.dispatch('save_profile', {'name': '  战斗  '}, 'save')['profiles'][0]['name'] == '战斗'
    assert profile_scan.call_count == 1, 'saving a Profile enumerated the directory more than once'
    assert runtime.calls == [], 'saving a preset must not enter a game/debugger'
    assert adapter.profiles.load('战斗') == desired
    assert HadesProfileStore(root / 'hades2/profiles').list() == [], 'profiles crossed the game boundary'

    adapter.dispatch('reload_preferences', {}, 'acquired')
    assert adapter.features['invincibility'] is True
    preferences.save({**desired, 'invincibility': False})
    adapter.dispatch('reload_preferences', {}, 'acquired-after-owner-update')
    adapter.dispatch('set_feature', {'feature': 'infiniteMoney', 'value': True}, 'detached-edit')
    assert preferences.load()['invincibility'] is False
    assert preferences.load()['infiniteMoney'] is True
    assert runtime.calls == [], 'ownership handoff must not attach or probe native state'

    preferences.save(DEFAULT_PREFERENCES)
    offline = adapter.dispatch('load_profile', {'name': '战斗'}, 'load-offline')
    assert not offline['connected'] and preferences.load() == desired
    assert offline['resourcesReady'] is False
    assert offline['features']['gameSpeed']['desired'] == 2
    assert offline['features']['gameSpeed']['actual'] is None and runtime.calls == []
    with patched_environment(root):
        diagnostic_reply = adapter.dispatch('diagnostics', {}, 'diagnostics')
    assert diagnostic_reply['connected'] is False and diagnostic_reply['heroReady'] is False
    report = diagnostic_reply['diagnostics']
    assert report['gameID'] == 'hades' and report['desired'] == desired
    assert report['supportedBuild'] == json.loads((context.module_dir / 'module.json').read_text())['supportedBuild']
    assert len(report['checks']) == 19 and report['total'] == 19
    assert all(not check['detail'].startswith('{') for check in report['checks']), 'raw JSON leaked into diagnostics'
    assert not next(check for check in report['checks'] if check['name'] == 'hades.diagnostics.connection')['ok']
    assert not next(check for check in report['checks'] if check['name'] == 'hades.diagnostics.hero')['ok']
    assert runtime.calls == [], 'offline diagnostics must not attach or probe native state'

    detached_checks = {check['id']: check for check in report['checks']}
    unavailable = ('connection', 'luaRevision', 'currentScene', 'hero', 'speed')
    assert all(detached_checks[key].get('status') == 'unknown' for key in unavailable), {
        key: detached_checks[key] for key in unavailable
    }
    assert failed_check_ids(report) == set()
    assert detached_checks['saves']['detail'] == str(root / 'Saves')
    linked_root = root / 'Symlinked saves'
    linked_root.symlink_to(root / 'Saves', target_is_directory=True)
    linked_spec = replace(spec, roots=(SaveRootSpec('main', str(linked_root), ('Profile*.sav',)),))
    with (
        patched_environment(root),
        patch.object(adapter, 'context', replace(context, save_management=linked_spec)),
    ):
        diagnostics = adapter.dispatch('diagnostics', {}, 'symlinked-saves')['diagnostics']
    rejected_root = next(check for check in diagnostics['checks'] if check['id'] == 'saves')
    assert not rejected_root['ok'] and rejected_root['detail'] == str(linked_root), rejected_root
    with patched_environment(root), patch.object(adapter, 'locate_process', return_value=None):
        no_process = adapter.dispatch('diagnostics', {}, 'no-running-game')['diagnostics']
    assert next(check for check in no_process['checks'] if check['id'] == 'process')['status'] == 'unknown'
    assert failed_check_ids(no_process) == set()

    # A known image with different release notes stays discoverable and gives
    # a distinct advisory. The inspection must never enter the runtime.
    fake_app = root / 'Synthetic.app'
    fake_executable = fake_app / 'Contents/MacOS/Game.macOS'
    fake_executable.parent.mkdir(parents=True)
    fake_executable.write_bytes(b'fixture image')
    with (
        patch.object(hades_config, 'resolve_game_install', return_value=(fake_app, fake_executable, root / 'manifest')),
        patch.object(hades_config, 'read_build_version', return_value='other release metadata'),
        patch.object(hades_config, '_read_acf', return_value={'buildid': 'another-release'}),
        patch.object(hades_config, 'executable_uuid', return_value=hades_config.SUPPORTED_BUILD['uuid']),
        patch.object(adapter, 'locate_process', return_value=(42, str(fake_executable))),
    ):
        state = adapter.dispatch('status', {}, 'metadata-advisory')
    assert state['status'] == 'disconnected' and len(state['releaseMetadataWarnings']) == 2
    assert runtime.calls == []

    adapter.dispatch('connect', {}, 'connect')
    assert runtime.features == to_runtime_features(desired, DEFAULT_FEATURES)
    assert runtime.speed == 2 and preferences.load() == desired
    reset = {**DEFAULT_PREFERENCES, 'damageMultiplier': 1.5, 'gameSpeed': 0.5}
    adapter.profiles.save('恢复', reset)
    state = adapter.dispatch('load_profile', {'name': '恢复'}, 'load-connected')
    assert runtime.features['damageMultiplier'] == 1.5 and not runtime.features['invincibility']
    assert runtime.speed == 0.5 and preferences.load() == reset
    assert state['health'] == 50 and state['money'] == 25, 'preset replay changed a one-shot value'
    assert state['features']['gameSpeed']['actual'] == 0.5
    assert [call[0] for call in runtime.calls if len(call) > 1 and call[0] == 'configure'] == ['configure']
    with patched_environment(root):
        report = adapter.dispatch('diagnostics', {}, 'diagnostics-connected')['diagnostics']
    assert len(report['checks']) == 19 and report['passed'] == 19 and report['total'] == 19
    assert all(check['ok'] for check in report['checks']), [c for c in report['checks'] if not c['ok']]
    assert report['desired'] == reset and report['state']['target']['heroId'] == 'run:hero:1'
    speed_fault = AdapterError('time_warp_set_failed', 'host.timeWarp.error.setFailed', arguments=[-7])
    with patch.object(runtime, 'set_game_speed', side_effect=speed_fault):
        rejected('time_warp_set_failed',
                 lambda: adapter.dispatch('set_feature', {'feature': 'gameSpeed', 'value': 2}, 'speed-refusal'))
    with patched_environment(root, build_mismatch=True):
        faulty = adapter.dispatch('diagnostics', {}, 'diagnostics-speed-fault')['diagnostics']
    faulty_checks = {check['id']: check for check in faulty['checks']}
    assert faulty_checks['gameBuild']['detail'] == 'hades.diagnostics.detail.gameBuildMismatch'
    assert faulty_checks['speed']['detail'] == 'host.timeWarp.error.setFailed'
    assert failed_check_ids(faulty) == {'gameBuild', 'speed'}
    adapter.dispatch('load_profile', {'name': '恢复'}, 'restore-before-next-case')
    # Failing install/environment probes & unreadable preferences stay safe and structured.
    preferences.path.write_text('{corrupt-json')
    try:
        with patched_environment(root / 'missing-env', installed=False, lldb_ok=False, python_ok=False, rosetta_ok=False, mailbox_ok=False):
            corrupt_diag = adapter.dispatch('diagnostics', {}, 'diagnostics-failing')['diagnostics']
        corrupt_by_id = {c['id']: c for c in corrupt_diag['checks']}
        assert corrupt_diag['desired'] is None
        assert corrupt_by_id['install']['ok'] is False and corrupt_by_id['install']['detail'] == 'hades.diagnostics.detail.notInstalled'
        assert corrupt_by_id['lldb']['ok'] is False and corrupt_by_id['preferences']['ok'] is False
    finally:
        preferences.save(reset)

    calls = list(runtime.calls)
    with patch.object(preferences, 'save', side_effect=AdapterError('preferences_failed', 'hades.error.preferencesFailed')):
        rejected('preferences_failed', lambda: adapter.dispatch('load_profile', {'name': '战斗'}, 'write-fails'))
    assert runtime.calls == calls, 'failed durable write still changed the runtime'

    with patch.object(runtime, 'current_game_speed', side_effect=AdapterError(
            'time_warp_verify_failed', 'host.timeWarp.error.verifyFailed')):
        rejected('time_warp_verify_failed', lambda: adapter.dispatch('load_profile', {'name': '战斗'}, 'speed-fails'))
    assert preferences.load() == desired and adapter._game_speed_error is not None
    assert adapter.connected, 'known speed failure incorrectly discarded the healthy runtime connection'

    runtime.unknown = True
    rejected('outcome_unknown', lambda: adapter.dispatch('load_profile', {'name': '战斗'}, 'unknown'))
    assert not adapter.connected and preferences.load() == desired
    assert runtime.calls[-1][0] == 'configure', 'unknown configure continued into another native operation'
    calls = list(runtime.calls)
    adapter.dispatch('list_profiles', {}, 'after-unknown')
    assert runtime.calls == calls, 'profile listing replayed uncertain native work'
    runtime.unknown = False
    adapter.dispatch('connect', {}, 'explicit-reconnect')
    assert runtime.features['invincibility'] and runtime.speed == 2

    path = adapter.profiles.path('战斗')
    document = json.loads(path.read_text())
    assert document['schemaVersion'] == PREFERENCE_SCHEMA_VERSION, 'a Profile must identify the current feature set'
    schema_one_set = {
        {'infiniteHealth': 'fullHealth', 'infiniteMoney': 'moneyNoDecrease',
         'infiniteRerolls': 'rerollsNoDecrease', 'forceEnableRerolls': 'forceRerolls'}.get(key, key): value
        for key, value in document['features'].items()
        if key not in {'boonForceLegendary', 'boonForceDuo', 'fishingChance', 'chaosGateChance',
                       'healthLock', 'moneyLock', 'rerollsLock',
                       'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                       'moneyMultiplier', 'resourceMultiplier', 'resourceLocks', 'dodgeBonus', 'dashIntervalMultiplier',
                        'criticalBonus', 'enemyProjectileSpeedMultiplier', 'enemyHealthMultiplier',
                        'attackHitboxMultiplier', 'specialHitboxMultiplier', 'castDurationMultiplier'}
    }
    path.write_text(json.dumps({**document, 'schemaVersion': 1, 'features': schema_one_set}))
    assert adapter.profiles.load('战斗') == document['features'], 'a schema-1 Profile did not migrate'
    schema_two_set = {
        {'infiniteHealth': 'fullHealth', 'infiniteMoney': 'moneyNoDecrease',
         'infiniteRerolls': 'rerollsNoDecrease', 'forceEnableRerolls': 'forceRerolls'}.get(key, key): value
        for key, value in document['features'].items()
        if key not in {'boonForceLegendary', 'boonForceDuo', 'fishingChance', 'chaosGateChance',
                       'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                       'moneyMultiplier', 'resourceMultiplier', 'resourceLocks', 'dodgeBonus', 'dashIntervalMultiplier',
                        'criticalBonus', 'enemyProjectileSpeedMultiplier', 'enemyHealthMultiplier',
                        'attackHitboxMultiplier', 'specialHitboxMultiplier', 'castDurationMultiplier'}
    }
    path.write_text(json.dumps({
        **document,
        'schemaVersion': 2,
        'features': schema_two_set,
        'shortcuts': {'_layoutVersion': 1, 'fullHealth': {'keyCode': 21, 'modifiers': 6144, 'keyLabel': '4'}},
    }))
    migrated_record = adapter.profiles.load_record('战斗')
    assert migrated_record['features'] == document['features'], 'a schema-2 Profile did not migrate'
    assert migrated_record['shortcuts']['infiniteHealth'] == {'keyCode': 21, 'modifiers': 6144, 'keyLabel': '4'}
    assert 'fullHealth' not in migrated_record['shortcuts']
    schema_three_set = {
        key: value for key, value in document['features'].items()
        if key not in {'boonForceLegendary', 'boonForceDuo', 'fishingChance', 'chaosGateChance',
                       'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                       'moneyMultiplier', 'resourceMultiplier', 'resourceLocks', 'dodgeBonus', 'dashIntervalMultiplier',
                        'criticalBonus', 'enemyProjectileSpeedMultiplier', 'enemyHealthMultiplier',
                        'attackHitboxMultiplier', 'specialHitboxMultiplier', 'castDurationMultiplier'}
    }
    path.write_text(json.dumps({**document, 'schemaVersion': 3, 'features': schema_three_set}))
    assert adapter.profiles.load('战斗') == document['features'], 'a schema-3 Profile did not migrate'
    schema_four_set = {
        key: value for key, value in document['features'].items()
        if key not in {'fishingChance', 'chaosGateChance',
                       'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                       'moneyMultiplier', 'resourceMultiplier', 'resourceLocks', 'dodgeBonus', 'dashIntervalMultiplier',
                        'criticalBonus', 'enemyProjectileSpeedMultiplier', 'enemyHealthMultiplier',
                        'attackHitboxMultiplier', 'specialHitboxMultiplier', 'castDurationMultiplier'}
    }
    path.write_text(json.dumps({**document, 'schemaVersion': 4, 'features': schema_four_set}))
    assert adapter.profiles.load('战斗') == document['features'], 'a schema-4 Profile did not migrate'
    schema_five_set = {
        key: value for key, value in document['features'].items()
        if key not in {'autoFishing', 'freezeTightDeadline', 'moneyMultiplierEnabled', 'resourceMultiplierEnabled',
                       'moneyMultiplier', 'resourceMultiplier', 'resourceLocks', 'dodgeBonus', 'dashIntervalMultiplier',
                        'criticalBonus', 'enemyProjectileSpeedMultiplier', 'enemyHealthMultiplier',
                        'attackHitboxMultiplier', 'specialHitboxMultiplier', 'castDurationMultiplier'}
    }
    path.write_text(json.dumps({**document, 'schemaVersion': 5, 'features': schema_five_set}))
    assert adapter.profiles.load('战斗') == document['features'], 'a schema-5 Profile did not migrate'
    for key, value in [('gameID', 'hades2'), ('schemaVersion', 0), ('schemaVersion', True),
                       ('features', {'health': 100}), ('features', schema_one_set), ('features', schema_two_set),
                       ('features', schema_three_set), ('features', schema_four_set), ('features', schema_five_set)]:
        malformed = {**document, key: value}
        path.write_text(json.dumps(malformed))
        rejected('profile_read_failed', lambda: adapter.profiles.load('战斗'))
        assert json.loads(path.read_text()) == malformed, 'reading modified an invalid profile'
    # A newer Profile stays visible and can be managed by its stored identity.
    newer = json.dumps({**document, 'schemaVersion': PREFERENCE_SCHEMA_VERSION + 1, 'features': {'futureFeature': True}})
    path.write_text(newer)
    try:
        adapter.dispatch('load_profile', {'name': '战斗'}, 'load-newer')
    except AdapterError as error:
        assert (error.code, error.presentation) == ('profile_unsupported_schema', 'hades.error.profileNewerFormat')
    else:
        raise AssertionError('a Profile from a newer Trainer was loaded')
    rejected('profile_unsupported_schema', lambda: adapter.dispatch('save_profile', {'name': '战斗'}, 'replace-newer'))
    logging.disable(logging.CRITICAL)
    try:
        listed = adapter.dispatch('list_profiles', {}, 'list-with-newer')['profiles']
    finally:
        logging.disable(logging.NOTSET)
    assert [row['name'] for row in listed] == ['恢复', '战斗'], listed
    assert listed[1]['newerSchemaVersion'] == str(PREFERENCE_SCHEMA_VERSION + 1)
    assert 'shortcuts' not in listed[1]
    assert path.read_text() == newer, 'a Profile from a newer Trainer was modified'
    path.write_text(json.dumps(document))
    # A truncated Profile is skipped:
    # it neither hides the others nor fails a save/delete that completed.
    damaged = adapter.profiles.root / ('0' * 64 + '.json')
    damaged.write_text('{"schemaVersion": 1, "gameID": "hades"')
    logging.disable(logging.CRITICAL)
    try:
        listed = adapter.dispatch('list_profiles', {}, 'list-with-damaged')['profiles']
        assert sorted(row['name'] for row in listed) == ['恢复', '战斗'], listed
        saved = adapter.dispatch('save_profile', {'name': '第三'}, 'save-with-damaged')['profiles']
        assert '第三' in [row['name'] for row in saved]
        adapter.dispatch('delete_profile', {'name': '第三'}, 'delete-with-damaged')
    finally:
        logging.disable(logging.NOTSET)
    assert damaged.read_text() == '{"schemaVersion": 1, "gameID": "hades"', 'listing modified a damaged profile'
    damaged.unlink()
    with patch.object(adapter.profiles._store, 'list', wraps=adapter.profiles._store.list) as profile_scan:
        deleted = adapter.dispatch('delete_profile', {'name': '恢复'}, 'delete')
    assert profile_scan.call_count == 1, 'deleting a Profile enumerated the directory more than once'
    assert [row['name'] for row in deleted['profiles']] == ['战斗']
    assert [row['name'] for row in adapter.dispatch('list_profiles', {}, 'list-final')['profiles']] == ['战斗']

# Use the real client and journal: an unknown receipt drops live connection
# before the Host asks for read-only observation, even though the process lives.
class ObservationSidecar:
    terminal = False
    started = True

    def __init__(self):
        self.calls = []

    def close(self):
        self.started = False

    def request(self, method, params, **_options):
        self.calls.append(method)
        if method == 'disconnect':
            return {'result': {'connected': False, 'gameSpeed': 1.0}}
        if method in ('configure', 'set_value'):
            return {
                'error': {'code': 'outcome_unknown', 'presentation': 'hades.error.outcomeUnknown'},
                'state': {'tainted': True},
            }
        if method not in ('connect', 'time_warp.current_speed', 'time_warp.set_speed'):
            raise AssertionError('Observation unexpectedly contacted the sidecar: ' + method)
        return {'result': {
            'connected': True, 'pid': params.get('pid', 42), 'heroReady': True, 'health': 77,
            'resourcesReady': True, 'resources': {'Gems': 5}, 'target': {'heroId': 'fixture:1'},
            'scene': 'run', 'roomName': 'A_Combat01', 'runtimeRevision': 'live-revision',
            'gameSpeed': params.get('value', 1.0), 'features': {},
        }}


with tempfile.TemporaryDirectory(prefix='mgt-hades-observation-') as directory:
    root = Path(directory)
    pending = HadesRecoveryJournal(root / 'runtime-request.json')
    preferences = HadesPreferenceStore(root / 'preferences.json')
    sidecar = ObservationSidecar()
    active = (42, 'birth-A')
    image = root / 'synthetic-game'
    image.touch()
    runtime = HadesRuntimeClient(sidecar, recovery=pending, identity=lambda _: active[1])
    adapter = HadesAdapter(context, runtime=runtime, preferences=preferences,
                           locate_process=lambda: (active[0], str(image)))
    with patched_environment(root):
        offline = adapter.dispatch('observe_status', {}, 'initial')
        assert not offline['connected'] and 'lastRuntimeObservation' not in offline and sidecar.calls == []
        assert adapter.dispatch('connect', {}, 'connected')['health'] == 77
        # RG-25 and RG-24 together: replay dies after the selected Profile is
        # saved. The error delivers its shortcuts once, without regaining authority.
        router = JsonlRequestRouter(adapter, save_data_root=root / 'save-data', target_running_probe=lambda: False)
        shortcuts = {
            '_layoutVersion': 1,
            'invincibility': {'keyCode': 99, 'keyLabel': 'F3', 'modifiers': 4352},
        }
        desired = {**DEFAULT_PREFERENCES, 'infiniteMoney': True}
        adapter.profiles.save('Interrupted', desired, shortcuts)
        calls_before_replay = list(sidecar.calls)
        request = {'id': 'failed-profile-replay', 'command': 'load_profile', 'params': {'name': 'Interrupted'}}
        with patch('core.protocol.logging.exception'):
            failed = router.handle(request)
        assert not failed['ok'] and failed['error']['code'] == 'outcome_unknown'
        assert not failed['state']['connected'] and not failed['state']['heroReady']
        assert failed['state']['recovery']['outcome'] == 'unknown'
        assert failed['state']['status'] == 'restart_required' and failed['state']['shortcuts'] == shortcuts
        assert failed['state']['features']['gameSpeed']['actual'] is None and preferences.load() == desired
        assert not adapter.connected and pending.describe()['method'] == 'configure'
        assert sidecar.calls == [*calls_before_replay, 'configure']
        assert router.handle(request) == failed, 'same request must return its receipt without replay'
        assert sidecar.calls == [*calls_before_replay, 'configure']
        calls = list(sidecar.calls)
        before = pending.path.read_bytes()
        frozen = adapter.dispatch('observe_status', {}, 'observe')
        assert not frozen['connected'] and not frozen['heroReady'] and frozen['status'] == 'restart_required'
        assert frozen['features']['gameSpeed']['actual'] is None
        snapshot = frozen['lastRuntimeObservation']
        assert snapshot['health'] == 77 and snapshot['resources'] == {'Gems': 5}
        assert snapshot['target'] == {'heroId': 'fixture:1'}
        assert frozen['recovery']['outcome'] == 'unknown' and 'diagnostics' not in frozen
        assert 'shortcuts' not in frozen, 'an unrelated Refresh re-applied the profile shortcuts'

        # The outer guard must cover the detached observation too: preferences
        # are already saved if the local install inspection fails.
        offline_shortcuts = {'_layoutVersion': 1, 'invincibility': {'keyCode': 118, 'keyLabel': 'F4', 'modifiers': 4352}}
        adapter.profiles.save('Local', DEFAULT_PREFERENCES, offline_shortcuts)
        with (
            patch.object(hades_config, 'inspect_install', side_effect=OSError('fixture inspection failed')),
            patch('core.protocol.logging.exception'),
        ):
            local_failure = router.handle({'id': 'failed-local-profile', 'command': 'load_profile', 'params': {'name': 'Local'}})
        assert not local_failure['ok'] and local_failure['state']['shortcuts'] == offline_shortcuts
        assert not local_failure['state']['connected'] and preferences.load() == DEFAULT_PREFERENCES
        assert sidecar.calls == calls and pending.path.read_bytes() == before

        # Observe first, then use every command that accepts detached durable intent.
        # Each edit must carry the same frozen values, not blank the display until Refresh.
        adapter.profiles.save('Pending', {**DEFAULT_PREFERENCES, 'gameSpeed': 2.0})
        changes = (
            ('set_feature', {'feature': 'invincibility', 'value': True}, 'invincibility', True),
            ('set_feature', {'feature': 'gameSpeed', 'value': 2.5}, 'gameSpeed', 2.5),
            ('set_boon_rarity', {'target': 'Rare', 'forceLegendary': True, 'forceDuo': False}, 'boonRarityTarget', 'Rare'),
            ('set_fishing_chance', {'chance': 35}, 'fishingChance', 35),
            ('set_chaos_gate_chance', {'chance': 25}, 'chaosGateChance', 25),
            ('disable_all', {}, 'invincibility', False),
            ('load_profile', {'name': 'Pending'}, 'gameSpeed', 2.0),
        )
        for command, params, key, expected in changes:
            edited = adapter.dispatch(command, params, 'desired')
            assert edited.get('lastRuntimeObservation') == snapshot, f'{command} erased the last-known telemetry'
            assert not edited['connected'] and not edited['heroReady'] and not edited['resourcesReady']
            assert edited['status'] == 'restart_required' and edited['recovery'] == frozen['recovery']
            assert preferences.load()[key] == expected
            assert edited['features']['gameSpeed']['actual'] is None
            assert sidecar.calls == calls and pending.path.read_bytes() == before
        report = adapter.dispatch('observe_status', {'diagnostics': True}, 'diagnostics')['diagnostics']
        assert report['state']['lastRuntimeObservation'] == frozen['lastRuntimeObservation']
        checks = {check['id']: check for check in report['checks']}
        assert len(checks) == 19 and not checks['connection']['ok'] and not checks['recovery']['ok']
        assert checks['currentScene']['status'] == 'unknown' and 'A_Combat01' in checks['currentScene']['detailArguments']
        assert checks['hero']['status'] == 'unknown' and checks['hero']['detailArguments'] == ['fixture:1']
        rejected('not_connected', lambda: adapter.dispatch('set_value', {
            'field': 'health', 'value': 99, 'target': {'heroId': 'fixture:1'},
        }, 'must-not-retry'))
        assert sidecar.calls == calls and pending.path.read_bytes() == before

        active = (42, None)
        unclear = adapter.dispatch('observe_status', {}, 'uncertain-birth')
        assert 'lastRuntimeObservation' not in unclear and unclear['status'] == 'restart_required'
        unclear_edit = adapter.dispatch('set_feature', {'feature': 'invincibility', 'value': True}, 'uncertain-edit')
        assert 'lastRuntimeObservation' not in unclear_edit and unclear_edit['status'] == 'restart_required'
        # PID equality is insufficient, and neither operation retires the recovery file.
        for active in ((42, 'birth-B'), (43, 'birth-C')):
            replacement = adapter.dispatch('observe_status', {}, 'replacement')
            assert replacement['recovery'] is None and 'lastRuntimeObservation' not in replacement
            replacement_edit = adapter.dispatch('set_feature', {'feature': 'invincibility', 'value': True}, 'replacement-edit')
            assert replacement_edit['recovery'] is None and 'lastRuntimeObservation' not in replacement_edit
            assert not replacement['connected'] and sidecar.calls == calls and pending.path.read_bytes() == before

        # A proved new lifetime may apply durable intent on explicit attach.
        resumed = adapter.dispatch('connect', {}, 'replacement-connect')
        assert resumed['connected'] and resumed['pid'] == 43
        assert sidecar.calls[len(calls):] == ['connect', 'time_warp.current_speed', 'time_warp.set_speed']
        assert resumed['features']['gameSpeed']['actual'] == 2.0
        assert not pending.path.is_file()


# Unlike a confirmed reset, an old non-default speed is never evidence about
# a new birth, even when the OS has reused its PID.
with tempfile.TemporaryDirectory(prefix='mgt-hades-speed-observation-') as directory:
    root = Path(directory)
    pending = HadesRecoveryJournal(root / 'runtime-request.json')
    preferences = HadesPreferenceStore(root / 'preferences.json')
    preferences.save({**DEFAULT_PREFERENCES, 'gameSpeed': 2.25})
    sidecar = ObservationSidecar()
    birth = 'speed-A'
    image = root / 'synthetic-game'
    image.touch()
    runtime = HadesRuntimeClient(sidecar, recovery=pending, identity=lambda _: birth)
    adapter = HadesAdapter(context, runtime=runtime, preferences=preferences,
                           locate_process=lambda: (42, str(image)))
    with patched_environment(root):
        before = adapter.dispatch('connect', {}, 'speed-A')
        assert before['features']['gameSpeed']['actual'] == 2.25 and before['features']['gameSpeed']['active'] is True
        rejected('outcome_unknown', lambda: adapter.dispatch('set_value', {
            'field': 'health', 'value': 99, 'target': {'heroId': 'fixture:1'},
        }, 'speed-A-unknown'))
        calls = list(sidecar.calls)
        journal = pending.path.read_bytes()

        birth = 'speed-B'
        read = adapter.dispatch('observe_status', {}, 'speed-B-read')
        edited = adapter.dispatch('set_feature', {'feature': 'infiniteMoney', 'value': True}, 'speed-B-edit')
        for reply in (read, edited):
            assert not reply['connected'] and reply['recovery'] is None and 'lastRuntimeObservation' not in reply
            speed = reply['features']['gameSpeed']
            assert speed['desired'] == 2.25
            assert speed['actual'] is None and speed['active'] is None, 'new birth inherited old native speed'
        assert preferences.load()['infiniteMoney']
        # The ordinary status route is also a local read while the worker is detached.
        for projection in (adapter.dispatch('status', {}, 'detached-status'), adapter.state_for_error()):
            speed = projection['features']['gameSpeed']
            assert speed['desired'] == 2.25 and speed['actual'] is None and speed['active'] is None
        assert sidecar.calls == calls and pending.path.read_bytes() == journal

        fresh = adapter.dispatch('connect', {}, 'speed-B-connect')
        assert fresh['connected'] and fresh['pid'] == 42
        assert fresh['features']['gameSpeed']['actual'] == 2.25 and fresh['features']['gameSpeed']['active'] is True
        assert sidecar.calls[len(calls):] == ['connect', 'time_warp.current_speed', 'time_warp.set_speed']
        assert not pending.path.is_file()

        reset = adapter.dispatch('disconnect', {}, 'confirmed-reset')['features']['gameSpeed']
        assert reset['actual'] == 1.0 and reset['active'] is False
        later_edit = adapter.dispatch('set_feature', {'feature': 'infiniteMoney', 'value': False}, 'detached-edit')
        assert later_edit['features']['gameSpeed']['actual'] is None
        assert later_edit['features']['gameSpeed']['active'] is None

print('hades_management_profiles_and_diagnostics_ok')
