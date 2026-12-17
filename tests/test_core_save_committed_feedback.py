"""Save receipts survive presentation and post-commit maintenance failures."""
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_snapshots import SaveNotFoundError, SaveSnapshotError
from core.save_service import CoreSaveService
from core.save_resolution import DefaultSaveProvider, ResolvedSaveFile, SaveProviderContext
from core.save_restore import SaveRestoreError
from test_core_structured_save_edit import CODEC, FixtureDocument, environment, open_session


class SaveCommittedFeedbackTests(unittest.TestCase):
    def test_invalid_provider_presentation_does_not_block_verified_backup(self):
        with tempfile.TemporaryDirectory() as temporary:
            saves, service, original = environment(Path(temporary))
            descriptions = (
                ("bad/name", [], {}),
                ("Valid", ["bad\nline"], {}),
                ("Valid", [], {"en": {"name": "bad/name"}}),
            )
            for description in descriptions:
                with self.assertLogs(level="WARNING"):
                    row = service.store.create_snapshot(service.resolved_files, describe=lambda *_: description)
                self.assertEqual(row["nameDetails"], [])
                self.assertEqual(row["localizedPresentation"], {})
                self.assertEqual(row["namingWarning"], "provider_invalid")
                verified = service.store.load_verified_snapshot(row["id"])
                self.assertEqual((verified["root"] / "files/main/Profile1.sav").read_bytes(), original)
                self.assertEqual(service.list_state()["namingWarning"], "provider_invalid")
            with self.assertRaises(ValueError):
                service.backup("bad/name")
            self.assertEqual((saves / "Profile1.sav").read_bytes(), original)

    def test_invalid_provider_description_still_allows_automatic_preedit_copy(self):
        class Provider(DefaultSaveProvider):
            def describe_snapshot(self, *_):
                return {"defaultName": "bad/name", "localizedPresentation": {"en": {"name": None}}}

        with tempfile.TemporaryDirectory() as temporary:
            saves, service, _ = environment(Path(temporary))
            service.provider = Provider(SaveProviderContext(Path(temporary)))
            session = open_session(service)
            with self.assertLogs(level="WARNING"):
                result = session.apply(FixtureDocument(77))
            self.assertTrue(result["applied"])
            self.assertEqual(CODEC.load(saves / "Profile1.sav").value, 77)
            self.assertEqual(service.list_state()["namingWarning"], "provider_invalid")

    def test_cleanup_failure_keeps_receipt_and_rolling_baseline(self):
        with tempfile.TemporaryDirectory() as temporary:
            saves, service, original = environment(Path(temporary))
            session = open_session(service)
            real_temporary_directory = tempfile.TemporaryDirectory

            class FailingCleanup(real_temporary_directory):
                def cleanup(self):
                    super().cleanup()
                    raise OSError("injected staging cleanup failure")

            with patch("core.structured_save_edit.tempfile.TemporaryDirectory", FailingCleanup):
                with self.assertLogs(level="ERROR"):
                    result = session.apply(FixtureDocument(77))
            self.assertTrue(result["applied"])
            self.assertEqual(result["maintenanceWarning"], "staging_cleanup_failed")
            self.assertEqual(CODEC.load(saves / "Profile1.sav").value, 77)
            self.assertEqual(session.target_sha256, hashlib.sha256((saves / "Profile1.sav").read_bytes()).hexdigest())
            self.assertEqual(session.source_sha256, hashlib.sha256(original).hexdigest())
            self.assertTrue(session.apply(FixtureDocument(78))["applied"])
            self.assertEqual(CODEC.load(saves / "Profile1.sav").value, 78)

    def test_missing_snapshot_has_one_not_found_code_without_masking_corruption(self):
        with tempfile.TemporaryDirectory() as temporary:
            _, service, _ = environment(Path(temporary))
            missing = "snap-20261107-000000-00000000"
            for operation in (service.store.load_verified_snapshot, service.store.snapshot_folder, service.store.delete_snapshot):
                with self.subTest(operation=operation), self.assertRaises(SaveNotFoundError):
                    operation(missing)
            with self.assertRaises(ValueError):
                service.store.load_verified_snapshot("../unsafe")
            snapshot = service.backup()
            (Path(snapshot["path"]) / "manifest.json").write_text("{}")
            with self.assertRaises(SaveSnapshotError) as failure:
                service.store.load_verified_snapshot(snapshot["id"])
            self.assertEqual(failure.exception.code, "snapshot_invalid")

    def test_cleanup_failure_does_not_replace_an_uncommitted_failure(self):
        with tempfile.TemporaryDirectory() as temporary:
            saves, service, original = environment(Path(temporary))
            session = open_session(service)
            real_directory = tempfile.TemporaryDirectory

            class FailingCleanup(real_directory):
                def cleanup(self):
                    super().cleanup()
                    raise OSError("injected staging cleanup failure")

            failure = SaveRestoreError("known failure before any replacement")
            with patch.object(service, "replace_files", side_effect=failure), patch(
                "core.structured_save_edit.tempfile.TemporaryDirectory", FailingCleanup
            ), self.assertLogs(level="ERROR"):
                with self.assertRaises(SaveRestoreError) as raised:
                    session.apply(FixtureDocument(77))
            self.assertIs(raised.exception, failure)
            self.assertEqual((saves / "Profile1.sav").read_bytes(), original)
            self.assertEqual(session.target_sha256, hashlib.sha256(original).hexdigest())


class LegacyRetentionFaultTests(unittest.TestCase):
    """Keep old-oracle encoding and fault seams not covered by the Swift probe."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='mgt-preedit-retention-')
        self.addCleanup(self.temporary.cleanup)
        self.folder = Path(self.temporary.name).resolve()
        self.saves = self.folder / 'saves'
        self.saves.mkdir()
        self.target = self.saves / 'Profile1.sav'
        self.target.write_bytes(b'original')
        self.running = False
        self.spec = SaveManagementSpec(
            roots=(SaveRootSpec('main', str(self.saves), ('*.sav',)),), provider=None,
            hot_backup=True, restore_policy='stoppedOnly', staged_restore=True,
        )
        self.service = CoreSaveService('fixture', self.spec, self.folder / 'data', lambda: self.running)

    def edit(self, value, verifier=None, *, target='Profile1.sav'):
        source = self.folder / 'replacement.sav'
        source.write_bytes(value)
        return self.service.replace_files((ResolvedSaveFile('main', target, source),),
                                          post_install_verify=verifier)

    def rows(self):
        return {row['id']: row for row in self.service.list_state()['snapshots']}

    def configure(self, count=1, size=1024 * 1024):
        return self.service.configure_retention(count, size)

    def test_recognized_json_encodings_preserve_future_policy(self):
        path = self.service.retention.policy_path
        for encoding in ('utf-8-sig', 'utf-16', 'utf-32'):
            with self.subTest(encoding=encoding):
                original = '{"schemaVersion":2,"future":"preserve"}'.encode(encoding)
                self.assertEqual(json.loads(original)['schemaVersion'], 2)
                path.write_bytes(original)
                with self.assertRaises(SaveSnapshotError):
                    self.configure(1, 4096)
                self.assertEqual(path.read_bytes(), original)
                self.assertEqual(list(path.parent.glob('.retention-*')), [])

    def test_future_policy_published_during_staging_is_preserved(self):
        self.configure(4, 4096)
        path = self.service.retention.policy_path
        future = b'{"schemaVersion":2,"future":"published during staging"}\n'
        fsync = os.fsync

        def publish_future(descriptor):
            fsync(descriptor)
            path.write_bytes(future)

        with mock.patch('core.save_retention.os.fsync', publish_future):
            with self.assertRaises(SaveSnapshotError):
                self.configure(1, 4096)
        self.assertEqual(path.read_bytes(), future)
        self.assertEqual(list(path.parent.glob('.retention-*')), [])

    def test_cleanup_failure_does_not_fail_or_roll_back_successful_apply(self):
        self.configure()
        self.edit(b'a')
        with mock.patch.object(self.service.store, 'delete_snapshot', side_effect=OSError('cannot remove backup')):
            result = self.edit(b'b')
        self.assertTrue(result['replaced'])
        self.assertEqual(self.target.read_bytes(), b'b')
        self.assertEqual(result['retention']['warning'], 'cleanup_failed')
        self.assertEqual(len(self.rows()), 2)
        self.assertEqual(self.service.list_state()['retention']['warning'], 'cleanup_failed')
        self.assertEqual(self.service._recovery_paths(), [])

    def test_completed_transaction_cleanup_failure_does_not_fence_next_edit(self):
        self.configure()
        with mock.patch('core.save_restore.remove_owned_save_tree', side_effect=OSError('cleanup unavailable')), \
             self.assertLogs(level='ERROR'):
            result = self.edit(b'verified replacement')
        self.assertTrue(result['replaced'])
        self.assertEqual(result['maintenanceWarning'], 'rollback_cleanup_failed')
        self.assertEqual(result['retention']['warning'], '')
        recovery = self.service._recovery_paths()
        self.assertTrue(recovery)
        self.service = CoreSaveService('fixture', self.spec, self.folder / 'data', lambda: False)
        next_result = self.edit(b'next verified replacement')
        self.assertTrue(next_result['replaced'])
        self.assertEqual(next_result['retention'], {'deletedIds': [result['previousSnapshotId']], 'warning': ''})
        self.assertEqual(self.target.read_bytes(), b'next verified replacement')
        state = self.service.list_state()
        self.assertEqual(state['recoveryPaths'], recovery)
        self.assertEqual(state['storageUsage']['recoveryCount'], 1)
        self.assertFalse(state['retention']['overBudget'])
        self.assertEqual((Path(recovery[0]) / 'files/main/Profile1.sav').read_bytes(), b'original')


if __name__ == "__main__":
    unittest.main()
