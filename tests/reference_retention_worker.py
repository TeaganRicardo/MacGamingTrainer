"""Build the real Swift Save worker used by the macOS retention UI journey."""

import json
from pathlib import Path
import shutil
import sys
import tempfile

from reference_module_project import MODULE_ID, ROOT, create_swift_project, tool


def prepare_retention_worker(root: Path) -> tuple[Path, Path]:
    checkout = root / "project"
    module = create_swift_project(checkout)
    # Keep the compiled router and Core Save, replacing only the synthetic game.
    fixture = ROOT / "tests/fixtures/reference_fixture/RetentionWorker.swift"
    shutil.copy2(fixture, module / "worker/ReferenceWorker.swift")
    manifest = module / "module.json"
    raw = json.loads(manifest.read_bytes())
    raw["saveManagement"]["roots"] = [{"id": "main", "path": str(module / "fixture-saves"), "include": ["*.sav"]}]
    raw["saveManagement"]["restorePolicy"] = "stoppedOnly"
    manifest.write_text(json.dumps(raw), encoding="utf-8")
    worker = root / "worker"
    tool(checkout, "build_swift_worker.py", MODULE_ID, "--development", "--output", worker)
    return worker, manifest


def check_worker():
    sys.path.insert(0, str(ROOT))
    from Tools.headless_worker import WorkerSession

    with tempfile.TemporaryDirectory(prefix="mgt-retention-worker-") as temporary:
        root = Path(temporary)
        worker, manifest = prepare_retention_worker(root)
        with WorkerSession([worker, manifest, "--game", MODULE_ID], home=root / "home", manifest=manifest) as session:
            def command(request_id, command_name, **params):
                response = session.send({"id": request_id, "command": command_name, "params": params})
                assert response["ok"], response
                return response["result"]

            state = command("start", "core.save.list")
            initial, = state["snapshots"]
            assert initial["localizedPresentation"]["en"] == {"name": "Auto Snapshot", "details": ["Localized detail"]}
            assert state["storageUsage"]["automaticCount"] == 1
            key = initial["id"]
            command("observe", "fixture.observe_policy")
            learned = command("policy", "core.save.set_retention", maxCount=4, maxBytes=8 * 1024 * 1024)
            assert learned["retention"]["maxCount"] == 4 and learned["retention"]["maxBytes"] == 8 * 1024 * 1024
            kept = command("keep", "core.save.protect", snapshotId=key, protected=True)
            assert kept["storageUsage"]["protectedCount"] == 1
            returned = command("unkeep", "core.save.protect", snapshotId=key, protected=False)
            assert returned["storageUsage"]["automaticCount"] == 1
            command("interrupt", "fixture.interrupted_restore")
            stuck = command("stuck", "core.save.list")
            assert stuck["pendingRestore"]["indeterminate"] and stuck["snapshots"]
            assert command("clear-interrupt", "core.save.cancel_staged")["pendingRestore"] is None
            renamed = command("rename", "core.save.rename", snapshotId=key, name="Saved title")
            assert renamed["snapshots"][0]["name"] == "Saved title"
            command("running", "fixture.set_running", running=True)
            assert command("live-backup", "core.save.backup")["snapshots"][0]["hot"] is True
            waiting = command("stage", "core.save.restore", snapshotId=key, preserveCurrent=True)
            assert waiting["pendingRestore"]["snapshotId"] == key and not waiting["pendingRestore"]["indeterminate"]
            assert command("clear-stage", "core.save.cancel_staged")["pendingRestore"] is None
            command("stopped", "fixture.set_running", running=False)
            command("seed", "fixture.seed_recovery")
            assert command("recovery", "core.save.list")["recoveryPaths"]
            refused = session.send({"id": "missing", "command": "core.save.restore", "params": {
                "snapshotId": "snap-20261107-000000-00000000", "preserveCurrent": True,
            }})
            assert not refused["ok"] and refused["error"]["presentation"] == "host.save.error.notFound", refused
        assert (manifest.parent / "commands.jsonl").is_file()


if __name__ == "__main__":
    check_worker()
    print("swift_retention_worker_ok")
