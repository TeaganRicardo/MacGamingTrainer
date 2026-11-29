"""Save replacements preserve captured metadata and report copy failures."""
import errno
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))
from core import save_metadata
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_resolution import ResolvedSaveFile
from core.save_restore import SaveRestoreError
from core.save_service import CoreSaveService


def environment(folder, running=False):
    saves = folder / 'saves'
    saves.mkdir()
    current = saves / 'Profile1.sav'
    current.write_bytes(b'current')
    current.chmod(0o640)
    original_time = 1_600_000_000_000_000_000
    os.utime(current, ns=(original_time, original_time))
    edited = folder / 'edited'
    edited.write_bytes(b'edited')
    edited_time = original_time + 30_000_000_000
    os.utime(edited, ns=(edited_time, edited_time))
    spec = SaveManagementSpec(
        roots=(SaveRootSpec('main', str(saves), ('*.sav',)),), provider=None,
        hot_backup=True, restore_policy='hotPreferred', staged_restore=True,
    )
    service = CoreSaveService('fixture', spec, folder / 'data', lambda: running)
    return service, current, edited


@unittest.skipUnless(sys.platform != 'darwin' and hasattr(os, 'listxattr'), 'portable xattr API is unavailable')
class SaveMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mgt-save-metadata-')
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)

    def test_cold_and_hot_edits_take_attributes_from_the_captured_original(self):
        for running in (False, True):
            with self.subTest(running=running):
                folder = self.folder / str(running)
                folder.mkdir()
                service, current, edited = environment(folder, running)
                attr = b'original\0metadata\xff'
                os.setxattr(current, 'user.mgt-tag', attr)
                os.setxattr(edited, 'user.generated-only', b'not a target attribute')
                original_time = current.stat().st_mtime_ns
                edited_time = edited.stat().st_mtime_ns
                result = service.replace_files((ResolvedSaveFile('main', current.name, edited),),
                                               allow_running=running)
                self.assertTrue(result['replaced'])
                self.assertEqual(current.read_bytes(), b'edited')
                self.assertEqual(os.getxattr(current, 'user.mgt-tag'), attr)
                self.assertNotIn('user.generated-only', os.listxattr(current))
                self.assertEqual(stat.S_IMODE(current.stat().st_mode), 0o640)
                self.assertEqual(current.stat().st_mtime_ns, edited_time)
                snapshot = service.store.load_verified_snapshot(result['previousSnapshotId'])
                copied = snapshot['root'] / 'files/main' / current.name
                self.assertEqual(copied.read_bytes(), b'current')
                self.assertEqual(os.getxattr(copied, 'user.mgt-tag'), attr)
                self.assertEqual(copied.stat().st_mtime_ns, original_time)

    def test_restore_uses_snapshot_metadata_and_time(self):
        service, current, _ = environment(self.folder)
        os.setxattr(current, 'user.mgt-tag', b'old')
        original_time = current.stat().st_mtime_ns
        snapshot = service.backup()
        current.write_bytes(b'newer')
        os.setxattr(current, 'user.mgt-tag', b'new')
        result = service.restore(snapshot['id'], preserve_current=True)
        self.assertTrue(result['restored'])
        self.assertEqual(current.read_bytes(), b'current')
        self.assertEqual(os.getxattr(current, 'user.mgt-tag'), b'old')
        self.assertEqual(current.stat().st_mtime_ns, original_time)
        previous = service.store.load_verified_snapshot(result['previousSnapshotId'])
        self.assertEqual(os.getxattr(previous['root'] / 'files/main' / current.name, 'user.mgt-tag'), b'new')

    def test_metadata_remains_bound_to_the_captured_prewrite_file(self):
        service, current, edited = environment(self.folder)
        os.setxattr(current, 'user.mgt-tag', b'captured')
        os.setxattr(edited, 'user.mgt-tag', b'redirected')
        create_snapshot = service.store.create_snapshot

        def snapshot_then_redirect_metadata_source(resolver, **options):
            rows = list(resolver())
            snapshot = create_snapshot(lambda: rows, **options)
            original = rows[0].source_path
            original.rename(original.with_suffix('.captured'))
            original.symlink_to(edited)
            return snapshot

        with patch.object(service.store, 'create_snapshot', snapshot_then_redirect_metadata_source):
            result = service.replace_files((ResolvedSaveFile('main', current.name, edited),))
        self.assertTrue(result['replaced'])
        self.assertEqual(current.read_bytes(), b'edited')
        self.assertEqual(os.getxattr(current, 'user.mgt-tag'), b'captured')
        self.assertEqual(stat.S_IMODE(current.stat().st_mode), 0o640)
        self.assertEqual(os.getxattr(edited, 'user.mgt-tag'), b'redirected')

    def test_an_unsupported_source_has_no_attributes_to_copy(self):
        source, destination = self.folder / 'source', self.folder / 'destination'
        source.write_bytes(b'source')
        destination.write_bytes(b'destination')
        with source.open('rb') as src, destination.open('r+b') as dst:
            with patch.object(save_metadata.os, 'listxattr', side_effect=OSError(errno.ENOTSUP, 'no source xattrs')):
                save_metadata.copy_save_metadata(src.fileno(), dst.fileno())
        self.assertEqual(destination.read_bytes(), b'destination')

    def test_known_attribute_read_or_write_failure_is_reported(self):
        source, destination = self.folder / 'source', self.folder / 'destination'
        source.write_bytes(b'source')
        destination.write_bytes(b'destination')
        os.setxattr(source, 'user.mgt-tag', b'value')
        for operation, code in (('listxattr', errno.EPERM), ('getxattr', errno.ENODATA),
                                ('setxattr', errno.EPERM), ('setxattr', errno.ENOTSUP)):
            with self.subTest(operation=operation, code=code), source.open('rb') as src, destination.open('r+b') as dst:
                with patch.object(save_metadata.os, operation, side_effect=OSError(code, 'metadata failure')):
                    with self.assertRaises(OSError) as failure:
                        save_metadata.copy_save_metadata(src.fileno(), dst.fileno())
                    self.assertEqual(failure.exception.errno, code)
        self.assertEqual(destination.read_bytes(), b'destination')

    def test_attribute_failure_during_staging_leaves_live_file_unchanged(self):
        for running in (False, True):
            folder = self.folder / str(running)
            folder.mkdir()
            service, current, edited = environment(folder, running)
            os.setxattr(current, 'user.mgt-tag', b'original')
            original_time = current.stat().st_mtime_ns
            original_set = os.setxattr
            metadata_copies = []

            def refuse_staged_attribute(fd, name, value, *args, **kwargs):
                metadata_copies.append((name, value))
                if os.fstat(fd).st_size == len(b'edited'):
                    raise OSError(errno.EPERM, 'staged metadata refused')
                return original_set(fd, name, value, *args, **kwargs)

            with patch.object(save_metadata.os, 'setxattr', refuse_staged_attribute):
                with self.assertRaises(SaveRestoreError):
                    service.replace_files((ResolvedSaveFile('main', current.name, edited),),
                                          allow_running=running)
            self.assertGreaterEqual(len(metadata_copies), 3)
            self.assertEqual(current.read_bytes(), b'current')
            self.assertEqual(os.getxattr(current, 'user.mgt-tag'), b'original')
            self.assertEqual(current.stat().st_mtime_ns, original_time)
            self.assertEqual(service.recovery_paths(), ())
            self.assertEqual(list(current.parent.glob('.mgt-*')), [])

    def test_later_metadata_failure_rolls_back_already_installed_files(self):
        for running in (False, True):
            with self.subTest(running=running):
                folder = self.folder / str(running)
                folder.mkdir()
                service, current, edited = environment(folder, running)
                second = current.with_name('Profile2.sav')
                second.write_bytes(b'second-current')
                second_edit = folder / 'second-edited'
                second_edit.write_bytes(b'second-edit')
                os.setxattr(current, 'user.mgt-tag', b'first-original')
                os.setxattr(second, 'user.mgt-tag', b'second-original')
                original_set = os.setxattr
                first_was_installed = []

                def refuse_second_staged_attribute(fd, name, value, *args, **kwargs):
                    if os.fstat(fd).st_size == len(b'second-edit'):
                        first_was_installed.append(current.read_bytes() == b'edited')
                        raise OSError(errno.EPERM, 'second staged metadata refused')
                    return original_set(fd, name, value, *args, **kwargs)

                replacements = (ResolvedSaveFile('main', current.name, edited),
                                ResolvedSaveFile('main', second.name, second_edit))
                with patch.object(save_metadata.os, 'setxattr', refuse_second_staged_attribute):
                    with self.assertRaises(SaveRestoreError):
                        service.replace_files(replacements, allow_running=running)
                self.assertEqual(first_was_installed, [True])
                self.assertEqual(current.read_bytes(), b'current')
                self.assertEqual(second.read_bytes(), b'second-current')
                self.assertEqual(os.getxattr(current, 'user.mgt-tag'), b'first-original')
                self.assertEqual(os.getxattr(second, 'user.mgt-tag'), b'second-original')
                self.assertEqual(service.recovery_paths(), ())
                self.assertEqual(list(current.parent.glob('.mgt-*')), [])


if __name__ == '__main__':
    unittest.main()
