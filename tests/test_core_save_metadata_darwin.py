"""Native Finder metadata survives copies; owned copies exclude locking flags."""

MGT_PLATFORM = "macos"

import ctypes
import errno
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core import save_metadata
from core.save_resolution import ResolvedSaveFile
from core.save_restore import SaveRestoreError
from core.save_metadata import remove_owned_save_tree
from test_core_save_metadata import environment as metadata_environment
from test_core_structured_save_edit import CODEC, FixtureDocument, environment, open_session


FINDER_TAG = 'com.apple.metadata:_kMDItemUserTags'
CUSTOM_ATTRIBUTE = 'com.macgamingtrainer.metadata-test'


def set_attribute(path, name, value):
    subprocess.run(['/usr/bin/xattr', '-wx', name, value.hex(), str(path)], check=True, capture_output=True)


def read_attribute(path, name):
    result = subprocess.run(['/usr/bin/xattr', '-px', name, str(path)], check=True, capture_output=True, text=True)
    return bytes.fromhex(result.stdout)


class FinderMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='mgt-native-save-metadata-')
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)
        self.attributes = {
            FINDER_TAG: plistlib.dumps(['AuditTest'], fmt=plistlib.FMT_BINARY),
            CUSTOM_ATTRIBUTE: b'custom\0binary\xff',
            CUSTOM_ATTRIBUTE + '.empty': b'',
        }

    def tag(self, path):
        for name, value in self.attributes.items():
            set_attribute(path, name, value)

    def assert_tagged(self, path):
        for name, value in self.attributes.items():
            self.assertEqual(read_attribute(path, name), value)

    def test_backup_and_restore_preserve_native_binary_attributes_and_time(self):
        service, current, _ = metadata_environment(self.folder)
        self.tag(current)
        original_time = current.stat().st_mtime_ns
        snapshot = service.backup()
        copied = Path(snapshot['path']) / 'files/main' / current.name
        self.assert_tagged(copied)
        self.assertEqual(copied.stat().st_mtime_ns, original_time)
        current.write_bytes(b'newer')
        set_attribute(current, FINDER_TAG, plistlib.dumps(['NewTag'], fmt=plistlib.FMT_BINARY))
        result = service.restore(snapshot['id'], preserve_current=True)
        self.assertTrue(result['restored'])
        self.assertEqual(current.read_bytes(), b'current')
        self.assert_tagged(current)
        self.assertEqual(current.stat().st_mtime_ns, original_time)
        self.assertEqual(stat.S_IMODE(current.stat().st_mode), 0o640)
        previous = service.store.load_verified_snapshot(result['previousSnapshotId'])
        pre_restore = previous['root'] / 'files/main' / current.name
        self.assertEqual(plistlib.loads(read_attribute(pre_restore, FINDER_TAG)), ['NewTag'])

    def test_cold_and_hot_edit_preserve_prewrite_attributes_and_generated_time(self):
        for running in (False, True):
            with self.subTest(running=running):
                folder = self.folder / str(running)
                folder.mkdir()
                service, current, edited = metadata_environment(folder, running)
                self.tag(current)
                set_attribute(edited, CUSTOM_ATTRIBUTE + '.generated', b'generated-only')
                original_time = current.stat().st_mtime_ns
                edited_time = edited.stat().st_mtime_ns
                result = service.replace_files((ResolvedSaveFile('main', current.name, edited),),
                                               allow_running=running)
                self.assertTrue(result['replaced'])
                self.assertEqual(result['hot'], running)
                self.assertEqual(current.read_bytes(), b'edited')
                self.assert_tagged(current)
                names = subprocess.run(['/usr/bin/xattr', str(current)], check=True, capture_output=True, text=True)
                self.assertNotIn(CUSTOM_ATTRIBUTE + '.generated', names.stdout.splitlines())
                self.assertEqual(current.stat().st_mtime_ns, edited_time)
                self.assertEqual(stat.S_IMODE(current.stat().st_mode), 0o640)
                self.assertFalse(current.stat().st_flags & save_metadata._LOCKING_FLAGS)
                previous = service.store.load_verified_snapshot(result['previousSnapshotId'])
                copied = previous['root'] / 'files/main' / current.name
                self.assertEqual(copied.read_bytes(), b'current')
                self.assert_tagged(copied)
                self.assertEqual(copied.stat().st_mtime_ns, original_time)

    def test_native_source_unsupported_and_known_attribute_copy_failures(self):
        source, destination = self.folder / 'source', self.folder / 'destination'
        source.write_bytes(b'source')
        destination.write_bytes(b'destination')
        self.tag(source)

        def native_failure(code):
            def fail(*args):
                ctypes.set_errno(code)
                return -1
            return fail

        with source.open('rb') as src, destination.open('r+b') as dst:
            with patch.object(save_metadata, '_flistxattr', native_failure(errno.ENOTSUP)):
                save_metadata.copy_save_metadata(src.fileno(), dst.fileno())
            for operation, code in (('_flistxattr', errno.EPERM), ('_fgetxattr', errno.ENOATTR),
                                    ('_fsetxattr', errno.EPERM), ('_fsetxattr', errno.ENOTSUP)):
                with self.subTest(operation=operation, code=code):
                    with patch.object(save_metadata, operation, native_failure(code)):
                        with self.assertRaises(OSError) as failure:
                            save_metadata.copy_save_metadata(src.fileno(), dst.fileno())
                        self.assertEqual(failure.exception.errno, code)
        self.assertEqual(destination.read_bytes(), b'destination')

    def test_native_attribute_failure_aborts_before_cold_or_hot_install(self):
        for running in (False, True):
            with self.subTest(running=running):
                folder = self.folder / str(running)
                folder.mkdir()
                service, current, edited = metadata_environment(folder, running)
                self.tag(current)
                original_time = current.stat().st_mtime_ns
                native_set = save_metadata._fsetxattr

                def refuse_staged_attribute(fd, *args):
                    if os.fstat(fd).st_size == len(b'edited'):
                        ctypes.set_errno(errno.EPERM)
                        return -1
                    return native_set(fd, *args)

                with patch.object(save_metadata, '_fsetxattr', refuse_staged_attribute):
                    with self.assertRaises(SaveRestoreError):
                        service.replace_files((ResolvedSaveFile('main', current.name, edited),),
                                              allow_running=running)
                self.assertEqual(current.read_bytes(), b'current')
                self.assert_tagged(current)
                self.assertEqual(current.stat().st_mtime_ns, original_time)
                self.assertEqual(service.recovery_paths(), ())
                self.assertEqual(list(current.parent.glob('.mgt-*')), [])


class SaveMetadataTests(unittest.TestCase):
    def test_immutable_source_is_backed_up_and_locked_target_is_not_unlocked(self):
        with tempfile.TemporaryDirectory() as temporary:
            saves, service, original = environment(Path(temporary))
            target = saves / "Profile1.sav"
            os.chflags(target, stat.UF_IMMUTABLE)
            try:
                snapshot = service.backup()
                copy = Path(snapshot["path"]) / "files/main/Profile1.sav"
                self.assertEqual(copy.read_bytes(), original)
                self.assertFalse(copy.stat().st_flags & stat.UF_IMMUTABLE)
                session = open_session(service)
                with self.assertRaises(SaveRestoreError) as failure:
                    session.apply(FixtureDocument(77))
                self.assertEqual(failure.exception.code, "restore_failed")
                self.assertEqual(target.read_bytes(), original)
                self.assertTrue(target.stat().st_flags & stat.UF_IMMUTABLE)
                self.assertEqual(service.recovery_paths(), ())
                service.delete(snapshot["id"])
            finally:
                os.chflags(target, 0)
                # Reclaim only this fixture's old-implementation copies after RED.
                for path in Path(temporary).rglob("*"):
                    if not path.is_symlink():
                        os.chflags(path, 0)

    def test_stale_owned_stage_with_immutable_copy_is_reclaimed(self):
        with tempfile.TemporaryDirectory() as temporary:
            _, service, _ = environment(Path(temporary))
            service.store._ensure_parent()
            stage = service.store.snapshots / ".snapshot-oldcopy"
            stage.mkdir()
            payload = stage / "payload"
            payload.write_bytes(b"old private staging")
            os.chflags(payload, stat.UF_IMMUTABLE)
            os.utime(stage, (time.time() - 172800,) * 2)
            try:
                service.store.list_snapshots()
                self.assertFalse(stage.exists())
            finally:
                if payload.exists():
                    os.chflags(payload, 0)

    def test_replaced_snapshot_stage_does_not_unlock_an_external_file(self):
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            _, service, _ = environment(base / "service")
            outside = base / "outside"
            outside.mkdir()
            protected = outside / "keep.sav"
            protected.write_bytes(b"external file")
            os.chflags(protected, stat.UF_IMMUTABLE)
            stages = []

            def swap_stage(_source, destination, *, sync):
                self.assertTrue(sync)
                stage = next(path for path in destination.parents if path.name.startswith(".snapshot-"))
                stage.rename(base / "original-stage")
                stage.symlink_to(outside, target_is_directory=True)
                stages.append(stage)
                raise OSError("injected stage namespace replacement")

            try:
                with patch("core.save_snapshots.copy_owned_save_file", swap_stage), self.assertLogs(level="ERROR"):
                    with self.assertRaises(OSError):
                        service.backup()
                self.assertTrue(protected.stat().st_flags & stat.UF_IMMUTABLE)
                self.assertEqual(protected.read_bytes(), b"external file")
            finally:
                os.chflags(protected, 0)
                for stage in stages:
                    stage.unlink()

    def test_child_directory_swap_cannot_redirect_flag_cleanup(self):
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            stage = base / "stage"
            child = stage / "child"
            child.mkdir(parents=True)
            outside = base / "outside"
            outside.mkdir()
            protected = outside / "keep.sav"
            protected.write_bytes(b"external file")
            os.chflags(protected, stat.UF_IMMUTABLE)
            original_open = os.open

            def swap_child(name, *args, **kwargs):
                if name == "child":
                    child.rename(base / "original-child")
                    child.symlink_to(outside, target_is_directory=True)
                return original_open(name, *args, **kwargs)

            try:
                with patch("core.save_metadata.os.open", swap_child):
                    with self.assertRaises(OSError):
                        remove_owned_save_tree(stage)
                self.assertTrue(protected.stat().st_flags & stat.UF_IMMUTABLE)
            finally:
                os.chflags(protected, 0)


if __name__ == "__main__":
    unittest.main()
