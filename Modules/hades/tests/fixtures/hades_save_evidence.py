"""Independent Hades I Save receipts and checkpoint inventories for offline fixtures."""

import gzip
from hashlib import sha256
import json
from pathlib import Path


def captured_results(name):
    with gzip.open(Path(__file__).with_name(name), "rt", encoding="utf-8") as stream:
        return json.load(stream)["results"]


def check_results(opened, actual, expected):
    for label, saved in expected.items():
        reply = actual[label]
        assert reply["ok"], (label, reply)
        result = json.dumps(reply["result"]).replace(opened["baselineGeneration"], "$generation").replace(
            opened["workspaceId"], "$workspace")
        assert json.loads(result) == saved, label


def verified_checkpoint(snapshots, snapshot_id):
    checkpoint = snapshots / snapshot_id
    inventory = json.loads((checkpoint / "manifest.json").read_bytes())
    assert (inventory["schemaVersion"], inventory["gameId"], inventory["snapshotId"]) == (1, "hades", snapshot_id)
    files = checkpoint / "files"
    listed = {files / row["rootId"] / row["relativePath"]: row for row in inventory["files"]}
    assert len(listed) == len(inventory["files"])
    assert {path for path in files.rglob("*") if path.is_file()} == listed.keys()
    for path, row in listed.items():
        data = path.read_bytes()
        assert (len(data), sha256(data).hexdigest()) == (row["size"], row["sha256"])
    return files


def typed_counter(value):
    if isinstance(value, bool):
        return {"luaType": "boolean", "value": value}
    return {"luaType": "number", "value": float(value)}
