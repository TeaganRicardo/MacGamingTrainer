"""#1528: run either prebuilt storage probe with python3 -I -S, no backend oracle."""

from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def versions(home, run):
    settings = home / "settings.json"
    settings.write_bytes(b'{"schemaVersion":1,"enabled":true}')
    future = home / "future.json"
    original = b'{"schemaVersion":3,"opaque":18446744073709551617}'
    future.write_bytes(original)
    run(home, "versions")
    assert json.loads(settings.read_bytes()) == {"schemaVersion": 2, "enabled": False}
    assert future.read_bytes() == original


def transactions(base, run):
    for action, code in (("killed", 73), ("interrupted", 0)):
        home = base / action
        slot = home / "fixture/Slot1.json"
        slot.parent.mkdir(parents=True)
        original = b'{"formatVersion":1,"gold":1}'
        slot.write_bytes(original)
        sibling = slot.with_name("Slot2.json")
        sibling.write_bytes(b'{"formatVersion":1,"gold":2}')
        run(home, action, code)
        # A fresh owner must refuse a second write, not replay or undo the first.
        run(home, "verify")
        assert slot.read_bytes() == b'{"formatVersion":1,"gold":81}'
        assert sibling.read_bytes() == b'{"formatVersion":1,"gold":2}'
        marker, = (home / "data").rglob("unresolved-targets.json")
        record, = json.loads(marker.read_bytes())["targets"]
        assert record == {"rootId": "main", "relativePath": slot.name, "path": str(slot),
                          "sha256": sha256(original).hexdigest(), "resolved": False}
        assert (marker.parent / "files/main/Slot1.json").read_bytes() == original
        if action == "killed":
            run(home, "retention-after-interruption")
    def slot_home(name):
        home = base / name
        (home / "fixture").mkdir(parents=True)
        (home / "fixture/Slot1.json").write_bytes(original)
        (home / "fixture/Slot2.json").write_bytes(b'{"formatVersion":1,"gold":2}')
        return home

    home = slot_home("competing-read")
    run(home, "ownership-interrupt", 73)
    run(home, "verify")
    marker, = (home / "data").rglob("unresolved-targets.json")
    assert json.loads(marker.read_bytes())["targets"][0]["resolved"] is False
    assert (marker.parent / "files/main/Slot1.json").read_bytes() == original
    assert (home / "fixture/Slot2.json").read_bytes() == b'{"formatVersion":1,"gold":27}'

    home = slot_home("pre-install-loss")
    run(home, "ownership-capture", 74)
    transactions_dir = home / "data/reference_fixture/saves/transactions"
    assert not list(transactions_dir.glob(".rollback-*")), "partial capture was published for recovery"
    assert (home / "fixture/Slot1.json").read_bytes() == original
    assert (home / "fixture/Slot2.json").read_bytes() == b'{"formatVersion":1,"gold":2}'
    # The new slot was never in the capture, let alone written by the interrupted owner.
    (home / "fixture/Slot3.json").write_bytes(b'{"formatVersion":1,"gold":3}')
    run(home, "ownership-after-capture")

    # Keep the older markerless format conservative: real captured bytes differ from live.
    home = slot_home("legacy-markerless")
    legacy = home / "data/reference_fixture/saves/transactions/.rollback-legacy/files/main"
    legacy.mkdir(parents=True)
    (legacy / "Slot1.json").write_bytes(original)
    (home / "fixture/Slot1.json").write_bytes(b'{"formatVersion":1,"gold":81}')
    run(home, "verify")
    assert (legacy / "Slot1.json").read_bytes() == original

    run(slot_home("replace-staged"), "ownership-staged")
    run(slot_home("restage-identity"), "ownership-restage-identity")
    retention(base, run)


def retention(base, run):
    def value(gold):
        return f'{{"formatVersion":1,"gold":{gold}}}'.encode()

    def setup(name):
        home = base / name
        fixture = home / "fixture"
        fixture.mkdir(parents=True)
        (fixture / "Slot1.json").write_bytes(value(1))
        (fixture / "Slot2.json").write_bytes(value(2))
        storage = home / "data/reference_fixture/saves"
        storage.mkdir(parents=True)
        return home, fixture, storage

    def snapshots(storage):
        return {
            path.parent.name: (
                json.loads(path.read_bytes())["retentionEligible"],
                (path.parent / "files/main/Slot1.json").read_bytes(),
            )
            for path in (storage / "snapshots").glob("*/manifest.json")
        }

    home, fixture, storage = setup("future-retention")
    policy = storage / "automatic-backup-policy.json"
    future = b'{"schemaVersion":2,"maxCount":1,"maxBytes":1,"opaque":18446744073709551617}\r\n'
    policy.write_bytes(future)
    run(home, "retention-future")
    assert policy.read_bytes() == future
    stored = snapshots(storage)
    expected = {(True, value(gold)) for gold in [1, *range(11, 31)]}
    assert len(stored) == len(expected) and set(stored.values()) == expected
    assert (fixture / "Slot1.json").read_bytes() == value(31)
    assert (fixture / "Slot2.json").read_bytes() == value(2)

    home, fixture, storage = setup("pinned-retention")
    run(home, "retention-pinned")
    policy = storage / "automatic-backup-policy.json"
    assert json.loads(policy.read_bytes()) == {"schemaVersion": 1, "maxCount": 1, "maxBytes": 1}
    retained = snapshots(storage)
    pinned = json.loads((storage / "staged-restore.json").read_bytes())["snapshotId"]
    assert retained.pop(pinned) == (True, value(1))
    assert sorted(retained.values()) == [(False, value(12)), (True, value(12))]
    assert (fixture / "Slot1.json").read_bytes() == value(13)
    assert (fixture / "Slot2.json").read_bytes() == value(2)


if __name__ == "__main__":
    probe = Path(sys.argv[2]).resolve()

    def run(home, action, expected=0):
        tables = Path(__file__).resolve().parents[3] / "ContractFixtures/reference_module/frontend/Presentation/Localization"
        result = subprocess.run([probe, home, action], timeout=15, cwd=home,
                                env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.defpath,
                                         MGT_WORKER_LOCALIZATION_FILES=json.dumps([str(p) for p in tables.glob("*.json")])))
        assert result.returncode == expected, (action, result.returncode)

    with tempfile.TemporaryDirectory() as directory:
        {"versions": versions, "transactions": transactions}[sys.argv[1]](Path(directory).resolve(), run)
