"""Exercise Save recovery, marker interchange and Swift preference versions on synthetic trees."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

from macos_fixture_watchdog_reporting import main as check_watchdog_reporting
from portable_worker_fixture import LINUX_FLAGS, ROOT, launch_worker_fixture
from swift_test_compiler import PACKAGE_FLAGS

sys.path.insert(0, str(ROOT / "Backend"))
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_service import CoreSaveService
from core.save_editor import CatalogSaveWorkspace, SaveDomainSpec, SaveEditorSpec, SaveFieldCatalog, SaveFieldSpec
from core.structured_save_edit import StructuredSaveEligibility

MGT_PLATFORM = "both"


def service(home):
    spec = SaveManagementSpec(
        (SaveRootSpec("main", str(home / "fixture"), ("*.json", "extras/*.json")),),
        provider=None, hot_backup=True, restore_policy="stoppedOnly", staged_restore=True,
    )
    return CoreSaveService("reference_fixture", spec, home / "data", lambda: False)


def compare_paired_drafts(root, run):
    class Codec:
        def encode(self, doc):
            if doc["life"] > doc["maxLife"] or doc["active"] > doc["absorbed"]:
                raise ValueError("Invalid paired values")
            return json.dumps(doc, sort_keys=True).encode()

        def decode(self, raw):
            return json.loads(raw)

        def load(self, path):
            return self.decode(path.read_bytes())

    def write_life(doc, value):
        doc["life"] = doc["mirror"] = value

    fields = tuple(
        SaveFieldSpec(key, "player", (key,), {"en": key}, "stats", {"en": "Stats"},
                      "hero", {"en": "Hero"}, "integer", write=write_life if key == "life" else None)
        for key in ("life", "maxLife", "active", "absorbed")
    )
    source = {"rootId": "main", "relativePath": "Slot1.json"}
    spec = SaveEditorSpec(
        Codec(), StructuredSaveEligibility(editor_files=lambda _: [source], is_source=lambda _: True),
        SaveFieldCatalog((SaveDomainSpec("player", {"en": "Player"}, icon="bag"),), fields),
    )
    old, new = root / "python", root / "swift"
    for home in (old, new):
        (home / "fixture").mkdir(parents=True)
        (home / "fixture/Slot1.json").write_bytes(Codec().encode(
            dict(life=70, mirror=42, maxLife=100, active=0, absorbed=0)
        ))
    editor = CatalogSaveWorkspace.registry(lambda: service(old), spec).handle
    opened = editor("open", {"source": source})
    identity = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}

    def stage(key, value):
        return dict(command="stage", entryId=key, operation="set", value=value)

    review = {"command": "review"}
    unstage = dict(command="unstage", entryId="maxLife")
    plan = [
        stage("life", 70), stage("maxLife", 200), stage("life", 150), stage("maxLife", 220),
        stage("maxLife", 120), review, stage("life", 160), unstage, review, stage("life", 70),
        unstage, {"command": "cancel"}, stage("absorbed", 3), stage("active", 2),
        stage("absorbed", 1), review, stage("active", 3), stage("active", 0), stage("absorbed", 0),
        review, stage("life", False), stage("life", 70.0), stage("absorbed", False), review,
    ]
    expected = []
    for request in plan:
        params = identity | request
        try:
            result = editor(params.pop("command"), params)
            expected.append([a["id"] + "=" + a["after"] for a in result["actions"]])
        except ValueError:
            expected.append(["failure"])
    assert expected[2] == ["maxLife=200", "life=150"] and expected[13] == ["absorbed=3", "active=2"]
    (new / "plan.json").write_text(json.dumps(plan))
    run(new, "paired")
    actual = json.loads((new / "answers.json").read_text())
    assert actual == expected, [(q, a, b) for q, a, b in zip(plan, actual, expected) if a != b]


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
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            ROOT / "ContractFixtures/reference_module/worker/Save/ReferenceSaveCodec.swift",
            ROOT / "tests/fixtures/reference_fixture/AdditionalSaveRetention.swift",
            ROOT / "tests/fixtures/reference_fixture/HistoricalReferenceSave.swift",
            ROOT / "tests/fixtures/reference_fixture/PairedSaveDraft.swift",
            ROOT / "tests/fixtures/reference_fixture/SaveTransactionJourney.swift", "-o", binary,
        ], check=True, timeout=90)

        def run(home, action, expected=0, *, operands=()):
            result = launch_worker_fixture(
                [str(binary), str(home), action, *map(str, operands)],
                journey="native.swift_save_transactions",
                budgets={"native.swift_save_transactions": 20.0},
            )
            assert result.returncode == expected, (action, result.returncode)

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
        compare_paired_drafts(root, run)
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
    try:
        watchdog_status = check_watchdog_reporting()
    finally:
        main()
    sys.exit(watchdog_status)
