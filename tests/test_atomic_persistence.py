"""Shared durable atomic file replacement and Core VersionedDocumentStore failure semantics."""

import json
import logging
import os
from pathlib import Path
import stat
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core import persistence  # noqa: E402
from persistence_test_helpers import assert_closed, assert_store_inspection_safety, fail_write_stage  # noqa: E402

with tempfile.TemporaryDirectory(prefix="mgt-atomic-persistence-") as directory:
    root = Path(directory)
    destination = root / "settings.txt"
    destination.write_text("old", encoding="utf-8")
    destination.chmod(0o644)
    events = []
    real_fsync, real_replace = os.fsync, os.replace

    def synced(descriptor):
        kind = "directory" if stat.S_ISDIR(os.fstat(descriptor).st_mode) else "file"
        events.append(kind)
        return real_fsync(descriptor)

    def replaced(source, target):
        source, target = Path(source), Path(target)
        assert source.parent == target.parent == destination.parent
        assert source.read_text(encoding="utf-8") == "新的配置\n"
        assert target.read_text(encoding="utf-8") == "old"
        assert stat.S_IMODE(source.stat().st_mode) == 0o600
        assert events == ["file"], "replacement preceded the successful file sync"
        events.append("replace")
        return real_replace(source, target)

    with patch.object(persistence.os, "fsync", side_effect=synced), patch.object(
        persistence.os, "replace", side_effect=replaced
    ):
        persistence.atomic_write_text(destination, "新的配置\n")
    assert events == ["file", "replace", "directory"]
    assert destination.read_bytes() == "新的配置\n".encode("utf-8")
    assert stat.S_IMODE(destination.stat().st_mode) == 0o600
    assert list(root.glob(".*.tmp")) == []
    first_run = root / "new/parent/settings.txt"
    persistence.atomic_write_text(first_run, "first")
    assert first_run.read_text() == "first"

    for stage in ("open", "write", "flush", "sync", "replace"):
        before = destination.read_bytes()
        failure = OSError("injected " + stage)
        with fail_write_stage(stage, failure) as descriptors:
            try:
                persistence.atomic_write_text(destination, "replacement")
            except OSError as error:
                assert error is failure, "Core replaced the original filesystem error"
            else:
                raise AssertionError(stage + " failure was swallowed")
        assert_closed(descriptors)
        assert destination.read_bytes() == before
        assert list(root.glob(".*.tmp")) == [], stage

    interruption = KeyboardInterrupt()
    with fail_write_stage("write", interruption) as descriptors:
        try:
            persistence.atomic_write_text(destination, "interrupted")
        except KeyboardInterrupt as error:
            assert error is interruption
        else:
            raise AssertionError("interrupted write returned success")
    assert_closed(descriptors)
    assert destination.read_bytes() == before
    assert list(root.glob(".*.tmp")) == []

    real_open, real_close = os.open, os.close
    for failing_phase in ("open", "sync", "close"):
        directory_events = []

        def open_directory(path, *arguments, **keywords):
            if Path(path) == destination.parent:
                directory_events.append("open")
                if failing_phase == "open":
                    raise OSError("directory open unavailable")
            return real_open(path, *arguments, **keywords)

        def sync_directory(descriptor):
            if stat.S_ISDIR(os.fstat(descriptor).st_mode):
                directory_events.append("sync")
                if failing_phase == "sync":
                    raise OSError("directory sync unavailable")
            return real_fsync(descriptor)

        def close_directory(descriptor):
            is_directory = stat.S_ISDIR(os.fstat(descriptor).st_mode)
            result = real_close(descriptor)
            if is_directory:
                directory_events.append("close")
                if failing_phase == "close":
                    raise OSError("directory close failed")
            return result

        with patch.object(persistence.os, "open", side_effect=open_directory), patch.object(
            persistence.os, "fsync", side_effect=sync_directory
        ), patch.object(persistence.os, "close", side_effect=close_directory):
            persistence.atomic_write_text(destination, failing_phase)
        assert destination.read_text() == failing_phase
        assert directory_events == (["open"] if failing_phase == "open" else ["open", "sync", "close"])
        assert list(root.glob(".*.tmp")) == []

    previous_logging = logging.root.manager.disable
    logging.disable(logging.CRITICAL)
    try:
        core_store = persistence.VersionedDocumentStore(
            root / "core.json",
            schema_version=1,
            defaults=dict,
            normalize=lambda raw, _version: raw,
        )
        assert_store_inspection_safety(((core_store.path, core_store.save, {}, OSError, None, None, ValueError, ()),))
    finally:
        logging.disable(previous_logging)

print("atomic_persistence_ok")
