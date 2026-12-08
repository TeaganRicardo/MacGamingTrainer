import logging
from dataclasses import replace
import plistlib
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))

import core.protocol as protocol_module
import core.target_probe as target_probe_module
from core.adapter import GameAdapter, GameAdapterContext
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.protocol import JsonlRequestRouter
from core.save_restore import SaveRollbackError


class FakeAdapter(GameAdapter):
    def __init__(self, context):
        super().__init__(context)
        self.calls = []
        self.state = {}
    def dispatch(self, command, params, request_id):
        self.calls.append((command, params, request_id))
        return {'gameCommand': command}
    def close(self):
        pass


base = Path(tempfile.mkdtemp(prefix='mgt-save-protocol-'))
saves = base / 'saves'; saves.mkdir()
(saves / 'Profile1.sav').write_bytes(b'one')
spec = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(saves), ('*.sav',)),), provider=None,
    hot_backup=True, restore_policy='hotPreferred', staged_restore=True,
)
context = GameAdapterContext(
    game_id='fake', display_name='Fake', module_protocol_version=1,
    module_dir=base, public_metadata={
        'id':'fake','displayName':'Fake','protocolVersion':1,
        'targetApplication':{'processName':'Fake','bundleIdentifier':'com.example.fake'},
        'saveManagement':{'supported':True,'hotBackup':True,'restorePolicy':'hotPreferred','stagedRestore':True},
    },
    process_name='Fake', save_management=spec,
)
adapter = FakeAdapter(context)
router = JsonlRequestRouter(adapter, save_data_root=base/'data', target_running_probe=lambda: False)
assert adapter.save_service is router.save_service

unscoped = base / 'outside-configured-home'
unsafe_context = replace(context, game_id=str(unscoped), home=base / 'home')
try:
    JsonlRequestRouter(FakeAdapter(unsafe_context), target_running_probe=lambda: False)
except ValueError as error:
    assert 'safe path component' in str(error)
else:
    raise AssertionError('router accepted an absolute game ID as its default storage location')
assert not unscoped.exists()

backup = router.handle({'id':'b1','command':'core.save.backup','params':{'name':'First'}})
assert backup['ok'] is True
assert backup['result']['operation']['name'] == 'First'
assert len(backup['result']['snapshots']) == 1
assert adapter.calls == []
snapshot_id = backup['result']['operation']['id']

listed = router.handle({'id':'l1','command':'core.save.list','params':{}})
assert listed['ok'] is True and listed['result']['snapshots'][0]['id'] == snapshot_id
assert adapter.calls == []

# Invalid inventory rows remain actionable through the public Core Save
# protocol, not only through the snapshot store helper.
router.save_service.store._ensure_parent()
invalid_snapshot = router.save_service.store.snapshots / 'snap-bad'
invalid_snapshot.mkdir()
invalid_list = router.handle({'id':'invalid-list','command':'core.save.list','params':{}})
invalid_row = next(row for row in invalid_list['result']['snapshots'] if row['id'] == 'snap-bad')
assert invalid_row['valid'] is False
invalid_folder = router.handle({
    'id':'invalid-folder','command':'core.save.open_folder','params':{'snapshotId':'snap-bad'},
})
assert invalid_folder['ok'] is True
assert Path(invalid_folder['result']['folder']) == invalid_snapshot.resolve()
invalid_deleted = router.handle({
    'id':'invalid-delete','command':'core.save.delete','params':{'snapshotId':'snap-bad'},
})
assert invalid_deleted['ok'] is True and invalid_deleted['result']['operation']['deleted'] is True
assert not invalid_snapshot.exists()
assert all(row['id'] != 'snap-bad' for row in invalid_deleted['result']['snapshots'])

renamed = router.handle({'id':'r1','command':'core.save.rename','params':{'snapshotId':snapshot_id,'name':'Renamed'}})
assert renamed['ok'] is True and renamed['result']['operation']['name'] == 'Renamed'
assert adapter.calls == []

# A committed mutation keeps its receipt even if the following observation
# fails. Retrying the same request id delivers that receipt without re-execution.
before_committed_backup = len(router.save_service.store.list_snapshots())
real_list_state = router.save_service.list_state
def observation_unavailable():
    raise OSError('fixture observation read failed after commit')
router.save_service.list_state = observation_unavailable
logging.disable(logging.CRITICAL)
try:
    committed_request = {'id':'committed-backup','command':'core.save.backup','params':{'name':'Committed'}}
    committed = router.handle(committed_request)
    assert committed['ok'] is True
    assert committed['result']['operation']['name'] == 'Committed'
    assert committed['result']['stateRefreshFailed'] is True
    assert 'snapshots' not in committed['result']
    assert router.handle(committed_request) == committed
    folder = router.handle({'id':'folder-without-observation','command':'core.save.open_folder','params':{}})
    assert folder['ok'] is True and folder['result']['stateRefreshFailed'] is True
    assert Path(folder['result']['folder']) == router.save_service.store.snapshots.resolve()
    assert 'snapshots' not in folder['result']
finally:
    logging.disable(logging.NOTSET)
    router.save_service.list_state = real_list_state
assert len(router.save_service.store.list_snapshots()) == before_committed_backup + 1

# Invalid interrupted claims remain observable alongside the inventory and
# explicit recovery controls; observing them never changes or replays them.
unrelated = router.save_service.backup(display_name='Unrelated to interrupted restore')['id']
claim = router.save_service.store.ensure_storage_root() / '.staged-restore-applying-malformed.json'
claim.write_text('{interrupted', encoding='utf-8')
logging.disable(logging.CRITICAL)
try:
    interrupted = router.handle({'id':'invalid-claim-list','command':'core.save.list','params':{}})
    assert interrupted['ok'] is True
    assert interrupted['result']['pendingRestore'] == {'indeterminate': True, 'indeterminateCount': 1}
    assert interrupted['result']['snapshots']
    assert claim.read_text(encoding='utf-8') == '{interrupted'
    assert router.save_service.apply_staged() == {'applied': False, 'indeterminate': True}
    deleted = router.handle({'id':'invalid-claim-delete','command':'core.save.delete','params':{'snapshotId':unrelated}})
    assert deleted['ok'] is True and deleted['result']['operation']['deleted'] is True
    assert deleted['result']['pendingRestoreSnapshotIds'] == [] and claim.exists()
    cleared = router.handle({'id':'invalid-claim-clear','command':'core.save.cancel_staged','params':{}})
finally:
    logging.disable(logging.NOTSET)
assert cleared['ok'] is True and cleared['result']['operation']['cancelled'] is True
assert cleared['result']['pendingRestore'] is None and not claim.exists()

policy = router.handle({'id':'policy1','command':'core.save.set_retention','params':{'maxCount':2,'maxBytes':1048576}})
assert policy['ok'] is True and policy['result']['retention']['maxCount'] == 2
assert policy['result']['snapshots'][0]['origin'] == 'manual'
assert policy['result']['storageUsage']['snapshotBytes'] > len(b'one')
invalid_policy = router.handle({'id':'policy-bad','command':'core.save.set_retention','params':{'maxCount':0,'maxBytes':1}})
assert invalid_policy['ok'] is False

automatic = router.save_service.store.create_snapshot(router.save_service._resolve, origin='automaticPreEdit')
router.save_service.store.confirm_pre_edit(automatic['id'])
protected = router.handle({'id':'protect1','command':'core.save.protect','params':{'snapshotId':automatic['id'],'protected':True}})
assert protected['ok'] is True
assert next(row for row in protected['result']['snapshots'] if row['id'] == automatic['id'])['protected'] is True
assert protected['result']['storageUsage']['protectedCount'] == 1

folder = router.handle({'id':'f1','command':'core.save.open_folder','params':{'snapshotId':snapshot_id}})
assert folder['ok'] is True and Path(folder['result']['folder']).name == snapshot_id
assert adapter.calls == []

# Catastrophic rollback failure must expose the preserved recovery copy path
# through the Core JSONL error envelope so Host can tell the user where the
# last recoverable bytes live.
recovery_path = base / 'data/fake/saves/transactions/.rollback-preserved'
real_restore = router.save_service.restore
def fail_with_preserved_rollback(snapshot_id, preserve_current=True):
    raise SaveRollbackError('restore and rollback failed', recovery_path)
router.save_service.restore = fail_with_preserved_rollback
logging.disable(logging.CRITICAL)
try:
    rollback_failed = router.handle({
        'id':'rr1',
        'command':'core.save.restore',
        'params':{'snapshotId':snapshot_id,'preserveCurrent':True},
    })
finally:
    logging.disable(logging.NOTSET)
    router.save_service.restore = real_restore
assert rollback_failed['ok'] is False
assert rollback_failed['error'] == {
    'code':'rollback_failed',
    'presentation':'host.save.error.rollbackFailed',
    'arguments':[str(recovery_path)],
    'diagnostic':'restore and rollback failed',
    'recoveryPath':str(recovery_path),
}
assert adapter.calls == []

for missing_path in ('   ', None):
    def fail_with_blank_rollback(snapshot_id, preserve_current=True):
        raise SaveRollbackError('restore and rollback failed without path', missing_path)
    router.save_service.restore = fail_with_blank_rollback
    logging.disable(logging.CRITICAL)
    try:
        blank_rollback = router.handle({
            'id':'rr2' if missing_path == '   ' else 'rr3',
            'command':'core.save.restore',
            'params':{'snapshotId':snapshot_id,'preserveCurrent':True},
        })
    finally:
        logging.disable(logging.NOTSET)
        router.save_service.restore = real_restore
    assert blank_rollback['ok'] is False
    assert blank_rollback['error'] == {
        'code':'rollback_failed',
        'presentation':'host.save.error.restoreFailed',
        'diagnostic':'restore and rollback failed without path',
    }

# Ordinary game command routing is unchanged.
game = router.handle({'id':'g1','command':'poke','params':{'x':1}})
assert game['ok'] is True and game['result']['gameCommand'] == 'poke'
assert [call[0] for call in adapter.calls] == ['poke']

# Reserved unknown/invalid Core save requests never fall through to the game adapter
# and carry the Core Save fallback presentation key directly from Python.
logging.disable(logging.CRITICAL)
try:
    unknown = router.handle({'id':'u1','command':'core.save.unknown','params':{}})
    assert unknown['ok'] is False
    assert unknown['error']['presentation'] == 'host.save.error.failed'
    invalid = router.handle({'id':'i1','command':'core.save.restore','params':{'snapshotId':snapshot_id,'preserveCurrent':'yes'}})
    assert invalid['ok'] is False and invalid['error']['code'] == 'invalid_request'
    assert invalid['error']['presentation'] == 'host.save.error.failed'
    invalid_rename = router.handle({'id':'i2','command':'core.save.rename','params':{'snapshotId':snapshot_id,'name':'bad/name'}})
    assert invalid_rename['ok'] is False and invalid_rename['error']['code'] == 'invalid_request'
    assert invalid_rename['error']['presentation'] == 'host.save.error.failed'
    def fail_backup(**_kw):
        raise OSError('disk full')
    real_backup = router.save_service.backup
    router.save_service.backup = fail_backup
    try:
        failed_backup = router.handle({'id':'backup-oserror','command':'core.save.backup','params':{}})
    finally:
        router.save_service.backup = real_backup
    assert failed_backup['ok'] is False and failed_backup['error']['code'] == 'operation_failed'
    assert failed_backup['error']['presentation'] == 'host.save.error.failed'

    # Unsupported module produces the generic Core capability error, not a game dispatch.
    plain_context = GameAdapterContext(
        game_id='plain', display_name='Plain', module_protocol_version=1,
        module_dir=base, public_metadata={'id':'plain','displayName':'Plain','protocolVersion':1},
    )
    plain_adapter = FakeAdapter(plain_context)
    plain_router = JsonlRequestRouter(plain_adapter, save_data_root=base/'plain-data', target_running_probe=lambda: False)
    unsupported = plain_router.handle({'id':'x1','command':'core.save.list','params':{}})
    assert unsupported['ok'] is False and unsupported['error']['code'] == 'save_unsupported'
    assert unsupported['error']['presentation'] == 'host.save.error.unsupported'
    assert plain_adapter.calls == []
finally:
    logging.disable(logging.NOTSET)
assert [call[0] for call in adapter.calls] == ['poke']

# Delete is Core-owned too.
deleted = router.handle({'id':'d1','command':'core.save.delete','params':{'snapshotId':snapshot_id}})
assert deleted['ok'] is True and deleted['result']['operation']['deleted'] is True
assert [call[0] for call in adapter.calls] == ['poke']

# No resolved game-save files is a different user condition from a corrupt
# snapshot and must have its own stable Core error code.
(saves / 'Profile1.sav').unlink()
logging.disable(logging.CRITICAL)
try:
    empty_backup = router.handle({'id':'empty1','command':'core.save.backup','params':{}})
finally:
    logging.disable(logging.NOTSET)
assert empty_backup['ok'] is False
assert empty_backup['error']['code'] == 'save_not_found'
assert empty_backup['error']['presentation'] == 'host.save.error.notFound'
assert 'save' in empty_backup['error']['diagnostic'].lower()

# Process-query failure is not evidence that the game stopped. Core Save must
# fail closed before a hotPreferred restore can mutate real save bytes.
(saves / 'Profile1.sav').write_bytes(b'probe-target')
probe_seed = JsonlRequestRouter(adapter, save_data_root=base/'probe-data', target_running_probe=lambda: False)
probe_backup = probe_seed.handle({'id':'probe-backup','command':'core.save.backup','params':{}})
assert probe_backup['ok'] is True
probe_snapshot_id = probe_backup['result']['operation']['id']
(saves / 'Profile1.sav').write_bytes(b'probe-current')
probe_router = JsonlRequestRouter(adapter, save_data_root=base/'probe-data')
real_run = target_probe_module.subprocess.run
class FailedProcessQuery:
    returncode = 2
try:
    target_probe_module.subprocess.run = lambda *args, **kwargs: FailedProcessQuery()
    logging.disable(logging.CRITICAL)
    probe_restore = probe_router.handle({
        'id':'probe-restore',
        'command':'core.save.restore',
        'params':{'snapshotId':probe_snapshot_id,'preserveCurrent':False},
    })
finally:
    logging.disable(logging.NOTSET)
    target_probe_module.subprocess.run = real_run
assert probe_restore['ok'] is False
assert probe_restore['error']['code'] == 'save_busy'
assert probe_restore['error']['presentation'] == 'host.save.error.busy'
assert protocol_module._target_process_running is target_probe_module.target_process_running
assert (saves / 'Profile1.sav').read_bytes() == b'probe-current'

identity_saves = base / 'identity-saves'; identity_saves.mkdir()
identity_file = identity_saves / 'Profile1.sav'
identity_file.write_bytes(b'identity-original')
identity_spec = SaveManagementSpec(
    roots=(SaveRootSpec('main', str(identity_saves), ('Profile*.sav',)),), provider=None,
    hot_backup=True, restore_policy='hotPreferred', staged_restore=True,
)
identity_context = GameAdapterContext(
    game_id='sample_game', display_name='Sample Game', module_protocol_version=1,
    module_dir=base, public_metadata={
        'id': 'sample_game', 'displayName': 'Sample Game', 'protocolVersion': 1,
        'targetApplication': {
            'processName': 'Game.macOS',
            'executablePathSuffix': 'SampleGame/Game.macOS.app/Contents/MacOS/Game.macOS',
        },
        'saveManagement': {'supported': True, 'hotBackup': True, 'restorePolicy': 'hotPreferred', 'stagedRestore': True},
    },
    process_name='Game.macOS',
    executable_path_suffix='SampleGame/Game.macOS.app/Contents/MacOS/Game.macOS',
    save_management=identity_spec,
    home=base / 'host-home',
)
identity_adapter = FakeAdapter(identity_context)
identity_data = base / 'host-home/Library/Application Support/MacGamingTrainer/sample_game'
assert identity_adapter.context.data_dir == identity_data
identity_router = JsonlRequestRouter(identity_adapter, save_data_root=base / 'identity-data')
identity_router.save_service.provider = SimpleNamespace(
    restore_busy=lambda files: False,
    describe_snapshot=lambda files, created_at: None,
)
process_rows = SimpleNamespace(returncode=0, stdout='/tmp/AnotherGame/Game.macOS\n')
with patch.object(target_probe_module.subprocess, 'run', return_value=process_rows):
    snapshot = identity_router.save_service.backup()
    assert snapshot['hot'] is False, 'An unrelated generic-name process was treated as the target game'
    identity_file.write_bytes(b'identity-changed')
    restored = identity_router.save_service.restore(snapshot['id'], preserve_current=False)
    assert restored.get('staged') is not True
    assert identity_file.read_bytes() == b'identity-original'
    process_rows.stdout = '/tmp/Steam/common/SampleGame/Game.macOS.app/Contents/MacOS/Game.macOS\n'
    assert identity_router.save_service.backup()['hot'] is True
    identity_file.write_bytes(b'identity-running')
    with patch.object(identity_router.save_service, '_provider_busy', return_value=True):
        assert identity_router.save_service.restore(snapshot['id'])['staged'] is True
        assert identity_file.read_bytes() == b'identity-running'
    retried = identity_router.handle({
        'id': 'retry-live', 'command': 'core.save.apply_staged', 'params': {'snapshotId': snapshot['id']},
    })
    assert retried['ok'] is True, retried
    assert retried['result']['operation']['restore']['hot'] is True
    assert retried['result']['pendingRestore'] is None
    assert identity_file.read_bytes() == b'identity-original'
    identity_file.write_bytes(b'identity-running-again')
    restored = identity_router.save_service.restore(snapshot['id'])
    assert restored['restored'] and restored['hot']
    assert identity_file.read_bytes() == b'identity-original'
    process_rows.returncode = 2
    try:
        identity_router.save_service.backup()
    except protocol_module.SaveBusyError:
        pass
    else:
        raise AssertionError('A failed executable-path query was treated as a stopped target')
identity_router.close()

# The running-target probe answers from the macOS process table: `ps -o comm`
# lists each executable path, while `pgrep -x` compares only the kernel p_comm,
# truncated to MAXCOMLEN bytes.
MACOS_MAXCOMLEN = 16


# The native probe test verifies full paths under piped ps. A direct relative
# launch may instead leave a relative command in either listing.
def macos_process_table(*executables):
    def run(command, **kwargs):
        if command == ['/bin/ps', '-axo', 'comm=']:
            return SimpleNamespace(returncode=0, stdout=''.join(path + '\n' for path in executables))
        if command == ['/bin/ps', '-axo', 'pid=,comm=']:
            return SimpleNamespace(
                returncode=0,
                stdout=''.join(f'  {pid} {path}\n' for pid, path in enumerate(executables, 1001)),
            )
        raise AssertionError(f'unexpected process query: {command}')
    return run


long_name = 'Example Long Game Name'
assert len(long_name.encode()) > MACOS_MAXCOMLEN
long_executable = f'/Applications/{long_name}.app/Contents/MacOS/{long_name}'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table('/sbin/launchd', long_executable)):
    assert protocol_module._target_process_running(long_name) is True, \
        'A running target whose name exceeds MAXCOMLEN was reported stopped'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table(
        '/Applications/SampleGame II.app/Contents/MacOS/SampleGame II', '/opt/SampleGame/launcher', '/usr/libexec/SampleGamed')):
    assert protocol_module._target_process_running('SampleGame') is False, \
        'A name that is only a prefix, substring or directory of an executable matched the target'
sample_suffix = 'SampleGame/Game.macOS.app/Contents/MacOS/Game.macOS'
steam_sample = '/Users/fixture/Library/Application Support/Steam/steamapps/common/' + sample_suffix
steam_sample2 = '/Users/fixture/Library/Application Support/Steam/steamapps/common/SampleGame II/SampleGame II.app/Contents/MacOS/SampleGame II'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table('/sbin/launchd', steam_sample)):
    assert protocol_module._target_process_running('Game.macOS', sample_suffix) is True, \
        'A running Steam install was reported stopped (path suffix)'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table('/sbin/launchd', steam_sample2)):
    assert protocol_module._target_process_running('SampleGame II') is True, \
        'A running Steam install whose path contains spaces was reported stopped (executable name)'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table(
        '/tmp/AnotherGame/Game.macOS', '/tmp/NotSampleGame/Game.macOS.app/Contents/MacOS/Game.macOS')):
    assert protocol_module._target_process_running('Game.macOS', sample_suffix) is False, \
        'An executable outside the declared path suffix matched the target'
for executable_path_suffix in ('', sample_suffix):
    for failure in (
            {'return_value': SimpleNamespace(returncode=1, stdout='')},
            {'side_effect': OSError('ps unavailable')},
            {'side_effect': target_probe_module.subprocess.TimeoutExpired(['/bin/ps'], 2)}):
        with patch.object(target_probe_module.subprocess, 'run', **failure):
            try:
                protocol_module._target_process_running(long_name, executable_path_suffix)
            except protocol_module.SaveBusyError:
                pass
            else:
                raise AssertionError(f'A failed process listing was treated as a stopped target: {failure}')


# A manifest that names a bundle identifier rules out a same-named executable
# whose app reports another identifier. An unreadable identity still counts as
# running, so a stopped-only write never proceeds under the game.
def app_executable(folder, name, identifier):
    executable = base / folder / f'{name}.app/Contents/MacOS/{name}'
    executable.parent.mkdir(parents=True)
    executable.write_bytes(b'')
    if identifier is not None:
        (executable.parents[1] / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identifier}))
    return str(executable)


bundle_id = 'com.example.samplegame2'
bundle_suffix = 'SampleGame II.app/Contents/MacOS/SampleGame II'
other_app = app_executable('bundle-other', 'SampleGame II', 'com.example.other')
own_app = app_executable('bundle-own', 'SampleGame II', bundle_id)
unread_app = app_executable('bundle-unread', 'SampleGame II', None)
for executables, expected in (
        ((other_app,), False),
        ((other_app, own_app), True),
        ((unread_app,), True)):
    for suffix in ('', bundle_suffix):
        with patch.object(target_probe_module.subprocess, 'run', macos_process_table('/sbin/launchd', *executables)):
            assert protocol_module._target_process_running('SampleGame II', suffix, bundle_id) is expected, \
                f'Bundle identity decided presence wrongly for {executables} (suffix {suffix!r})'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table(other_app)):
    assert protocol_module._target_process_running('SampleGame II') is True, \
        'A target without a declared bundle identifier stopped matching by executable name'

bundle_saves = base / 'bundle-saves'; bundle_saves.mkdir()
(bundle_saves / 'Profile1.sav').write_bytes(b'bundle')
bundle_context = GameAdapterContext(
    game_id='sample_bundle', display_name='Sample Bundle', module_protocol_version=1,
    module_dir=base, public_metadata={'id': 'sample_bundle'},
    process_name='SampleGame II', bundle_identifier=bundle_id,
    save_management=SaveManagementSpec(
        roots=(SaveRootSpec('main', str(bundle_saves), ('Profile*.sav',)),), provider=None,
        hot_backup=True, restore_policy='hotPreferred', staged_restore=True,
    ),
    home=base / 'bundle-home',
)
bundle_router = JsonlRequestRouter(FakeAdapter(bundle_context), save_data_root=base / 'bundle-data')
bundle_router.save_service.provider = SimpleNamespace(
    restore_busy=lambda files: False,
    describe_snapshot=lambda files, created_at: None,
)
with patch.object(target_probe_module.subprocess, 'run', macos_process_table(other_app)):
    assert bundle_router.save_service.backup()['hot'] is False, \
        'Save treated a same-named process from another app as the running game'
with patch.object(target_probe_module.subprocess, 'run', macos_process_table(other_app, own_app)):
    assert bundle_router.save_service.backup()['hot'] is True, 'Save missed the running game'

# On macOS a direct relative launch can publish a relative command. Its process
# working directory is not ours, but proc_pidpath can still identify its bundle.
relative_command = './SampleGame II'
for resolved, expected_hot in ((other_app, False), (own_app, True), (unread_app, True), (None, True)):
    with patch.object(
        target_probe_module.subprocess, 'run', macos_process_table('/sbin/launchd', relative_command)
    ), patch.object(target_probe_module, 'process_executable_path', side_effect={1002: resolved}.get):
        assert bundle_router.save_service.backup()['hot'] is expected_hot, (
            f'Save decided relative-launch presence incorrectly for {resolved!r}'
        )
bundle_router.close()

print('core_save_protocol_ok')
