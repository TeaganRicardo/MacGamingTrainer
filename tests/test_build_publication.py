"""Build publication keeps the last verified product across failed swaps."""
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "Tools"))

from Tools.publish_module_build import publish_app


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
        source = app(root / "source.app", "hades2", "new")
        dist = root / "dist"
        old = app(dist / "Mac Gaming Trainer.app", "hades2", "old")
        with patch("Tools.publish_module_build._copy_app", side_effect=OSError("copy failed")), \
             patch("Tools.publish_module_build._verify_signature"):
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
        source = app(root / "source.app", "hades2", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "hades2", "old")
        import Tools.publish_module_build as publisher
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
        source = app(root / "source.app", "hades2", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "hades2", "old")
        import Tools.publish_module_build as publisher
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
        source = app(root / "source.app", "hades2", "new")
        dist = root / "dist"
        app(dist / "Mac Gaming Trainer.app", "hades2", "old")
        with patch("Tools.publish_module_build._verify_signature"), patch("Tools.publish_module_build.clean_signing_metadata"):
            published = publish_app(source, dist, "Mac Gaming Trainer")
        assert (published / "Contents/Resources/payload.txt").read_text() == "new"
        assert not list(dist.glob("*.previous.app"))


if __name__ == "__main__":
    test_failed_candidate_copy_preserves_previous_app()
    test_failed_candidate_rename_restores_previous_app()
    test_failed_post_publish_verification_restores_previous_app()
    test_successful_publication_replaces_previous_app()
    print("build_publication_ok")
