"""Portable checks for cached OS probes, persisted document stat guards, and rendezvous paths."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.mailbox_rendezvous import parse_uuid_bytes, pid_alive, rendezvous_socket_path  # noqa: E402
from core.persistence import VersionedDocumentStore  # noqa: E402
from core.runtime_recovery import process_identity  # noqa: E402
from core.target_probe import locate_target  # noqa: E402


with tempfile.TemporaryDirectory(prefix="mgt-fast-probes-") as temp:
    store_path = Path(temp) / "doc.json"
    read_calls = 0
    original_read_text = Path.read_text

    def counting_read_text(self, *args, **kwargs):
        global read_calls
        if self == store_path:
            read_calls += 1
        return original_read_text(self, *args, **kwargs)

    store = VersionedDocumentStore(
        store_path,
        schema_version=2,
        defaults=lambda: {"enabled": False},
        normalize=lambda raw, _version: {"enabled": bool(raw.get("enabled", False))},
    )
    store.save({"enabled": True})
    first_verified = store._verified_stat
    assert first_verified is not None

    with patch.object(Path, "read_text", counting_read_text):
        store.protect_future_overwrite()
        assert read_calls == 0, "unmodified file skipped redundant JSON read"

    # External write modifying content + mtime invalidates the stat signature and blocks newer schemas.
    store_path.write_text(json.dumps({"schemaVersion": 99, "enabled": True}), encoding="utf-8")
    os.utime(store_path, ns=(first_verified[2] + 1_000_000_000, first_verified[2] + 1_000_000_000))
    try:
        store.protect_future_overwrite()
    except ValueError as exc:
        assert "99" in str(exc)
    else:
        raise AssertionError("external newer schemaVersion write was not rejected")
    assert store._verified_stat is None

    # Loading valid data resets _verified_stat and subsequent saves refresh it.
    store_path.write_text(json.dumps({"schemaVersion": 2, "enabled": False}), encoding="utf-8")
    loaded = store.load()
    assert loaded == {"enabled": False}
    store.save({"enabled": True})
    assert store._verified_stat is not None

    assert parse_uuid_bytes("35CD2E50-2D78-3A63-835B-3EB1224C6D65") == bytes.fromhex(
        "35cd2e502d783a63835b3eb1224c6d65"
    )
    try:
        parse_uuid_bytes("deadbeef")
    except ValueError:
        pass
    else:
        raise AssertionError("short UUID accepted")

    assert pid_alive(os.getpid()) is True
    assert pid_alive(-1) is False

    short_dir = Path("/tmp") / f"mgt-tp-{os.getpid()}"
    short_dir.mkdir(mode=0o700, exist_ok=True)
    try:
        with patch.dict(os.environ, {"MGT_MAILBOX_RENDEZVOUS_DIR": str(short_dir), "MGT_MAILBOX_RENDEZVOUS": "1"}):
            sock = rendezvous_socket_path("h2", os.getpid())
            if sys.platform == "darwin":
                assert sock == short_dir.resolve() / f"mgt-r-h2-{os.getpid()}.sock", sock
            else:
                assert sock is None
            assert rendezvous_socket_path("", os.getpid()) is None
            assert rendezvous_socket_path("h2", 0) is None
    finally:
        shutil.rmtree(short_dir, ignore_errors=True)

    with patch.dict(
        os.environ,
        {"MGT_MAILBOX_RENDEZVOUS_DIR": str(short_dir), "MGT_MAILBOX_RENDEZVOUS": "0"},
    ):
        assert rendezvous_socket_path("h2", os.getpid()) is None

    if sys.platform == "darwin":
        assert rendezvous_socket_path("a" * 100, os.getpid()) is None
        # Verify Darwin libproc process identity matches /bin/ps lstart formatting.
        ps_lstart = subprocess.check_output(
            ["/bin/ps", "-p", str(os.getpid()), "-o", "lstart="],
            text=True,
            timeout=2.0,
            env={**os.environ, "TZ": "UTC", "LC_ALL": "C"},
        ).strip()
        assert process_identity(os.getpid(), 2.0) == "ps-utc-v1:" + " ".join(ps_lstart.split())

        sleep_proc = subprocess.Popen(["/bin/sleep", "30"])
        try:
            target = SimpleNamespace(
                process_name="sleep",
                bundle_identifier="",
                executable_path_suffix="bin/sleep",
            )
            located = locate_target(target)
            assert located is not None and located.pid == sleep_proc.pid, located
            assert located.executable_path == Path("/bin/sleep")
        finally:
            sleep_proc.terminate()
            sleep_proc.wait(timeout=3.0)

print("fast_os_probes_and_persistence_ok")
