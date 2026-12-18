"""Check the shipping Hades II worker's flat-to-namespaced settings handover."""

from concurrent.futures import ThreadPoolExecutor, wait
import fcntl
from hashlib import sha256
import json
import os
from threading import Event
from time import monotonic, sleep

from portable_worker_fixture import worker_exchange


def check_namespace(root, worker, manifest):
    """Keep the old marker, lock order, restart boundaries, and both histories."""
    def home(name):
        folder = root / name
        target = folder / "Library/Application Support/MacGamingTrainer/hades2"
        target.parent.mkdir(parents=True)
        return folder, target, target.parent / "desired-state.json", target / "desired-state.json"

    def start(folder, *, warning=False, load=False):
        batch = [{"id": "1", "command": "reload_preferences", "params": {}}]
        if load:
            batch.append({"id": "2", "command": "load_profile", "params": {"name": "Old"}})
        first, *rest = worker_exchange(worker, manifest, folder, batch)
        assert first["ok"], first
        state = first["result"]
        assert state.get("warnings", []) == (["hades2.warning.dataMigrationFailed"] if warning else []), (folder, state)
        return state["invincibility"], rest

    def profile(directory, enabled):
        target = directory / "profiles" / (sha256(b"Old").hexdigest()[:24] + ".json")
        target.parent.mkdir(exist_ok=True, parents=True)
        target.write_text(json.dumps({"schemaVersion": 7, "desiredSchemaVersion": 14, "name": "Old",
                                     "updatedAt": "2026-12-13", "desired": {"invincibility": enabled}}))
        return target.name

    data = b'{"schemaVersion": 14, "invincibility": true}\r\n'
    marker = dict(schemaVersion=15, relocatedTo="hades2/desired-state.json")
    folder, target, old, new = home("fresh")
    assert start(folder) == (False, []) and not new.exists()
    original = old.read_bytes()
    assert json.loads(original) == dict(marker, sourceWasPresent=False)
    assert start(folder) == (False, []) and old.read_bytes() == original and not new.exists()

    folder, target, old, new = home("legacy")
    old.write_bytes(data)
    root_dir = old.parent
    slug = profile(root_dir, True)
    original_profile = (root_dir / "profiles" / slug).read_bytes()
    for path in ("backups/sig/manifest.json", "diagnostics/item", "diagnostics/block", "desired-state.json.corrupt-7"):
        (root_dir / path).parent.mkdir(exist_ok=True, parents=True)
        (root_dir / path).write_bytes(b"original")
    (target / "diagnostics").mkdir(parents=True)
    (target / "diagnostics/block").write_bytes(b"retained")
    assert start(folder) == (True, []) and new.read_bytes() == data
    assert old.read_bytes() == (json.dumps(dict(marker, sourceWasPresent=True), sort_keys=True) + "\n").encode()
    assert (target / "diagnostics/block").read_bytes() == b"retained"
    assert (root_dir / "diagnostics/block").read_bytes() == b"original"
    for path in ("backups/sig/manifest.json", "diagnostics/item", "desired-state.json.corrupt-7"):
        assert (target / path).read_bytes() == b"original" and not (root_dir / path).exists()
    assert not (root_dir / "profiles").exists() and (target / "profiles" / slug).read_bytes() == original_profile
    assert start(folder) == (True, []) and new.read_bytes() == data

    for payload in (b"broken\r\n", data.replace(b"true", b"false")):
        old.write_bytes(payload)
        assert start(folder) == (True, []) and new.read_bytes() == data
        archive = target / "legacy-desired-state" / (sha256(payload).hexdigest() + ".json")
        assert archive.read_bytes() == payload
        old.write_bytes(payload)
        assert start(folder) == (True, []) and archive.read_bytes() == payload

    for phase in ("staged", "marked", "installed"):
        folder, target, old, new = home(phase)
        target.mkdir()
        pending = target / ".legacy-desired-state.json"
        old.write_bytes(data if phase == "staged" else json.dumps(marker).encode())
        (new if phase == "installed" else pending).write_bytes(b"stale" if phase == "staged" else data)
        assert start(folder) == (True, []) and new.read_bytes() == data and not pending.exists()
        assert start(folder) == (True, []) and new.read_bytes() == data

    folder, target, old, new = home("missing")
    old.write_text(json.dumps(marker))
    profile(target, False)
    _, (failure,) = start(folder, warning=True, load=True)
    assert failure["error"]["code"] == "persistence_failed" and not new.exists()
    assert json.loads(old.read_text()) == marker
    (target / ".legacy-desired-state.json").write_bytes(data)
    assert start(folder) == (True, []) and new.read_bytes() == data

    folder, target, old, new = home("not-a-marker")
    old.write_text(json.dumps(dict(marker, sourceWasPresent=1)))
    original = old.read_bytes()
    assert start(folder) == (False, []) and new.read_bytes() == original

    folder, target, old, new = home("malformed")
    old.write_bytes(b"\xff")
    assert start(folder, warning=True) == (False, []) and old.read_bytes() == b"\xff" and not new.exists()
    old.write_bytes(b"broken")
    assert start(folder) == (False, []) and not new.exists()
    quarantined, = target.glob("desired-state.json.corrupt-*")
    assert quarantined.read_bytes() == b"broken"

    folder, target, old, new = home("locked-out")
    old.write_bytes(data)
    lock = old.parent / "desired-state.json.lock"
    lock.mkdir()
    assert start(folder, warning=True) == (False, [])
    assert old.read_bytes() == data and not new.exists() and not (target / ".legacy-desired-state.json").exists()
    lock.rmdir()
    assert start(folder) == (True, []) and new.read_bytes() == data

    folder, target, old, new = home("completed")
    old.write_text(json.dumps(marker))
    target.mkdir()
    new.write_bytes(data)
    old.parent.chmod(0o555)
    try:
        assert start(folder) == (True, [])
        assert not (old.parent / "desired-state.json.lock").exists()
    finally:
        old.parent.chmod(0o755)

    if os.geteuid() != 0:
        folder, target, old, new = home("readonly-root")
        target.mkdir()
        old.write_bytes(data)
        (old.parent / "desired-state.json.lock").touch()
        old.parent.chmod(0o555)
        try:
            assert start(folder, warning=True) == (False, [])
        finally:
            old.parent.chmod(0o755)
        assert old.read_bytes() == data and not new.exists()
        assert (target / ".legacy-desired-state.json").read_bytes() == data
        assert start(folder) == (True, []) and new.read_bytes() == data

        folder, target, old, new = home("readonly-item")
        profile(target, False)
        old.write_text(json.dumps(marker))
        pending = target / ".legacy-desired-state.json"
        pending.write_bytes(data)
        source = old.parent / "diagnostics"
        source.mkdir()
        (source / "report").write_bytes(data)
        (target / "diagnostics").mkdir()
        source.chmod(0o555)
        try:
            enabled, (loaded,) = start(folder, warning=True, load=True)
        finally:
            source.chmod(0o755)
        assert enabled and loaded["ok"] and not pending.exists()
        assert json.loads(new.read_bytes())["invincibility"] is False
        assert (source / "report").read_bytes() == data and start(folder) == (False, [])
        assert (target / "diagnostics/report").read_bytes() == data and not source.exists()

    # Model only the historical on-disk writer protocol: take the path's lock,
    # re-read the version, and replace only a supported document.
    folder, target, old, new = home("old-writer-first")
    old.write_bytes(data.replace(b"true", b"false"))
    with ThreadPoolExecutor() as pool:
        with old.with_suffix(".json.lock").open("a") as writer:
            fcntl.flock(writer, fcntl.LOCK_EX)
            native = pool.submit(start, folder)
            wait([native], timeout=1)
            assert not new.exists() and not native.done()
            staged = old.with_suffix(".tmp")
            staged.write_bytes(data)
            staged.replace(old)
        assert native.result() == (True, [])
    assert start(folder) == (True, []) and new.read_bytes() == data
    assert not (target / "legacy-desired-state").exists()

    folder, target, old, new = home("worker-first")
    old.write_bytes(data)
    target.mkdir()
    entering = Event()

    def historical_writer():
        with old.with_suffix(".json.lock").open("a") as handle:
            entering.set()
            fcntl.flock(handle, fcntl.LOCK_EX)
            if json.loads(old.read_bytes())["schemaVersion"] > 14:
                return "unsupported_schema"
            old.write_bytes(data.replace(b"true", b"false"))
            return "written"

    with ThreadPoolExecutor() as pool:
        with new.with_suffix(".json.lock").open("a") as gate, old.with_suffix(".json.lock").open("a") as probe:
            fcntl.flock(gate, fcntl.LOCK_EX)
            native = pool.submit(start, folder)
            deadline = monotonic() + 10
            while not native.done() and monotonic() < deadline:
                try:
                    fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    break
                fcntl.flock(probe, fcntl.LOCK_UN)
                sleep(0.01)
            else:
                raise AssertionError("Swift did not lock the old file before the new one")
            writer = pool.submit(historical_writer)
            assert entering.wait(5)
        assert native.result() == (True, [])
        assert writer.result() == "unsupported_schema"
    assert start(folder) == (True, []) and new.read_bytes() == data
    assert json.loads(old.read_bytes())["relocatedTo"] == "hades2/desired-state.json"
