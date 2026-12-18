"""Legacy Hades selected-file transaction recovery cases."""

from pathlib import Path
import stat
import tempfile
from unittest.mock import patch

from core.save_restore import SaveRestoreTransaction, SaveRestoreError, SaveRollbackError
from games.hades.save_document import HadesSaveDocument
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import build_save
from hades_save_comparison import environment
from save_transaction_fixture import intercept_save_mutations


def check_recovery():
    """Selected-file races, verified rollback and outcome-unknown non-replay."""
    def stage(workspace, *args):
        return workspace.stage(*args, baseline_generation=workspace.baseline_generation)


    def apply(workspace):
        return workspace.apply(baseline_generation=workspace.baseline_generation)


    def rejects(kind, action):
        try: action()
        except kind as error: return error
        raise AssertionError('Unverified transaction reported success')


    def opened(base):
        saves, service = environment(base)
        workspace = HadesSaveWorkspace.open(service, source={'rootId': 'main', 'relativePath': 'Profile1.sav'},
            target={'rootId': 'main', 'relativePath': 'Profile2.sav'})
        stage(workspace, 'resource:MetaPoints', 'set', {'luaType': 'number', 'value': 55})
        return saves, service, workspace


    with tempfile.TemporaryDirectory(prefix='mgt-hades-editor-recovery-') as temporary:
        base = Path(temporary)
        saves, service, workspace = opened(base / 'post-verify')
        captured_generation = workspace.baseline_generation
        target = saves / 'Profile2.sav'
        target.chmod(0o600)
        original = target.read_bytes()
        original_load = HadesSaveDocument.load
        unrelated = saves / 'Profile1.sjson'
        concurrent = build_save(777, 'concurrent-target-writer')

        def racing_load(cls, path):
            decoded = original_load(path)
            Path(path).write_bytes(concurrent)
            unrelated.write_bytes(b'concurrent-unrelated-settings')
            return decoded

        with patch.object(HadesSaveDocument, 'load', classmethod(racing_load)):
            rejects(SaveRestoreError, lambda: apply(workspace))
        assert target.read_bytes() == concurrent
        assert stat.S_IMODE(target.stat().st_mode) == 0o600
        assert unrelated.read_bytes() == b'concurrent-unrelated-settings'
        assert workspace.review()['count'] == 1
        assert workspace.baseline_generation == captured_generation
        assert workspace.session.recovery_path is None
        assert service.list_state()['recoveryPaths'] == []
        (snapshot,) = service.list_state()['snapshots']
        previous = service.store.load_verified_snapshot(snapshot['id'])
        assert (previous['root'] / 'files/main/Profile2.sav').read_bytes() == original

        # Target writes during baseline capture are races, even in pinned mode.
        saves, service, workspace = opened(base / 'capture-race')
        target = saves / 'Profile2.sav'
        original_capture = SaveRestoreTransaction._capture_rollback
        foreign = build_save(888, 'after-baseline')

        def racing_capture(self, *args, **kwargs):
            result = original_capture(self, *args, **kwargs)
            target.write_bytes(foreign)
            return result

        with patch.object(SaveRestoreTransaction, '_capture_rollback', racing_capture):
            rejects(SaveRestoreError, lambda: apply(workspace))
        assert target.read_bytes() == foreign
        assert workspace.review()['count'] == 1

        # The replacement happened, acknowledgement failed, then rollback failed.
        # Retained contained recovery evidence prohibits replay in this workspace.
        saves, service, workspace = opened(base / 'unknown')
        captured_generation = workspace.baseline_generation
        target = saves / 'Profile2.sav'
        original = target.read_bytes()
        calls = []

        def lost_ack_and_rollback(destination, perform):
            if Path(destination) == target.resolve():
                calls.append(destination)
                if len(calls) == 1:
                    perform()
                    raise OSError('synthetic lost write acknowledgement')
                raise OSError('synthetic failed rollback')
            return perform()

        with intercept_save_mutations(lost_ack_and_rollback):
            failure = rejects(SaveRollbackError, lambda: apply(workspace))
            assert workspace.session.recovery_path == failure.recovery_path
            assert workspace.summary()["recoveryPath"] == failure.recovery_path
            assert workspace.summary()["recoveryUnresolved"] is True
            assert workspace.summary()["recoveryPaths"] == [failure.recovery_path]
            blocked = rejects(ValueError, lambda: apply(workspace))
            assert blocked.code == "rollback_failed"
            assert blocked.recovery_path == failure.recovery_path
            assert len(calls) == 2, 'Uncertain Apply was replayed'
        recovery = Path(failure.recovery_path)
        assert recovery.is_dir() and (recovery / 'files/main/Profile2.sav').read_bytes() == original
        assert str(recovery.resolve()) in service.list_state()['recoveryPaths']
        assert workspace.review()['count'] == 1
        assert workspace.baseline_generation == captured_generation
        # A later Core service discovers evidence without restoring or deleting it.
        from core.save_service import CoreSaveService
        reloaded = CoreSaveService('hades', service.spec, base / 'unknown/data', lambda: False)
        assert str(recovery.resolve()) in reloaded.list_state()['recoveryPaths']
        assert recovery.is_dir()

    print('hades_save_editor_races_rollback_and_non_replay_ok')
