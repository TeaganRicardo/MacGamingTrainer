"""Structured percent metadata and actual, disposable Save review/apply/reopen."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory
import sys

from reference_generic_save_worker import prepare_generic_save_worker

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from Tools.headless_worker import WorkerSession  # noqa: E402


def check_save_speed_percent(worker, manifest, home):
    slot = manifest.parent / "saves/Slot1.json"
    original = json.loads(slot.read_text())

    def session():
        return WorkerSession([str(worker), str(manifest), "--game", "reference_fixture"], home=home, manifest=manifest)

    source = {"rootId": "main", "relativePath": "Slot1.json"}

    def send(w, cmd, **params):
        nonlocal count
        count += 1
        raw = w.send({"id": str(count), "command": "save_editor_" + cmd, "params": params})
        assert raw["ok"], raw
        return raw["result"]

    count = 0

    def open_row(w):
        offer = send(w, "open", source=source)
        ids = {k: offer[k] for k in ("workspaceId", "baselineGeneration")}
        page = send(w, "query", domain="inventory", **ids)
        return ids, next(r for r in page["rows"] if r["id"] == "inventory.speed")

    with session() as w:
        ids, row = open_row(w)
        assert (row["value"], row["displayValue"], row["relativePercentBasis"]) == (1.25, "125%", "sampleSpeed")
        bad = w.send({"id": "inexact-wide", "command": "save_editor_stage",
                      "params": {**ids, "entryId": row["id"], "operation": "set", "value": 2**64 + 1}})
        assert not bad["ok"] and bad["error"]["code"] == "invalid_request", bad
        review = send(w, "stage", entryId=row["id"], operation="set", value=1.5, **ids)
        (action,) = review["actions"]
        assert (action["before"], action["after"], action["value"]) == ("125%", "150%", 1.5)
        assert json.loads(slot.read_text()) == original
        assert send(w, "apply", **ids)["verified"]
    expected = dict(original, inventory=dict(original["inventory"], speed=1.5))
    assert json.loads(slot.read_text()) == expected
    with session() as w:
        _, row = open_row(w)
        assert row["value"] == 1.5 and row["displayValue"] == "150%"


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        worker, manifest = prepare_generic_save_worker(root)
        home = root / "home"
        home.mkdir()
        check_save_speed_percent(worker, manifest, home)
    print("Reference structured Save percent round trip passed")
