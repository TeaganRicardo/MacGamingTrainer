import hashlib
import json
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))

from core import save_restore
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_resolution import ResolvedSaveFile
from core.save_restore import SaveBusyError, SaveRestoreError, SaveRestoreTransaction, SaveRollbackError
from core.save_service import CoreSaveService

base = Path(tempfile.mkdtemp(prefix='mgt-save-running-transition-'))
save_root = base / 'game-saves'
save_root.mkdir()
current = save_root / 'Profile1.sav'
current.write_bytes(b'current')

snapshot_root = base / 'snapshot'
snapshot_file = snapshot_root / 'files/main/Profile1.sav'
snapshot_file.parent.mkdir(parents=True)
snapshot_file.write_bytes(b'target')
target_digest = hashlib.sha256(b'target').hexdigest()

class Store:
    def ensure_storage_root(self):
        path = base / 'trainer-storage'
        path.mkdir(exist_ok=True)
        return path

    def load_verified_snapshot(self, snapshot_id):
        return {
            'root': snapshot_root,
            'manifest': {
                'files': [{
                    'rootId': 'main',
                    'relativePath': 'Profile1.sav',
                    'sha256': target_digest,
                }],
            },
        }

store = Store()
spec = SimpleNamespace(
    roots=(SimpleNamespace(id='main', path=str(save_root)),),
)

def resolver():
    return [ResolvedSaveFile('main', 'Profile1.sav', current)]

probe_calls = 0

def running_probe():
    global probe_calls
    probe_calls += 1
    return True

transaction = SaveRestoreTransaction(
    store,
    spec,
    resolver,
    target_running_probe=running_probe,
)

try:
    transaction.restore('target', preserve_current=False, target_running=False)
except SaveBusyError:
    pass
else:
    raise AssertionError('cold restore ignored a target that started before mutation')

assert current.read_bytes() == b'current'
assert probe_calls >= 1

# CoreSaveService handing its live probe to this transaction is exercised by
# the launch-during-restore race in test_core_save_service.py.


def check_launch_after_staging(policy, operation, target_index):
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        saves = folder / 'saves'
        saves.mkdir()
        live = [saves / 'Profile1.sav', saves / 'Profile2.sav']
        manifest = SaveManagementSpec(
            roots=(SaveRootSpec('main', str(saves), ('*.sav',)),),
            provider=None, hot_backup=False, restore_policy=policy, staged_restore=True,
        )
        running = False
        service = CoreSaveService('example', manifest, folder / 'data', lambda: running)
        for file in live:
            file.write_bytes(b'restored')
        target = service.backup()['id']
        for file in live:
            file.write_bytes(b'current')
        incoming = folder / 'edited'
        incoming.write_bytes(b'edited')
        replacements = tuple(ResolvedSaveFile('main', file.name, incoming) for file in live)

        real_stage = SaveRestoreTransaction._stage_file
        staged = 0

        def launch_after_stage(self, *args, **kwargs):
            nonlocal staged, running
            inode = real_stage(self, *args, **kwargs)
            staged += 1
            if staged == target_index + 1:
                running = True
                # A save after capture is not in the verified pre-write copy.
                live[target_index].write_bytes(b'newer-game-save')
            return inode

        with patch.object(SaveRestoreTransaction, '_stage_file', launch_after_stage):
            try:
                if operation == 'restore':
                    result = service.restore(target, preserve_current=True)
                    assert result.get('staged') and target_index == 0, result
                else:
                    service.replace_files(replacements, allow_running=False)
            except (SaveBusyError, SaveRestoreError):
                pass
            else:
                assert operation == 'restore', 'Apply reported a cold success after launch'

        assert staged == target_index + 1
        assert live[target_index].read_bytes() == b'newer-game-save'
        assert live[1 - target_index].read_bytes() == b'current'
        assert not service.recovery_paths()


for restore_policy in ('stoppedOnly', 'hotPreferred'):
    for mutation in ('restore', 'apply'):
        for launch_index in (0, 1):
            check_launch_after_staging(restore_policy, mutation, launch_index)


for launch_step in ('delete', 'rollback'):
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        saves = folder / 'saves'
        saves.mkdir()
        live = saves / 'Profile1.sav'
        obsolete = saves / 'obsolete.sav'
        manifest = SaveManagementSpec(
            roots=(SaveRootSpec('main', str(saves), ('*.sav',)),),
            provider=None, hot_backup=False, restore_policy='stoppedOnly', staged_restore=True,
        )
        running = False
        service = CoreSaveService('example', manifest, folder / 'data', lambda: running)
        live.write_bytes(b'snapshot')
        target = service.backup()['id']
        live.write_bytes(b'current')
        obsolete.write_bytes(b'old extra save')

        real_rename = save_restore._rename_retaining
        live_exchanges = 0

        def launch_at_rename(source, destination, directory_fd, *, exchange=False):
            global live_exchanges, running
            if exchange and destination == live.name:
                live_exchanges += 1
            if launch_step == 'delete' and source == obsolete.name:
                running = True
                obsolete.write_bytes(b'new extra save')
            if launch_step == 'rollback' and live_exchanges == 2:
                running = True
                live.write_bytes(b'new save during rollback')
            return real_rename(source, destination, directory_fd, exchange=exchange)

        with patch.object(save_restore, '_rename_retaining', launch_at_rename):
            if launch_step == 'delete':
                try:
                    service.restore(target, preserve_current=True)
                except SaveRestoreError as error:
                    assert not isinstance(error, SaveRollbackError), error
                else:
                    raise AssertionError('cold Restore discarded a save written during deletion')
                assert obsolete.read_bytes() == b'new extra save'
                assert not service.recovery_paths()
            else:
                incoming = folder / 'edited'
                incoming.write_bytes(b'edited')

                def reject_installed():
                    assert live.read_bytes() == b'edited'
                    raise ValueError('fixture rejected the installed save')

                try:
                    service.replace_files((ResolvedSaveFile('main', live.name, incoming),),
                                          post_install_verify=reject_installed)
                except SaveRollbackError as error:
                    recovery = Path(error.recovery_path)
                else:
                    raise AssertionError('rollback failed to report its competing save')
                (held,) = json.loads((recovery / 'hot-files.json').read_text())['files']
                assert Path(held['holdingPath']).read_bytes() == b'new save during rollback'
                assert service.recovery_paths() == (str(recovery.resolve()),)

        assert running and live_exchanges == 2
        assert live.read_bytes() == b'current'

print('core_save_running_transition_ok')
