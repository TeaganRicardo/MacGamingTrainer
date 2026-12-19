"""Exercise Save recovery, marker interchange and Swift preference versions on synthetic trees."""

from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from macos_fixture_watchdog_reporting import main as check_watchdog_reporting
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture
from swift_test_compiler import PACKAGE_FLAGS

def check_paired_drafts(root, run):
    def stage(key, value):
        return dict(command="stage", entryId=key, operation="set", value=value)

    review = {"command": "review"}
    unstage = dict(command="unstage", entryId="maxLife")
    # Expected staged operations are explicit: a refusal leaves the previous
    # paired draft unchanged. A no-op must neither touch disk nor stage a row.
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
    slot = root / "fixture/Slot1.json"
    slot.parent.mkdir(parents=True)
    original = b'{"absorbed": 0, "active": 0, "life": 70, "maxLife": 100, "mirror": 42}'
    slot.write_bytes(original)
    (root / "plan.json").write_text(json.dumps([command for command, _ in cases]))
    run(root, "paired")
    actual = json.loads((root / "answers.json").read_text())
    assert len(actual) == len(cases)
    assert all(observed == expected for observed, (_, expected) in zip(actual, cases)), (cases, actual)
    assert json.loads(slot.read_bytes()) == json.loads(original) | {"K": 7, "resource": 0}


def recovery_marker(home, target, baseline):
    folder, = (home / "data/reference_fixture/saves/transactions").glob(".rollback-*")
    marker = folder / "unresolved-targets.json"
    recorded, = json.loads(marker.read_bytes())["targets"]
    assert recorded == {"rootId": "main", "relativePath": "Slot1.json", "path": str(target),
                        "sha256": sha256(baseline).hexdigest(), "resolved": False}, recorded
    return folder, marker


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-save-worker-") as temporary:
        root = Path(temporary).resolve()
        binary = root / "SaveProbe"
        subprocess.run([
            "swiftc", "-swift-version", "6", *PACKAGE_FLAGS, *LINUX_FLAGS,
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            ROOT / "Sources/Backend/State/VersionedDocumentStore.swift",
            ROOT / "Sources/Backend/State/LinuxSHA256.swift",
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            ROOT / "ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift",
            ROOT / "tests/fixtures/reference_fixture/AdditionalSaveRetention.swift",
            ROOT / "tests/fixtures/reference_fixture/HistoricalReferenceSave.swift",
            ROOT / "tests/fixtures/reference_fixture/PairedSaveDraft.swift",
            ROOT / "tests/fixtures/reference_fixture/SaveOwnershipJourney.swift",
            ROOT / "tests/fixtures/reference_fixture/SaveTransactionJourney.swift", "-o", binary,
        ], check=True, timeout=90)

        def run(home, action, expected=0, *, operands=(), capture=False):
            result = launch_worker_fixture(
                [str(binary), str(home), action, *map(str, operands)],
                journey="native.swift_save_transactions",
                budgets={"native.swift_save_transactions": 20.0}, capture_output=capture,
            )
            assert result.returncode == expected, (action, result.returncode, result.stderr)
            return result.stdout

        run(
            root / "reference-history",
            "reference-history",
            operands=(
                ROOT / "tests/fixtures/reference_fixture/historical_reference_save",
                ROOT / "ContractFixtures/reference_module/module.json",
            ),
        )
        run(root / "retention-contracts", "retention-contracts")
        for mode, seconds in (("transactions", 30.0), ("versions", 15.0)):
            journey = f"native.swift_storage_{mode}"
            launch_worker_fixture(
                [sys.executable, "-I", "-S", str(ROOT / "tests/fixtures/reference_fixture/worker_storage.py"),
                 mode, str(binary)], cwd=root, check=True, journey=journey, budgets={journey: seconds},
            )
        check_paired_drafts(root / "paired-drafts", run)
        home = root / "main"
        run(home, "normal")
        def state(home, action="list"):
            return json.loads(run(home, action, capture=True))

        current = state(home)
        assert not current["recoveryPaths"] and all(row["valid"] for row in current["snapshots"])
        assert current["retention"]["maxCount"] == 1
        assert current["storageUsage"]["protectedCount"] >= 2
        manual = next(row for row in current["snapshots"] if row["name"] == "手动")
        assert manual["hot"] and manual["protected"] and manual["fileCount"] == 3
        slot = home / "fixture/Slot1.json"
        original = slot.read_bytes()
        # Historical on-disk shape: write the intent independently, without
        # going through the Swift producer that we expect to consume it.
        marker = home / "data/reference_fixture/saves/staged-restore.json"
        intent = json.dumps({"snapshotId": manual["id"], "preserveCurrent": True, "stagedAt": "2026-01-01T00:00:00Z"})
        marker.write_text(intent)
        slot.write_bytes(b"modified")
        run(home, "claim")
        assert slot.read_bytes() == original and state(home)["pendingRestore"] is None
        assert not marker.exists()
        claim = marker.with_name(".staged-restore-applying-interrupted.json")
        claim.write_text(intent)
        old_bytes = claim.read_bytes()
        run(home, "indeterminate")
        assert claim.read_bytes() == old_bytes and state(home)["pendingRestore"]["indeterminate"]
        assert state(home, "cancel-staged")["operation"]["cancelled"] and not claim.exists()

        for action, code in (("killed", 73), ("interrupted", 0)):
            case = root / action
            (case / "fixture").mkdir(parents=True)
            selected = case / "fixture/Slot1.json"
            selected.write_bytes(original)
            run(case, action, code)
            run(case, "verify")
            preserved, marker = recovery_marker(case, selected, original)
            copy = preserved / "files/main/Slot1.json"
            assert copy.read_bytes() == original and json.loads(selected.read_bytes())["gold"] == 81
            # Restore the exact captured bytes, then start another Swift worker.
            selected.write_bytes(copy.read_bytes())
            assert str(preserved) in state(case, "resolve-recovery")["recoveryPaths"]
            assert json.loads(marker.read_bytes())["targets"][0]["resolved"] is True
            assert copy.read_bytes() == original

        for action in ("moved", "moved-two-writers"):
            case = root / action
            selected = case / "fixture/Slot1.json"
            selected.parent.mkdir(parents=True)
            selected.write_bytes(original)
            run(case, action)
            assert selected.read_bytes() == b"unrelated"
            recovery, _ = recovery_marker(case, selected, original)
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
            # Inventory after a restart must not restore or prune any evidence.
            assert str(recovery) in state(case)["recoveryPaths"]
            assert selected.read_bytes() == b"unrelated" and live.is_file() and held.is_file()

        # An otherwise intact snapshot must reject a member modified after capture.
        member = Path(manual["path"]) / "files/main/Slot1.json"
        member.write_bytes(b"invalid")
        run(home, "tamper")
        assert slot.read_bytes() == original


if __name__ == "__main__":
    try:
        watchdog_status = check_watchdog_reporting()
    finally:
        main()
    sys.exit(watchdog_status)
