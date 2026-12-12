"""Exercise atomic Save recovery and marker interchange on synthetic trees only."""

MGT_PLATFORM = "macos"

import json
from pathlib import Path
import subprocess
import sys
import tempfile

from macos_fixture_policy import launch_fixture

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_service import CoreSaveService


def service(home):
    spec = SaveManagementSpec(
        (SaveRootSpec("main", str(home / "fixture"), ("*.json", "extras/*.json")),),
        provider=None, hot_backup=True, restore_policy="stoppedOnly", staged_restore=True,
    )
    return CoreSaveService("reference_fixture", spec, home / "data", lambda: False)


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-save-worker-") as temporary:
        root = Path(temporary).resolve()
        binary = root / "SaveProbe"
        subprocess.run([
            "swiftc", "-swift-version", "6", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            ROOT / "tests/fixtures/reference_fixture/SaveTransactionJourney.swift", "-o", binary,
        ], check=True, timeout=90)

        def run(home, action, expected=0):
            result = launch_fixture([str(binary), str(home), action], journey="native.swift_save_transactions",
                                    budgets={"native.swift_save_transactions": 20.0})
            assert result.returncode == expected, (action, result.returncode)

        home = root / "main"
        run(home, "normal")
        previous = service(home)
        state = previous.list_state()
        assert not state["recoveryPaths"] and all(row["valid"] for row in state["snapshots"])
        assert state["retention"]["maxCount"] == 1
        assert state["storageUsage"]["protectedCount"] >= 2
        manual = next(row for row in state["snapshots"] if row["name"] == "手动")
        assert manual["hot"] and manual["protected"] and manual["fileCount"] == 3
        slot = home / "fixture/Slot1.json"
        original = slot.read_bytes()
        # Python stages; Swift claims. Both preserve the same set of paths.
        previous._stage(manual["id"], True)
        slot.write_bytes(b"modified")
        run(home, "claim")
        assert slot.read_bytes() == original and previous.pending_restore() is None
        previous._stage(manual["id"], True)
        marker = previous._staged_path()
        claim = marker.with_name(".staged-restore-applying-interrupted.json")
        marker.rename(claim)
        run(home, "indeterminate")
        assert claim.is_file() and previous.pending_restore()["indeterminate"]
        previous.cancel_staged()

        for action, code in (("killed", 73), ("interrupted", 0)):
            case = root / action
            (case / "fixture").mkdir(parents=True)
            selected = case / "fixture/Slot1.json"
            selected.write_bytes(original)
            run(case, action, code)
            run(case, "verify")
            old = service(case)
            records = old.recovery_targets()
            assert len(records) == 1 and records[0]["targetPath"] == str(selected), records
            preserved = Path(records[0]["recoveryPath"])
            copy = preserved / "files/main/Slot1.json"
            assert copy.read_bytes() == original and json.loads(selected.read_bytes())["gold"] == 81
            # Explicit owner recovery, followed by an old-worker restart. Both
            # tools leave recovery evidence on disk even after resolution.
            selected.write_bytes(copy.read_bytes())
            assert service(case).recovery_targets() == ()
            assert copy.read_bytes() == original

        for action in ("moved", "moved-two-writers"):
            case = root / action
            selected = case / "fixture/Slot1.json"
            selected.parent.mkdir(parents=True)
            selected.write_bytes(original)
            run(case, action)
            assert selected.read_bytes() == b"unrelated"
            record, = service(case).recovery_targets()
            assert record["targetPath"] == str(selected)
            recovery = Path(record["recoveryPath"])
            assert (recovery / "files/main/Slot1.json").read_bytes() == original
            row, = json.loads((recovery / "hot-files.json").read_text())["files"]
            assert row["target"] == str(selected) and not Path(row["holdingPath"]).exists()
            held = recovery / "hot-displaced/main/Slot1.json"
            live = recovery / "hot-relocated-live/main/Slot1.json"
            assert Path(row["recoveryCopyPath"]) == held
            assert Path(row["relocatedLiveCopyPath"]) == live
            assert held.read_bytes() == (case / "moved" / Path(row["holdingPath"]).name).read_bytes() == b"concurrent-held"
            assert live.read_bytes() == (case / "moved/Slot1.json").read_bytes()
            if action == "moved-two-writers":
                assert live.read_bytes() == b"concurrent-live"
            else:
                assert json.loads(live.read_bytes())["gold"] == 81
            # Switching back to Python must not restore or prune any evidence.
            assert str(recovery) in service(case).list_state()["recoveryPaths"]
            assert selected.read_bytes() == b"unrelated" and live.is_file() and held.is_file()

        # The Python snapshot is intact but a member was modified afterwards.
        member = Path(manual["path"]) / "files/main/Slot1.json"
        member.write_bytes(b"invalid")
        run(home, "tamper")
        assert slot.read_bytes() == original


if __name__ == "__main__":
    main()
