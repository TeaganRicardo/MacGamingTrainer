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


if __name__ == "__main__":
    probe = Path(sys.argv[2]).resolve()

    def run(home, action, expected=0):
        result = subprocess.run([probe, home, action], timeout=15, cwd=home,
                                env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.defpath))
        assert result.returncode == expected, (action, result.returncode)

    with tempfile.TemporaryDirectory() as directory:
        {"versions": versions, "transactions": transactions}[sys.argv[1]](Path(directory).resolve(), run)
