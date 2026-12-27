"""Portable fault-injection model of publication failures.

These cases preserve the independent filesystem expectations. The actual
signed Swift publication is exercised by tests/BuildSupport/StagingTests.swift.
"""
from contextlib import nullcontext
import os
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tests"))

from fixtures import publication_model as publisher
from fixtures.publication_model import publish_app


def app(path: Path, module: str, payload: str) -> Path:
    path.mkdir(parents=True)
    resources = path / "Contents" / "Resources"
    resources.mkdir(parents=True)
    (resources / "ACTIVE_GAME_ID").write_text(module, encoding="utf-8")
    (resources / "payload.txt").write_text(payload, encoding="utf-8")
    return path


def test_failed_candidate_copy_preserves_previous_app():
    with tempfile.TemporaryDirectory(prefix="mgt-publish-copy-") as temporary:
        root = Path(temporary)
        source = app(root / "source.app", "sample_game", "new")
        dist = root / "dist"
        old = app(dist / "Mac Gaming Trainer.app", "sample_game", "old")
        with patch("fixtures.publication_model._copy_app", side_effect=OSError("copy failed")), \
             patch("fixtures.publication_model._verify_signature"):
            try:
                publish_app(source, dist, "Mac Gaming Trainer")
            except OSError:
                pass
            else:
                raise AssertionError("copy failure was not propagated")
        assert (old / "Contents/Resources/payload.txt").read_text() == "old"


def test_failed_candidate_rename_restores_previous_app():
    with tempfile.TemporaryDirectory(prefix="mgt-publish-rename-") as temporary:
        root = Path(temporary)
        source = app(root / "source.app", "sample_game", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "sample_game", "old")
        original_rename = publisher.os.rename
        failed = False

        def fail_candidate_rename(src, dst):
            nonlocal failed
            if not failed and Path(src).name == "Mac Gaming Trainer.app" and Path(dst) == Path("Mac Gaming Trainer.app"):
                failed = True
                raise OSError("injected final candidate rename failure")
            return original_rename(src, dst)

        with patch.object(publisher, "_verify_signature"), patch.object(publisher, "clean_signing_metadata"), patch.object(publisher.os, "rename", side_effect=fail_candidate_rename):
            try:
                publisher.publish_app(source, dist, "Mac Gaming Trainer")
            except OSError as error:
                assert "injected final candidate rename failure" in str(error)
            else:
                raise AssertionError("final rename failure was not propagated")
        restored = dist / "Mac Gaming Trainer.app"
        assert restored.is_dir()
        assert (restored / "Contents/Resources/payload.txt").read_text() == "old"


def test_failed_post_publish_verification_restores_previous_app():
    with tempfile.TemporaryDirectory(prefix="mgt-publish-verify-") as temporary:
        root = Path(temporary)
        source = app(root / "source.app", "sample_game", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "sample_game", "old")
        calls = 0

        def fail_published_verification(path):
            nonlocal calls
            calls += 1
            if calls == 2:
                raise RuntimeError("injected post-publication verification failure")

        with patch.object(publisher, "_verify_signature", side_effect=fail_published_verification), patch.object(publisher, "clean_signing_metadata"):
            try:
                publisher.publish_app(source, dist, "Mac Gaming Trainer")
            except RuntimeError as error:
                assert "injected post-publication verification failure" in str(error)
            else:
                raise AssertionError("post-publication verification failure was not propagated")
        restored = dist / "Mac Gaming Trainer.app"
        assert restored.is_dir()
        assert (restored / "Contents/Resources/payload.txt").read_text() == "old"


def test_successful_publication_replaces_previous_app():
    with tempfile.TemporaryDirectory(prefix="mgt-publish-success-") as temporary:
        root = Path(temporary)
        source = app(root / "source.app", "sample_game", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "sample_game", "old")
        with patch("fixtures.publication_model._verify_signature"), patch("fixtures.publication_model.clean_signing_metadata"):
            published = publish_app(source, dist, "Mac Gaming Trainer")
        assert (published / "Contents/Resources/payload.txt").read_text() == "new"
        assert list(dist.iterdir()) == [published]


def test_publication_preserves_verified_bundle_permissions():
    for mask in (0o022, 0o077):
        with tempfile.TemporaryDirectory(prefix="mgt-publish-modes-") as temporary:
            root = Path(temporary)
            source = app(root / "source.app", "sample_game", "new")
            resources = source / "Contents/Resources"
            icon = resources / "Modules/sample_game/SidebarIcon.icns"
            icon.parent.mkdir(parents=True)
            icon.write_bytes(b"test icon")
            icon.chmod(0o644)
            private = resources / "payload.txt"
            private.chmod(0o600)
            link = resources / "icon-alias"
            link.symlink_to(icon.relative_to(resources))
            dist = root / "dist"
            dist.mkdir(mode=0o700)
            macos = sys.platform == "darwin"
            attribute = "org.macgamingtrainer.publication-test"
            if macos:
                subprocess.run(["/usr/bin/xattr", "-w", attribute, "keep", icon], check=True)
                finder_info = "544553544d475420" + "00" * 24
                subprocess.run(["/usr/bin/xattr", "-wx", "com.apple.FinderInfo", finder_info, icon], check=True)
            # The signature check is mocked, but copy, publication and Mac
            # signing-metadata cleanup run as in a real build.
            cleanup = nullcontext() if macos else patch("fixtures.publication_model.clean_signing_metadata")
            previous_mask = os.umask(mask)
            try:
                with patch("fixtures.publication_model._verify_signature"), cleanup:
                    published = publish_app(source, dist, "Mac Gaming Trainer")
            finally:
                os.umask(previous_mask)
            for original in (icon, private):
                copied = published / original.relative_to(source)
                assert copied.read_bytes() == original.read_bytes()
                expected = original.stat()
                actual = copied.stat()
                assert stat.S_IMODE(actual.st_mode) == stat.S_IMODE(expected.st_mode), (
                    f"{copied.name}, umask {mask:03o}: expected {stat.S_IMODE(expected.st_mode):04o}, "
                    f"got {stat.S_IMODE(actual.st_mode):04o}"
                )
                assert (actual.st_uid, actual.st_gid) == (expected.st_uid, expected.st_gid)
            copied_link = published / link.relative_to(source)
            assert copied_link.is_symlink() and copied_link.readlink() == link.readlink()
            assert stat.S_IMODE(dist.stat().st_mode) == 0o700
            assert list(dist.iterdir()) == [published]
            if macos:
                copied_icon = published / icon.relative_to(source)
                assert subprocess.check_output(["/usr/bin/xattr", "-p", attribute, copied_icon]).strip() == b"keep"
                assert b"com.apple.FinderInfo" not in subprocess.check_output(["/usr/bin/xattr", copied_icon]).splitlines()
                assert b"com.apple.FinderInfo" in subprocess.check_output(["/usr/bin/xattr", icon]).splitlines()


def test_failed_recovery_preserves_previous_app_outside_temporary_cleanup():

    for failure in ("move_failed_candidate", "restore_and_preserve"):
        with tempfile.TemporaryDirectory(prefix="mgt-publish-recovery-") as temporary:
            root = Path(temporary)
            source = app(root / "source.app", "sample_game", "new")
            dist = root / "dist"
            app(dist / "Mac Gaming Trainer.app", "sample_game", "old")
            original_rename = publisher.os.rename
            verifications = 0

            def fail_published_verification(path):
                nonlocal verifications
                verifications += 1
                if verifications == 2:
                    raise RuntimeError("injected post-publication verification failure")

            def fail_recovery_rename(src, dst):
                if failure == "move_failed_candidate" and Path(dst).name.endswith(".failed.app"):
                    raise OSError("injected failed-candidate move failure")
                if failure == "restore_and_preserve" and ".previous" in Path(src).name:
                    raise OSError("injected restore and preserve rename failure")
                return original_rename(src, dst)

            with patch.object(publisher, "_verify_signature", side_effect=fail_published_verification), \
                 patch.object(publisher, "clean_signing_metadata"), \
                 patch.object(publisher.os, "rename", side_effect=fail_recovery_rename):
                try:
                    publisher.publish_app(source, dist, "Mac Gaming Trainer")
                except (OSError, RuntimeError) as error:
                    diagnostic = str(error)
                else:
                    raise AssertionError("publication failure was not propagated")

            old_payloads = [path for path in dist.rglob("payload.txt") if path.read_text() == "old"]
            assert len(old_payloads) == 1, (failure, old_payloads)
            preserved = old_payloads[0].parents[2]
            assert preserved.parent == dist
            assert str(preserved) in diagnostic
            assert not list(dist.glob(".mgt-publish-*"))


if __name__ == "__main__":
    test_failed_candidate_copy_preserves_previous_app()
    test_failed_candidate_rename_restores_previous_app()
    test_failed_post_publish_verification_restores_previous_app()
    test_successful_publication_replaces_previous_app()
    test_publication_preserves_verified_bundle_permissions()
    test_failed_recovery_preserves_previous_app_outside_temporary_cleanup()
    print("build_publication_ok")
