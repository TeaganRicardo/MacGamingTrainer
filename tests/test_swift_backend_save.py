"""Exercise atomic Save recovery and marker interchange on synthetic trees only."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

# The standalone Swift editor path also runs under -I -S.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture
from reference_save_vectors import ORIGINAL, UPDATED

MGT_PLATFORM = "both"


def service(home):
    # Only the retained historical Python/Swift transaction checks need Backend.
    sys.path.insert(0, str(ROOT / "Backend"))
    from core.module_manifest import SaveManagementSpec, SaveRootSpec
    from core.save_service import CoreSaveService

    spec = SaveManagementSpec(
        (SaveRootSpec("main", str(home / "fixture"), ("*.json", "extras/*.json")),),
        provider=None, hot_backup=True, restore_policy="stoppedOnly", staged_restore=True,
    )
    return CoreSaveService("reference_fixture", spec, home / "data", lambda: False)


def check_reference_editor(root, run):
    fixture = ROOT / "ContractFixtures/reference_module"
    home = root / "reference-editor"
    slot = home / "ReferenceFixture/Saves/Slot1.json"
    slot.parent.mkdir(parents=True)
    slot.write_bytes(ORIGINAL)
    expected = home / "expected.json"
    expected.write_bytes(UPDATED)
    run(home, "reference-editor", args=(fixture / "module.json", expected))
    assert slot.read_bytes() == ORIGINAL


def check_paired_drafts(root, run):
    home = root / "paired-drafts"
    (home / "fixture").mkdir(parents=True)
    (home / "fixture/Slot1.json").write_text(json.dumps(dict(life=70, mirror=42, maxLife=100, active=0, absorbed=0)))

    def stage(key, value):
        return dict(command="stage", entryId=key, operation="set", value=value)

    review = {"command": "review"}
    unstage = dict(command="unstage", entryId="maxLife")
    # Same ordered actions/refusals as the previous Python comparison. The
    # expectations are explicit, including the retained draft after a refusal.
    cases = [
        (stage("life", 70), []),
        (stage("maxLife", 200), ["maxLife=200"]),
        (stage("life", 150), ["maxLife=200", "life=150"]),
        (stage("maxLife", 220), ["maxLife=220", "life=150"]),
        (stage("maxLife", 120), ["failure"]),
        (review, ["maxLife=220", "life=150"]),
        (stage("life", 160), ["maxLife=220", "life=160"]),
        (unstage, ["failure"]),
        (review, ["maxLife=220", "life=160"]),
        (stage("life", 70), ["maxLife=220"]),
        (unstage, []),
        ({"command": "cancel"}, []),
        (stage("absorbed", 3), ["absorbed=3"]),
        (stage("active", 2), ["absorbed=3", "active=2"]),
        (stage("absorbed", 1), ["failure"]),
        (review, ["absorbed=3", "active=2"]),
        (stage("active", 3), ["absorbed=3", "active=3"]),
        (stage("active", 0), ["absorbed=3"]),
        (stage("absorbed", 0), []),
        (review, []),
        (stage("life", False), ["failure"]),
        (stage("life", 70.0), ["failure"]),
        (stage("absorbed", False), ["failure"]),
        (review, []),
    ]
    plan, expected = map(list, zip(*cases, strict=True))
    (home / "plan.json").write_text(json.dumps(plan))
    run(home, "paired")
    actual = json.loads((home / "answers.json").read_text())
    assert len(actual) == len(expected)
    for request, observed, answer in zip(plan, actual, expected, strict=True):
        assert observed == answer, (request, observed, answer)


def main(*, offline_editor_only=False):
    with tempfile.TemporaryDirectory(prefix="mgt-save-worker-") as temporary:
        root = Path(temporary).resolve()
        binary = root / "SaveProbe"
        subprocess.run([
            "swiftc", "-swift-version", "6", *LINUX_FLAGS, ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Backend/State/LinuxSHA256.swift",
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            ROOT / "ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift",
            ROOT / "tests/fixtures/reference_fixture/ReferenceSaveJourney.swift",
            ROOT / "tests/fixtures/reference_fixture/PairedSaveDraft.swift",
            ROOT / "tests/fixtures/reference_fixture/SaveTransactionJourney.swift", "-o", binary,
        ], check=True, timeout=90)

        def run(home, action, expected=0, *, args=()):
            result = launch_worker_fixture([str(binary), str(home), action, *args], journey="native.swift_save_transactions",
                                    budgets={"native.swift_save_transactions": 20.0})
            assert result.returncode == expected, (action, result.returncode)

        check_reference_editor(root, run)
        check_paired_drafts(root, run)
        if offline_editor_only:
            return

        launch_worker_fixture(
            [sys.executable, "-I", "-S", str(ROOT / "tests/fixtures/reference_fixture/worker_storage.py"),
             "transactions", str(binary)], cwd=root, check=True, journey="native.swift_storage_transactions",
            budgets={"native.swift_storage_transactions": 30.0},
        )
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline-editor-only", action="store_true")
    main(offline_editor_only=parser.parse_args().offline_editor_only)
